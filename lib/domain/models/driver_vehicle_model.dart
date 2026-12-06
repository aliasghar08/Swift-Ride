import 'vehicle_type.dart';

/// Represents a single registered vehicle in `/drivers/{uid}/vehicles/{vehicleId}`.
class DriverVehicle {
  final String id;
  final VehicleType vehicleType;
  final String makeModel;
  final String plateNumber;
  final String color;
  final String colorHex;
  final int year;
  final bool hasAc;
  final int seats;
  final String? registrationDocUrl;
  final bool isVehicleVerified;
  final bool isActive;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const DriverVehicle({
    required this.id,
    required this.vehicleType,
    required this.makeModel,
    required this.plateNumber,
    required this.color,
    this.colorHex = '#1E293B',
    required this.year,
    required this.hasAc,
    required this.seats,
    this.registrationDocUrl,
    this.isVehicleVerified = false,
    this.isActive = false,
    this.createdAt,
    this.updatedAt,
  });

  /// Default seat count for a given [VehicleType].
  static int defaultSeatsFor(VehicleType type) {
    switch (type) {
      case VehicleType.bike:
        return 1;
      case VehicleType.rikshaw:
        return 2;
      case VehicleType.car:
        return 4;
      case VehicleType.sevenSeater:
        return 6;
    }
  }

  /// Splits `makeModel` (e.g. `Toyota Corolla`) into `(make, model)`.
  (String make, String model) get splitMakeModel {
    final parts = makeModel.trim().split(RegExp(r'\s+'));
    if (parts.length <= 1) {
      return (parts.firstOrNull ?? makeModel, parts.firstOrNull ?? makeModel);
    }
    return (parts.first, parts.sublist(1).join(' '));
  }

  DriverVehicle copyWith({
    String? id,
    VehicleType? vehicleType,
    String? makeModel,
    String? plateNumber,
    String? color,
    String? colorHex,
    int? year,
    bool? hasAc,
    int? seats,
    String? registrationDocUrl,
    bool? isVehicleVerified,
    bool? isActive,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return DriverVehicle(
      id: id ?? this.id,
      vehicleType: vehicleType ?? this.vehicleType,
      makeModel: makeModel ?? this.makeModel,
      plateNumber: plateNumber ?? this.plateNumber,
      color: color ?? this.color,
      colorHex: colorHex ?? this.colorHex,
      year: year ?? this.year,
      hasAc: hasAc ?? this.hasAc,
      seats: seats ?? this.seats,
      registrationDocUrl: registrationDocUrl ?? this.registrationDocUrl,
      isVehicleVerified: isVehicleVerified ?? this.isVehicleVerified,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'vehicleType': vehicleType.name,
      'makeModel': makeModel,
      'plateNumber': plateNumber,
      'color': color,
      'colorHex': colorHex,
      'year': year,
      'modelYear': year,
      'hasAc': hasAc,
      'seats': seats,
      if (registrationDocUrl != null) 'registrationDocUrl': registrationDocUrl,
      'isVehicleVerified': isVehicleVerified,
      'isActive': isActive,
    };
  }

  factory DriverVehicle.fromMap(Map<String, dynamic> map, {String? docId}) {
    final rawType = (map['vehicleType'] ?? 'car').toString();
    final type = _parseVehicleType(rawType);
    final year = (map['year'] as num?)?.toInt() ??
        (map['modelYear'] as num?)?.toInt() ??
        DateTime.now().year;

    return DriverVehicle(
      id: docId ?? (map['id']?.toString() ?? ''),
      vehicleType: type,
      makeModel: (map['makeModel'] ?? '${map['vehicleMake'] ?? ''} ${map['vehicleModel'] ?? ''}')
          .toString()
          .trim(),
      plateNumber: (map['plateNumber'] ?? map['vehiclePlate'] ?? '').toString(),
      color: (map['color'] ?? map['vehicleColor'] ?? 'White').toString(),
      colorHex: (map['colorHex'] ?? '#1E293B').toString(),
      year: year,
      hasAc: map['hasAc'] as bool? ?? (type != VehicleType.bike && type != VehicleType.rikshaw),
      seats: (map['seats'] as num?)?.toInt() ?? defaultSeatsFor(type),
      registrationDocUrl: map['registrationDocUrl'] as String?,
      isVehicleVerified: map['isVehicleVerified'] == true,
      isActive: map['isActive'] == true,
      createdAt: _parseDate(map['createdAt']),
      updatedAt: _parseDate(map['updatedAt']),
    );
  }

  static VehicleType _parseVehicleType(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'bike':
      case 'moto':
      case 'motorcycle':
        return VehicleType.bike;
      case 'rikshaw':
      case 'rickshaw':
      case 'auto':
        return VehicleType.rikshaw;
      case 'sevenseater':
      case 'seven_seater':
      case '7seater':
      case 'van':
      case 'mpv':
        return VehicleType.sevenSeater;
      default:
        return VehicleType.car;
    }
  }

  static DateTime? _parseDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    try {
      return (raw as dynamic).toDate() as DateTime?;
    } catch (_) {
      return null;
    }
  }
}
