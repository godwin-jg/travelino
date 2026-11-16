import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';

/// In-app reporting of AI output (Google Play's AI-Generated Content policy:
/// AI output must be reportable from where it is shown, without leaving the
/// app). Reports go to the `report_ai_content` RPC through
/// [PlanTemplateRepository.reportAiContent].
abstract final class AiContentReport {
  static const reasons = [
    'Inappropriate or offensive',
    'Inaccurate or misleading',
    'Unsafe or dangerous advice',
    'Other',
  ];

  /// Compact-JSON budget for an itinerary snapshot. report_ai_content rejects
  /// content whose `jsonb::text` exceeds 65,536 bytes, and Postgres prints
  /// jsonb with a space after every `:` and `,`, so the stored text is larger
  /// than the compact JSON measured here.
  static const _itineraryMaxBytes = 45000;

  /// Asks the user for a reason, then files the report and confirms or
  /// reports the failure with a toast. [onSending] runs once a reason is
  /// picked, before the request. Returns whether the report was stored.
  static Future<bool> start({
    required BuildContext context,
    required WidgetRef ref,
    required String kind,
    required String subject,
    required Map<String, dynamic> content,
    required String title,
    required String description,
    VoidCallback? onSending,
  }) async {
    // Read up front: the screen may be gone once the sheet or request ends.
    final repository = ref.read(planTemplateRepositoryProvider);
    final reason = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
              child: Text(
                title,
                style: Theme.of(ctx)
                    .textTheme
                    .titleLarge
                    ?.copyWith(fontWeight: FontWeight.w800),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                description,
                style: Theme.of(ctx).textTheme.bodySmall,
              ),
            ),
            for (final r in reasons)
              ListTile(title: Text(r), onTap: () => Navigator.pop(ctx, r)),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (reason == null || !context.mounted) return false;

    onSending?.call();
    try {
      await repository.reportAiContent(
        kind: kind,
        subject: subject,
        content: content,
        reason: reason,
      );
    } catch (e) {
      debugPrint('[AiContentReport] $kind report failed for $subject: $e');
      if (context.mounted) {
        final limited =
            e is PostgrestException && e.message.contains('report limit');
        context.showErrorToast(
          limited
              ? "You've sent a lot of reports today. Please try again tomorrow."
              : "Couldn't send your report. Please try again.",
        );
      }
      return false;
    }
    if (context.mounted) {
      context.showSuccessToast('Thanks — our team will take a look');
    }
    return true;
  }

  /// [value] cut to at most [maxChars] UTF-16 units, never splitting a
  /// surrogate pair.
  static String? cap(Object? value, int maxChars) {
    final s = value?.toString();
    if (s == null || s.length <= maxChars) return s;
    final end = (s.codeUnitAt(maxChars - 1) & 0xFC00) == 0xD800
        ? maxChars - 1
        : maxChars;
    return s.substring(0, end);
  }

  /// What an itinerary report stores: the plan's label, summary and events,
  /// trimmed to stay under report_ai_content's 64 KB limit.
  static Map<String, dynamic> itinerarySnapshot(
    Map<String, dynamic> itinerary,
  ) {
    List<Object?> jsonList(Object? value) =>
        value is List ? List<Object?>.of(value) : const [];
    final timeline = jsonList(itinerary['timeline']);
    final eventsKey = timeline.isNotEmpty ? 'timeline' : 'stops';
    var events = timeline.isNotEmpty ? timeline : jsonList(itinerary['stops']);
    // Capped so an oversized model string can't push the report over the
    // limit on its own (the loop below only trims events).
    final label = cap(itinerary['route_label'], 300);
    final summary = cap(itinerary['route_summary'], 4000);
    Map<String, dynamic> snapshot() => {
          'route_label': label,
          'route_summary': summary,
          eventsKey: events,
        };
    while (events.isNotEmpty &&
        utf8.encode(jsonEncode(snapshot())).length > _itineraryMaxBytes) {
      events = events.sublist(0, events.length * 3 ~/ 4);
    }
    return snapshot();
  }
}
