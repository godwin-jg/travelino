import 'package:equatable/equatable.dart';

class Vehicle extends Equatable {
  const Vehicle({
    required this.id,
    required this.userId,
    required this.name,
    required this.type,
    required this.mileageKmPerLiter,
    this.fuelTankCapacityLiters,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String userId;
  final String name;
  final String type;
  final double mileageKmPerLiter;
  final double? fuelTankCapacityLiters;
  final DateTime createdAt;
  final DateTime updatedAt;

  factory Vehicle.fromJson(Map<String, dynamic> json) {
    return Vehicle(
      id: json['id'] as String,
      userId: json['user_id'] as String,
      name: json['name'] as String,
      type: json['type'] as String,
      mileageKmPerLiter: (json['mileage_km_per_liter'] as num).toDouble(),
      fuelTankCapacityLiters: (json['fuel_tank_capacity_liters'] as num?)?.toDouble(),
      createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
      updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'user_id': userId,
      'name': name,
      'type': type,
      'mileage_km_per_liter': mileageKmPerLiter,
      'fuel_tank_capacity_liters': fuelTankCapacityLiters,
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
    };
  }

  Vehicle copyWith({
    String? id,
    String? userId,
    String? name,
    String? type,
    double? mileageKmPerLiter,
    double? fuelTankCapacityLiters,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return Vehicle(
      id: id ?? this.id,
      userId: userId ?? this.userId,
      name: name ?? this.name,
      type: type ?? this.type,
      mileageKmPerLiter: mileageKmPerLiter ?? this.mileageKmPerLiter,
      fuelTankCapacityLiters: fuelTankCapacityLiters ?? this.fuelTankCapacityLiters,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  @override
  List<Object?> get props =>
      [id, userId, name, type, mileageKmPerLiter, fuelTankCapacityLiters, createdAt, updatedAt];
}
