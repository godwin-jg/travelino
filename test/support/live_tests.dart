import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';

/// Live tests call real APIs (Gemini, Unsplash, Supabase), need a populated
/// `.env`, and spend quota. They only run when `RUN_LIVE_TESTS=1` is set, so a
/// plain `flutter test` stays green offline:
///
///   RUN_LIVE_TESTS=1 flutter test test/integration/gemini_plan_model_test.dart
final bool runLiveTests = Platform.environment['RUN_LIVE_TESTS'] == '1';

/// Pass as `skip:` on a live `test` or `group`.
final Object skipUnlessLive =
    runLiveTests ? false : 'Live test: set RUN_LIVE_TESTS=1 to run';

/// Loads the project's `.env` into [dotenv] for a live test (call it from the
/// live `setUpAll` or test body). Fails with a clear message when the file is
/// missing, instead of a swallowed load followed by a NotInitializedError on
/// the first `dotenv.env` read.
void loadLiveEnv() {
  final file = File('.env');
  if (!file.existsSync()) {
    fail('RUN_LIVE_TESTS=1 needs a populated .env at the project root, but '
        '${file.absolute.path} was not found.');
  }
  dotenv.testLoad(fileInput: file.readAsStringSync());
}

/// The value of [key] from the `.env` loaded by [loadLiveEnv]. Fails with a
/// clear message when the key is missing or empty.
String requireLiveEnv(String key) {
  final value = dotenv.isInitialized ? dotenv.env[key]?.trim() : null;
  if (value == null || value.isEmpty) {
    fail('RUN_LIVE_TESTS=1 needs $key set in .env.');
  }
  return value;
}
