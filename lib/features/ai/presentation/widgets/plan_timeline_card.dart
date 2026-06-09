import 'package:flutter/material.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/core/utils/currency_utils.dart';

class PlanTimelineCard extends StatelessWidget {
  const PlanTimelineCard({
    super.key,
    required this.time,
    this.endTime,
    required this.title,
    this.subtitle,
    required this.type,
    this.durationMinutes,
    this.distanceKm,
    this.costEstimate,
    this.roadInfo,
    this.tip,
    this.isHiddenGem = false,
    this.onMore,
    this.moreIcon = Icons.more_horiz_rounded,
    required this.isFirst,
    required this.isLast,
    this.day,
    this.isFirstInDay = false,
    this.currencyCode = 'INR',
    this.profileCurrencyCode = 'INR',
  });

  final String time;
  final String? endTime;
  final String title;
  final String? subtitle;
  final String type;
  final num? durationMinutes;
  final num? distanceKm;
  final num? costEstimate;
  final String? roadInfo;
  final String? tip;
  final bool isHiddenGem;

  /// When non-null, a discreet corner control is shown on place-type events
  /// that opens a per-stop action hub (e.g. view photos, remove). Kept out of
  /// the card body so the timeline stays dense.
  final VoidCallback? onMore;

  /// Glyph for the corner control. Use a photo icon when the stop has images so
  /// the affordance signals there's something to view.
  final IconData moreIcon;
  final bool isFirst;
  final bool isLast;

  /// 1-indexed day number from the AI itinerary.
  final int? day;

  /// True for the first event of each new day — renders a day chip above the
  /// time column so the user sees the day change at a glance.
  final bool isFirstInDay;
  final String currencyCode;
  final String profileCurrencyCode;

  ({IconData icon, Color Function(ColorScheme) color}) get _typeVisuals {
    switch (type) {
      case 'depart':
        return (icon: Icons.play_circle_filled_rounded, color: (cs) => const Color(0xFF4CAF50));
      case 'arrive':
        return (icon: Icons.flag_circle_rounded, color: (cs) => const Color(0xFFE53935));
      case 'drive':
        return (icon: Icons.directions_car_rounded, color: (cs) => cs.secondary);
      case 'breakfast':
        return (icon: Icons.egg_alt_rounded, color: (cs) => const Color(0xFFFF9800));
      case 'lunch':
        return (icon: Icons.restaurant_rounded, color: (cs) => const Color(0xFFFF9800));
      case 'dinner':
        return (icon: Icons.dinner_dining_rounded, color: (cs) => const Color(0xFFFF9800));
      case 'snack':
        return (icon: Icons.local_cafe_rounded, color: (cs) => const Color(0xFF795548));
      case 'fuel':
        return (icon: Icons.local_gas_station_rounded, color: (cs) => const Color(0xFF607D8B));
      case 'rest_break':
        return (icon: Icons.self_improvement_rounded, color: (cs) => cs.tertiary);
      case 'attraction':
        return (icon: Icons.temple_hindu_rounded, color: (cs) => cs.primary);
      case 'viewpoint':
        return (icon: Icons.landscape_rounded, color: (cs) => const Color(0xFF4CAF50));
      case 'hidden_gem':
        return (icon: Icons.auto_awesome_rounded, color: (cs) => const Color(0xFFAB47BC));
      case 'photo_op':
        return (icon: Icons.camera_alt_rounded, color: (cs) => const Color(0xFFE91E63));
      case 'hotel':
        return (icon: Icons.hotel_rounded, color: (cs) => const Color(0xFF3F51B5));
      default:
        return (icon: Icons.circle, color: (cs) => cs.onSurfaceVariant);
    }
  }

  bool get _isDriveEvent => type == 'drive';

  String get _formattedDuration {
    if (durationMinutes == null) return '';
    final hours = durationMinutes! ~/ 60;
    final mins = (durationMinutes! % 60).toInt();
    if (hours > 0 && mins > 0) return '${hours}h ${mins}m';
    if (hours > 0) return '${hours}h';
    return '${mins}m';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final visuals = _typeVisuals;
    final eventColor = visuals.color(colorScheme);

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Time column (+ day chip when this event starts a new day)
          SizedBox(
            width: 52,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (isFirstInDay && day != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: AppSpacing.xs),
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: colorScheme.primary.withValues(alpha: 0.14),
                      borderRadius: AppRadii.brSm,
                    ),
                    child: Text(
                      'Day $day',
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        fontSize: 10,
                        color: colorScheme.primary,
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                if (time.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      time,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                        letterSpacing: -0.3,
                      ),
                    ),
                  ),
                if (endTime != null && endTime!.isNotEmpty)
                  Text(
                    endTime!,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colorScheme.onSurfaceVariant.withAlpha(160),
                      fontWeight: FontWeight.w500,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 10),

