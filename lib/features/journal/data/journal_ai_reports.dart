import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/plans/data/plan_template_repository.dart';

/// AI-written journal text a user can report.
enum JournalAiText {
  /// The trip story on the Post-Trip Reel (`ai_itinerary.ai_narrative`).
  tripStory('trip_story'),

  /// A journal entry's AI summary (`journal_entries.ai_summary`).
  entrySummary('journal_summary');

  const JournalAiText(this.surface);

  /// Stored in the report so moderators can tell the two apart.
  final String surface;
}

/// Files reports on AI-written journal text for moderation (Play
/// AI-generated content policy), through the `report_ai_content` RPC.
class JournalAiReports {
  JournalAiReports(this._templates);

  final PlanTemplateRepository _templates;

  /// report_ai_content (migration 032) accepts the kinds `teaser` and
  /// `itinerary`. Both texts here are generated for a trip, so they are filed
  /// as `itinerary` reports on the trip id, with `surface` naming the text.
  static const _kind = 'itinerary';

  /// Keeps the snapshot well under report_ai_content's 64 KB content limit
  /// (a char is at most 3 UTF-8 bytes, plus JSON escaping).
  static const _maxChars = 10000;

  /// Sends a snapshot of exactly the [text] the user saw, since it can be
  /// regenerated or edited afterwards. Throws if the report wasn't saved.
  Future<void> report({
    required JournalAiText kind,
    required String tripId,
    String? entryId,
    required String text,
    required String reason,
  }) {
    return _templates.reportAiContent(
      kind: _kind,
      subject: tripId,
      content: {
        'surface': kind.surface,
        'trip_id': tripId,
        'entry_id': ?entryId,
        'text': _capped(text),
      },
      reason: reason,
    );
  }

  static String _capped(String s) {
    if (s.length <= _maxChars) return s;
    // Don't split a surrogate pair.
    final end = (s.codeUnitAt(_maxChars - 1) & 0xFC00) == 0xD800
        ? _maxChars - 1
        : _maxChars;
    return s.substring(0, end);
  }
}

final journalAiReportsProvider = Provider<JournalAiReports>((ref) {
  return JournalAiReports(ref.watch(planTemplateRepositoryProvider));
});
