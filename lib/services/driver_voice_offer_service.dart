import '../core/utils/async_queues.dart';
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

  /// Speaks [ride] aloud once if voice alerts are enabled and no higher-priority audio is active.
  Future<bool> announceOfferIfEligible(
    RideModel ride, {
    required double netProfitPkr,
    bool isSharedPool = false,
    double detourKm = 0.0,
  }) async {
    if (!_enabled || _isTurnByTurnSpeaking || _isInPhoneCall || _isSpeakingOffer) {
      return false;
    }
    if (_announcedRideIds.toList().contains(ride.id)) return false;

    _announcedRideIds.enqueue(ride.id);
    _isSpeakingOffer = true;
    final text = formatRomanUrduOffer(
      ride,
      netProfitPkr: netProfitPkr,
      isSharedPool: isSharedPool,
      detourKm: detourKm,
    );
    try {
      if (_speaker != null) {
        return await _speaker(text);
      }
      await _audio.enqueueVoicePrompt(
        text: text,
        fallbackText: text,
        locale: 'ur-PK',
        priority: VoicePromptPriority.normal,
      );
      return true;
    } finally {
      _isSpeakingOffer = false;
    }
  }
}
