import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'dart:io';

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
    // Load .env
    dotenv.testLoad(fileInput: File('.env').readAsStringSync());

    final supabaseUrl = dotenv.env['SUPABASE_URL'];
    final supabaseAnonKey = dotenv.env['SUPABASE_ANON_KEY'];

    await Supabase.initialize(
      url: supabaseUrl!,
      anonKey: supabaseAnonKey!,
      localStorage: const MockLocalStorage(),
    );

    final response = await Supabase.instance.client
        .from('trips')
        .select('*')
        .limit(1);

    if (response.isNotEmpty) {
      print('Columns in trips table: ${response.first.keys.join(', ')}');
    } else {
      print('No trips found, cannot infer columns.');
    }
  });
}
