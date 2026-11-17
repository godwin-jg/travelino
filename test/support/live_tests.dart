import 'dart:io';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/core/services/api_proxy.dart';

/// Live tests call real APIs (Gemini, Unsplash, Supabase), need a populated
/// `.env` (and `.env.direct` for third-party keys), and spend quota. They
/// only run when `RUN_LIVE_TESTS=1` is set, so a plain `flutter test` stays
/// green offline:
///
///   RUN_LIVE_TESTS=1 flutter test test/integration/gemini_plan_model_test.dart
final bool runLiveTests = Platform.environment['RUN_LIVE_TESTS'] == '1';

/// Pass as `skip:` on a live `test` or `group`.
final Object skipUnlessLive =
    runLiveTests ? false : 'Live test: set RUN_LIVE_TESTS=1 to run';

/// Loads the project's `.env` into [dotenv] for a live test (call it from the
/// live `setUpAll` or test body), and `.env.direct` (the dev-only direct-mode
/// keys and model ids; never bundled) into [ApiProxy.debugDirectSettings].
/// [directMode] also sets `API_MODE=direct`, so services call the APIs with
/// those keys instead of the proxy. Fails with a clear message when `.env` is
/// missing, instead of a swallowed load followed by a NotInitializedError on
/// the first `dotenv.env` read.
void loadLiveEnv({bool directMode = false}) {
  final file = File('.env');
  if (!file.existsSync()) {
    fail('RUN_LIVE_TESTS=1 needs a populated .env at the project root, but '
        '${file.absolute.path} was not found.');
  }
  dotenv.testLoad(fileInput: file.readAsStringSync());

  final directFile = File('.env.direct');
  final direct = DotEnv();
  if (directFile.existsSync()) {
    direct.testLoad(fileInput: directFile.readAsStringSync());
  }
  ApiProxy.debugDirectSettings = {
    ...direct.env,
    if (directMode) 'API_MODE': 'direct',
  };
}

/// The value of [key] loaded by [loadLiveEnv]: a third-party key or model id
/// from `.env.direct`, anything else from `.env`. Fails with a clear message
/// when the key is missing or empty.
String requireLiveEnv(String key) {
  final fromDirect = ApiProxy.debugDirectSettings?[key]?.trim() ?? '';
  if (fromDirect.isNotEmpty) return fromDirect;
  if (ApiProxy.bundledSecretNames.contains(key)) {
    fail('RUN_LIVE_TESTS=1 needs $key set in .env.direct (never in .env, '
        'which is bundled into the app).');
  }
  final value = dotenv.isInitialized ? dotenv.env[key]?.trim() : null;
  if (value == null || value.isEmpty) {
    fail('RUN_LIVE_TESTS=1 needs $key set in .env.');
  }
  return value;
}
