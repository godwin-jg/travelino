import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:travelino/core/utils/currency_utils.dart';

/// The user's home currency (ISO 4217 code, e.g. "INR").
///
/// Initialised from the device locale's country code on first launch, then
/// persisted in SharedPreferences. The user can override it from the profile
/// screen. Used as the comparison baseline for price-bracket annotations and
/// as the fallback when a trip has no detected currency.
class ProfileCurrencyNotifier extends StateNotifier<String> {
  ProfileCurrencyNotifier() : super(_defaultCode()) {
    _load();
  }

  static const _key = 'profile_currency_code';

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_key);
    if (stored != null && stored.isNotEmpty) {
      state = stored;
    } else {
      // Persist the locale-derived default so subsequent reads are stable.
      await prefs.setString(_key, state);
    }
  }

  Future<void> setCurrency(String code) async {
    final normalized = code.toUpperCase();
    state = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, normalized);
  }

  static String _defaultCode() {
    try {
      // Try the platform locale first (e.g. "en_IN" → "IN", "en-US" → "US").
      String? localeStr;
      try {
        localeStr = Platform.localeName;
      } catch (_) {
        // Platform.localeName isn't available on web; fall back to dispatcher.
        localeStr = PlatformDispatcher.instance.locale.toString();
      }
      final region = _extractRegion(localeStr ?? '');
      final code = currencyForCountry(region);
      if (code != null) return code;
    } catch (e) {
      debugPrint('[ProfileCurrency] locale detection failed: $e');
    }
    // Sensible fallback — most of the app's existing data is in INR.
    return 'INR';
  }

  /// Extracts the region/country portion of a locale string.
  /// Handles formats like "en_US", "en-US", "en_IN.UTF-8".
  static String? _extractRegion(String locale) {
    if (locale.isEmpty) return null;
    final base = locale.split('.').first;
    final parts = base.split(RegExp(r'[_\-]'));
    if (parts.length < 2) return null;
    final region = parts[1];
    if (region.length != 2) return null;
    return region.toUpperCase();
  }
}

final profileCurrencyProvider =
    StateNotifierProvider<ProfileCurrencyNotifier, String>((ref) {
  return ProfileCurrencyNotifier();
});
