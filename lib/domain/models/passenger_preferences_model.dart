/// A Passenger's saved quick-pick destination (`Home`, `Work`, `Shop`, `Custom`).
class SavedPlace {
  final String id;
  final String label; // 'Home' | 'Work' | 'Shop' | 'Custom'
  final String address;
  final double lat;
  final double lng;
  final String? defaultCargoRecipientName;
  final String? defaultCargoRecipientPhone;

  const SavedPlace({
    required this.id,
    required this.label,
    required this.address,
    required this.lat,
    required this.lng,
    this.defaultCargoRecipientName,
    this.defaultCargoRecipientPhone,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'label': label,
        'address': address,
        'lat': lat,
        'lng': lng,
        if (defaultCargoRecipientName != null && defaultCargoRecipientName!.isNotEmpty)
          'defaultCargoRecipientName': defaultCargoRecipientName,
        if (defaultCargoRecipientPhone != null && defaultCargoRecipientPhone!.isNotEmpty)
          'defaultCargoRecipientPhone': defaultCargoRecipientPhone,
      };

  factory SavedPlace.fromMap(Map<String, dynamic> map) {
    return SavedPlace(
      id: map['id']?.toString() ?? '',
      label: map['label']?.toString() ?? 'Custom',
      address: map['address']?.toString() ?? '',
      lat: (map['lat'] as num?)?.toDouble() ?? 0.0,
      lng: (map['lng'] as num?)?.toDouble() ?? 0.0,
      defaultCargoRecipientName: map['defaultCargoRecipientName']?.toString(),
      defaultCargoRecipientPhone: map['defaultCargoRecipientPhone']?.toString(),
    );
  }
}

/// Persisted Passenger preferences (`savedPlaces` and `favoriteDriverIds`) on `/users/{uid}`.
class PassengerPreferences {
  final List<SavedPlace> savedPlaces;
  final List<String> favoriteDriverIds;

  const PassengerPreferences({
    this.savedPlaces = const [],
    this.favoriteDriverIds = const [],
  });

  bool isFavoriteDriver(String? driverId) =>
      driverId != null && driverId.isNotEmpty && favoriteDriverIds.contains(driverId);

  PassengerPreferences copyWith({
    List<SavedPlace>? savedPlaces,
    List<String>? favoriteDriverIds,
  }) {
    return PassengerPreferences(
      savedPlaces: savedPlaces ?? this.savedPlaces,
      favoriteDriverIds: favoriteDriverIds ?? this.favoriteDriverIds,
    );
  }

  Map<String, dynamic> toMap() => {
        'savedPlaces': savedPlaces.map((p) => p.toMap()).toList(),
        'favoriteDriverIds': favoriteDriverIds,
      };

  factory PassengerPreferences.fromMap(Map<String, dynamic>? map) {
    if (map == null) return const PassengerPreferences();
    final rawPlaces = map['savedPlaces'] as List<dynamic>? ?? const [];
    final rawFavs = map['favoriteDriverIds'] as List<dynamic>? ?? const [];
    return PassengerPreferences(
      savedPlaces: rawPlaces
          .whereType<Map>()
          .map((e) => SavedPlace.fromMap(Map<String, dynamic>.from(e)))
          .toList(),
      favoriteDriverIds: rawFavs.map((e) => e.toString()).toList(),
    );
  }
}
