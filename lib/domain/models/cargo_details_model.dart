/// Weight brackets for Swift Cargo (Pakistan vehicle-tiered up to 25 kg).
enum CargoWeightTier {
  light0to5('LIGHT_0_5', '0.1–5 kg'),
  medium5to12('MEDIUM_5_12', '5.1–12 kg'),
  heavy12to25('HEAVY_12_25', '12.1–25 kg');

  const CargoWeightTier(this.code, this.label);
  final String code;
  final String label;

  static CargoWeightTier fromWeight(double weightKg) {
    if (weightKg <= 5.0) return CargoWeightTier.light0to5;
    if (weightKg <= 12.0) return CargoWeightTier.medium5to12;
    return CargoWeightTier.heavy12to25;
  }

  static CargoWeightTier fromCode(String? code) {
    for (final t in CargoWeightTier.values) {
      if (t.code == code) return t;
    }
    return CargoWeightTier.light0to5;
  }
}

/// Volumetric box size presets for Pakistani courier matching.
enum ParcelSizePreset {
  flyer('FLYER', 'Flyer / Envelope'),
  shoebox('SHOEBOX', 'Shoebox'),
  mediumCarton('MEDIUM_CARTON', 'Medium Carton (≤45×35×30 cm)'),
  trunkBox('TRUNK_BOX', 'Trunk / Rickshaw Box');

  const ParcelSizePreset(this.code, this.label);
  final String code;
  final String label;

  bool get requiresThreeOrFourWheeler => this == ParcelSizePreset.trunkBox;
  bool get isBatchSizeEligible =>
      this == ParcelSizePreset.flyer || this == ParcelSizePreset.shoebox;

  static ParcelSizePreset fromCode(String? code) {
    for (final p in ParcelSizePreset.values) {
      if (p.code == code) return p;
    }
    return ParcelSizePreset.shoebox;
  }
}

/// Delivery speed mode: 1-to-1 Direct Express vs 2-parcel Route Saver Batch.
enum DeliverySpeedMode {
  directExpress('DIRECT_EXPRESS', 'Direct Express'),
  routeSaverBatch('ROUTE_SAVER_BATCH', 'Route Saver (-20%)');

  const DeliverySpeedMode(this.code, this.label);
  final String code;
  final String label;

  static DeliverySpeedMode fromCode(String? code) {
    if (code?.toUpperCase() == 'ROUTE_SAVER_BATCH') {
      return DeliverySpeedMode.routeSaverBatch;
    }
    return DeliverySpeedMode.directExpress;
  }
}

/// Who pays the agreed fare for a Swift Cargo order.
enum CargoPayer {
  sender('SENDER', 'Sender Pays at Pickup'),
  recipient('RECIPIENT', 'Recipient Pays on Delivery');

  const CargoPayer(this.code, this.label);
  final String code;
  final String label;

  static CargoPayer fromCode(String? code) {
    if (code?.toUpperCase() == 'RECIPIENT') return CargoPayer.recipient;
    return CargoPayer.sender;
  }
}

/// Parcel metadata, volumetric preset, handover codes, and recipient contact.
class CargoDetails {
  static const double minWeightKg = 0.1;
  static const double maxWeightKg = 25.0;
  static const double maxBatchWeightKg = 5.0;

  static const List<String> defaultCategories = [
    'Documents',
    'Food/Groceries',
    'Electronics',
    'Clothing/Box',
    'Fragile',
  ];

  final String title;
  final String category;
  final double weightKg;
  final ParcelSizePreset sizePreset;
  final DeliverySpeedMode speedMode;
  final bool isFragile;
  final bool acceptedContentDeclaration;
  final String? notes;
  final String recipientName;
  final String recipientPhone;
  final String? senderName;
  final String? senderPhone;
  final CargoPayer payer;
  final String? pickupPin;
  final String? deliveryOtp;
  final String? packagePhotoUrl;
  final String? deliveryProofUrl;

  const CargoDetails({
    required this.title,
    this.category = 'Documents',
    required this.weightKg,
    this.sizePreset = ParcelSizePreset.shoebox,
    this.speedMode = DeliverySpeedMode.directExpress,
    this.isFragile = false,
    this.acceptedContentDeclaration = true,
    this.notes,
    required this.recipientName,
    required this.recipientPhone,
    this.senderName,
    this.senderPhone,
    this.payer = CargoPayer.sender,
    this.pickupPin,
    this.deliveryOtp,
    this.packagePhotoUrl,
    this.deliveryProofUrl,
  });

  CargoWeightTier get weightTier => CargoWeightTier.fromWeight(weightKg);

