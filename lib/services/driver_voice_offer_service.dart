import '../core/utils/async_queues.dart';
import '../core/utils/global_region_registry.dart';
import '../domain/models/ride_model.dart';
import 'native/native_audio_service.dart';
import 'native/native_storage_service.dart';

/// Queue-safe Roman Urdu voice offer reader for bike and auto-rickshaw captains.
class DriverVoiceOfferService {
  DriverVoiceOfferService({
    NativeAudioService? audioService,
    NativeStorageService? storageService,
    Future<bool> Function(String text)? speaker,
  })  : _audio = audioService ?? NativeAudioService(),
        _storage = storageService ?? NativeStorageService(),
        _speaker = speaker;

  static final DriverVoiceOfferService instance = DriverVoiceOfferService();
  static const String _prefKey = 'driver_voice_offers_enabled';

  final NativeAudioService _audio;
  final NativeStorageService _storage;
  final Future<bool> Function(String text)? _speaker;

  bool _enabled = true;
  bool _isTurnByTurnSpeaking = false;
  bool _isInPhoneCall = false;
  bool _isSpeakingOffer = false;
  final BoundedRingQueue<String> _announcedRideIds =
      BoundedRingQueue<String>(capacity: 50);

  bool get isEnabled => _enabled;
  bool get isTurnByTurnSpeaking => _isTurnByTurnSpeaking;
  bool get isInPhoneCall => _isInPhoneCall;

  Future<bool> loadPreference() async {
    try {
      final stored = await _storage.getBool(_prefKey);
      if (stored != null) _enabled = stored;
    } catch (_) {}
    return _enabled;
  }

  Future<void> setEnabled(bool enabled) async {
    _enabled = enabled;
    if (!enabled) {
      await _audio.stop();
    }
    try {
      await _storage.setBool(_prefKey, enabled);
    } catch (_) {}
  }

  void setTurnByTurnSpeaking(bool speaking) {
    _isTurnByTurnSpeaking = speaking;
  }

  void setInPhoneCall(bool inCall) {
    _isInPhoneCall = inCall;
  }

  void clearHistory() {
    _announcedRideIds.clear();
  }

  static String _shortArea(String address) {
    final trimmed = address.trim();
    if (trimmed.isEmpty) return 'Pickup';
    final commaIdx = trimmed.indexOf(',');
    return (commaIdx > 0 ? trimmed.substring(0, commaIdx) : trimmed).trim();
  }

  /// Formats a ride, shared pool, or cargo offer into concise Roman Urdu speech.
  static String formatRomanUrduOffer(
    RideModel ride, {
    required double netProfitPkr,
    bool isSharedPool = false,
    double detourKm = 0.0,
  }) {
    final pickupArea = _shortArea(ride.pickup.address);
    final dropoffArea = _shortArea(ride.dropoff.address);
    final fare = ride.offeredFare.round();
    final net = netProfitPkr.round();
    final distStr = ride.distanceKm.toStringAsFixed(1);

    if (isSharedPool) {
      final detourStr = detourKm.toStringAsFixed(1);
      return 'Saath sawari: $pickupArea se $dropoffArea, izafi faasla $detourStr kilometer, izafi kamayi $fare rupay.';
    }

    if (ride.isCargo && ride.cargoDetails != null) {
      final weightStr = ride.cargoDetails!.weightKg % 1 == 0
          ? ride.cargoDetails!.weightKg.toStringAsFixed(0)
          : ride.cargoDetails!.weightKg.toStringAsFixed(1);
      return 'Naya cargo $weightStr kilo: $pickupArea se $dropoffArea, karaya $fare rupay, aapki bachat $net rupay.';
    }

    return 'Nayi ride: $pickupArea se $dropoffArea, $distStr kilometer, karaya $fare rupay, aapki bachat $net rupay.';
  }

  /// Formats a ride, shared pool, or cargo offer using [region] (`ur-PK` Roman Urdu
  /// in Pakistan, `en-US` English with local currency globally).
  static String formatOffer(
    RideModel ride, {
    required double netProfitPkr,
    bool isSharedPool = false,
    double detourKm = 0.0,
    RegionConfig? region,
  }) {
    final active = region ?? GlobalRegionRegistry.fallbackRegion;
    if (active.isPakistan) {
      return formatRomanUrduOffer(
        ride,
        netProfitPkr: netProfitPkr,
        isSharedPool: isSharedPool,
        detourKm: detourKm,
      );
    }

    final pickupArea = _shortArea(ride.pickup.address);
    final dropoffArea = _shortArea(ride.dropoff.address);
    final fare = ride.offeredFare.round();
    final net = netProfitPkr.round();
    final distStr = ride.distanceKm.toStringAsFixed(1);
    final sym = active.currencySymbol;

    if (isSharedPool) {
      final detourStr = detourKm.toStringAsFixed(1);
      return 'Shared pool rider: $pickupArea to $dropoffArea, extra distance $detourStr kilometers, extra fare $sym $fare.';
    }

    if (ride.isCargo && ride.cargoDetails != null) {
      final weightStr = ride.cargoDetails!.weightKg % 1 == 0
          ? ride.cargoDetails!.weightKg.toStringAsFixed(0)
          : ride.cargoDetails!.weightKg.toStringAsFixed(1);
      return 'New cargo $weightStr kilograms: $pickupArea to $dropoffArea, fare $sym $fare, net profit $sym $net.';
    }

    return 'New ride: $pickupArea to $dropoffArea, $distStr kilometers, fare $sym $fare, net profit $sym $net.';
  }

  /// Speaks [ride] aloud once if voice alerts are enabled and no higher-priority audio is active.
  Future<bool> announceOfferIfEligible(
    RideModel ride, {
    required double netProfitPkr,
    bool isSharedPool = false,
    double detourKm = 0.0,
    RegionConfig? region,
  }) async {
    if (!_enabled || _isTurnByTurnSpeaking || _isInPhoneCall || _isSpeakingOffer) {
      return false;
    }
    if (_announcedRideIds.toList().contains(ride.id)) return false;

    _announcedRideIds.enqueue(ride.id);
    _isSpeakingOffer = true;
    final activeRegion = region ?? GlobalRegionRegistry.fallbackRegion;
    final text = formatOffer(
      ride,
      netProfitPkr: netProfitPkr,
      isSharedPool: isSharedPool,
      detourKm: detourKm,
      region: activeRegion,
    );
    try {
      if (_speaker != null) {
        return await _speaker(text);
      }
      await _audio.enqueueVoicePrompt(
        text: text,
        fallbackText: text,
        locale: activeRegion.defaultVoiceLocale,
        priority: VoicePromptPriority.normal,
      );
      return true;
    } finally {
      _isSpeakingOffer = false;
    }
  }
}
