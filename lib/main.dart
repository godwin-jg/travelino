import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/router/app_router.dart';
import 'core/services/notification_service.dart';
import 'core/services/supabase_service.dart';
import 'core/theme/app_theme.dart';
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
    await SupabaseService.init();
    await _initPostHog();
    // Plugin init only — no permission prompt yet. That happens the first
    // time the user actually starts a trip, at which point a dialog in
    // context makes sense instead of an ambush at app launch.
    await NotificationService.instance.initialize();
    // Push the "plan your next trip" nudges further out on every cold start, so
    // they only fire after several days away. Resume is handled in the app too.
    unawaited(NotificationService.instance.scheduleReengagementNudges());

    runApp(const ProviderScope(child: TravelinoApp()));
  } catch (e, st) {
    debugPrint('Initialization failed: $e\n$st');
    runApp(_InitErrorApp(error: e.toString()));
  }
}

/// Initializes PostHog analytics + mobile session replay, then keeps the
/// identified user in sync with Supabase auth. No-ops cleanly if the API key
/// isn't configured, so the app still runs without analytics.
Future<void> _initPostHog() async {
  final apiKey = dotenv.env['POSTHOG_API_KEY'] ?? '';
  if (apiKey.isEmpty) {
    debugPrint('[PostHog] POSTHOG_API_KEY missing — analytics disabled.');
    return;
  }

  final config = PostHogConfig(apiKey)
    ..host = 'https://us.i.posthog.com'
    ..captureApplicationLifecycleEvents = true
    ..sessionReplay = true;
  // Minimal masking (per product decision): record text + images so replays
  // are useful. Trade-off: this can capture on-screen PII (emails, names,
  // locations). Tighten via maskAll* if that becomes a concern.
  config.sessionReplayConfig.maskAllTexts = false;
  config.sessionReplayConfig.maskAllImages = false;
  config.sessionReplayConfig.throttleDelay = const Duration(milliseconds: 1000);

  await Posthog().setup(config);

  // Tie sessions/events to the signed-in user; clear identity on sign-out.
  final auth = Supabase.instance.client.auth;
  final current = auth.currentUser;
  if (current != null) {
    await Posthog().identify(
      userId: current.id,
      userProperties: {if (current.email != null) 'email': current.email!},
    );
  }
  auth.onAuthStateChange.listen((state) {
    final user = state.session?.user;
    if (state.event == AuthChangeEvent.signedIn && user != null) {
      Posthog().identify(
        userId: user.id,
        userProperties: {if (user.email != null) 'email': user.email!},
      );
    } else if (state.event == AuthChangeEvent.signedOut) {
      Posthog().reset();
    }
  });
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
                      child: child ?? const SizedBox.shrink())),
            ],
          );
        },
      ),
    );
  }
}

class _DeepLinkHandler extends StatefulWidget {
  const _DeepLinkHandler({required this.child});

  final Widget child;

  @override
  State<_DeepLinkHandler> createState() => _DeepLinkHandlerState();
}

class _DeepLinkHandlerState extends State<_DeepLinkHandler>
    with WidgetsBindingObserver {
  final _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;
  StreamSubscription<String>? _notifSub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _handleInitialLink();
    _sub = _appLinks.uriLinkStream.listen(_openUri);

    // Notifications: route taps while running, and handle a tap that
    // cold-started the app from a terminated state.
    _notifSub =
        NotificationService.instance.onNotificationTap.listen(_openPayload);
    _handleNotificationLaunch();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Each time the user comes back, push the re-engagement nudges out again so
    // they only fire after a genuine stretch of inactivity.
    if (state == AppLifecycleState.resumed) {
      NotificationService.instance.scheduleReengagementNudges();
    }
  }

  Future<void> _handleInitialLink() async {
    final uri = await _appLinks.getInitialLink();
    if (uri != null) _openUri(uri);
  }

  Future<void> _handleNotificationLaunch() async {
    final payload = await NotificationService.instance.consumeLaunchPayload();
    if (payload != null) _openPayload(payload);
  }

  void _openPayload(String payload) {
    if (!mounted) return;
    context.go(NotificationService.routeForPayload(payload));
  }

  void _openUri(Uri uri) {
    if (uri.scheme != 'travelino' || uri.host != 'trip') return;
    if (uri.pathSegments.length >= 2 && uri.pathSegments.first == 'join') {
      final code = uri.pathSegments[1];
      if (mounted) context.go('/trip/join/$code');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sub?.cancel();
    _notifSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
