import 'package:flutter/material.dart';
import 'package:travelino/core/utils/currency_utils.dart';

class BudgetTracker extends StatelessWidget {
  const BudgetTracker({
    super.key,
    required this.budget,
    required this.spent,
    required this.currencyCode,
    required this.profileCurrencyCode,
  });

  final double budget;
  final double spent;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final progress = budget > 0 ? (spent / budget).clamp(0.0, 1.0) : 0.0;
    // Unclamped, so an over-budget plan reads e.g. 120% rather than 100%.
    final percentage =
        (budget > 0 ? spent / budget * 100 : 0.0).toStringAsFixed(0);
    final remaining = (budget - spent).clamp(0.0, double.infinity);

    final progressColor = _colorForProgress(progress, colorScheme);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.account_balance_wallet_outlined,
                    size: 20, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text('Budget', style: theme.textTheme.titleSmall),
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: progressColor.withAlpha(25),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    '$percentage%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: progressColor,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                _AmountLabel(
                  label: 'Spent',
                  amount: spent,
                  color: colorScheme.onSurface,
                  currencyCode: currencyCode,
                  profileCurrencyCode: profileCurrencyCode,
                ),
                _AmountLabel(
                  label: 'Total',
                  amount: budget,
                  color: colorScheme.onSurfaceVariant,
                  currencyCode: currencyCode,
                  profileCurrencyCode: profileCurrencyCode,
                ),
                _AmountLabel(
                  label: 'Remaining',
                  amount: remaining,
                  color: progressColor,
                  currencyCode: currencyCode,
                  profileCurrencyCode: profileCurrencyCode,
                ),
              ],
            ),
            const SizedBox(height: 12),
            TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: progress),
              duration: const Duration(milliseconds: 800),
              curve: Curves.easeOutCubic,
              builder: (context, value, _) => ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: value,
                  minHeight: 10,
                  backgroundColor: colorScheme.surfaceContainerHighest,
                  valueColor: AlwaysStoppedAnimation(
                    _colorForProgress(value, colorScheme),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Color _colorForProgress(double progress, ColorScheme cs) {
    if (progress >= 0.8) return Colors.red;
    if (progress >= 0.5) return Colors.amber.shade700;
    return Colors.green;
  }
}

class _AmountLabel extends StatelessWidget {
  const _AmountLabel({
    required this.label,
    required this.amount,
    required this.color,
    required this.currencyCode,
    required this.profileCurrencyCode,
  });

  final String label;
  final double amount;
  final Color color;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Text(
          formatPrice(
            amount,
            currencyCode: currencyCode,
            profileCurrencyCode: profileCurrencyCode,
          ),
          style: theme.textTheme.titleMedium?.copyWith(
            color: color,
            fontWeight: FontWeight.bold,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
