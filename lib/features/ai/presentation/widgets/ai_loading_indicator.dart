import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';

class TripContext {
  const TripContext({
    this.routeDistance,
    this.placeCount = 0,
    this.vibeTags = const [],
    this.vehicleName,
  });

  final String? routeDistance;
  final int placeCount;
  final List<String> vibeTags;
  final String? vehicleName;
}

class AILoadingIndicator extends StatefulWidget {
  const AILoadingIndicator({
    super.key,
    this.estimatedSeconds = 20,
    this.tripContext,
    @Deprecated('Use tripContext instead') this.messages,
  });

  final int estimatedSeconds;
  final TripContext? tripContext;
  final List<String>? messages;

  @override
  State<AILoadingIndicator> createState() => _AILoadingIndicatorState();
}

class _AILoadingIndicatorState extends State<AILoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _progressController;
  late final Timer _tipTimer;
  int _tipIndex = 0;
  late final List<_Tip> _tips;

  @override
  void initState() {
    super.initState();

    // Animate to 0.9 over the estimated time; never reaches 1.0 until API returns
    _progressController = AnimationController(
      vsync: this,
      duration: Duration(seconds: widget.estimatedSeconds),
    )..animateTo(0.92, curve: Curves.easeOutCubic);

    _tips = _buildTips(widget.tripContext, widget.messages);
    _tips.shuffle(Random());

    _tipTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (mounted) {
        setState(() => _tipIndex = (_tipIndex + 1) % _tips.length);
      }
    });
  }

  @override
  void dispose() {
    _progressController.dispose();
    _tipTimer.cancel();
    super.dispose();
  }

  List<_Tip> _buildTips(TripContext? ctx, List<String>? legacyMessages) {
    final tips = <_Tip>[];

    // Support legacy messages parameter
    if (legacyMessages != null && legacyMessages.isNotEmpty) {
      for (final msg in legacyMessages) {
        tips.add(_Tip(Icons.auto_awesome_rounded, msg));
      }
      return tips;
    }

    // Contextual tips based on trip data
    if (ctx != null) {
      if (ctx.routeDistance != null) {
        tips.add(_Tip(
          Icons.route_rounded,
          'Your route covers ${ctx.routeDistance} — sit back while we plan every stop',
        ));
      }
      if (ctx.placeCount > 0) {
        final encouragement = ctx.placeCount >= 8
            ? "that's an epic journey"
            : ctx.placeCount >= 4
                ? 'a solid itinerary'
                : 'quality over quantity';
        tips.add(_Tip(
          Icons.place_rounded,
          '${ctx.placeCount} places selected — $encouragement',
        ));
      }
      if (ctx.vehicleName != null) {
        tips.add(_Tip(
          Icons.directions_car_rounded,
          'Planning fuel stops for your ${ctx.vehicleName}',
        ));
      }
      if (ctx.vibeTags.isNotEmpty) {
        final vibe = ctx.vibeTags.first;
        tips.add(_Tip(
          Icons.auto_awesome_rounded,
          'Optimizing for a $vibe experience',
        ));
      }
    }

    // General travel tips
    tips.addAll(const [
      _Tip(Icons.water_drop_rounded, 'Pack a reusable water bottle — many stops have refill stations'),
      _Tip(Icons.payments_rounded, 'Keep some cash handy — not all places accept cards'),
      _Tip(Icons.cloud_download_rounded, 'Download offline maps for areas with poor coverage'),
      _Tip(Icons.wb_sunny_rounded, 'Start early to catch golden hour at viewpoints'),
      _Tip(Icons.restaurant_rounded, 'Try local snacks at highway dhabas — they\'re half the experience'),
      _Tip(Icons.battery_charging_full_rounded, 'Carry a power bank — your phone is your navigator'),
      _Tip(Icons.local_gas_station_rounded, 'Fill up when you see a station — the next one might be far'),
      _Tip(Icons.camera_alt_rounded, 'Best photos happen during stops, not through the window'),
      _Tip(Icons.nights_stay_rounded, 'Avoid driving after sunset on unfamiliar roads'),
      _Tip(Icons.medical_services_rounded, 'A small first-aid kit goes a long way on road trips'),
      _Tip(Icons.headphones_rounded, 'Queue up playlists before you leave — signal can be patchy'),
      _Tip(Icons.tire_repair_rounded, 'Check your tyre pressure before a long drive'),
    ]);

    return tips;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Pulsing route icon
        TweenAnimationBuilder<double>(
          tween: Tween(begin: 0.6, end: 1.0),
          duration: const Duration(milliseconds: 1400),
          curve: Curves.easeInOut,
          builder: (context, value, child) {
            return Opacity(
              opacity: value,
              child: child,
            );
          },
          onEnd: () {
            // Loops by rebuilding (flutter will alternate begin/end)
          },
          child: Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: colorScheme.primary.withAlpha(20),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.explore_rounded,
              size: 28,
              color: colorScheme.primary,
            ),
          ),
        ),

        const SizedBox(height: 20),

        // Estimated time
        Text(
          'Usually takes about ~${widget.estimatedSeconds}s',
          style: theme.textTheme.labelMedium?.copyWith(
            color: colorScheme.onSurfaceVariant.withAlpha(140),
          ),
        ),

        const SizedBox(height: 14),

        // Deterministic progress bar
        AnimatedBuilder(
          animation: _progressController,
          builder: (context, _) {
            return SizedBox(
              width: 220,
              child: Column(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: _progressController.value,
                      minHeight: 4,
                      backgroundColor: colorScheme.surfaceContainerHighest,
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${(_progressController.value * 100).toInt()}%',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontSize: 10,
                      color: colorScheme.onSurfaceVariant.withAlpha(100),
                    ),
                  ),
                ],
              ),
            );
          },
        ),

        const SizedBox(height: 24),

        // Contextual tips carousel
        SizedBox(
          height: 44,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 400),
            switchInCurve: Curves.easeOut,
            switchOutCurve: Curves.easeIn,
            child: _TipCard(
              key: ValueKey(_tipIndex),
              tip: _tips[_tipIndex % _tips.length],
            ),
          ),
        ),
      ],
    );
  }
}

class _Tip {
  const _Tip(this.icon, this.text);
  final IconData icon;
  final String text;
}

class _TipCard extends StatelessWidget {
  const _TipCard({super.key, required this.tip});
  final _Tip tip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(tip.icon, size: 16, color: colorScheme.primary.withAlpha(160)),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              tip.text,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ),
    );
  }
}
