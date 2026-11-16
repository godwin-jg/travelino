// Debug helper: prints the trips table columns.
// ignore_for_file: avoid_print
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/live_tests.dart';

class MockLocalStorage extends LocalStorage {
  const MockLocalStorage();

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> hasAccessToken() async => false;

  @override
  Future<String?> accessToken() async => null;

  @override
  Future<void> removePersistedSession() async {}

  @override
  Future<void> persistSession(String persistSessionString) async {}
}

void main() {
  test('Check DB Schema', () async {
    loadLiveEnv();

    final supabaseUrl = requireLiveEnv('SUPABASE_URL');
    final supabaseAnonKey = requireLiveEnv('SUPABASE_ANON_KEY');

    await Supabase.initialize(
      url: supabaseUrl,
      publishableKey: supabaseAnonKey,
      authOptions: const FlutterAuthClientOptions(
        localStorage: MockLocalStorage(),
      ),
    );

    // Signed out, so RLS may hide every row; that only means no columns can
    // be inferred, not that the query failed.
    final response = await Supabase.instance.client
        .from('trips')
        .select('*')
        .limit(1);

    if (response.isNotEmpty) {
      print('Columns in trips table: ${response.first.keys.join(', ')}');
    } else {
      print('No trips found, cannot infer columns.');
    }
  }, skip: skipUnlessLive);
}
