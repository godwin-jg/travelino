import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/gemini_service.dart';

import '../../support/api_proxy_fakes.dart';

String sseEvent(String text, {String? finish}) => 'data: ${jsonEncode({
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': text},
            ],
          },
          'finishReason': ?finish,
        },
      ],
    })}\n\n';

Map<String, Object?> textResponse(String text) => {
      'candidates': [
        {
          'content': {
            'role': 'model',
            'parts': [
              {'text': text},
            ],
          },
          'finishReason': 'STOP',
        },
      ],
    };

class Captured {
  final requests = <http.BaseRequest>[];
  final bodies = <String>[];
  http.BaseRequest get last => requests.last;
}

http.StreamedResponse jsonResponse(Object body, [int status = 200]) =>
    http.StreamedResponse(
      Stream.value(utf8.encode(jsonEncode(body))),
      status,
      headers: {'content-type': 'application/json'},
    );

MockClient recordingClient(
  Captured captured,
  FutureOr<http.StreamedResponse> Function(http.BaseRequest request) respond,
) =>
    MockClient.streaming((request, body) async {
      captured.requests.add(request);
      captured.bodies.add(await utf8.decodeStream(body));
      return respond(request);
    });

void main() {
  setUp(useProxyMode);
  tearDown(resetApiProxyOverrides);

  group('ProxyGenerativeHttpClient.rewrite', () {
    final base = Uri.parse(testProxyBase);

    test('maps the Gemini path under <baseUri>/gemini', () {
      expect(
        ProxyGenerativeHttpClient.rewrite(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
          ),
          base,
        ).toString(),
        '$testProxyBase/gemini/v1beta/models/plan:generateContent',
      );
    });

    test('keeps the query (alt=sse)', () {
      expect(
        ProxyGenerativeHttpClient.rewrite(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/workhorse:streamGenerateContent?alt=sse',
          ),
          base,
        ).toString(),
        '$testProxyBase/gemini/v1beta/models/workhorse:streamGenerateContent?alt=sse',
      );
    });

    test('refuses any other host', () {
      expect(
        () => ProxyGenerativeHttpClient.rewrite(
          Uri.parse('https://example.com/v1beta/models/plan:generateContent'),
          base,
        ),
        throwsArgumentError,
      );
    });
  });

  group('ProxyGenerativeHttpClient.send', () {
    test('drops x-goog-api-key, adds auth, forwards the body', () async {
      final captured = Captured();
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(captured, (_) => jsonResponse({'ok': true})),
      );

      final response = await client.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
        ),
        headers: {
          'x-goog-api-key': 'SECRET',
          'x-goog-api-client': 'genai-dart/0.4.7',
          'Content-Type': 'application/json',
        },
        body: '{"contents":[]}',
      );

      expect(response.statusCode, 200);
      final request = captured.last;
      expect(request.method, 'POST');
      expect(request.url.toString(),
          '$testProxyBase/gemini/v1beta/models/plan:generateContent');
      final headers = {
        for (final e in request.headers.entries) e.key.toLowerCase(): e.value,
      };
      expect(headers.containsKey('x-goog-api-key'), isFalse);
      expect(headers.values, isNot(contains('SECRET')));
      expect(headers['authorization'], 'Bearer $testAccessToken');
      expect(headers['apikey'], testAnonKey);
      expect(headers['content-type'], startsWith('application/json'));
      expect(headers['x-goog-api-client'], 'genai-dart/0.4.7');
      expect(captured.bodies.single, '{"contents":[]}');
    });

    test('signed out: throws ApiAuthException before any request', () async {
      useSignedOut();
      final captured = Captured();
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(captured, (_) => jsonResponse({})),
      );

      await expectLater(
        client.post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
          ),
          body: '{}',
        ),
        throwsA(isA<ApiAuthException>()),
      );
      expect(captured.requests, isEmpty);
    });

    test('quota 429 throws ApiQuotaExceededException', () async {
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(
          Captured(),
          (_) => jsonResponse(quotaBody(bucket: 'gemini_heavy'), 429),
        ),
      );

      await expectLater(
        client.post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
          ),
          body: '{}',
        ),
        throwsA(
          isA<ApiQuotaExceededException>()
              .having((e) => e.bucket, 'bucket', 'gemini_heavy'),
        ),
      );
    });

    test("Google's own 429 reaches the SDK unchanged", () async {
      final google = {
        'error': {
          'code': 429,
          'message': 'Resource has been exhausted',
          'status': 'RESOURCE_EXHAUSTED',
        },
      };
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(Captured(), (_) => jsonResponse(google, 429)),
      );

      final response = await client.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
        ),
        body: '{}',
      );
      expect(response.statusCode, 429);
      expect(jsonDecode(response.body), google);
    });

    test("the proxy's own 5xx throws ApiProxyException with its message",
        () async {
      for (final (code, reason) in [
        (503, 'upstream_limited'),
        (503, 'not_configured'),
        (502, 'upstream_error'),
      ]) {
        final client = ProxyGenerativeHttpClient(
          inner: recordingClient(
            Captured(),
            (_) => jsonResponse(
              proxyErrorBody(code: code, reason: reason, message: 'Busy.'),
              code,
            ),
          ),
        );

        await expectLater(
          client.post(
            Uri.parse(
              'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
            ),
            body: '{}',
          ),
          throwsA(
            isA<ApiProxyException>()
                .having((e) => e.reason, 'reason', reason)
                .having((e) => e.statusCode, 'statusCode', code)
                .having((e) => e.message, 'message', 'Busy.'),
          ),
          reason: reason,
        );
      }
    });

    test("Google's own 5xx reaches the SDK unchanged", () async {
      final google = {
        'error': {
          'code': 500,
          'message': 'Internal error encountered.',
          'status': 'INTERNAL',
        },
      };
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(Captured(), (_) => jsonResponse(google, 500)),
      );

      final response = await client.post(
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
        ),
        body: '{}',
      );
      expect(response.statusCode, 500);
      expect(jsonDecode(response.body), google);
    });

    test('a streamed response is passed on chunk by chunk', () async {
      final upstream = StreamController<List<int>>();
      final client = ProxyGenerativeHttpClient(
        inner: recordingClient(
          Captured(),
          (_) => http.StreamedResponse(upstream.stream, 200),
        ),
      );

      final request = http.Request(
        'POST',
        Uri.parse(
          'https://generativelanguage.googleapis.com/v1beta/models/plan:streamGenerateContent?alt=sse',
        ),
      )..body = '{}';
      final response = await client.send(request);
      final chunks = StreamIterator(response.stream);

      upstream.add(utf8.encode('first'));
      expect(await chunks.moveNext(), isTrue);
      expect(utf8.decode(chunks.current), 'first');
      expect(upstream.isClosed, isFalse,
          reason: 'first chunk must arrive while upstream is still open');

      upstream.add(utf8.encode('second'));
      expect(await chunks.moveNext(), isTrue);
      expect(utf8.decode(chunks.current), 'second');

      // close() completes once the listener has seen "done".
      final closed = upstream.close();
      expect(await chunks.moveNext(), isFalse);
      await closed;
    });
  });

  group('GenerativeModel through the proxy', () {
    test('generateContentStream streams through, alt=sse kept', () async {
      final captured = Captured();
      final upstream = StreamController<List<int>>();
      final model = GenerativeModel(
        model: kProxyPlanModel,
        apiKey: kProxyPlaceholderApiKey,
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(
            captured,
            (_) => http.StreamedResponse(upstream.stream, 200),
          ),
        ),
      );

      final chunks = StreamIterator(
        model.generateContentStream([Content.text('hi')]),
      );
      final first = chunks.moveNext();
      upstream.add(utf8.encode(sseEvent('Hel')));
      expect(await first, isTrue);
      expect(chunks.current.text, 'Hel');
      expect(upstream.isClosed, isFalse);

      upstream.add(utf8.encode(sseEvent('lo', finish: 'STOP')));
      expect(await chunks.moveNext(), isTrue);
      expect(chunks.current.text, 'lo');
      // close() completes once the listener has seen "done".
      final closed = upstream.close();
      expect(await chunks.moveNext(), isFalse);
      await closed;

      final url = captured.last.url;
      expect(url.toString(),
          '$testProxyBase/gemini/v1beta/models/plan:streamGenerateContent?alt=sse');
      expect(captured.last.headers.keys.map((k) => k.toLowerCase()),
          isNot(contains('x-goog-api-key')));
    });
  });

  group('GeminiService.proxied', () {
    test('uses logical model names; plan candidates stay distinct', () async {
      final captured = Captured();
      final service = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(
            captured,
            (_) => jsonResponse(textResponse('[]')),
          ),
        ),
      );

      expect(service.viaProxy, isTrue);
      expect(service.planModelId, kProxyPlanModel);
      expect(service.planBackupModelId, kProxyPlanBackupModel);

      await service.matchVibe(vibeQuery: 'calm', places: const []);
      expect(captured.last.url.path,
          '/functions/v1/api-proxy/gemini/v1beta/models/workhorse:generateContent');

      await service.generateTeasers(city: 'Goa');
      expect(captured.last.url.path,
          '/functions/v1/api-proxy/gemini/v1beta/models/budget:generateContent');
    });

    test('plan deadline: proxy capped at 140 s, direct unchanged', () {
      const fiveMinutes = Duration(minutes: 5);
      final proxied = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(Captured(), (_) => jsonResponse({})),
        ),
      );
      expect(proxied.planDeadline(fiveMinutes), const Duration(seconds: 140));

      useProxyMode(extraEnv: 'AI_PROXY_MAX_STREAM_SECONDS=380');
      expect(proxied.planDeadline(fiveMinutes), fiveMinutes);
      expect(proxied.planDeadline(const Duration(minutes: 10)),
          const Duration(seconds: 380));

      final model = GenerativeModel(model: 'm', apiKey: 'k');
      final direct = GeminiService(
        expert: model,
        workhorse: model,
        budget: model,
        planModelId: 'p',
        planBackupModelId: 'pb',
      );
      useProxyMode();
      expect(direct.viaProxy, isFalse);
      expect(direct.planDeadline(fiveMinutes), fiveMinutes);
    });

    test('quota 429: GeminiException with the message, no retry', () async {
      final captured = Captured();
      final service = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(
            captured,
            (_) => jsonResponse(
              quotaBody(
                bucket: 'gemini_heavy',
                message: "You've reached today's limit for AI plans.",
              ),
              429,
            ),
          ),
        ),
      );

      final stream = service.generatePlanStream(
        startLocation: 'A',
        endLocation: 'B',
        selectedPlaces: const [
          {'place_id': 'p', 'name': 'Fort', 'lat': 1.0, 'lng': 1.0},
        ],
        route: const {'summary': 'r'},
        durationDays: 1,
      );
      await expectLater(
        stream.drain<void>(),
        throwsA(
          isA<GeminiException>()
              .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isTrue)
              .having((e) => e.isProxyRefusal, 'isProxyRefusal', isTrue)
              .having((e) => e.message, 'message',
                  "You've reached today's limit for AI plans."),
        ),
      );
      expect(captured.requests, hasLength(1),
          reason: 'the backup model must not be tried');

      await expectLater(
        service.generatePlan(
          startLocation: 'A',
          endLocation: 'B',
          selectedPlaces: const [],
          route: const {},
        ),
        throwsA(isA<GeminiException>()
            .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isTrue)),
      );
      expect(captured.requests, hasLength(2));

      await expectLater(
        service.answerLandmarkQuestion(
          question: 'When was it built?',
          placeContext: const {'name': 'Fort'},
        ),
        throwsA(isA<GeminiException>().having(
          (e) => e.toString(),
          'message',
          "You've reached today's limit for AI plans.",
        )),
      );
      expect(captured.requests, hasLength(3));
    });

    test('proxy 503 on non-streaming calls: its message, never raw JSON, '
        'no retry', () async {
      const busy = 'Travelino is busy right now. Please try again later.';
      const unavailable = "This feature isn't available right now.";
      var body = proxyErrorBody(
        code: 503,
        reason: 'upstream_limited',
        message: busy,
      );
      final captured = Captured();
      final service = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(captured, (_) => jsonResponse(body, 503)),
        ),
      );
      Matcher readable(String message) => throwsA(
            isA<GeminiException>()
                .having((e) => e.toString(), 'message', message)
                .having((e) => e.isProxyRefusal, 'isProxyRefusal', isTrue)
                .having((e) => e.isQuotaExceeded, 'isQuotaExceeded', isFalse),
          );

      await expectLater(
        service.matchVibe(vibeQuery: 'calm', places: const []),
        readable(busy),
      );
      expect(captured.requests, hasLength(1));

      await expectLater(
        service.answerLandmarkQuestion(
          question: 'When was it built?',
          placeContext: const {'name': 'Fort'},
        ),
        readable(busy),
      );
      expect(captured.requests, hasLength(2));

      body = proxyErrorBody(
        code: 503,
        reason: 'not_configured',
        message: unavailable,
      );
      await expectLater(
        service.summarizeJournalEntry(rawData: 'day 1'),
        readable(unavailable),
      );
      await expectLater(
        service.suggestReroute(
          currentLocation: const {'lat': 1.0},
          remainingStops: const [],
          reason: 'closure',
        ),
        readable(unavailable),
      );
      expect(captured.requests, hasLength(4));

      // A refusal is not retried on the backup plan model either.
      await expectLater(
        service.generatePlan(
          startLocation: 'A',
          endLocation: 'B',
          selectedPlaces: const [],
          route: const {},
        ),
        readable(unavailable),
      );
      expect(captured.requests, hasLength(5));
    });

    test('proxy 502 upstream_error: the plan stream fails over to the backup '
        'model', () async {
      final captured = Captured();
      final service = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(captured, (_) {
            if (captured.requests.length == 1) {
              return jsonResponse(
                proxyErrorBody(
                  code: 502,
                  reason: 'upstream_error',
                  message:
                      "The service didn't respond. Please try again in a moment.",
                ),
                502,
              );
            }
            return http.StreamedResponse(
              Stream.value(utf8.encode(sseEvent('{}', finish: 'STOP'))),
              200,
            );
          }),
        ),
      );

      final chunks = await service
          .generatePlanStream(
            startLocation: 'A',
            endLocation: 'B',
            selectedPlaces: const [
              {'place_id': 'p', 'name': 'Fort', 'lat': 1.0, 'lng': 1.0},
            ],
            route: const {'summary': 'r'},
            durationDays: 1,
          )
          .toList();

      expect(chunks.join(), '{}');
      expect(captured.requests, hasLength(2));
      expect(captured.requests.first.url.path, endsWith('/plan:streamGenerateContent'));
      expect(captured.requests.last.url.path,
          endsWith('/plan_backup:streamGenerateContent'));
    });

    test('signed out: GeminiException, nothing sent', () async {
      useSignedOut();
      final captured = Captured();
      final service = GeminiService.proxied(
        httpClient: ProxyGenerativeHttpClient(
          inner: recordingClient(captured, (_) => jsonResponse({})),
        ),
      );

      await expectLater(
        service.summarizeJournalEntry(rawData: 'day 1'),
        throwsA(isA<GeminiException>()
            .having((e) => e.isProxyRefusal, 'isProxyRefusal', isTrue)
            .having((e) => e.message, 'message', ApiAuthException.defaultMessage)),
      );
      expect(captured.requests, isEmpty);
    });
  });
}
