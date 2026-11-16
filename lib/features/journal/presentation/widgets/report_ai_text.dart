import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/ui/widgets/ai_report_sheet.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';
import 'package:travelino/features/journal/data/journal_ai_reports.dart';

/// Asks for a reason, then reports AI-written journal [text] (the trip story
/// or an entry summary) and tells the user whether the report was sent.
Future<void> reportJournalAiText(
  BuildContext context,
  WidgetRef ref, {
  required JournalAiText kind,
  required String tripId,
  String? entryId,
  required String text,
}) async {
  final reason = await showAiReportSheet(
    context,
    title: kind == JournalAiText.tripStory
        ? 'Report this story'
        : 'Report this summary',
    description: kind == JournalAiText.tripStory
        ? 'This story was written by AI from your journal. Our team will '
            'review it.'
        : 'This summary was written by AI. Our team will review it.',
  );
  if (reason == null || !context.mounted) return;
  try {
    await ref.read(journalAiReportsProvider).report(
          kind: kind,
          tripId: tripId,
          entryId: entryId,
          text: text,
          reason: reason,
        );
    if (context.mounted) {
      context.showSuccessToast('Thanks — our team will take a look');
    }
  } catch (e) {
    debugPrint('AI ${kind.surface} report failed for trip $tripId: $e');
    if (context.mounted) {
      context.showErrorToast("Couldn't send your report. Please try again.");
    }
  }
}
