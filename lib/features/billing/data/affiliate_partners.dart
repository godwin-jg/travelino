import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// What an affiliate link is for: `stay` (hotel events) or `activity`
/// (attractions: tickets and tours).
enum AffiliateKind { stay, activity }

/// An enabled row of `public.affiliate_partners`.
@immutable
class AffiliatePartner {
  const AffiliatePartner({
    required this.partner,
    required this.kinds,
    required this.urlTemplate,
    this.affiliateId,
    this.countries,
    this.priority = 0,
    this.disclosure,
    this.name,
  });

  /// The row's key, e.g. `booking`.
  final String partner;
  final Set<AffiliateKind> kinds;

  /// https URL with {query} {lat} {lng} {checkin} {checkout} {adults} {aid}.
  final String urlTemplate;
  final String? affiliateId;

  /// Upper-case ISO 3166-1 alpha-2 codes the partner is shown for; null (or
  /// empty) = everywhere.
  final Set<String>? countries;

  /// Lower first.
  final int priority;
  final String? disclosure;

  /// Optional display name column; see [displayName].
  final String? name;

  static const defaultDisclosure = 'We may earn a commission';

  static const _knownNames = {
    'booking': 'Booking.com',
    'booking_com': 'Booking.com',
    'bookingcom': 'Booking.com',
    'agoda': 'Agoda',
    'klook': 'Klook',
    'getyourguide': 'GetYourGuide',
    'get_your_guide': 'GetYourGuide',
  };

  bool get isGlobal => countries == null || countries!.isEmpty;

  /// Whether to show it for a trip in [countryCode] (null = unknown: only
  /// global partners).
  bool availableIn(String? countryCode) {
    if (isGlobal) return true;
    final code = countryCode?.trim().toUpperCase();
    return code != null && code.isNotEmpty && countries!.contains(code);
  }

  String get displayName {
    final explicit = name?.trim();
    if (explicit != null && explicit.isNotEmpty) return explicit;
    final known = _knownNames[partner.toLowerCase()];
    if (known != null) return known;
    if (partner.isEmpty) return partner;
    return partner[0].toUpperCase() + partner.substring(1);
  }

  String get disclosureText {
    final text = disclosure?.trim();
    return text == null || text.isEmpty ? defaultDisclosure : text;
  }

  /// Null for a row that can't make links (no key, template or kind) or a
  /// disabled one.
  static AffiliatePartner? tryParse(Map<dynamic, dynamic> row) {
    final partner = row['partner']?.toString().trim() ?? '';
    final template =
        (row['url_template'] ?? row['urlTemplate'])?.toString().trim() ?? '';
    if (partner.isEmpty || template.isEmpty) return null;
    final enabled = row['enabled'];
    if (enabled == false || enabled == 'false') return null;
    final kinds = <AffiliateKind>{
      for (final k in _strings(row['kinds']))
        if (k.toLowerCase() == 'stay')
          AffiliateKind.stay
        else if (k.toLowerCase() == 'activity')
          AffiliateKind.activity,
    };
    if (kinds.isEmpty) return null;
    final countries = row['countries'] == null
        ? null
        : {
            for (final c in _strings(row['countries']))
              if (c.trim().isNotEmpty) c.trim().toUpperCase(),
          };
    final priority = row['priority'];
    return AffiliatePartner(
      partner: partner,
      kinds: kinds,
      urlTemplate: template,
      affiliateId: _nonEmpty(row['affiliate_id']),
      countries: countries,
      priority: priority is num
          ? priority.toInt()
          : int.tryParse('${priority ?? ''}') ?? 0,
      disclosure: _nonEmpty(row['disclosure']),
      name: _nonEmpty(row['display_name'] ?? row['name']),
    );
  }

  /// A Postgres text[] arrives as a JSON list; tolerate a single string too.
  static List<String> _strings(Object? value) {
    if (value is List) return [for (final v in value) if (v != null) '$v'];
    if (value is String && value.trim().isNotEmpty) {
      return value
          .replaceAll(RegExp(r'[{}"]'), '')
          .split(',')
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
    }
    return const [];
  }

  static String? _nonEmpty(Object? value) {
    final s = value?.toString().trim();
    return s == null || s.isEmpty ? null : s;
  }
}