  /// Route Saver Batch is only eligible for non-fragile parcels <= 5 kg
  /// in Flyer or Shoebox size.
  bool get isBatchEligible =>
      weightKg <= maxBatchWeightKg &&
      !isFragile &&
      sizePreset.isBatchSizeEligible;

  static bool isValidWeight(double w) =>
      w.isFinite && w >= minWeightKg && w <= maxWeightKg;

  CargoDetails copyWith({
    String? title,
    String? category,
    double? weightKg,
    ParcelSizePreset? sizePreset,
    DeliverySpeedMode? speedMode,
    bool? isFragile,
    bool? acceptedContentDeclaration,
    String? notes,
    String? recipientName,
    String? recipientPhone,
    String? senderName,
    String? senderPhone,
    CargoPayer? payer,
    String? pickupPin,
    String? deliveryOtp,
    String? packagePhotoUrl,
    String? deliveryProofUrl,
  }) {
    return CargoDetails(
      title: title ?? this.title,
      category: category ?? this.category,
      weightKg: weightKg ?? this.weightKg,
      sizePreset: sizePreset ?? this.sizePreset,
      speedMode: speedMode ?? this.speedMode,
      isFragile: isFragile ?? this.isFragile,
      acceptedContentDeclaration:
          acceptedContentDeclaration ?? this.acceptedContentDeclaration,
      notes: notes ?? this.notes,
      recipientName: recipientName ?? this.recipientName,
      recipientPhone: recipientPhone ?? this.recipientPhone,
      senderName: senderName ?? this.senderName,
      senderPhone: senderPhone ?? this.senderPhone,
      payer: payer ?? this.payer,
      pickupPin: pickupPin ?? this.pickupPin,
      deliveryOtp: deliveryOtp ?? this.deliveryOtp,
      packagePhotoUrl: packagePhotoUrl ?? this.packagePhotoUrl,
      deliveryProofUrl: deliveryProofUrl ?? this.deliveryProofUrl,
    );
  }

  Map<String, dynamic> toMap() => {
        'title': title,
        'category': category,
        'weightKg': weightKg.clamp(minWeightKg, maxWeightKg),
        'weightTier': weightTier.code,
        'sizePreset': sizePreset.code,
        'speedMode': speedMode.code,
        'isFragile': isFragile,
        'acceptedContentDeclaration': acceptedContentDeclaration,
        if (notes != null && notes!.trim().isNotEmpty) 'notes': notes!.trim(),
        'recipientName': recipientName,
        'recipientPhone': recipientPhone,
        if (senderName != null && senderName!.trim().isNotEmpty)
          'senderName': senderName!.trim(),
        if (senderPhone != null && senderPhone!.trim().isNotEmpty)
          'senderPhone': senderPhone!.trim(),
        'payer': payer.code,
        if (pickupPin != null) 'pickupPin': pickupPin,
        if (deliveryOtp != null) 'deliveryOtp': deliveryOtp,
        if (packagePhotoUrl != null) 'packagePhotoUrl': packagePhotoUrl,
        if (deliveryProofUrl != null) 'deliveryProofUrl': deliveryProofUrl,
      };

  factory CargoDetails.fromMap(Map<String, dynamic> map) {
    final rawWeight = (map['weightKg'] as num?)?.toDouble() ?? 1.0;
    final clampedWeight = rawWeight.clamp(minWeightKg, maxWeightKg);
    return CargoDetails(
      title: map['title']?.toString() ?? 'Parcel',
      category: map['category']?.toString() ?? 'Documents',
      weightKg: clampedWeight,
      sizePreset: ParcelSizePreset.fromCode(map['sizePreset']?.toString()),
      speedMode: DeliverySpeedMode.fromCode(map['speedMode']?.toString()),
      isFragile: map['isFragile'] == true,
      acceptedContentDeclaration: map['acceptedContentDeclaration'] as bool? ?? true,
      notes: map['notes']?.toString(),
      recipientName: map['recipientName']?.toString() ?? '',
      recipientPhone: map['recipientPhone']?.toString() ?? '',
      senderName: map['senderName']?.toString(),
      senderPhone: map['senderPhone']?.toString(),
      payer: CargoPayer.fromCode(map['payer']?.toString()),
      pickupPin: map['pickupPin']?.toString(),
      deliveryOtp: map['deliveryOtp']?.toString(),
      packagePhotoUrl: map['packagePhotoUrl']?.toString(),
      deliveryProofUrl: map['deliveryProofUrl']?.toString(),
    );
  }
}
