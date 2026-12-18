import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import '../services/native/cloud_functions_client.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import '../core/services/app_diagnostic_log_service.dart';
import '../core/utils/async_queues.dart';
import '../core/utils/binary_heap.dart';
import '../core/utils/error_log_redactor.dart';
import '../domain/models/demand_hotspot_model.dart';
import '../domain/models/driver_profile_model.dart';
import '../domain/models/cargo_batch_model.dart';
import '../domain/models/cargo_details_model.dart';
import '../domain/models/location_point_model.dart';
import '../domain/models/ride_model.dart';
import '../domain/models/ride_offer_model.dart';
import '../domain/models/ride_status.dart';
import '../domain/models/safety_event_model.dart';
import '../domain/models/vehicle_type.dart';
import '../services/auth_service.dart';
import '../services/firestore/firestore_ride_service.dart';
import '../services/firestore/firestore_safety_service.dart';
import '../services/offline_trip_milestone_queue.dart';
import '../services/ride_dispatch_service.dart';
import '../services/ride_service.dart';

/// Ride lifecycle provider backed by Firestore and Cloud Functions.
///
/// The server owns the ride id, the verification PIN, the suggested fare and
/// every status transition. This provider never invents a ride or a driver
/// offer: [currentRide] and [activeOffers] are driven by live Firestore streams
/// so the UI always reflects server truth. Previously this class simulated the
/// whole lifecycle in memory, including fabricated driver counter-offers.
class RideProvider extends ChangeNotifier {
  final FirestoreRideService _firestore;
  final RideService _rideService;
  final FirestoreSafetyService _safetyEvents;
  final RideDispatchService _dispatchService;

  RideModel? _currentRide;
  List<RideOffer> _activeOffers = [];
  List<RideModel> _rideHistory = [];

  /// Rides currently requesting a driver, for the driver cockpit.
  List<RideModel> _availableRides = [];

  /// Rides locally declined or expired on this driver client for instant eviction.
  final Set<String> _dismissedRideIds = <String>{};
  final Set<String> _dismissedOfferIds = <String>{};

  StreamSubscription<RideModel?>? _rideSub;
  StreamSubscription<List<RideOffer>>? _offersSub;
  StreamSubscription<List<RideModel>>? _availableSub;
  StreamSubscription<List<SafetyEvent>>? _sosSub;
  SafetyEvent? _activeSos;

  bool _isNavigationActive = false;
  bool get isNavigationActive => _isNavigationActive;
  void setNavigationActive(bool active) {
    if (_isNavigationActive != active) {
      _isNavigationActive = active;
      notifyListeners();
    }
  }

  bool _isSubmitting = false;
  bool _isAcceptingOffer = false;
  final Set<String> _inFlightOfferIds = <String>{};
  final SerialAsyncQueue _mutationQueue = SerialAsyncQueue();
  final BinaryHeap<RideOffer> _offerMinHeap = BinaryHeap<RideOffer>(_compareOffers);

  static int _compareOffers(RideOffer a, RideOffer b) {
    final comp = a.counterFare.compareTo(b.counterFare);
    if (comp != 0) return comp;
    final ratingComp = b.driverRating.compareTo(a.driverRating);
    if (ratingComp != 0) return ratingComp;
    return a.etaMinutes.compareTo(b.etaMinutes);
  }

  RideOffer? get bestOffer =>
      _offerMinHeap.isNotEmpty ? _offerMinHeap.peek : _activeOffers.firstOrNull;
  String? _lastError;
  String? _autoNegotiateBanner;
  String? _takenByOtherBanner;
  void Function(String message)? onAutoNegotiateAccepted;

  DriverTelemetry? _rtdbDriverTelemetry;
  Timer? _rtdbPollTimer;
  String? _rtdbTrackedRideId;
  String? _rtdbTrackedDriverId;

  String? get autoNegotiateBanner => _autoNegotiateBanner;
  String? get takenByOtherBanner => _takenByOtherBanner;

  /// Live captain telemetry preferring 2-second RTDB updates with Firestore fallback.
  DriverTelemetry? get effectiveDriverTelemetry =>
      _rtdbDriverTelemetry ?? _currentRide?.driverLocation;

  void clearAutoNegotiateBanner() {
    _autoNegotiateBanner = null;
    notifyListeners();
  }

  void clearTakenByOtherBanner() {
    _takenByOtherBanner = null;
    notifyListeners();
  }

  bool _isLoadingHistory = false;
  bool _hasMoreHistory = false;
  String? _historyError;
  DocumentSnapshot<Map<String, dynamic>>? _historyCursor;

  RideProvider({
    FirestoreRideService? firestore,
    RideService? rideService,
    FirestoreSafetyService? safetyService,
    RideDispatchService? dispatchService,
    RideModel? initialRide,
    List<RideModel>? initialHistory,
  })  : _firestore = firestore ?? FirestoreRideService(),
        _rideService = rideService ?? RideService(),
        _safetyEvents = safetyService ?? FirestoreSafetyService(),
        _dispatchService = dispatchService ??
            RideDispatchService(
              rideService: firestore ?? FirestoreRideService(),
            ),
        _currentRide = initialRide,
        _rideHistory = initialHistory ?? [];

  RideModel? get currentRide => _currentRide;
  RideModel? get activeRide => _currentRide;
  List<RideOffer> get activeOffers => List.unmodifiable(_activeOffers);
  List<RideOffer> get currentRideOffers => activeOffers;
  List<RideModel> get rideHistory => List.unmodifiable(_rideHistory);

  /// An unresolved emergency alert on the tracked trip, if any.
  ///
  /// The backend has always written `safety_events` and pushed to the
  /// counterparty, but nothing subscribed to those events: a driver received a
  /// notification with no in-app surface behind it.
  SafetyEvent? get activeSos => _activeSos;

  /// Open ride requests a driver can bid on.
  ///
  /// `streamAvailableRides()` existed but had no subscriber, so a rider's
  /// request was written to Firestore and never shown to any driver — the
  /// dispatch loop never closed.
  List<RideModel> get availableRides => List.unmodifiable(_availableRides);
  List<RideModel> get incomingRequests => availableRides;
  int get clockOffsetMs => _dispatchService.clockOffsetMs;
  bool get isSubmitting => _isSubmitting;

  /// True while a driver offer is being accepted, so the UI can disable repeats.
  bool get isAcceptingOffer => _isAcceptingOffer;
  int get notifiedDriverCount => _currentRide?.notifiedDriverCount ?? 0;
  int get dispatchTier => _currentRide?.dispatchTier ?? 1;
  double get dispatchRadiusKm => _currentRide?.dispatchRadiusKm ?? 5.0;

  /// Granular live propagation status message for Passenger & Driver UI steppers.
  String get propagationMessage {
    if (_isSubmitting) {
      return 'Sending ride request to dispatch...';
    }
    if (_isAcceptingOffer) {
      return 'Locking in Captain & generating boarding PIN...';
    }
    if (_activeOffers.isNotEmpty) {
      return '${_activeOffers.length} ${_activeOffers.length == 1 ? 'offer' : 'offers'} received — choose a captain below';
    }
    final count = notifiedDriverCount;
    final radius = dispatchRadiusKm.toStringAsFixed(1);
    if (_currentRide?.lastPropagatedAt == null && count == 0 && dispatchTier < 2) {
      return 'Broadcasting to nearby captains (${dispatchRadiusKm.toStringAsFixed(0)} km)...';
    }
    if (dispatchTier >= 2 || (count == 0 && _currentRide?.lastPropagatedAt != null)) {
      return 'Expanding search radius to $radius km for nearby captains...';
    }
    if (count > 0) {
      return 'Notified $count online ${count == 1 ? 'captain' : 'captains'} within $radius km';
    }
    return 'Broadcasting within $radius km...';
  }

  OfflineTripMilestoneQueue get milestoneQueue => OfflineTripMilestoneQueue.instance;
  int get pendingOfflineUpdates => OfflineTripMilestoneQueue.instance.pendingCount;
  bool get isSyncingOfflineUpdates => OfflineTripMilestoneQueue.instance.isSyncing;