/// Where a link should point: the place (and dates for a stay).
@immutable
class AffiliateLinkTarget {
  const AffiliateLinkTarget({
    required this.query,
    this.lat,
    this.lng,
    this.checkIn,
    this.nights = 1,
    this.adults,
  });

  final String query;
  final double? lat;
  final double? lng;
  final DateTime? checkIn;
  final int nights;
  final int? adults;
}

/// Builds affiliate URLs from the partners' templates.
abstract final class AffiliateLinks {
  static final _placeholder = RegExp(r'\{([a-z_]+)\}');
  static final _wholeValuePlaceholder = RegExp(r'^([^=]*)=\{([a-z_]+)\}$');

  /// Template values for [partner] and [target]. Unknown ones become ''.
  static Map<String, String?> valuesFor(
    AffiliatePartner partner,
    AffiliateLinkTarget target,
  ) {
    final checkIn = target.checkIn;
    return {
      'query': target.query.trim(),
      'lat': target.lat?.toStringAsFixed(5),
      'lng': target.lng?.toStringAsFixed(5),
      'checkin': checkIn == null ? null : _date(checkIn),
      'checkout': checkIn == null
          ? null
          : _date(checkIn.add(Duration(days: target.nights < 1 ? 1 : target.nights))),
      'adults': target.adults?.toString(),
      'aid': partner.affiliateId,
    };
  }

  static Uri? forPartner(AffiliatePartner partner, AffiliateLinkTarget target) =>
      build(partner.urlTemplate, valuesFor(partner, target));

  /// Fills [template]'s placeholders with percent-encoded [values]. A query
  /// parameter whose whole value is a placeholder with no value (e.g.
  /// `checkin={checkin}` without dates) is dropped. Returns null unless the
  /// result is an https URL with a host.
  static Uri? build(String template, Map<String, String?> values) {
    var rest = template.trim();
    var fragment = '';
    final hash = rest.indexOf('#');
    if (hash >= 0) {
      fragment = rest.substring(hash);
      rest = rest.substring(0, hash);
    }
    var query = '';
    final question = rest.indexOf('?');
    if (question >= 0) {
      query = rest.substring(question + 1);
      rest = rest.substring(0, question);
    }

    String fill(String part) => part.replaceAllMapped(
          _placeholder,
          (m) => Uri.encodeComponent(values[m.group(1)] ?? ''),
        );

    final pairs = <String>[];
    for (final pair in query.split('&')) {
      if (pair.isEmpty) continue;
      final whole = _wholeValuePlaceholder.firstMatch(pair);
      if (whole != null && (values[whole.group(2)] ?? '').isEmpty) continue;
      pairs.add(fill(pair));
    }

    final url = StringBuffer(fill(rest));
    if (pairs.isNotEmpty) url.write('?${pairs.join('&')}');
    url.write(fill(fragment));

    final uri = Uri.tryParse(url.toString());
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return null;
    return uri;
  }

  static String _date(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  /// [partners] that make [kind] links for a trip in [countryCode] (null =
  /// unknown: global partners only), lower priority first.
  static List<AffiliatePartner> select(
    Iterable<AffiliatePartner> partners, {
    required AffiliateKind kind,
    required String? countryCode,
  }) {
    final selected = [
      for (final p in partners)
        if (p.kinds.contains(kind) && p.availableIn(countryCode)) p,
    ]..sort((a, b) {
        final byPriority = a.priority.compareTo(b.priority);
        return byPriority != 0 ? byPriority : a.partner.compareTo(b.partner);
      });
    return selected;
  }
}

/// Reads the enabled partners (RLS only returns enabled rows to signed-in
/// users; writes are owner-only).
class AffiliateRepository {
  AffiliateRepository(this._fetchRows);

  factory AffiliateRepository.supabase(SupabaseClient client) =>
      AffiliateRepository(
        () async => await client.from('affiliate_partners').select(),
      );

  final Future<List<dynamic>> Function() _fetchRows;

  Future<List<AffiliatePartner>> enabledPartners() async {
    final rows = await _fetchRows();
    return [
      for (final row in rows.whereType<Map<dynamic, dynamic>>())
        ?AffiliatePartner.tryParse(row),
    ];
  }
}
