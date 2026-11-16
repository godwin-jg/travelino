// Debug helper: prints the configured model ids.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:travelino/core/services/gemini_service.dart';

import 'support/live_tests.dart';

void main() {
  test('Test Gemini Service models', () async {
    loadLiveEnv();
    final service = GeminiService.fromEnv();

    // GenerativeModel does not expose its model id, so the expert, workhorse
    // and budget ids are read from the same env keys fromEnv() uses.
    print('--- GEMINI SERVICE CONFIGURATION ---');
    print('Expert Model: ${dotenv.env['MODEL_EXPERT'] ?? service.planModelId}');
    print('Workhorse Model: '
        '${dotenv.env['MODEL_WORKHORSE'] ?? kDefaultWorkhorseModel}');
    print('Budget Model: '
        '${dotenv.env['MODEL_BUDGET'] ?? service.planBackupModelId}');
    print('Primary Plan Model: ${service.planModelId}');
    print('Backup Plan Model: ${service.planBackupModelId}');
    print('------------------------------------');
  }, skip: skipUnlessLive);
}