          // Timeline rail
          SizedBox(
            width: 28,
            child: Column(
              children: [
                if (!isFirst)
                  Container(
                    width: 2,
                    height: 4,
                    color: eventColor.withAlpha(60),
                  ),
                Container(
                  width: _isDriveEvent ? 10 : 28,
                  height: _isDriveEvent ? 10 : 28,
                  decoration: _isDriveEvent
                      ? BoxDecoration(
                          shape: BoxShape.circle,
                          color: eventColor.withAlpha(40),
                          border: Border.all(color: eventColor.withAlpha(120), width: 2),
                        )
                      : BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: eventColor.withAlpha(30),
                          border: Border.all(color: eventColor.withAlpha(100)),
                        ),
                  child: _isDriveEvent
                      ? null
                      : Icon(visuals.icon, size: 14, color: eventColor),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            eventColor.withAlpha(60),
                            eventColor.withAlpha(20),
                          ],
                        ),
                      ),
                    ),
                  )
                else
                  const Spacer(),
              ],
            ),
          ),
          const SizedBox(width: 10),

          // Content
          Expanded(
            child: Container(
              margin: EdgeInsets.only(bottom: isLast ? 0 : 6),
              padding: _isDriveEvent
                  ? const EdgeInsets.symmetric(vertical: 2)
                  : const EdgeInsets.all(14),
              decoration: _isDriveEvent
                  ? null
                  : BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: isHiddenGem
                          ? const Color(0xFFAB47BC).withAlpha(12)
                          : colorScheme.surfaceContainerLow,
                      border: Border.all(
                        color: isHiddenGem
                            ? const Color(0xFFAB47BC).withAlpha(50)
                            : colorScheme.outlineVariant.withAlpha(80),
                      ),
                    ),
              child: _isDriveEvent ? _buildDriveContent(theme, colorScheme, eventColor) : _buildEventContent(theme, colorScheme, eventColor),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDriveContent(ThemeData theme, ColorScheme colorScheme, Color eventColor) {
    final chips = <Widget>[];
    if (distanceKm != null) {
      chips.add(_MiniChip(
        label: '${distanceKm!.toStringAsFixed(0)} km',
        color: colorScheme.onSurfaceVariant.withAlpha(180),
      ));
    }
    if (durationMinutes != null) {
      chips.add(_MiniChip(
        label: _formattedDuration,
        color: colorScheme.onSurfaceVariant.withAlpha(180),
      ));
    }
    if (roadInfo != null) {
      chips.add(_MiniChip(
        label: roadInfo!,
        color: colorScheme.secondary.withAlpha(180),
      ));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.more_vert_rounded, size: 14, color: eventColor.withAlpha(120)),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant.withAlpha(180),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          if (chips.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 18, top: 2),
              child: Wrap(spacing: 8, children: chips),
            ),
        ],
      ),
    );
  }

  Widget _buildEventContent(ThemeData theme, ColorScheme colorScheme, Color eventColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (isHiddenGem)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFAB47BC).withAlpha(25),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.auto_awesome_rounded, size: 10, color: Color(0xFFAB47BC)),
                    const SizedBox(width: 3),
                    Text(
                      'Hidden Gem',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: const Color(0xFFAB47BC),
                        fontWeight: FontWeight.w700,
                        fontSize: 9,
                      ),
                    ),
                  ],
                ),
              ),
            if (onMore != null) ...[
              const SizedBox(width: 4),
              _MoreButton(icon: moreIcon, color: eventColor, onTap: onMore!),
            ],
          ],
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 3),
          Text(
            subtitle!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colorScheme.onSurfaceVariant,
            ),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (durationMinutes != null && _formattedDuration.isNotEmpty)
              _InfoChip(
                icon: Icons.schedule_rounded,
                label: _formattedDuration,
                color: colorScheme.secondary,
                backgroundColor: colorScheme.secondaryContainer.withAlpha(80),
              ),
            if (costEstimate != null && costEstimate! > 0)
              _InfoChip(
                icon: Icons.account_balance_wallet_outlined,
                label: formatPrice(costEstimate!, currencyCode: currencyCode, profileCurrencyCode: profileCurrencyCode),
                color: const Color(0xFFFF9800),
                backgroundColor: const Color(0xFFFF9800).withAlpha(20),
              ),
            if (distanceKm != null && distanceKm! > 0)
              _InfoChip(
                icon: Icons.straighten_rounded,
                label: '${distanceKm!.toStringAsFixed(0)} km',
                color: colorScheme.tertiary,
                backgroundColor: colorScheme.tertiaryContainer.withAlpha(80),
              ),
          ],
        ),
        if (tip != null && tip!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              color: colorScheme.primary.withAlpha(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.lightbulb_outline_rounded, size: 14, color: colorScheme.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    tip!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      fontStyle: FontStyle.italic,
                      fontSize: 11,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _MoreButton extends StatelessWidget {
  const _MoreButton({
    required this.icon,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: color.withAlpha(20),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Icon(icon, size: 16, color: color),
        ),
      ),
    );
  }
}

class _MiniChip extends StatelessWidget {
  const _MiniChip({required this.label, required this.color});
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: FontWeight.w500,
            fontSize: 11,
          ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
    required this.backgroundColor,
  });

  final IconData icon;
  final String label;
  final Color color;
  final Color backgroundColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