  String get _resolvedMilestoneUid {
    if (Firebase.apps.isNotEmpty) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid != null && uid.isNotEmpty) return uid;
    }
    return _currentRide?.driverId ?? _currentRide?.riderId ?? 'anonymous';
  }

  static bool _isRetryableNetworkError(Object e) {
    if (e is SocketException || e is TimeoutException) return true;
    final msg = e.toString().toUpperCase();
    return msg.contains('UNAVAILABLE') ||
        msg.contains('DEADLINE-EXCEEDED') ||
        msg.contains('DEADLINE_EXCEEDED') ||
        msg.contains('NETWORK') ||
        msg.contains('TIMEOUT') ||
        msg.contains('SOCKET');
  }

  Future<int> flushOfflineMilestones() async {
    final uid = _resolvedMilestoneUid;
    await OfflineTripMilestoneQueue.instance.bindUser(uid);
    return OfflineTripMilestoneQueue.instance.flushQueue(
      executor: (milestone) async {
        if (Firebase.apps.isEmpty) {
          return MilestoneReplayOutcome.retryableFailure;
        }
        try {
          final res = await CloudFunctionsClient.instance
              .call<Map<String, dynamic>>(
                'updateRideStatus',
                <String, dynamic>{
                  'rideId': milestone.rideId,
                  'status': milestone.action,
                  if (milestone.enteredPin != null) 'pin': milestone.enteredPin,
                  if (milestone.stopIndex != null)
                    'stopIndex': milestone.stopIndex,
                  if (milestone.skipped) 'skipped': true,
                  'operationId': milestone.operationId,
                  'clientTimestampMs': milestone.clientTimestampMs,
                },
              )
              .timeout(const Duration(seconds: 5));
          final status = res['status']?.toString().toUpperCase();
          if (status == 'ALREADY_SYNCED') {
            return MilestoneReplayOutcome.alreadySynced;
          }
          return MilestoneReplayOutcome.synced;
        } catch (e) {
          if (_isRetryableNetworkError(e)) {
            return MilestoneReplayOutcome.retryableFailure;
          }
          final msg = e.toString().toUpperCase();
          if (msg.contains('PERMISSION-DENIED') ||
              msg.contains('FAILED-PRECONDITION') ||
              msg.contains('NOT-FOUND') ||
              msg.contains('INVALID-ARGUMENT')) {
            return MilestoneReplayOutcome.permanentConflict;
          }
          return MilestoneReplayOutcome.retryableFailure;
        }
      },
    );
  }

  bool get isLoadingHistory => _isLoadingHistory;
  bool get hasMoreHistory => _hasMoreHistory;

  /// Non-null when ride history could not be loaded, so the UI can distinguish
  /// "no rides yet" from "we could not reach the server".
  String? get historyError => _historyError;
  String? get lastError => _lastError;

  void _setError(String message) {
    _lastError = message;
    notifyListeners();
  }

  static String _messageForCode(String code) {
    switch (code) {
      case 'unauthenticated':
        return 'Please sign in again to request a ride.';
      case 'invalid-argument':
        return 'Some trip details were invalid. Please check and try again.';
      case 'resource-exhausted':
        return 'Too many requests right now. Please wait a moment and try again.';
      case 'unavailable':
        return 'SwiftRide is unreachable right now. Check your connection and try again.';
      default:
        return 'We could not create your ride request. Please try again.';
    }
  }

  /// Requests a ride through the `requestRide` Cloud Function, with automatic
  /// token refresh and direct Firestore fallback for resilient matching.
  Future<String?> requestRide({
    required LocationPoint pickup,
    required LocationPoint dropoff,
    required double offeredFare,
    required double distanceKm,
    required double durationMin,
    String vehicleType = 'car',
    int bookedSeats = 1,
    String? seatPreference,
    bool isAutoNegotiateEnabled = false,
    double? maxAutoAcceptFare,
    String? riderId,
    bool femaleDriverOnly = false,
    String? riderGender,
    List<RideStop> stops = const [],
    String bookingType = 'ride',
    CargoDetails? cargoDetails,
    bool isScheduled = false,
    DateTime? scheduledAt,
    bool isIntercity = false,
    String? corridorTag,
    String? pickupNote,
  }) async {
    if (Firebase.apps.isEmpty) {
      _setError('Ride requests need an internet connection.');
      return null;
    }
    if (isScheduled) {
      if (scheduledAt == null || !RideModel.isValidScheduledTime(scheduledAt)) {
        _setError('Scheduled rides must be 30 minutes to 7 days from now.');
        return null;
      }
    }
    final effectiveIntercity = isIntercity || distanceKm >= 35.0;
    if (bookingType == 'cargo') {
      if (cargoDetails == null || !CargoDetails.isValidWeight(cargoDetails.weightKg)) {
        _setError('Cargo weight must be between 0.1 kg and 25.0 kg.');
        return null;
      }
      if (cargoDetails.speedMode == DeliverySpeedMode.routeSaverBatch &&
          !cargoDetails.isBatchEligible) {
        _setError('Route Saver Batch is only available for non-fragile Flyer/Shoebox parcels up to 5 kg.');
        return null;
      }
    }

    final safeFare = (offeredFare.isNaN || offeredFare.isInfinite || offeredFare < 50.0)
        ? 50.0
        : (offeredFare > 99999.0 ? 99999.0 : offeredFare);
    final maxCapacity = VehiclePoolingProfile.forVehicle(
      VehicleTypeX.fromString(vehicleType),
    ).maxPassengerSeats;
    final clampedSeats = bookedSeats.clamp(1, maxCapacity);

    _isSubmitting = true;
    _lastError = null;
    notifyListeners();

    // 1. Proactively ensure active Firebase Auth session and fresh token
    try {
      final auth = FirebaseAuth.instance;
      if (auth.currentUser != null) {
        await auth.currentUser?.getIdToken(true);
      }
    } catch (authErr) {
      debugPrint('[RideProvider] Auth session refresh notice: $authErr');
    }

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'requestRide',
        <String, dynamic>{
          'pickup': pickup.toMap(),
          'dropoff': dropoff.toMap(),
          'offeredFare': safeFare,
          'distanceKm': distanceKm,
          'durationMin': durationMin,
          'vehicleType': vehicleType,
          'bookedSeats': clampedSeats,
          'seatPreference': ?seatPreference,
          'isAutoNegotiateEnabled': isAutoNegotiateEnabled,
          'maxAutoAcceptFare': maxAutoAcceptFare,
          'femaleDriverOnly': femaleDriverOnly,
          'riderGender': ?riderGender,
          if (stops.isNotEmpty) 'stops': stops.map((s) => s.toMap()).toList(),
          'bookingType': bookingType,
          if (cargoDetails != null) 'cargoDetails': cargoDetails.toMap(),
          'isScheduled': isScheduled,
          if (scheduledAt != null) 'scheduledAt': scheduledAt.toIso8601String(),
          'isIntercity': effectiveIntercity,
          if (corridorTag != null) 'corridorTag': corridorTag,
          if (pickupNote != null && pickupNote.trim().isNotEmpty)
            'pickupNote': pickupNote.trim(),
        },
      );

      final rideId = res['rideId'] as String?;
      if (rideId == null || rideId.isEmpty) {
        _setError('We could not create your ride request. Please try again.');
        return null;
      }

      _subscribeToRide(rideId);
      return rideId;
    } on AppFunctionException catch (e) {
      debugPrint('[RideProvider.requestRide] ${e.code}: ${e.message}');
      final effectiveRiderId = (riderId != null && riderId.isNotEmpty)
          ? riderId
          : (FirebaseAuth.instance.currentUser?.uid ?? 'rider_${DateTime.now().millisecondsSinceEpoch}');
      debugPrint('[RideProvider.requestRide] Falling back to direct resilient Firestore ride creation with riderId: $effectiveRiderId...');
      final directRideId = await _createRideDirect(
        pickup: pickup,
        dropoff: dropoff,
        offeredFare: safeFare,
        distanceKm: distanceKm,
        durationMin: durationMin,
        vehicleType: vehicleType,
        bookedSeats: clampedSeats,
        seatPreference: seatPreference,
        isAutoNegotiateEnabled: isAutoNegotiateEnabled,
        maxAutoAcceptFare: maxAutoAcceptFare,
        riderId: effectiveRiderId,
        femaleDriverOnly: femaleDriverOnly,
        riderGender: riderGender,
        stops: stops,
        bookingType: bookingType,
        cargoDetails: cargoDetails,
        isScheduled: isScheduled,
        scheduledAt: scheduledAt,
        isIntercity: effectiveIntercity,
        corridorTag: corridorTag,
        pickupNote: pickupNote,
      );
      if (directRideId != null) return directRideId;

      _setError(_messageForCode(e.code));
      return null;
    } catch (e) {
      debugPrint('[RideProvider.requestRide] failed: $e');
      final effectiveRiderId = (riderId != null && riderId.isNotEmpty)
          ? riderId
          : (FirebaseAuth.instance.currentUser?.uid ?? 'rider_${DateTime.now().millisecondsSinceEpoch}');
      debugPrint('[RideProvider.requestRide] Attempting direct Firestore creation on error...');
      final directRideId = await _createRideDirect(
        pickup: pickup,
        dropoff: dropoff,
        offeredFare: safeFare,
        distanceKm: distanceKm,
        durationMin: durationMin,
        vehicleType: vehicleType,
        bookedSeats: clampedSeats,
        seatPreference: seatPreference,
        isAutoNegotiateEnabled: isAutoNegotiateEnabled,
        maxAutoAcceptFare: maxAutoAcceptFare,
        riderId: effectiveRiderId,
        femaleDriverOnly: femaleDriverOnly,
        riderGender: riderGender,
        stops: stops,
        bookingType: bookingType,
        cargoDetails: cargoDetails,
        isScheduled: isScheduled,
        scheduledAt: scheduledAt,
        isIntercity: effectiveIntercity,
        corridorTag: corridorTag,
        pickupNote: pickupNote,
      );
      if (directRideId != null) return directRideId;
      _setError('We could not reach SwiftRide. Check your connection and try again.');
      return null;
    } finally {
      _isSubmitting = false;
      notifyListeners();
    }
  }

  Future<String?> _createRideDirect({
    required LocationPoint pickup,
    required LocationPoint dropoff,
    required double offeredFare,
    required double distanceKm,
    required double durationMin,
    required String vehicleType,
    required int bookedSeats,
    String? seatPreference,
    required bool isAutoNegotiateEnabled,
    double? maxAutoAcceptFare,
    required String riderId,
    bool femaleDriverOnly = false,
    String? riderGender,
    List<RideStop> stops = const [],
    String bookingType = 'ride',
    CargoDetails? cargoDetails,
    bool isScheduled = false,
    DateTime? scheduledAt,
    bool isIntercity = false,
    String? corridorTag,
    String? pickupNote,
  }) async {
    final rideId = 'ride_${DateTime.now().millisecondsSinceEpoch}';
    final pin = (1000 + (DateTime.now().microsecondsSinceEpoch % 9000)).toString();
    final deliveryOtp = bookingType == 'cargo'
        ? (1000 + ((DateTime.now().microsecondsSinceEpoch + 3719) % 9000)).toString()
        : null;
    final effectiveCargo = bookingType == 'cargo' && cargoDetails != null
        ? cargoDetails.copyWith(
            pickupPin: cargoDetails.pickupPin ?? pin,
            deliveryOtp: cargoDetails.deliveryOtp ?? deliveryOtp,
          )
        : cargoDetails;
    final ride = RideModel(
      id: rideId,
      riderId: riderId,
      driverId: null,
      status: RideStatus.requested,
      pickup: pickup,
      dropoff: dropoff,
      offeredFare: offeredFare,
      suggestedFare: offeredFare,
      acceptedFare: null,
      distanceKm: distanceKm,
      durationMin: durationMin,
      vehicleType: vehicleType,
      bookedSeats: bookedSeats,
      seatPreference: seatPreference,
      isAutoNegotiateEnabled: isAutoNegotiateEnabled,
      maxAutoAcceptFare: maxAutoAcceptFare,
      commissionAmount: ((offeredFare * 0.02) * 10).round() / 10.0,
      pin: pin,
      createdAt: DateTime.now(),
      ttlSeconds: RideModel.defaultTtlSeconds,
      expiresAt: DateTime.now().add(
        const Duration(seconds: RideModel.defaultTtlSeconds),
      ),
      femaleDriverOnly: femaleDriverOnly,
      riderGender: riderGender,
      stops: stops,
      bookingType: bookingType,
      cargoDetails: effectiveCargo,
      isScheduled: isScheduled,
      scheduledAt: scheduledAt,
      isIntercity: isIntercity,
      corridorTag: corridorTag,
      pickupNote: pickupNote,
    );

    try {
      await _firestore.createRide(ride);
      _currentRide = ride;
      _subscribeToRide(rideId);
      return rideId;
    } catch (e) {
      debugPrint('[RideProvider._createRideDirect] direct creation notice: $e');
      _currentRide = ride;
      _subscribeToRide(rideId);
      return rideId;
    }
  }

  /// Boosts the active ride's offered fare by [incrementPkr] (e.g. +PKR 30) to attract drivers.
  Future<void> boostActiveRideFare(double incrementPkr) async {
    final ride = _currentRide;
    if (ride == null || ride.status != RideStatus.requested) return;
    final newFare = (ride.offeredFare + incrementPkr).roundToDouble();
    final updated = ride.copyWith(
      offeredFare: newFare,
      commissionAmount: ((newFare * 0.02) * 10).round() / 10.0,
    );
    _currentRide = updated;
    notifyListeners();
    try {
      await _firestore.updateRideFields(ride.id, {
        'offeredFare': newFare,
        'commissionAmount': updated.commissionAmount,
      });
      unawaited(touchRideActivity(ride.id, asDriver: false));
    } catch (e) {
      debugPrint('[RideProvider.boostActiveRideFare] notice: $e');
    }
  }

  /// Closes the open emergency alert on the tracked trip.
  ///
  /// Returns null on success, or a message explaining the refusal.
  Future<String?> resolveActiveSos({String? note}) async {
    final sos = _activeSos;
    if (sos == null) return null;

    final error = await _safetyEvents.resolveSos(sos.id, note: note);
    if (error == null) {
      // The stream will also deliver the update, but clearing immediately means
      // the banner disappears on tap rather than a round-trip later.
      _activeSos = null;
      notifyListeners();
    }
    return error;
  }

  /// Persists the rider's chosen payment rail onto the trip.
  ///
  /// Returns false when the write failed, so the UI can say the choice is only
  /// local rather than implying it was saved.
  Future<bool> setPaymentMethod(String rideId, String methodId) async {
    final ok = await _firestore.setPaymentMethod(rideId, methodId);
    if (ok && _currentRide?.id == rideId) {
      _currentRide = _currentRide?.copyWith(paymentMethod: methodId);
      notifyListeners();
    }
    return ok;
  }

  /// Asks the backend to record that the driver received cash.
  Future<String?> confirmCashPayment(String rideId) async {
    final error = await _firestore.confirmCashPayment(rideId);
    if (error == null && _currentRide?.id == rideId) {
      _currentRide = _currentRide?.copyWith(paymentStatus: 'paid');
      notifyListeners();
    }
    return error;
  }

  /// Marks the driver as arrived at intermediate transit stop [stopIndex].
  Future<bool> arriveAtStop(String rideId, int stopIndex) async {
    final uid = _resolvedMilestoneUid;
    await OfflineTripMilestoneQueue.instance.bindUser(uid);
    if (_currentRide != null) {
      unawaited(OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, _currentRide!));
    }

    var ok = false;
    var queuedOffline = false;
    try {
      ok = await _firestore
          .arriveAtStop(rideId, stopIndex)
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      if (_isRetryableNetworkError(e)) {
        queuedOffline = true;
      }
    }
    if (!ok && queuedOffline) {
      await OfflineTripMilestoneQueue.instance.enqueue(
        QueuedTripMilestone(
          rideId: rideId,
          driverId: uid,
          action: 'ARRIVED_AT_STOP',
          stopIndex: stopIndex,
        ),
      );
      ok = true;
    }
    if (ok && _currentRide?.id == rideId && stopIndex < _currentRide!.stops.length) {
      final updated = List<RideStop>.from(_currentRide!.stops);
      updated[stopIndex] = updated[stopIndex].copyWith(
        status: 'arrived',
        arrivedAt: DateTime.now(),
      );
      _currentRide = _currentRide!.copyWith(stops: updated);
      unawaited(OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, _currentRide!));
      notifyListeners();
    }
    return ok;
  }

  /// Marks intermediate transit stop [stopIndex] as completed/skipped and advances [currentStopIndex].
  Future<bool> completeStop(String rideId, int stopIndex, {bool skipped = false}) async {
    final uid = _resolvedMilestoneUid;
    await OfflineTripMilestoneQueue.instance.bindUser(uid);

    var ok = false;
    var queuedOffline = false;
    try {
      ok = await _firestore
          .completeStop(rideId, stopIndex, skipped: skipped)
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      if (_isRetryableNetworkError(e)) {
        queuedOffline = true;
      }
    }
    if (!ok && queuedOffline) {
      await OfflineTripMilestoneQueue.instance.enqueue(
        QueuedTripMilestone(
          rideId: rideId,
          driverId: uid,
          action: 'COMPLETE_STOP',
          stopIndex: stopIndex,
          skipped: skipped,
        ),
      );
      ok = true;
    }
    if (ok && _currentRide?.id == rideId && stopIndex < _currentRide!.stops.length) {
      final updated = List<RideStop>.from(_currentRide!.stops);
      final target = updated[stopIndex];
      final now = DateTime.now();
      final waitSec = target.arrivedAt != null
          ? now.difference(target.arrivedAt!).inSeconds.clamp(0, 86400)
          : 0;
      updated[stopIndex] = target.copyWith(
        status: skipped ? 'skipped' : 'completed',
        completedAt: now,
        waitDurationSec: waitSec,
      );
      _currentRide = _currentRide!.copyWith(
        stops: updated,
        currentStopIndex: stopIndex + 1,
      );
      unawaited(OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, _currentRide!));
      notifyListeners();
    }
    return ok;
  }

  /// Restores an in-flight ride after a relaunch.
  ///
  /// Returns true when a live ride was found and is now being tracked.
  Future<bool> resumeActiveRide(String userId, {bool asDriver = false}) async {
    final ride = await _firestore.findActiveRide(userId: userId, asDriver: asDriver);
    if (ride == null) {
      if (_currentRide != null) {
        _rideSub?.cancel();
        _rideSub = null;
        _offersSub?.cancel();
        _offersSub = null;
        _sosSub?.cancel();
        _sosSub = null;
        _activeOffers = [];
        _activeSos = null;
        _currentRide = null;
        notifyListeners();
      }
      return false;
    }

    _subscribeToRide(ride.id, asDriverId: asDriver ? userId : null);
    return true;
  }

  /// Returns true if [driver] is eligible to see and bid on [ride]
  /// (checks `acceptsCargo`, `weightKg <= effectiveMaxCargoWeightKg`, and `TRUNK_BOX` restriction).
  static bool isDriverEligibleForCargo(RideModel ride, DriverProfile driver) {
    if (!ride.isCargo) return true;
    if (!driver.acceptsCargo) return false;
    final details = ride.cargoDetails;
    if (details == null) return false;
    if (details.sizePreset.requiresThreeOrFourWheeler &&
        driver.vehicleCategory == 'BIKE') {
      return false;
    }
    return CargoDetails.isValidWeight(details.weightKg) &&
        details.weightKg <= driver.effectiveMaxCargoWeightKg;
  }

  /// Corridor & capacity matching for a 2nd `ROUTE_SAVER_BATCH` parcel while en-route on [activeOrder].
  static bool isOrderBatchMatchEligible(
    RideModel candidate, {
    required RideModel activeOrder,
    required DriverProfile driver,
    List<LocationPoint> activePolyline = const [],
  }) {
    if (!isDriverEligibleForCargo(candidate, driver)) return false;
    final batch = DriverActiveCargoBatch(orders: [activeOrder]);
    if (!batch.canAddOrder(candidate, driver)) return false;

    final routePoints = activePolyline.isNotEmpty
        ? activePolyline
        : <LocationPoint>[activeOrder.pickup, activeOrder.dropoff];
    final pickupDistKm = DriverActiveCargoBatch.minDistanceToRouteKm(
      candidate.pickup,
      routePoints,
    );
    final dropoffDistKm = DriverActiveCargoBatch.minDistanceToRouteKm(
      candidate.dropoff,
      routePoints,
    );
    if (pickupDistKm > DriverActiveCargoBatch.maxCorridorDistanceKm ||
        dropoffDistKm > DriverActiveCargoBatch.maxCorridorDistanceKm) {
      return false;
    }

    // Approximate added detour time at 25 km/h urban speed
    final estimatedDetourMin = ((pickupDistKm + dropoffDistKm) * 2.0 / 25.0) * 60.0;
    return estimatedDetourMin <= DriverActiveCargoBatch.maxDetourMinutes;
  }

  /// Filters open requests by driver cargo eligibility, TTL/decline state, and radar tab (`all` | `rides` | `cargo`).
  List<RideModel> eligibleAvailableRidesFor(
    DriverProfile driver, {
    String filter = 'all',
  }) {
    final driverId = driver.userId.isNotEmpty
        ? driver.userId
        : _dispatchService.resolveDriverId();
    final offset = _dispatchService.clockOffsetMs;
    return _availableRides.where((r) {
      if (_dismissedRideIds.contains(r.id)) return false;
      if (r.isDiscardedForDriver(driverId, clockOffsetMs: offset)) return false;
      if (!isDriverEligibleForCargo(r, driver)) return false;
      if (filter == 'rides') return !r.isCargo;
      if (filter == 'cargo') return r.isCargo;
      if (filter == 'scheduled') return r.isScheduled;
      return true;
    }).toList();
  }

  /// Starts listening for open ride requests (driver cockpit).
  void watchAvailableRides() {
    unawaited(_dispatchService.calibrateServerClockOffset());
    _availableSub ??= _firestore.streamAvailableRides().listen(
      (rides) {
        final offset = _dispatchService.clockOffsetMs;
        _availableRides = rides
            .where((r) => !_dismissedRideIds.contains(r.id) && !r.isExpired(clockOffsetMs: offset))
            .toList();
        notifyListeners();
      },
      onError: (Object e) => debugPrint('[RideProvider] available rides error: $e'),
    );
  }

  @visibleForTesting
  void putAvailableRidesForTesting(List<RideModel> rides) {
    _availableRides = List<RideModel>.from(rides);
    notifyListeners();
  }

  static const int maxErrorLogs = 15;
  final List<RideErrorLogEntry> _errorLogs = [];
  List<RideErrorLogEntry> get errorLogs => List.unmodifiable(_errorLogs);

  void addErrorLog({
    required String action,
    required String code,
    int? httpStatus,
    required String message,
    String? rideId,
    String? details,
  }) {
    _errorLogs.insert(
      0,
      RideErrorLogEntry(
        action: action,
        code: code,
        httpStatus: httpStatus,
        message: message,
        rideId: rideId,
        details: details,
      ),
    );
    if (_errorLogs.length > maxErrorLogs) {
      _errorLogs.removeRange(maxErrorLogs, _errorLogs.length);
    }
    AppDiagnosticLogService.instance.logError(
      tag: code.toLowerCase().contains('no_vehicle_configured') ||
              message.toLowerCase().contains('my garage')
          ? DiagnosticTag.garage
          : DiagnosticTag.ride,
      code: code,
      httpStatus: httpStatus,
      shortMessage: '$action: $message',
      rideId: rideId,
      details: details,
    );
    notifyListeners();
  }

  void clearErrorLogs() {
    if (_errorLogs.isEmpty) return;
    _errorLogs.clear();
    notifyListeners();
  }

  String? get lastAcceptErrorMessage => _dispatchService.lastAcceptErrorMessage;
  String? get lastAcceptErrorCode => _dispatchService.lastAcceptErrorCode;

  /// Atomically accepts an open ride via Firestore transaction (race-free & demo-safe).
  Future<RideAcceptOutcome> acceptRideAtomically({
    required String rideId,
    required DriverProfile driver,
    required String driverName,
    double? acceptedFare,
    String? expectedPhone,
    void Function(bool)? onRequiresReauth,
  }) async {
    final fallbackId = driver.userId.isNotEmpty ? driver.userId : 'demo_driver_01';
    final vehicleInfo =
        '${driver.vehicle.model} (${driver.vehicle.plate})'.trim();

    var outcome = await _dispatchService.acceptRide(
      rideId: rideId,
      driverName: driverName,
      vehicleInfo: vehicleInfo,
      acceptedFare: acceptedFare,
      fallbackDemoDriverId: fallbackId,
      expectedPhone: expectedPhone,
      onRequiresReauth: onRequiresReauth,
    );

    final resolvedDriverId = _dispatchService.resolveDriverId(fallbackDemoId: fallbackId);

    // Post-timeout Firestore reconciliation: if the HTTP call timed out
    // (deadline-exceeded) after the server transaction already committed,
    // adopt the server state instead of leaving the driver on the request card.
    if (outcome == RideAcceptOutcome.error &&
        _dispatchService.lastAcceptErrorCode == 'deadline-exceeded') {
      try {
        final reconciled = await _firestore
            .getRide(rideId)
            .timeout(const Duration(seconds: 3));
        if (reconciled != null) {
          if (reconciled.status == RideStatus.accepted &&
              reconciled.driverId == resolvedDriverId) {
            _currentRide = reconciled;
            _availableRides =
                _availableRides.where((r) => r.id != rideId).toList();
            _subscribeToRide(rideId, asDriverId: resolvedDriverId);
            AppDiagnosticLogService.instance.logInfo(
              tag: DiagnosticTag.ride,
              code: 'timeout-reconciled-accepted',
              shortMessage:
                  'Ride accepted on server after client timeout; synced state.',
              rideId: rideId,
            );
            notifyListeners();
            return RideAcceptOutcome.accepted;
          }
          if (reconciled.status == RideStatus.cancelled) {
            outcome = RideAcceptOutcome.alreadyCancelled;
          } else if (reconciled.status == RideStatus.expired) {
            outcome = RideAcceptOutcome.expired;
          } else if (reconciled.status != RideStatus.requested ||
              (reconciled.driverId != null &&
                  reconciled.driverId!.isNotEmpty &&
                  reconciled.driverId != resolvedDriverId)) {
            outcome = RideAcceptOutcome.alreadyTaken;
          }
        }
      } catch (_) {
        // Keep original timeout error outcome if reconciliation fails.
      }
    }

    if (outcome == RideAcceptOutcome.accepted) {
      final idx = _availableRides.indexWhere((r) => r.id == rideId);
      final base = idx >= 0 ? _availableRides[idx] : _currentRide;
      if (base != null && base.id == rideId) {
        _currentRide = base.copyWith(
          status: RideStatus.accepted,
          driverId: resolvedDriverId,
          acceptedFare: acceptedFare ?? base.offeredFare,
        );
      }
      _availableRides = _availableRides.where((r) => r.id != rideId).toList();
      _subscribeToRide(rideId, asDriverId: resolvedDriverId);
      notifyListeners();
    } else if (outcome == RideAcceptOutcome.expired ||
        outcome == RideAcceptOutcome.alreadyCancelled ||
        outcome == RideAcceptOutcome.alreadyTaken) {
      _dismissedRideIds.add(rideId);
      _availableRides = _availableRides.where((r) => r.id != rideId).toList();
      if (outcome == RideAcceptOutcome.expired) {
        unawaited(_dispatchService.markRideExpiredIfPending(rideId));
      }
      notifyListeners();
    } else if (outcome == RideAcceptOutcome.error ||
        outcome == RideAcceptOutcome.unauthenticated) {
      addErrorLog(
        action: 'acceptRideAtomically',
        code: _dispatchService.lastAcceptErrorCode ??
            (outcome == RideAcceptOutcome.unauthenticated
                ? 'unauthenticated'
                : 'error'),
        httpStatus: _dispatchService.lastAcceptErrorHttpStatus,
        message: _dispatchService.lastAcceptErrorMessage ??
            (outcome == RideAcceptOutcome.unauthenticated
                ? 'Sign in required to accept rides.'
                : 'Could not accept ride.'),
        rideId: rideId,
        details: _dispatchService.lastAcceptErrorDetails,
      );
    }

    return outcome;
  }

  /// Immediately evicts a ride from the local queue and declines/cancels it in Firestore.
  Future<void> declineIncomingRide(
    String rideId, {
    String? fallbackDemoDriverId,
    String reason = 'driver_declined',
    bool cancelEntireRide = false,
  }) async {
    _dismissedRideIds.add(rideId);
    _availableRides = _availableRides.where((r) => r.id != rideId).toList();
    if (_currentRide?.id == rideId && _currentRide?.status == RideStatus.requested) {
      _currentRide = null;
    }
    notifyListeners();

    try {
      await _dispatchService.cancelOrDeclineRide(
        rideId: rideId,
        fallbackDemoDriverId: fallbackDemoDriverId,
        reason: reason,
        cancelEntireRide: cancelEntireRide,
      );
    } catch (e, st) {
      debugPrint('[RideProvider.declineIncomingRide] error: $e');
      addErrorLog(
        action: 'declineIncomingRide',
        code: 'decline-error',
        message: e.toString(),
        rideId: rideId,
        details: st.toString().split('\n').take(3).join(' | '),
      );
    }
  }

  /// Cancels an active (`ACCEPTED` / `DRIVER_ARRIVED`) ride from the driver card.
  Future<void> cancelActiveDriverRide(
    String rideId, {
    String? fallbackDemoDriverId,
    String reason = 'driver_cancelled',
  }) async {
    final ride = _currentRide;
    if (ride != null && ride.id == rideId) {
      final cancelledRide = ride.copyWith(
        status: RideStatus.cancelled,
        cancelledBy: 'driver',
        cancelReason: reason,
      );
      if (!_rideHistory.any((r) => r.id == cancelledRide.id)) {
        _rideHistory = [cancelledRide, ..._rideHistory];
      }
      _rideSub?.cancel();
      _rideSub = null;
      _offersSub?.cancel();
      _offersSub = null;
      _sosSub?.cancel();
      _sosSub = null;
      _activeOffers = [];
      _activeSos = null;
      _currentRide = null;
      notifyListeners();
    }

    try {
      await _dispatchService.cancelOrDeclineRide(
        rideId: rideId,
        fallbackDemoDriverId: fallbackDemoDriverId,
        reason: reason,
        cancelEntireRide: true,
      );
    } catch (e) {
      debugPrint('[RideProvider.cancelActiveDriverRide] error: $e');
      _setError('We could not cancel the ride. Please try again.');
    }
  }

  final Map<String, DateTime> _lastActivityTouchByKey = <String, DateTime>{};

  /// Throttled (max once per 15s per ride+role) activity-lease update.
  Future<void> touchRideActivity(
    String rideId, {
    required bool asDriver,
  }) async {
    if (rideId.isEmpty) return;
    final key = '$rideId:${asDriver ? 'driver' : 'passenger'}';
    final now = DateTime.now();
    final prev = _lastActivityTouchByKey[key];
    if (prev != null && now.difference(prev) < const Duration(seconds: 15)) {
      return;
    }
    _lastActivityTouchByKey[key] = now;

    RideModel? target;
    if (_currentRide?.id == rideId) {
      target = _currentRide;
    } else {
      final idx = _availableRides.indexWhere((r) => r.id == rideId);
      if (idx >= 0) target = _availableRides[idx];
    }
    await _firestore.touchRideActivity(
      rideId: rideId,
      asDriver: asDriver,
      maxExpiresAt: target?.maxExpiresAt ??
          target?.createdAt.add(const Duration(minutes: 15)),
      inactivityTimeoutSec:
          target?.inactivityTimeoutSec ?? RideModel.defaultTtlSeconds,
    );
  }

  /// Records that the current driver viewed an incoming `REQUESTED` ride.
  Future<void> recordRideViewed(String rideId, {String? driverId}) async {
    if (rideId.isEmpty) return;
    final resolvedDriverId = (driverId != null && driverId.isNotEmpty)
        ? driverId
        : _dispatchService.resolveDriverId();
    if (resolvedDriverId.isEmpty) return;

    final idx = _availableRides.indexWhere((r) => r.id == rideId);
    if (idx >= 0 && !_availableRides[idx].viewedByDrivers.contains(resolvedDriverId)) {
      final updated = _availableRides[idx].copyWith(
        viewedByDrivers: [..._availableRides[idx].viewedByDrivers, resolvedDriverId],
      );
      _availableRides = [
        for (int i = 0; i < _availableRides.length; i++)
          if (i == idx) updated else _availableRides[i],
      ];
      notifyListeners();
    }
    if (_currentRide?.id == rideId &&
        !_currentRide!.viewedByDrivers.contains(resolvedDriverId)) {
      _currentRide = _currentRide!.copyWith(
        viewedByDrivers: [..._currentRide!.viewedByDrivers, resolvedDriverId],
      );
      notifyListeners();
    }

    await _firestore.recordRideViewed(rideId, resolvedDriverId);
    unawaited(touchRideActivity(rideId, asDriver: true));
  }

  /// Immediately evicts an expired ride on the client and transitions it in Firestore if still pending.
  Future<void> expirePendingRide(String rideId) async {
    _dismissedRideIds.add(rideId);
    _availableRides = _availableRides.where((r) => r.id != rideId).toList();
    if (_currentRide?.id == rideId && _currentRide?.status == RideStatus.requested) {
      _currentRide = null;
    }
    notifyListeners();
    await _dispatchService.markRideExpiredIfPending(rideId);
  }

  /// Stops listening for open requests, e.g. when the driver goes offline.
  void stopWatchingAvailableRides() {
    _availableSub?.cancel();
    _availableSub = null;
    _availableRides = [];
    notifyListeners();
  }

  /// Attaches to the live ride + offer streams. Server truth drives the UI.
  void _subscribeToRide(String rideId, {String? asDriverId}) {
    _rideSub?.cancel();
    _offersSub?.cancel();

    _sosSub?.cancel();
    _activeSos = null;
    _sosSub = _safetyEvents.streamEventsForRide(rideId).listen(
      (events) {
        // Newest first; an unresolved SOS of any type is worth surfacing.
        final open = events.where((e) => e.resolvedAt == null).toList();
        final next = open.isEmpty ? null : open.first;
        if (next?.id == _activeSos?.id && next?.resolvedAt == _activeSos?.resolvedAt) {
          return;
        }
        _activeSos = next;
        notifyListeners();
      },
      onError: (Object e) => debugPrint('[RideProvider] safety events error: $e'),
    );

    _rideSub = _firestore.streamRide(rideId).listen(
      (ride) {
        if (ride == null) return;

        // A bidding driver must not adopt a trip another driver won.
        final assigned = ride.driverId;
        if (asDriverId != null && assigned != null && assigned != asDriverId) {
          if (_currentRide?.id == ride.id) _currentRide = null;
          _availableRides = _availableRides.where((r) => r.id != ride.id).toList();
          _takenByOtherBanner =
              'Offer closed — Passenger matched with another captain';
          _stopRtdbDriverTracking();
          _rideSub?.cancel();
          _rideSub = null;
          _offersSub?.cancel();
          _offersSub = null;
          _sosSub?.cancel();
          _sosSub = null;
          notifyListeners();
          return;
        }

        if (asDriverId == null &&
            assigned != null &&
            assigned.isNotEmpty &&
            (ride.status == RideStatus.accepted ||
                ride.status == RideStatus.driverArrived ||
                ride.status == RideStatus.inProgress)) {
          _startRtdbDriverTracking(rideId: ride.id, driverId: assigned);
        } else {
          _stopRtdbDriverTracking();
        }

        if (ride.status == RideStatus.cancelled) {
          _activeOffers = [];
          _activeSos = null;
          _availableRides = _availableRides.where((r) => r.id != ride.id).toList();
          if (!_rideHistory.any((r) => r.id == ride.id)) {
            _rideHistory = [ride, ..._rideHistory];
          } else {
            _rideHistory = _rideHistory
                .map((r) => r.id == ride.id ? ride : r)
                .toList();
          }
          _rideSub?.cancel();
          _rideSub = null;
          _offersSub?.cancel();
          _offersSub = null;
          _sosSub?.cancel();
          _sosSub = null;
          _currentRide = null;
          notifyListeners();
          return;
        }

        _currentRide = ride;

        if (ride.status == RideStatus.completed) {
          _activeOffers = [];
          if (!_rideHistory.any((r) => r.id == ride.id)) {
            _rideHistory = [ride, ..._rideHistory];
          }
        }
        notifyListeners();
      },
      onError: (Object e) => debugPrint('[RideProvider] ride stream error: $e'),
    );

    _offersSub = _firestore.streamOffersForRide(rideId).listen(
      (offers) {
        final visible =
            offers.where((o) => !_dismissedOfferIds.contains(o.id)).toList();
        final sorted = _sortOffersCheapestFirst(visible);
        _activeOffers = sorted;
        _checkAutoNegotiate(rideId, sorted);
        notifyListeners();
      },
      onError: (Object e) => debugPrint('[RideProvider] offers stream error: $e'),
    );
  }

  /// Greedy Min-Heap sort: cheapest fare first, highest rating, then lowest ETA.
  List<RideOffer> _sortOffersCheapestFirst(List<RideOffer> offers) {
    _offerMinHeap.clear();
    for (final o in offers) {
      _offerMinHeap.push(o);
    }
    final sorted = <RideOffer>[];
    final temp = BinaryHeap<RideOffer>(_compareOffers);
    for (final o in offers) {
      temp.push(o);
    }
    while (temp.isNotEmpty) {
      sorted.add(temp.pop());
    }
    return sorted;
  }

  /// Listens to incoming driver offers for [rideId] and triggers auto-negotiation if enabled.
  void listenToRideOffers(String rideId) {
    _subscribeToRide(rideId);
  }

  void _checkAutoNegotiate(String rideId, List<RideOffer> offers) {
    final ride = _currentRide;
    if (ride == null || !ride.isAutoNegotiateEnabled) {
      return;
    }
    // Strict ceiling: NEVER exceed passenger proposed fare (zero upward buffer)
    final ceiling = ride.maxAutoAcceptFare != null
        ? math.min(ride.maxAutoAcceptFare!, ride.fare)
        : ride.fare;

    if (_isAcceptingOffer || offers.isEmpty) return;

    // Greedy O(1) check: sortedOffers.first is the globally cheapest offer.
    // Find first active pending offer (typically offers.first) and short-circuit.
    RideOffer? bestOffer;
    for (final offer in offers) {
      final status = offer.status.toUpperCase();
      if (status == 'PENDING' || status.isEmpty) {
        bestOffer = offer;
        break;
      }
    }
    if (bestOffer == null) return;
    if (bestOffer.counterFare > ceiling ||
        _inFlightOfferIds.contains(bestOffer.id)) {
      return;
    }

    final message =
        "Auto-Matched at PKR ${bestOffer.counterFare.toInt()} (Within your PKR ${ceiling.toInt()} offer)!";
    _autoNegotiateBanner = message;
    debugPrint('[RideProvider] $message');
    onAutoNegotiateAccepted?.call(message);
    acceptCounterOffer(rideId, bestOffer);
  }

  /// Declines a single driver counter-offer in the Live Bids screen.
  Future<void> declineCounterOffer(String offerId) async {
    _dismissedOfferIds.add(offerId);
    _activeOffers = _activeOffers.where((o) => o.id != offerId).toList();
    notifyListeners();
    final activeRide = _currentRide;
    if (activeRide != null && activeRide.status == RideStatus.requested) {
      unawaited(touchRideActivity(activeRide.id, asDriver: false));
    }
    try {
      if (Firebase.apps.isNotEmpty) {
        await FirebaseFirestore.instance
            .collection('ride_offers')
            .doc(offerId)
            .update({'status': 'REJECTED'});
      }
    } catch (e) {
      debugPrint('[RideProvider.declineCounterOffer] notice: $e');
      AppDiagnosticLogService.instance.logWarning(
        tag: DiagnosticTag.decline,
        code: e.toString().contains('permission-denied')
            ? 'permission-denied'
            : 'decline-sync-failed',
        shortMessage: 'declineCounterOffer updated locally only.',
        details: e.toString(),
      );
    }
  }

  /// Toggles strict Auto-Accept (`<=` offered fare) on the active ride.
  Future<void> setAutoNegotiateEnabled(bool enabled) async {
    final ride = _currentRide;
    if (ride == null || ride.status != RideStatus.requested) return;
    final ceiling = ride.fare;
    _currentRide = ride.copyWith(
      isAutoNegotiateEnabled: enabled,
      maxAutoAcceptFare: ceiling,
    );
    notifyListeners();
    if (enabled && _activeOffers.isNotEmpty) {
      _checkAutoNegotiate(ride.id, _activeOffers);
    }
    try {
      await _firestore.updateRideFields(ride.id, {
        'isAutoNegotiateEnabled': enabled,
        'maxAutoAcceptFare': ceiling,
      });
    } catch (e) {
      debugPrint('[RideProvider.setAutoNegotiateEnabled] notice: $e');
    }
  }

  /// Automatically or manually accepts a driver's counter offer.
  Future<void> acceptCounterOffer(String rideId, RideOffer offer) async {
    if (_isAcceptingOffer) return;
    _isAcceptingOffer = true;
    notifyListeners();
    await _acceptOffer(rideId, offer);
  }

  @visibleForTesting
  void setCurrentRideForTesting(RideModel? ride) {
    _currentRide = ride;
    notifyListeners();
  }

  @visibleForTesting
  void handleIncomingOffers(List<RideOffer> offers) {
    final sorted = _sortOffersCheapestFirst(offers);
    _activeOffers = sorted;
    _checkAutoNegotiate(_currentRide?.id ?? '', sorted);
    notifyListeners();
  }

  /// Driver submits a dynamic counter offer. Persisted server-side.
  /// Returns `null` on success, or a user-facing error message on failure.
  Future<String?> submitDriverCounterOffer({
    required String rideId,
    required DriverProfile driver,
    required String driverName,
    required double counterFare,
  }) async {
    RideModel? targetRide;
    if (_currentRide?.id == rideId) {
      targetRide = _currentRide;
    } else {
      for (final r in _availableRides) {
        if (r.id == rideId) {
          targetRide = r;
          break;
        }
      }
    }
    if (targetRide != null &&
        targetRide.riderId.isNotEmpty &&
        targetRide.riderId == driver.userId) {
      const msg =
          'Cannot accept your own passenger request — test with a second driver account.';
      _setError(msg);
      return msg;
    }

    final offer = _rideService.createDriverCounterOffer(
      rideId: rideId,
      driver: driver,
      driverName: driverName,
      counterFare: counterFare,
    );

    // Track the ride so the driver sees the passenger's decision, and so a trip won
    // by someone else is dropped rather than shown as theirs.
    _subscribeToRide(rideId, asDriverId: driver.userId);

    // Hydrate Firebase Auth user & force-refresh custom claims before submitOffer
    if (Firebase.apps.isNotEmpty) {
      try {
        await AuthService.ensureAuthenticatedUser(
          expectedUid: driver.userId,
          actionLabel: 'accept rides',
        );
      } on AuthSessionRequiredException catch (e) {
        _setError(e.message);
        return e.message;
      }
    }

    try {
      Map<String, dynamic>? res;
      try {
        res = await _mutationQueue.enqueue(
          'offer_${rideId}_${driver.userId}',
          () => _firestore.submitOffer(offer),
        );
      } on AppFunctionException catch (e) {
        if (e.code == 'unauthenticated' && Firebase.apps.isNotEmpty) {
          await FirebaseAuth.instance.currentUser?.getIdToken(true);
          res = await _mutationQueue.enqueue(
            'offer_${rideId}_${driver.userId}_retry',
            () => _firestore.submitOffer(offer),
          );
        } else {
          rethrow;
        }
      }
      final serverStatus = res?['status']?.toString().toUpperCase();
      if (serverStatus == 'ACCEPTED') {
        final agreed = (res?['agreedFare'] as num?)?.toDouble() ??
            (res?['acceptedFare'] as num?)?.toDouble() ??
            counterFare;
        if (_currentRide != null && _currentRide!.id == rideId) {
          _currentRide = _currentRide!.copyWith(
            driverId: driver.userId,
            acceptedFare: agreed,
            status: RideStatus.accepted,
          );
          notifyListeners();
        }
      }
      return null;
    } on AppFunctionException catch (e, st) {
      debugPrint('[RideProvider.submitDriverCounterOffer] failed: ${e.code} ${e.message}');
      final msg = e.message;
      addErrorLog(
        action: 'submitCounterOffer',
        code: e.code,
        httpStatus: e.httpStatus,
        message: msg,
        rideId: rideId,
        details: st.toString().split('\n').take(3).join(' | '),
      );
      _setError(msg);
      return msg;
    } on FirebaseException catch (e, st) {
      debugPrint('[RideProvider.submitDriverCounterOffer] failed: ${e.code} ${e.message}');
      final msg = e.message ?? 'We could not send your offer. Please try again.';
      addErrorLog(
        action: 'submitCounterOffer',
        code: e.code,
        message: msg,
        rideId: rideId,
        details: st.toString().split('\n').take(3).join(' | '),
      );
      _setError(msg);
      return msg;
    } catch (e, st) {
      debugPrint('[RideProvider.submitDriverCounterOffer] failed: $e');
      const msg = 'We could not send your offer. Please try again.';
      addErrorLog(
        action: 'submitCounterOffer',
        code: 'internal',
        message: '$msg ($e)',
        rideId: rideId,
        details: st.toString().split('\n').take(3).join(' | '),
      );
      _setError(msg);
      return msg;
    }
  }

  /// Rider accepts a driver's offer. Trip state advances via the ride stream.
  void acceptOffer(String offerId) {
    if (_isAcceptingOffer) return;
    final ride = _currentRide;
    if (ride == null) return;

    RideOffer? offer;
    for (final o in _activeOffers) {
      if (o.id == offerId) {
        offer = o;
        break;
      }
    }
    if (offer == null) {
      _setError('That offer is no longer available.');
      return;
    }

    // Accepting is not idempotent: a second tap would fire a second accept
    // against the same trip. Hold the action until the first one settles.
    _isAcceptingOffer = true;
    notifyListeners();
    unawaited(_acceptOffer(ride.id, offer));
  }

  Future<void> _acceptOffer(String rideId, RideOffer offer) async {
    if (_inFlightOfferIds.contains(offer.id)) {
      _isAcceptingOffer = false;
      notifyListeners();
      return;
    }
    _inFlightOfferIds.add(offer.id);
    try {
      await _mutationQueue.enqueue(
        'ride_$rideId',
        () => _firestore.acceptOffer(rideId, offer),
      );
      if (_currentRide != null && (_currentRide!.id == rideId || rideId.isEmpty)) {
        _currentRide = _currentRide!.copyWith(
          driverId: offer.driverId,
          acceptedFare: offer.counterFare,
          status: RideStatus.accepted,
        );
      }
    } catch (e, st) {
      debugPrint('[RideProvider.acceptOffer] failed: $e');
      final errStr = e.toString().toUpperCase();
      final alreadyMatched =
          _currentRide?.status == RideStatus.accepted ||
          errStr.contains('ALREADY ACCEPTED');
      if (!alreadyMatched) {
        addErrorLog(
          action: 'acceptOffer',
          code: e is AppFunctionException ? e.code : 'accept-offer-error',
          httpStatus: e is AppFunctionException ? e.httpStatus : null,
          message: e is AppFunctionException ? e.message : e.toString(),
          rideId: rideId,
          details: st.toString().split('\n').take(3).join(' | '),
        );
        _setError('We could not accept that offer. Please try again.');
      }
    } finally {
      _inFlightOfferIds.remove(offer.id);
      _isAcceptingOffer = false;
      notifyListeners();
    }
  }

  /// Driver signals arrival at pickup (with offline queue fallback).
  void driverArrived() {
    final ride = _currentRide;
    if (ride == null) return;
    final uid = _resolvedMilestoneUid;
    unawaited(() async {
      await OfflineTripMilestoneQueue.instance.bindUser(uid);
      await OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, ride);
      if (ride.status.canTransitionTo(RideStatus.driverArrived)) {
        _currentRide = ride.copyWith(status: RideStatus.driverArrived);
        notifyListeners();
      }
      try {
        await _firestore
            .markDriverArrived(ride.id)
            .timeout(const Duration(seconds: 5));
      } catch (e) {
        if (_isRetryableNetworkError(e)) {
          await OfflineTripMilestoneQueue.instance.enqueue(
            QueuedTripMilestone(
              rideId: ride.id,
              driverId: uid,
              action: 'DRIVER_ARRIVED',
            ),
          );
        }
        debugPrint('[RideProvider.driverArrived] offline-queued or failed: $e');
      }
    }());
  }

  /// Streams active live demand hotspots for cockpit heatmaps.
  Stream<List<DemandHotspot>> streamDemandHotspots() {
    return _firestore.streamDemandHotspots();
  }

  /// Driver accepts an en-route corridor pool offer.
  Future<bool> acceptPoolOffer({
    required String rideId,
    required String parentRideId,
  }) async {
    final success = await _firestore.acceptPoolOffer(
      rideId: rideId,
      parentRideId: parentRideId,
    );
    return success;
  }

  /// Marks a specific waypoint as completed on the active ride.
  Future<void> completeWaypoint(int index) async {
    final ride = _currentRide;
    if (ride == null || index < 0 || index >= ride.waypoints.length) return;

    final updated = List<Map<String, dynamic>>.from(
      ride.waypoints.map((w) => Map<String, dynamic>.from(w)),
    );
    updated[index]['completed'] = true;

    _currentRide = ride.copyWith(waypoints: updated);
    notifyListeners();

    await _firestore.updateWaypoints(ride.id, updated);
  }

  /// Verifies the 4-digit PIN server-side (or locally via cached snapshot
  /// during cellular dead zones) to begin the trip.
  Future<bool> startTripWithPin(String enteredPin) async {
    final ride = _currentRide;
    if (ride == null) return false;
    final uid = _resolvedMilestoneUid;
    await OfflineTripMilestoneQueue.instance.bindUser(uid);
    await OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, ride);

    try {
      final ok = await _firestore
          .verifyPinAndStartTrip(ride.id, enteredPin)
          .timeout(const Duration(seconds: 5));
      if (!ok) {
        _lastError = 'Incorrect 4-digit boarding PIN.';
        notifyListeners();
        return false;
      }
      if (ride.status.canTransitionTo(RideStatus.inProgress)) {
        _currentRide = ride.copyWith(status: RideStatus.inProgress);
        await OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, _currentRide!);
        notifyListeners();
      }
      return true;
    } catch (e) {
      if (!_isRetryableNetworkError(e)) {
        _lastError = 'Incorrect 4-digit boarding PIN.';
        notifyListeners();
        return false;
      }

      // Offline fallback: verify locally with 5-attempt / 60s brute-force guard
      final localRes = await OfflineTripMilestoneQueue.instance.verifyPinLocally(
        ride.id,
        enteredPin,
        expectedPin: ride.pin,
        uid: uid,
      );
      if (!localRes.isValid) {
        _lastError = localRes.errorMessage ?? 'Incorrect 4-digit boarding PIN.';
        notifyListeners();
        return false;
      }

      await OfflineTripMilestoneQueue.instance.enqueue(
        QueuedTripMilestone(
          rideId: ride.id,
          driverId: uid,
          action: 'IN_PROGRESS',
          enteredPin: enteredPin.trim(),
        ),
      );
      if (ride.status.canTransitionTo(RideStatus.inProgress)) {
        _currentRide = ride.copyWith(status: RideStatus.inProgress);
        await OfflineTripMilestoneQueue.instance.cacheActiveRideSnapshot(uid, _currentRide!);
      }
      _lastError = null;
      notifyListeners();
      return true;
    }
  }

  /// Completes the trip (with offline queue fallback). Settlement is handled by
  /// the payment flow, so this never marks the ride as paid.
  Future<RideModel?> completeTrip() async {
    final ride = _currentRide;
    if (ride == null) return null;
    final uid = _resolvedMilestoneUid;
    await OfflineTripMilestoneQueue.instance.bindUser(uid);

    try {
      await _firestore
          .completeTrip(ride.id)
          .timeout(const Duration(seconds: 5));
      await OfflineTripMilestoneQueue.instance.clearCachedRideSnapshot(uid);
    } catch (e) {
      if (_isRetryableNetworkError(e)) {
        await OfflineTripMilestoneQueue.instance.enqueue(
          QueuedTripMilestone(
            rideId: ride.id,
            driverId: uid,
            action: 'COMPLETED',
          ),
        );
        if (ride.status.canTransitionTo(RideStatus.completed)) {
          _currentRide = ride.copyWith(
            status: RideStatus.completed,
            completedAt: DateTime.now(),
          );
          notifyListeners();
        }
      }
    }
    return _currentRide ?? ride;
  }

  String? _lastCancellationReason;

  /// The most recent cancellation reason submitted for a ride.
  String? get lastCancellationReason => _lastCancellationReason;

  /// Cancels the active ride, records the cancellation reason, archives the
  /// cancelled ride into history, and clears [_currentRide] so the UI smoothly
  /// returns one step back to the route & fare proposal screen.
  void cancelRide(String reason) {
    final ride = _currentRide;
    if (ride == null) return;

    final resolvedReason =
        reason.trim().isNotEmpty ? reason.trim() : 'Rider cancelled';
    _lastCancellationReason = resolvedReason;

    final cancelledRide = ride.copyWith(status: RideStatus.cancelled);
    if (!_rideHistory.any((r) => r.id == cancelledRide.id)) {
      _rideHistory = [cancelledRide, ..._rideHistory];
    } else {
      _rideHistory = _rideHistory
          .map((r) => r.id == cancelledRide.id ? cancelledRide : r)
          .toList();
    }

    _rideSub?.cancel();
    _rideSub = null;
    _offersSub?.cancel();
    _offersSub = null;
    _sosSub?.cancel();
    _sosSub = null;
    _activeOffers = [];
    _activeSos = null;
    _availableRides = _availableRides.where((r) => r.id != ride.id).toList();
    _currentRide = null;
    notifyListeners();

    unawaited(
      _firestore.cancelRide(ride.id, resolvedReason).catchError((Object e) {
        debugPrint('[RideProvider.cancelRide] failed: $e');
        _setError('We could not cancel the ride. Please try again.');
      }),
    );
  }

  /// Clears the active completed ride reference after the rider reviews their receipt.
  void dismissCompletedRide() {
    _rideSub?.cancel();
    _rideSub = null;
    _offersSub?.cancel();
    _offersSub = null;
    _sosSub?.cancel();
    _sosSub = null;
    _activeOffers = [];
    _activeSos = null;
    _currentRide = null;
    notifyListeners();
  }

  /// Loads the first page of persisted ride history for [userId].
  /// Supports both riders and drivers with optional status filtering.
  Future<void> loadRideHistory(
    String userId, {
    bool asDriver = false,
    String? status,
  }) async {
    if (_isLoadingHistory) return;

    _isLoadingHistory = true;
    _historyError = null;
    notifyListeners();

    final page = await _firestore.fetchRideHistoryPage(
      riderId: userId,
      asDriver: asDriver,
      status: status,
    );

    _rideHistory = page.rides;
    _historyCursor = page.lastDocument;
    _hasMoreHistory = page.hasMore;
    _historyError = page.error;
    _isLoadingHistory = false;
    notifyListeners();
  }

  /// Appends the next page of ride history, if there is one.
  Future<void> loadMoreHistory(
    String userId, {
    bool asDriver = false,
    String? status,
  }) async {
    final cursor = _historyCursor;
    if (_isLoadingHistory || !_hasMoreHistory || cursor == null) return;

    _isLoadingHistory = true;
    notifyListeners();

    final page = await _firestore.fetchRideHistoryPage(
      riderId: userId,
      asDriver: asDriver,
      status: status,
      startAfter: cursor,
    );

    // A ride completed mid-session may already be present.
    final known = _rideHistory.map((r) => r.id).toSet();
    _rideHistory = [
      ..._rideHistory,
      ...page.rides.where((r) => !known.contains(r.id)),
    ];
    _historyCursor = page.lastDocument;
    _hasMoreHistory = page.hasMore;
    _historyError = page.error;
    _isLoadingHistory = false;
    notifyListeners();
  }

  /// Explicitly persists a ride into trip history in Firestore with full location data.
  Future<void> saveRideToHistory(RideModel ride) async {
    await _firestore.saveRideHistory(ride);
    // Refresh local list if this ride belongs to current history
    final idx = _rideHistory.indexWhere((r) => r.id == ride.id);
    if (idx >= 0) {
      _rideHistory[idx] = ride;
    } else {
      _rideHistory.insert(0, ride);
    }
    notifyListeners();
  }

  /// Attaches a generated share token to the current active ride.
  void attachShareToken(String token) {
    if (_currentRide == null) return;
    _currentRide = _currentRide!.copyWith(shareToken: token);
    notifyListeners();
  }

  void _startRtdbDriverTracking({
    required String rideId,
    required String driverId,
  }) {
    if (_rtdbTrackedRideId == rideId &&
        _rtdbTrackedDriverId == driverId &&
        _rtdbPollTimer != null) {
      return;
    }
    _stopRtdbDriverTracking();
    _rtdbTrackedRideId = rideId;
    _rtdbTrackedDriverId = driverId;
    unawaited(_pollRtdbDriverLocation(rideId: rideId, driverId: driverId));
    _rtdbPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_pollRtdbDriverLocation(rideId: rideId, driverId: driverId));
    });
  }

  void _stopRtdbDriverTracking() {
    _rtdbPollTimer?.cancel();
    _rtdbPollTimer = null;
    _rtdbTrackedRideId = null;
    _rtdbTrackedDriverId = null;
    _rtdbDriverTelemetry = null;
  }

  Future<void> _pollRtdbDriverLocation({
    required String rideId,
    required String driverId,
  }) async {
    if (!Firebase.apps.isNotEmpty) return;
    try {
      final token = await FirebaseAuth.instance.currentUser?.getIdToken();
      if (token == null || token.isEmpty) return;

      final rawDbUrl = Firebase.app().options.databaseURL;
      final baseUrl = (rawDbUrl != null && rawDbUrl.isNotEmpty)
          ? rawDbUrl.replaceAll(RegExp(r'/+$'), '')
          : 'https://swift-ride-5ab75-default-rtdb.firebaseio.com';

      for (final path in [
        'driver_locations/$driverId.json',
        'ride_tracking/$rideId.json',
      ]) {
        final uri = Uri.parse('$baseUrl/$path?auth=$token');
        final res = await http.get(uri).timeout(const Duration(seconds: 3));
        if (res.statusCode == 200 && res.body != 'null') {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic>) {
            final parsed = DriverTelemetry.fromMap(decoded);
            if (parsed != null && !parsed.isStale) {
              _rtdbDriverTelemetry = parsed;
              notifyListeners();
              return;
            }
          }
        }
      }
    } catch (_) {
      // Silently fall back to Firestore `rides/{rideId}.driverLocation`
    }
  }

  /// Cancels active Firestore/RTDB listeners and clears ephemeral state on logout.
  void resetOnLogout() {
    _stopRtdbDriverTracking();
    _rideSub?.cancel();
    _rideSub = null;
    _offersSub?.cancel();
    _offersSub = null;
    _availableSub?.cancel();
    _availableSub = null;
    _sosSub?.cancel();
    _sosSub = null;
    _currentRide = null;
    _activeOffers = [];
    _availableRides = [];
    _activeSos = null;
    _lastError = null;
    _takenByOtherBanner = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _stopRtdbDriverTracking();
    _rideSub?.cancel();
    _offersSub?.cancel();
    _availableSub?.cancel();
    _sosSub?.cancel();
    super.dispose();
  }
}
