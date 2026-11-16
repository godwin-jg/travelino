import 'package:equatable/equatable.dart';

class TripCollaborator extends Equatable {
  const TripCollaborator({
    required this.id,
    required this.tripId,
    required this.userId,
    required this.role,
    required this.createdAt,
  });

  final String id;
  final String tripId;
  final String userId;
  final String role;
  final DateTime createdAt;

  factory TripCollaborator.fromJson(Map<String, dynamic> json) {
    return TripCollaborator(
      id: json['id'] as String,
      tripId: json['trip_id'] as String,
      userId: json['user_id'] as String,
      role: json['role'] as String,
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'trip_id': tripId,
      'user_id': userId,
      'role': role,
      'created_at': createdAt.toUtc().toIso8601String(),
    };
  }

  TripCollaborator copyWith({
    String? id,
    String? tripId,
    String? userId,
    String? role,
    DateTime? createdAt,
  }) {
    return TripCollaborator(
      id: id ?? this.id,
      tripId: tripId ?? this.tripId,
      userId: userId ?? this.userId,
      role: role ?? this.role,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  @override
  List<Object?> get props => [id, tripId, userId, role, createdAt];
}
