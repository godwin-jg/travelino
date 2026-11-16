import 'package:flutter/material.dart';

import 'package:travelino/core/ui/widgets/app_toast.dart';

/// "Show more" footer for the paginated plan/review lists. Shows a spinner
/// while [loading]; failures from [onLoadMore] surface as an error toast.
class LoadMoreButton extends StatelessWidget {
  const LoadMoreButton({
    super.key,
    required this.loading,
    required this.onLoadMore,
    this.label = 'Show more',
  });

  final bool loading;
  final Future<void> Function() onLoadMore;
  final String label;

  Future<void> _load(BuildContext context) async {
    try {
      await onLoadMore();
    } catch (_) {
      if (context.mounted) {
        context.showErrorToast("Couldn't load more. Please try again.");
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: loading
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : TextButton.icon(
                onPressed: () => _load(context),
                icon: const Icon(Icons.expand_more_rounded),
                label: Text(label),
              ),
      ),
    );
  }
}
