import 'package:flutter/material.dart';
import 'package:travelino/features/map/data/predictive_service.dart';

class CrowdOverlayBadge extends StatelessWidget {
  const CrowdOverlayBadge({
    super.key,
    required this.crowdLevel,
    this.queueTime,
    this.compact = true,
  });

  final CrowdLevel crowdLevel;
  final Duration? queueTime;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    if (compact) return _buildCompact(context);
    return _buildExpanded(context);
  }

  Widget _buildCompact(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: _backgroundColor(context),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.1),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 6,
            height: 6,
            decoration: BoxDecoration(
              color: _dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            _label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w600,
              color: _textColor(context),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildExpanded(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: _backgroundColor(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: _dotColor.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: _dotColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 8),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                _label,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: _textColor(context),
                ),
              ),
              if (queueTime != null && queueTime!.inMinutes > 0)
                Text(
                  '~${queueTime!.inMinutes} min wait',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: _textColor(context).withValues(alpha: 0.7),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String get _label => switch (crowdLevel) {
        CrowdLevel.low => 'Quiet',
        CrowdLevel.moderate => 'Moderate',
        CrowdLevel.busy => 'Busy',
        CrowdLevel.veryBusy => 'Very Busy',
      };

  Color get _dotColor => switch (crowdLevel) {
        CrowdLevel.low => const Color(0xFF4CAF50),
        CrowdLevel.moderate => const Color(0xFFFFC107),
        CrowdLevel.busy => const Color(0xFFFF9800),
        CrowdLevel.veryBusy => const Color(0xFFF44336),
      };

  Color _backgroundColor(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return brightness == Brightness.light
        ? Colors.white.withValues(alpha: 0.95)
        : Colors.grey[900]!.withValues(alpha: 0.95);
  }

  Color _textColor(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    return brightness == Brightness.light
        ? Colors.grey[800]!
        : Colors.grey[200]!;
  }
}
