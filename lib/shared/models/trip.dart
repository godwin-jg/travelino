import 'package:equatable/equatable.dart';

class Trip extends Equatable {
  const Trip({
    required this.id,
    required this.userId,
    this.title,
    required this.startLocationName,
    required this.startLat,
    required this.startLng,
    required this.endLocationName,
    required this.endLat,
    required this.endLng,
    this.budget,
    required this.budgetSpent,
    this.vehicleId,
    required this.status,
    this.aiItinerary,
    this.shareCode,
    required this.vibeTags,
    required this.stayPreference,
    this.durationDays,
    this.currency,
    this.templateId,
    this.startedAt,
    this.completedAt,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String userId;
  final String? title;
  final String startLocationName;
  final double startLat;
  final double startLng;
  final String endLocationName;
  final double endLat;
  final double endLng;
  final double? budget;
  final double budgetSpent;
  final String? vehicleId;
  final String status;
  final Map<String, dynamic>? aiItinerary;
  final String? shareCode;
  final List<String> vibeTags;
  final String stayPreference;
  final int? durationDays;

  /// ISO 4217 currency code (e.g. "INR", "USD") for the trip's region.
  /// Inferred from the start location at creation. Null on older rows; the
  /// UI backfills these on first load.
  final String? currency;

  /// Source curated template this trip was adopted from, if any. Null for
  /// trips created from scratch. Drives template popularity counters server-side.
  final String? templateId;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final DateTime createdAt;
  final DateTime updatedAt;

  bool get hasAiPlan {
    final timeline = aiItinerary?['timeline'];
    return aiItinerary != null && (timeline is! List || timeline.isNotEmpty);
  }

  /// Whether this trip is a single-destination city stay rather than a road trip.
  bool get isSingleDestination => startLat == endLat && startLng == endLng;

  /// UI-safe status. A trip with a persisted AI plan is ready even if older
  /// rows still have the raw DB status `draft`.
  String get effectiveStatus =>
      status == 'draft' && hasAiPlan ? 'planned' : status;

  bool get isReadyToDrive =>
      effectiveStatus == 'planned' || effectiveStatus == 'active';

  factory Trip.fromJson(Map<String, dynamic> json) {
    return Trip(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      title: json['title'] as String?,
      startLocationName: json['start_location_name'] as String,
      startLat: (json['start_lat'] as num).toDouble(),
      startLng: (json['start_lng'] as num).toDouble(),
      endLocationName: json['end_location_name'] as String,
      endLat: (json['end_lat'] as num).toDouble(),
      endLng: (json['end_lng'] as num).toDouble(),
      budget: (json['budget'] as num?)?.toDouble(),
      budgetSpent: (json['budget_spent'] as num?)?.toDouble() ?? 0.0,
      vehicleId: json['vehicle_id'] as String?,
      status: json['status'] as String? ?? 'draft',
      aiItinerary: json['ai_itinerary'] as Map<String, dynamic>?,
      shareCode: json['share_code'] as String?,
      vibeTags:
          (json['vibe_tags'] as List<dynamic>?)?.map((e) => e as String).toList() ?? [],
      stayPreference: json['stay_preference'] as String? ?? 'without',
      durationDays: json['duration_days'] as int?,
      currency: json['currency'] as String?,
      templateId: json['template_id'] as String?,
      startedAt: json['started_at'] != null ? DateTime.parse(json['started_at'] as String).toLocal() : null,
      completedAt:
          json['completed_at'] != null ? DateTime.parse(json['completed_at'] as String).toLocal() : null,
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'user_id': userId,
      'title': title,
      'start_location_name': startLocationName,
      'start_lat': startLat,
      'start_lng': startLng,
      'end_location_name': endLocationName,
      'end_lat': endLat,
      'end_lng': endLng,
      'budget': budget,
      'budget_spent': budgetSpent,
      'vehicle_id': vehicleId,
      'status': status,
      'ai_itinerary': aiItinerary,
      'share_code': shareCode,
      'vibe_tags': vibeTags,
      'stay_preference': stayPreference,
      'duration_days': durationDays,
      'currency': currency,
      'template_id': templateId,
      'started_at': startedAt?.toUtc().toIso8601String(),
      'completed_at': completedAt?.toUtc().toIso8601String(),
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
    };
  }

  Trip copyWith({
    String? id,
    String? userId,
    String? title,
    String? startLocationName,
    double? startLat,
    double? startLng,
    String? endLocationName,
    double? endLat,
    double? endLng,
    double? budget,
    double? budgetSpent,
    String? vehicleId,
    String? status,
    Map<String, dynamic>? aiItinerary,
    String? shareCode,
    List<String>? vibeTags,
    String? stayPreference,
    int? durationDays,
    String? currency,
    String? templateId,
    DateTime? startedAt,
    DateTime? completedAt,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Trip(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      title: title ?? this.title,
      startLocationName: startLocationName ?? this.startLocationName,
      startLat: startLat ?? this.startLat,
      startLng: startLng ?? this.startLng,
      endLocationName: endLocationName ?? this.endLocationName,
      endLat: endLat ?? this.endLat,
      endLng: endLng ?? this.endLng,
      budget: budget ?? this.budget,
      budgetSpent: budgetSpent ?? this.budgetSpent,
      vehicleId: vehicleId ?? this.vehicleId,
      status: status ?? this.status,
      aiItinerary: aiItinerary ?? this.aiItinerary,
      shareCode: shareCode ?? this.shareCode,
      vibeTags: vibeTags ?? this.vibeTags,
      stayPreference: stayPreference ?? this.stayPreference,
      durationDays: durationDays ?? this.durationDays,
      currency: currency ?? this.currency,
      templateId: templateId ?? this.templateId,
      startedAt: startedAt ?? this.startedAt,
      completedAt: completedAt ?? this.completedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  List<Object?> get props => [
        id,
        userId,
        title,
        startLocationName,
        startLat,
        startLng,
        endLocationName,
        endLat,
        endLng,
        budget,
        budgetSpent,
        vehicleId,
        status,
        aiItinerary,
        shareCode,
        vibeTags,
        stayPreference,
        durationDays,
        currency,
        templateId,
        startedAt,
        completedAt,
        createdAt,
        updatedAt,
      ];
}
