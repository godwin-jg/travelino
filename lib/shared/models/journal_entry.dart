import 'package:equatable/equatable.dart';

class JournalEntry extends Equatable {
  const JournalEntry({
    required this.id,
    required this.tripId,
    this.stopId,
    required this.userId,
    required this.entryType,
    this.content,
    this.photoUrl,
    this.aiSummary,
    required this.recordedAt,
    this.lat,
    this.lng,
    required this.createdAt,
  });

  final String id;
  final String tripId;
  final String? stopId;
  final String userId;
  final String entryType;
  final String? content;
  final String? photoUrl;
  final String? aiSummary;
  final DateTime recordedAt;
  final double? lat;
  final double? lng;
  final DateTime createdAt;

  factory JournalEntry.fromJson(Map<String, dynamic> json) {
    return JournalEntry(
      id: json['id'] as String,
      tripId: json['trip_id'] as String,
      stopId: json['stop_id'] as String?,
      userId: json['user_id'] as String,
      entryType: json['entry_type'] as String,
      content: json['content'] as String?,
      photoUrl: json['photo_url'] as String?,
      aiSummary: json['ai_summary'] as String?,
      recordedAt: json['recorded_at'] != null ? DateTime.parse(json['recorded_at'] as String).toLocal() : DateTime.now(),
      lat: (json['lat'] as num?)?.toDouble(),
      lng: (json['lng'] as num?)?.toDouble(),
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'trip_id': tripId,
      'stop_id': stopId,
      'user_id': userId,
      'entry_type': entryType,
      'content': content,
      'photo_url': photoUrl,
      'ai_summary': aiSummary,
      'recorded_at': recordedAt.toUtc().toIso8601String(),
      'lat': lat,
      'lng': lng,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }

  JournalEntry copyWith({
    String? id,
    String? tripId,
    String? stopId,
    String? userId,
    String? entryType,
    String? content,
    String? photoUrl,
    String? aiSummary,
    DateTime? recordedAt,
    double? lat,
    double? lng,
    DateTime? createdAt,
  }) {
    return JournalEntry(
      id: id ?? this.id,
      tripId: tripId ?? this.tripId,
      stopId: stopId ?? this.stopId,
      userId: userId ?? this.userId,
      entryType: entryType ?? this.entryType,
      content: content ?? this.content,
      photoUrl: photoUrl ?? this.photoUrl,
      aiSummary: aiSummary ?? this.aiSummary,
      recordedAt: recordedAt ?? this.recordedAt,
      lat: lat ?? this.lat,
      lng: lng ?? this.lng,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  List<Object?> get props =>
      [id, tripId, stopId, userId, entryType, content, photoUrl, aiSummary, recordedAt, lat, lng, createdAt];
}
