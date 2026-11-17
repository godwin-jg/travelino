// Debug helper: prints the configured model ids.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/core/services/gemini_service.dart';

import 'support/live_tests.dart';

void main() {
  test('Test Gemini Service models', () async {
    // Direct mode: the model ids from .env.direct (proxy mode would only
    // show the logical names).
    loadLiveEnv(directMode: true);
    final service = GeminiService.fromEnv();
    String setting(String name, String fallback) {
      final value = ApiProxy.directSetting(name);
      return value.isEmpty ? fallback : value;
    }

    // GenerativeModel does not expose its model id, so the expert, workhorse
    // and budget ids are read from the same settings fromEnv() uses.
    print('--- GEMINI SERVICE CONFIGURATION ---');
    print('Expert Model: ${setting('MODEL_EXPERT', service.planModelId)}');
    print('Workhorse Model: '
        '${setting('MODEL_WORKHORSE', kDefaultWorkhorseModel)}');
    print('Budget Model: '
        '${setting('MODEL_BUDGET', service.planBackupModelId)}');
    print('Primary Plan Model: ${service.planModelId}');
    print('Backup Plan Model: ${service.planBackupModelId}');
    print('------------------------------------');
  }, skip: skipUnlessLive);
}
