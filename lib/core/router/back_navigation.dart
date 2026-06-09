import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Back-navigation helpers that keep the OS back gesture / back button always
/// landing on a sensible previous screen — never dropping the user out of the
/// app unexpectedly.
///
/// Some screens are reached via [GoRouter.go] (which replaces the navigation
/// stack) or via a deep link, so there is nothing to pop. In those cases the
/// back action routes to a logical parent (Amazon-style "go home" instead of
/// exiting), rather than killing the app.

/// Pops the current route if there is something to pop, otherwise navigates to
/// [fallback]. Use for in-screen back buttons.
void popOrGo(BuildContext context, [String fallback = '/home']) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go(fallback);
  }
}

/// Wraps [child] so the OS back gesture / system back button pops normally when
/// possible, and otherwise routes to [fallback] instead of exiting the app.
///
/// Pair this with an app bar whose leading back button calls [popOrGo] so the
/// visible button and the gesture behave identically.
class BackToFallback extends StatelessWidget {
  const BackToFallback({
    super.key,
    required this.child,
    this.fallback = '/home',
    this.canPopOverride,
  });

  final Widget child;
  final String fallback;

  /// When non-null, forces whether the route is allowed to pop. Useful for
  /// screens that want to block back entirely while a critical action runs
  /// (e.g. while saving). When false, the gesture is swallowed (no fallback).
  final bool? canPopOverride;

  @override
  Widget build(BuildContext context) {
    final canPop = canPopOverride ?? context.canPop();
    return PopScope(
      canPop: canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (canPopOverride == false) return; // intentionally blocked
        context.go(fallback);
      },
      child: child,
    );
  }
}
