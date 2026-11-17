import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/router/app_router.dart';
import 'core/services/analytics.dart';
import 'core/services/api_proxy.dart';
import 'core/services/app_image_cache.dart';
import 'core/services/notification_service.dart';
import 'core/services/supabase_service.dart';
import 'core/theme/app_theme.dart';
import 'features/auth/data/auth_repository.dart';
import 'features/billing/data/ads_service.dart';
import 'features/billing/presentation/providers/billing_providers.dart';
import 'features/billing/presentation/widgets/monetization_scope.dart';
import 'shared/widgets/offline_banner.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // Limit Flutter's in-memory image cache to avoid OOM on devices
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 << 20; // 50 MB
  PaintingBinding.instance.imageCache.maximumSize = 100;

  try {
    await dotenv.load(fileName: '.env');
    // `.env` ships inside every build: a release/profile build that bundles
    // a third-party key stops here (init error screen) instead of quietly
    // leaking it. Debug builds only warn.
    ApiProxy.checkBundledEnv(dotenv.env);
    if (!ApiProxy.enabled) {
      // Only possible in debug builds; release always uses the proxy.
      debugPrint(
        '[ApiProxy] API_MODE=direct: calling Gemini/Maps/Unsplash with .env.direct keys',
      );
    }
    // Every CachedNetworkImage without an explicit cacheManager now uses the
    // app cache, which resolves stored key-less photo URLs via the proxy.
    AppImageCacheManager.install();
    await SupabaseService.init();
    // Google's UMP consent info (requested on every launch) tells analytics
    // whether this is a region where it needs the user's opt-in (GDPR).
    // Only while that isn't known yet (first launch) is it briefly awaited,
    // so analytics and session replay start in this session where allowed.
    final adsConsent = AdsConsent();
    final consentInfo = adsConsent.updateConsentInfo();
    if (await Analytics.consentRegion() == AnalyticsConsentRegion.unknown) {
      await consentInfo.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () => null,
      );
    }
    await _initPostHog();
    // Plugin init only — no permission prompt yet. That happens the first
    // time the user actually starts a trip, at which point a dialog in
    // context makes sense instead of an ambush at app launch.
    await NotificationService.instance.initialize();
    // Push the "plan your next trip" nudges further out on every cold start, so
    // they only fire after several days away. Resume is handled in the app too.
    // Also drop reminders for trips completed/deleted elsewhere.
    unawaited(_refreshScheduledNotifications());

    runApp(ProviderScope(
      overrides: [adsConsentProvider.overrideWith((ref) => adsConsent)],
      child: const TravelinoApp(),
    ));
  } catch (e, st) {
    debugPrint('Initialization failed: $e\n$st');
    runApp(_InitErrorApp(error: e.toString()));
  }
}

/// Runs on cold start and on every resume. Re-engagement nudges are for
/// signed-in users only (everything is cancelled on sign-out), and trip
/// reminders for trips completed or deleted elsewhere are dropped.
Future<void> _refreshScheduledNotifications() async {
  final notifications = NotificationService.instance;
  try {
    if (Supabase.instance.client.auth.currentSession != null) {
      await notifications.scheduleReengagementNudges();
    }
    await notifications.reconcileTripReminders();
  } catch (e) {
    debugPrint('[Notifications] refresh failed: $e');
  }
}

/// Initializes PostHog analytics + mobile session replay, then keeps the
/// identified user in sync with Supabase auth. No-ops cleanly if the API key
/// isn't configured, so the app still runs without analytics.
///
/// PostHog is only set up once collection is allowed (see [Analytics]):
/// right away where no consent is needed (unless the user opted out), and
/// only after the user opts in where it is (GDPR regions).
Future<void> _initPostHog() async {
  final apiKey = dotenv.env['POSTHOG_API_KEY'] ?? '';
  if (apiKey.isEmpty) {
    debugPrint('[PostHog] POSTHOG_API_KEY missing — analytics disabled.');
    return;
  }

  PostHogConfig config() {
    final config = PostHogConfig(apiKey)
      ..host = 'https://us.i.posthog.com'
      ..captureApplicationLifecycleEvents = true
      ..sessionReplay = true;
    // Replays must never carry PII: every text (emails, passwords even when
    // revealed, names, journal notes, addresses) and every image (journal
    // photos, avatars, map tiles) is masked in the recording.
    config.sessionReplayConfig.maskAllTexts = true;
    config.sessionReplayConfig.maskAllImages = true;
    config.sessionReplayConfig.throttleDelay =
        const Duration(milliseconds: 1000);
    // Client-side replay sampling (0..1). It takes precedence over the
    // PostHog project setting, so replay cost doesn't depend on a dashboard
    // toggle: record 10% of sessions unless POSTHOG_REPLAY_SAMPLE_RATE says
    // otherwise.
    final sampleRate =
        double.tryParse(dotenv.env['POSTHOG_REPLAY_SAMPLE_RATE'] ?? '') ?? 0.1;
    config.sessionReplayConfig.sampleRate = sampleRate.clamp(0.0, 1.0);
    return config;
  }

  // Tie sessions/events to the signed-in user by opaque id only (no email or
  // other person properties); clear identity on sign-out.
  final auth = Supabase.instance.client.auth;
  await Analytics.start(
    config: config,
    currentUserId: () => auth.currentUser?.id,
  );
  auth.onAuthStateChange.listen(
    (state) {
      final user = state.session?.user;
      if (state.event == AuthChangeEvent.signedIn && user != null) {
        Analytics.identify(user.id);
      } else if (state.event == AuthChangeEvent.signedOut) {
        Analytics.reset();
      }
    },
    // Auth errors are handled (and shown) by _DeepLinkHandler.
    onError: (Object _) {},
  );
}

