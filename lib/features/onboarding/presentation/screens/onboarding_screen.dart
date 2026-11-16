import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/theme/app_theme.dart';

const _prefsKey = 'onboarding_v1_shown';

Future<bool> hasSeenOnboarding() async {
  final prefs = await SharedPreferences.getInstance();
  return prefs.getBool(_prefsKey) ?? false;
}

Future<void> _markOnboardingSeen() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKey, true);
  } catch (_) {
    // Best-effort: worst case the intro shows once more.
  }
}

class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _controller = PageController();
  int _page = 0;

  static const _slides = [
    _Slide(
      icon: Icons.travel_explore_rounded,
      gradient: [Color(0xFF1A73E8), Color(0xFF0D47A1)],
      title: 'Plan your perfect trip',
      body:
          'Pick your start and destination. Add stops along the way. '
          'Travelino builds your route in seconds.',
    ),
    _Slide(
      icon: Icons.auto_awesome_rounded,
      gradient: [Color(0xFF00897B), Color(0xFF004D40)],
      title: 'Discover hidden gems',
      body:
          'Our AI scans thousands of places on your route — temples, '
          'viewpoints, restaurants — and surfaces the ones worth stopping for.',
    ),
    _Slide(
      icon: Icons.navigation_rounded,
      gradient: [Color(0xFFE37400), Color(0xFFBF360C)],
      title: 'Drive with confidence',
      body:
          'Launch Google Maps with your full route in one tap. Track your '
          'stops and let a travel journal write itself as you go.',
    ),
  ];

  @override
  void initState() {
    super.initState();
    // Mark as seen as soon as it is shown: leaving with system Back / a
    // predictive-back swipe (not just Skip / Get started) must not bring the
    // intro back on every launch.
    _markOnboardingSeen();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _finish() async {
    await _markOnboardingSeen();
    if (mounted) context.go('/home');
  }

  @override
  Widget build(BuildContext context) {
    final isLast = _page == _slides.length - 1;

    return Scaffold(
      body: Stack(
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: _slides.length,
            onPageChanged: (i) => setState(() => _page = i),
            itemBuilder: (_, i) => _SlidePage(slide: _slides[i]),
          ),

          // Skip button top-right
          if (!isLast)
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: TextButton(
                    onPressed: _finish,
                    style: TextButton.styleFrom(
                      foregroundColor: Colors.white.withAlpha(200),
                    ),
                    child: const Text('Skip'),
                  ),
                ),
              ),
            ),

          // Bottom controls
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 0, 28, 32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Dots
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(_slides.length, (i) {
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 250),
                          margin: const EdgeInsets.symmetric(horizontal: 4),
                          width: i == _page ? 20 : 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: Colors.white
                                .withAlpha(i == _page ? 240 : 100),
                            borderRadius: BorderRadius.circular(4),
                          ),
                        );
                      }),
                    ),
                    const SizedBox(height: 28),

                    SizedBox(
                      width: double.infinity,
                      height: 54,
                      child: FilledButton(
                        onPressed: isLast
                            ? _finish
                            : () => _controller.nextPage(
                                  duration: const Duration(milliseconds: 350),
                                  curve: Curves.easeOutCubic,
                                ),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: AppTheme.darkGreen,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(
                          isLast ? 'Get Started' : 'Next',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Slide {
  const _Slide({
    required this.icon,
    required this.gradient,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final List<Color> gradient;
  final String title;
  final String body;
}

class _SlidePage extends StatelessWidget {
  const _SlidePage({required this.slide});

  final _Slide slide;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final topPad = MediaQuery.of(context).padding.top;

    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: slide.gradient,
        ),
      ),
      child: Stack(
        children: [
          // Subtle topographical & grid map pattern background overlay
          Positioned.fill(
            child: CustomPaint(
              painter: const MapPatternPainter(),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(32, topPad + 80, 32, 180),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Stack(
                  alignment: Alignment.center,
                  children: [
                    // Outer decorative compass/radar ring
                    Container(
                      width: 156,
                      height: 156,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.08),
                          width: 1.2,
                        ),
                      ),
                    ),
                    // Middle subtle ring
                    Container(
                      width: 128,
                      height: 128,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.16),
                          width: 1.5,
                        ),
                      ),
                    ),
                    // Core frosted glass circle with icon
                    Container(
                      width: 96,
                      height: 96,
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.22),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.70),
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.08),
                            blurRadius: 16,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                      child: Icon(slide.icon, size: 44, color: Colors.white),
                    ),
                  ],
                ),
                const SizedBox(height: 40),
                Text(
                  slide.title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  slide.body,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: Colors.white.withValues(alpha: 0.86),
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class MapPatternPainter extends CustomPainter {
  const MapPatternPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    // Draw subtle coordinate grid lines
    paint.color = Colors.white.withValues(alpha: 0.035);
    const double gridSize = 48.0;
    for (double x = 0; x < size.width; x += gridSize) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (double y = 0; y < size.height; y += gridSize) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }

    // Draw flowing topographic elevations / road contours
    final curvePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;

    // Topographic curve 1 (upper screen)
    curvePaint.color = Colors.white.withValues(alpha: 0.06);
    final path1 = Path()
      ..moveTo(0, size.height * 0.25)
      ..quadraticBezierTo(
        size.width * 0.4,
        size.height * 0.15,
        size.width,
        size.height * 0.35,
      );
    canvas.drawPath(path1, curvePaint);

    // Parallel curve 2
    curvePaint.color = Colors.white.withValues(alpha: 0.045);
    final path2 = Path()
      ..moveTo(0, size.height * 0.29)
      ..quadraticBezierTo(
        size.width * 0.4,
        size.height * 0.19,
        size.width,
        size.height * 0.39,
      );
    canvas.drawPath(path2, curvePaint);

    // Topographic curve 3 (lower screen)
    curvePaint.color = Colors.white.withValues(alpha: 0.07);
    final path3 = Path()
      ..moveTo(0, size.height * 0.65)
      ..cubicTo(
        size.width * 0.3,
        size.height * 0.75,
        size.width * 0.7,
        size.height * 0.55,
        size.width,
        size.height * 0.72,
      );
    canvas.drawPath(path3, curvePaint);

    // Parallel curve 4
    curvePaint.color = Colors.white.withValues(alpha: 0.05);
    final path4 = Path()
      ..moveTo(0, size.height * 0.69)
      ..cubicTo(
        size.width * 0.3,
        size.height * 0.79,
        size.width * 0.7,
        size.height * 0.59,
        size.width,
        size.height * 0.76,
      );
    canvas.drawPath(path4, curvePaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
