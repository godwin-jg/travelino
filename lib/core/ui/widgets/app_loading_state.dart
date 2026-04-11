import 'package:flutter/material.dart';
import 'package:travelino/core/ui/spacing.dart';

/// Unified loading state. Replaces the ad-hoc CircularProgressIndicator
/// usage scattered across screens.
class AppLoadingState extends StatelessWidget {
  const AppLoadingState({
    super.key,
    this.message,
    this.compact = false,
  });

  final String? message;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final spinnerSize = compact ? 20.0 : 32.0;

    final spinner = SizedBox(
      width: spinnerSize,
      height: spinnerSize,
      child: CircularProgressIndicator(
        strokeWidth: compact ? 2 : 2.5,
        color: cs.primary,
      ),
    );

    if (message == null) {
      return Center(child: spinner);
    }

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          spinner,
          AppSpacing.vMd,
          Text(
            message!,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: cs.onSurfaceVariant,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}