class _InitErrorApp extends StatelessWidget {
  const _InitErrorApp({required this.error});
  final String error;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, size: 64, color: Colors.red),
                const SizedBox(height: 24),
                const Text(
                  'Failed to start Travelino',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                Text(
                  error,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.grey),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class TravelinoApp extends ConsumerWidget {
  const TravelinoApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeProvider);
    final router = ref.watch(routerProvider);

    return PostHogWidget(
      child: MaterialApp.router(
        title: 'Travelino',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        darkTheme: AppTheme.dark,
        themeMode: themeMode,
        routerConfig: router,
        builder: (context, child) {
          return Column(
            children: [
              const OfflineBanner(),
              Expanded(
                child: _DeepLinkHandler(
                  // Billing, consent, and the daily-limit sheet. Above the
                  // Router like the deep-link handler, so it shows sheets
                  // through GoRouter's root navigator.
                  child: MonetizationScope(
                    navigatorKey: rootNavigatorKey,
                    openPaywall: (source) => router.push('/pro?source=$source'),
                    child: child ?? const SizedBox.shrink(),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Routes deep links, notification taps and password-recovery sessions.
///
/// It wraps the Router (MaterialApp.router's `builder`), so its context sits
/// ABOVE GoRouter's InheritedGoRouter and `context.go` would throw. Always
/// navigate through the router instance from [routerProvider] instead.
class _DeepLinkHandler extends ConsumerStatefulWidget {
  const _DeepLinkHandler({required this.child});

  final Widget child;

  @override
  ConsumerState<_DeepLinkHandler> createState() => _DeepLinkHandlerState();
}

class _DeepLinkHandlerState extends ConsumerState<_DeepLinkHandler>
    with WidgetsBindingObserver {
  final _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;
  StreamSubscription<String>? _notifSub;
  StreamSubscription<AuthState>? _authSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Links that arrive while the app is running come in on the stream.
    _sub = _appLinks.uriLinkStream.listen(
      _onLink,
      onError: (Object e) => debugPrint('[DeepLink] link stream error: $e'),
    );
    // The link that cold-started the app does NOT reliably come in on the
    // stream: AppLinks is a singleton with one unbuffered broadcast stream,
    // and native app_links pushes the launch link only once, to the first
    // subscriber. That is supabase_flutter's listener (Supabase.initialize()
    // runs before runApp), which ignores non-auth links. Native keeps the
    // launch link for getInitialLink(), so read it from there.
    _launchLinkHandled = _openLaunchLink();

    // Notifications: route taps while running, and handle a tap that
    // cold-started the app from a terminated state.
    _notifSub =
        NotificationService.instance.onNotificationTap.listen(_openPayload);
    _handleNotificationLaunch();

    // supabase_flutter exchanges travelino://auth-callback links itself. A
    // password-reset link yields a recovery session: send the user to set a
    // new password. (The auth stream replays its latest event, so a recovery
    // that completed before this widget mounted is still seen.)
    _authSub = Supabase.instance.client.auth.onAuthStateChange.listen(
      (state) {
        switch (state.event) {
          case AuthChangeEvent.passwordRecovery:
            _onAuthSucceeded();
            _go('/reset-password');
          case AuthChangeEvent.signedIn:
          case AuthChangeEvent.userUpdated:
          case AuthChangeEvent.tokenRefreshed:
            _onAuthSucceeded();
          case AuthChangeEvent.signedOut:
            // Don't leave the previous user's trip reminders on the device.
            NotificationService.instance.cancelAll();
          default:
            break;
        }
      },
      onError: (Object error, StackTrace _) => _onAuthError(error),
    );
  }

  /// When the last travelino://auth-callback link (sign-up confirmation or
  /// password reset) arrived; cleared by any successful auth event.
  DateTime? _authLinkAt;
  static const _authLinkErrorWindow = Duration(seconds: 30);

  /// Whether a successful auth event has been seen. On a cold start
  /// Supabase.initialize() has already exchanged the launch link, and its
  /// result is replayed here BEFORE the launch link is read (see _openUri).
  bool _authSucceeded = false;

  /// Completes once the cold-start link (if any) has been read.
  late final Future<void> _launchLinkHandled;

  void _onAuthSucceeded() {
    _authSucceeded = true;
    _authLinkAt = null;
  }

  /// supabase_flutter reports a failed auth link (expired, already used, or
  /// requested on another device) only as an error on the auth stream, which
  /// also carries unrelated errors such as a token refresh that failed
  /// offline. So only an error shortly after an auth link is about the link.
  Future<void> _onAuthError(Object error) async {
    debugPrint('[Auth] auth stream error: $error');
    // When it arrived, not when it's looked at below.
    final errorAt = DateTime.now();
    // On a cold start the error is replayed before the launch link is read
    // (so errorAt may precede linkAt slightly).
    await _launchLinkHandled;
    final linkAt = _authLinkAt;
    if (!mounted ||
        linkAt == null ||
        errorAt.difference(linkAt) > _authLinkErrorWindow) {
      return;
    }
    _authLinkAt = null; // One message per link.

    final wasReset = await AuthRepository.passwordResetRecentlyRequested();
    if (!mounted) return;
    // This widget sits under MaterialApp's ScaffoldMessenger.
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text(
          'This link has expired or was already used. Request a new one.',
        ),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 6),
      ),
    );
    // A reset link: take them to where a new one is requested.
    if (wasReset) _go('/forgot-password');
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Each time the user comes back, push the re-engagement nudges out again so
    // they only fire after a genuine stretch of inactivity (and pick up a time
    // zone change), and drop reminders for trips that ended elsewhere.
    if (state == AppLifecycleState.resumed) {
      _refreshScheduledNotifications();
    }
  }

  Future<void> _handleNotificationLaunch() async {
    final payload = await NotificationService.instance.consumeLaunchPayload();
    if (payload != null) _openPayload(payload);
  }

  void _go(String location) {
    if (!mounted) return;
    ref.read(routerProvider).go(location);
  }

  void _openPayload(String payload) {
    _go(NotificationService.routeForPayload(payload));
  }

  /// The last link handled and when, so one link delivered by both
  /// getInitialLink() and the stream (possible only if this widget happened to
  /// be the stream's first subscriber) opens once. Time-bounded, so tapping
  /// the same invite again later still works.
  String? _lastLink;
  DateTime? _lastLinkAt;
  static const _duplicateLinkWindow = Duration(seconds: 3);

  Future<void> _openLaunchLink() async {
    try {
      final uri = await _appLinks.getInitialLink();
      if (uri != null) _onLink(uri, launch: true);
    } catch (e) {
      debugPrint('[DeepLink] getInitialLink failed: $e');
    }
  }

  void _onLink(Uri uri, {bool launch = false}) {
    final link = uri.toString();
    final now = DateTime.now();
    final last = _lastLinkAt;
    if (link == _lastLink &&
        last != null &&
        now.difference(last) < _duplicateLinkWindow) {
      return;
    }
    _lastLink = link;
    _lastLinkAt = now;
    _openUri(uri, launch: launch);
  }

  void _openUri(Uri uri, {bool launch = false}) {
    if (uri.scheme != 'travelino') return;
    // travelino://auth-callback belongs to supabase_flutter (see above).
    // Only note when it came, to explain a failure (see _onAuthError). A
    // launch link whose success was already replayed has nothing to explain.
    if (uri.host == 'auth-callback') {
      if (!(launch && _authSucceeded)) _authLinkAt = DateTime.now();
      return;
    }
    if (uri.host != 'trip') return;
    // travelino://trip/join/<code>: the host is 'trip', so the path is
    // /join/<code>.
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2 && segments.first == 'join') {
      _go('/trip/join/${Uri.encodeComponent(segments[1])}');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _notifSub?.cancel();
    _authSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
