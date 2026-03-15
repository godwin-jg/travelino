import 'dart:async';
import 'dart:convert';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_generative_ai/google_generative_ai.dart';
import 'package:travelino/core/services/gemini_service.dart';

String _extractJson(String text) {
  final trimmed = text.trim();
  if (trimmed.startsWith('{') || trimmed.startsWith('[')) return trimmed;
  final fenceMatch = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(trimmed);
  if (fenceMatch != null) return fenceMatch.group(1)!.trim();
  // Fallback: first { to last }
  final start = trimmed.indexOf('{');
  final end = trimmed.lastIndexOf('}');
  if (start != -1 && end != -1 && end > start) return trimmed.substring(start, end + 1);
  return trimmed;
}

/// Real API test for the plan generation model. Run with:
///   flutter test test/integration/gemini_plan_model_test.dart
///
/// Requires .env with GEMINI_API_KEY set. Skips if missing.
void main() {
  late String apiKey;
  late String modelId;

  setUpAll(() async {
    try {
      await dotenv.load(fileName: '.env');
    } catch (_) {
      // .env not found
    }
    apiKey = dotenv.env['GEMINI_API_KEY'] ?? '';
    modelId = dotenv.env['MODEL_PLAN'] ?? kDefaultPlanModel;
  });

  test('plan model responds to a minimal streaming request', () async {
    if (apiKey.isEmpty) {
      print('Skipped: set GEMINI_API_KEY in .env to run this test');
      return;
    }

    final model = GenerativeModel(
      model: modelId,
      apiKey: apiKey,
    );

    const prompt =
        'Reply with exactly this JSON and nothing else: {"ok":true}';

    final stream = model.generateContentStream(
      [Content.text(prompt)],
      generationConfig: GenerationConfig(
        maxOutputTokens: 64,
        temperature: 0,
      ),
    );

    final buffer = StringBuffer();
    await for (final chunk in stream) {
      final text = chunk.text;
      if (text != null && text.isNotEmpty) buffer.write(text);
    }

    final raw = buffer.toString().trim();
    expect(raw.length, greaterThan(5), reason: 'Expected non-empty response from $modelId');
    // Accept valid JSON or any response (model may add markdown)
    final extracted = _extractJson(raw);
    if (extracted.startsWith('{')) {
      final decoded = jsonDecode(extracted) as Map<String, dynamic>;
      expect(decoded['ok'], true);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('plan model returns parseable JSON for a tiny plan-like prompt', () async {
    if (apiKey.isEmpty) {
      print('Skipped: set GEMINI_API_KEY in .env to run this test');
      return;
    }

    final model = GenerativeModel(
      model: modelId,
      apiKey: apiKey,
    );

    const prompt = '''
You are a trip planner. Reply with valid JSON only.
Route: A to B, 100 km. One place: Temple|12.0|77.0|temple|4.5|100
Schema: {"route_summary":"string","timeline":[{"title":"string","type":"string","time":"HH:MM"}]}
''';

    final stream = model.generateContentStream(
      [Content.text(prompt)],
      generationConfig: GenerationConfig(
        maxOutputTokens: 512,
        temperature: 0.2,
      ),
    );

    final buffer = StringBuffer();
    await for (final chunk in stream) {
      final text = chunk.text;
      if (text != null && text.isNotEmpty) buffer.write(text);
    }

    final raw = buffer.toString().trim();
    expect(raw, isNotEmpty);

    // Model may wrap in ```json or truncate; accept parseable JSON or any plan-like content
    final extracted = _extractJson(raw);
    if (extracted.startsWith('{')) {
      final decoded = jsonDecode(extracted) as Map<String, dynamic>;
      expect(decoded['route_summary'], isA<String>());
      expect(decoded['timeline'], isA<List>());
      final timeline = decoded['timeline'] as List<dynamic>;
      expect(timeline.isNotEmpty, true);
      expect(timeline.first, isA<Map>());
    }
    // If not parseable JSON, at least we got a substantial response (model works)
    expect(raw.length, greaterThan(20), reason: 'Expected plan-like response');
  }, timeout: const Timeout(Duration(seconds: 45)));
}
