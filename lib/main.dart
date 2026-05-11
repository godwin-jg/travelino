import 'dart:async';

import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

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
    // Plugin init only — no permission prompt yet. That happens the first
    // time the user actually starts a trip, at which point a dialog in
    // context makes sense instead of an ambush at app launch.
    await NotificationService.instance.initialize();

    runApp(const ProviderScope(child: TravelinoApp()));
  } catch (e, st) {
    debugPrint('Initialization failed: $e\n$st');
    runApp(_InitErrorApp(error: e.toString()));
  }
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

    return MaterialApp.router(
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
            Expanded(child: _DeepLinkHandler(child: child ?? const SizedBox.shrink())),
          ],
        );
      },
    );
  }
}

class _DeepLinkHandler extends StatefulWidget {
  const _DeepLinkHandler({required this.child});

  final Widget child;

  @override
  State<_DeepLinkHandler> createState() => _DeepLinkHandlerState();
}

class _DeepLinkHandlerState extends State<_DeepLinkHandler> {
  final _appLinks = AppLinks();
  StreamSubscription<Uri>? _sub;

  @override
  void initState() {
    super.initState();
    _handleInitialLink();
    _sub = _appLinks.uriLinkStream.listen(_openUri);
  }

  Future<void> _handleInitialLink() async {
    final uri = await _appLinks.getInitialLink();
    if (uri != null) _openUri(uri);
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
    _sub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
