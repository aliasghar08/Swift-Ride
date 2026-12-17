import 'dart:async';
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import '../domain/models/driver_profile_model.dart';
import '../core/config/app_config.dart';
import '../core/services/app_diagnostic_log_service.dart';
import '../core/constants/app_constants.dart';
import '../core/network/network_connectivity_service.dart';
import '../domain/models/driver_document_model.dart';
import '../domain/models/driver_vehicle_model.dart';
import '../domain/models/vehicle_info_model.dart';
import '../domain/models/vehicle_type.dart';
import '../services/driver_service.dart';
import '../services/firestore/firestore_driver_service.dart';
import '../services/location_service.dart';
import '../services/native/native_location_service.dart';
import '../services/native/native_storage_service.dart';

/// Live sync state for the Driver Cockpit / Dashboard online pill.
enum OnlineSyncState { onlineLive, onlineSyncing, offline }

/// Zero-dependency Driver Provider managing driver state, online availability,
/// and earnings from rides (with 98% driver pass-through after 2% platform commission).
class DriverProvider extends ChangeNotifier {
  final DriverService _driverService;
  final FirestoreDriverService _firestoreService;
  final NativeStorageService _storageService;
  final NativeLocationService _nativeLocationService;
  DriverProfile _driverProfile;
  bool _cachedCnicVerifiedOnce = false;
  String? _cachedCnicVerifiedUid;
  bool _isSyncingOnlineState = false;

  DriverProvider({
    DriverService? driverService,
    FirestoreDriverService? firestoreService,
    NativeStorageService? storageService,
    NativeLocationService? nativeLocationService,
    DriverProfile? initialProfile,
  })  : _driverService = driverService ?? DriverService(),
        _firestoreService = firestoreService ?? FirestoreDriverService(),
        _storageService = storageService ?? NativeStorageService(),
        _nativeLocationService = nativeLocationService ?? NativeLocationService(),
        // Starts empty. This used to be seeded with a fabricated driver
        // ("driver_marcus_202", plate 7XYZ890, 318 rides, PKR 4,250 earned), so
        // the cockpit displayed invented earnings a driver could try to withdraw.
        _driverProfile = initialProfile ?? DriverProfile.empty();

  /// Real earnings and payout balance reported by the backend.
  DriverEarnings? _earnings;
  bool _isLoadingProfile = false;
  String? _profileError;
  List<DriverVehicle> _vehicles = <DriverVehicle>[];
  StreamSubscription<List<DriverVehicle>>? _vehiclesSub;
  final Set<String> _autoSelectedVehicleIds = <String>{};

  DriverEarnings? get earnings => _earnings;
  bool get isLoadingProfile => _isLoadingProfile;
  String? get profileError => _profileError;
  bool get isSyncingOnlineState => _isSyncingOnlineState;
  List<DriverVehicle> get vehicles => List.unmodifiable(_vehicles);
  bool get hasSingleVehicle => _vehicles.length == 1;
  OnlineSyncState get onlineSyncState => !isOnline
      ? OnlineSyncState.offline
      : (_isSyncingOnlineState ? OnlineSyncState.onlineSyncing : OnlineSyncState.onlineLive);

  DriverVehicle? get activeVehicle {
    if (_vehicles.isEmpty) return null;
    final activeId = _driverProfile.activeVehicleId;
    if (activeId != null && activeId.isNotEmpty) {
      for (final v in _vehicles) {
        if (v.id == activeId) return v;
      }
    }
    for (final v in _vehicles) {
      if (v.isActive) return v;
    }
    return _vehicles.length == 1 ? _vehicles.first : null;
  }

  static String cockpitSnapshotKey(String uid) => 'driver_cockpit_snapshot_$uid';

  /// Resets in-memory driver state on logout or account switch so Driver A's
  /// cached online state or vehicle badge never flashes for Driver B.
  void resetForAccountSwitch() {
    _documentsSub?.cancel();
    _profileSub?.cancel();
    _vehiclesSub?.cancel();
    _vehicles = <DriverVehicle>[];
    _autoSelectedVehicleIds.clear();
    _driverProfile = DriverProfile.empty();
    _earnings = null;
    _isLoadingProfile = false;
    _isSyncingOnlineState = false;
    _profileError = null;
    _availabilityError = null;
    _cachedCnicVerifiedOnce = false;
    _cachedCnicVerifiedUid = null;
    _documentsByType.clear();
    notifyListeners();
  }

  /// Synchronously (when cached) and asynchronously hydrates `isOnline` and the
  /// active-vehicle summary from per-UID local storage so Driver mode renders
  /// frame-1 without flashing Offline.
  Future<void> hydrateCockpitSnapshot(String userId) async {
    if (userId.isEmpty) return;
    if (_driverProfile.userId.isNotEmpty && _driverProfile.userId != userId) {
      resetForAccountSwitch();
    }

    final key = cockpitSnapshotKey(userId);
    final syncRaw = _storageService.peekStringSync(key);
    _applySnapshotJson(userId, syncRaw, notify: true);

    final asyncRaw = await _storageService.getStringFresh(key);
    if (asyncRaw != null && asyncRaw != syncRaw) {
      _applySnapshotJson(userId, asyncRaw, notify: true);
    }

    await _checkNativeOfflineOverride(userId);
  }

  void _applySnapshotJson(String userId, String? raw, {bool notify = true}) {
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) return;
      final cachedOnline = map['isOnline'] == true;
      final cachedExplicitOffline = map['explicitlyOffline'] == true;
      final activeVehicleId = map['activeVehicleId'] as String?;
      final vehicleType = map['vehicleType'] as String?;
      final vehicleLabel = map['vehicleLabel'] as String?;
      final vehiclePlate = map['vehiclePlate'] as String?;
      final seats = (map['seats'] as num?)?.toInt();
      final hasAc = map['hasAc'] as bool?;

      var nextVehicle = _driverProfile.vehicle;
      if (!nextVehicle.isConfigured &&
          vehicleType != null &&
          vehicleType.isNotEmpty &&
          vehiclePlate != null &&
          vehiclePlate.isNotEmpty) {
        final parts = (vehicleLabel ?? '').trim().split(RegExp(r'\s+'));
        final make = parts.isNotEmpty && parts.first.isNotEmpty ? parts.first : 'SwiftRide';
        final model = parts.length > 1 ? parts.sublist(1).join(' ') : make;
        nextVehicle = nextVehicle.copyWith(
          type: vehicleType,
          make: make,
          model: model,
          plate: vehiclePlate,
          seats: seats ?? nextVehicle.seats,
          hasAc: hasAc ?? nextVehicle.hasAc,
        );
      }

      final effectiveOnline = cachedOnline && !cachedExplicitOffline;
      _driverProfile = _driverProfile.copyWith(
        userId: userId,
        isOnline: effectiveOnline,
        activeVehicleId: activeVehicleId ?? _driverProfile.activeVehicleId,
        vehicle: nextVehicle,
      );
      _isSyncingOnlineState = effectiveOnline;
      if (notify) notifyListeners();
    } catch (_) {}
  }

  Future<int> _readSnapshotUpdatedAtMs(String userId) async {
    final raw = await _storageService.getStringFresh(cockpitSnapshotKey(userId));
    if (raw == null || raw.isEmpty) return 0;
    try {
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) {
        return (map['updatedAtMs'] as num?)?.toInt() ?? 0;
      }
    } catch (_) {}
    return 0;
  }

  /// Checks whether native Android notification ("Go Offline") turned the driver
  /// offline outside the Dart isolate, and reconciles local + Firestore state.
  Future<bool> _checkNativeOfflineOverride(String userId) async {
    if (userId.isEmpty) return false;
    final nativeState = await _nativeLocationService.getDriverOnlineState();
    if (nativeState == null) return false;
    final nativeUid = (nativeState['driverUid'] ?? '').toString();
    final nativeOnline = nativeState['isOnline'] == true;
    final nativeUpdatedAtMs = (nativeState['updatedAtMs'] as num?)?.toInt() ?? 0;
    if (nativeUid != userId || nativeOnline) return false;

    final snapshotUpdatedAtMs = await _readSnapshotUpdatedAtMs(userId);
    if (nativeUpdatedAtMs > snapshotUpdatedAtMs) {
      _driverProfile = _driverService.setOnlineStatus(_driverProfile, false);
      _isSyncingOnlineState = false;
      AppDiagnosticLogService.instance.logInfo(
        tag: DiagnosticTag.sync,
        code: 'native-go-offline',
        shortMessage: 'Synced Go Offline from Android notification.',
      );
      await _storageService.setBool('driver_explicitly_offline_$userId', true);
      await _storageService.setBool('driver_explicitly_offline', true);
      await _persistCockpitSnapshot(_driverProfile, explicitlyOffline: true, updatedAtMs: nativeUpdatedAtMs);
      notifyListeners();
      return true;
    }
    return false;
  }

  /// Called on `AppLifecycleState.resumed` to sync any background notification
  /// "Go Offline" action immediately into the cockpit UI.
  Future<void> reconcileNativeOnlineStateOnResume() async {
    final uid = _driverProfile.userId;
    if (uid.isEmpty) return;
    final wasOnline = _driverProfile.isOnline;
    final overridden = await _checkNativeOfflineOverride(uid);
    if (overridden && wasOnline) {
      unawaited(_firestoreService.setOnline(isOnline: false));
    }
  }

  Future<void> _persistCockpitSnapshot(
    DriverProfile profile, {
    required bool explicitlyOffline,
    int? updatedAtMs,
  }) async {
    final uid = profile.userId;
    if (uid.isEmpty) return;
    final label = '${profile.vehicle.make} ${profile.vehicle.model}'.trim();
    final payload = <String, dynamic>{
      'isOnline': profile.isOnline,
      'explicitlyOffline': explicitlyOffline,
      'activeVehicleId': profile.activeVehicleId,
      'vehicleType': profile.vehicle.type,
      'vehicleLabel': label.isNotEmpty ? label : null,
      'vehiclePlate': profile.vehicle.plate.isNotEmpty ? profile.vehicle.plate : null,
      'seats': profile.vehicle.seats,
      'hasAc': profile.vehicle.hasAc,
      'updatedAtMs': updatedAtMs ?? DateTime.now().millisecondsSinceEpoch,
    };
    await _storageService.setString(cockpitSnapshotKey(uid), jsonEncode(payload));
  }

  /// Streams `/drivers/{uid}/vehicles` and auto-selects when exactly 1 vehicle exists.
  void watchDriverVehicles(String uid) {
    if (uid.isEmpty || _isTestDocumentsOverride) return;
    _vehiclesSub?.cancel();
    _vehiclesSub = _firestoreService.watchDriverVehicles(uid).listen((list) {
      _handleVehicleListUpdate(uid, list);
    });
  }

  void _handleVehicleListUpdate(String uid, List<DriverVehicle> list) {
    _vehicles = list;
    if (list.length == 1) {
      final sole = list.first;
      final needsSelection = !sole.isActive || _driverProfile.activeVehicleId != sole.id;
      if (needsSelection) {
        _vehicles = [sole.copyWith(isActive: true)];
        _mirrorVehicleToProfile(sole, vehicleCount: 1);
        if (!_autoSelectedVehicleIds.contains(sole.id)) {
          _autoSelectedVehicleIds.add(sole.id);
          AppDiagnosticLogService.instance.logInfo(
            tag: DiagnosticTag.garage,
            code: 'sole-vehicle-auto-select',
            shortMessage: 'Auto-selected sole vehicle (${sole.plateNumber}).',
          );
          unawaited(setActiveVehicle(sole.id));
        }
      } else {
        _mirrorVehicleToProfile(sole, vehicleCount: 1);
      }
    } else if (list.isNotEmpty) {
      final active = activeVehicle;
      if (active != null) {
        _mirrorVehicleToProfile(active, vehicleCount: list.length);
      }
    } else {
      _driverProfile = _driverProfile.copyWith(vehicleCount: 0);
    }
    unawaited(_persistCockpitSnapshot(_driverProfile, explicitlyOffline: !_driverProfile.isOnline));
    notifyListeners();
  }

  void _mirrorVehicleToProfile(DriverVehicle v, {required int vehicleCount}) {
    final (make, model) = v.splitMakeModel;
    _driverProfile = _driverProfile.copyWith(
      activeVehicleId: v.id,
      vehicleCount: vehicleCount,
      acceptsStandardCarRides: v.vehicleType == VehicleType.bike
          ? false
          : _driverProfile.acceptsStandardCarRides,
      vehicle: _driverProfile.vehicle.copyWith(
        type: v.vehicleType.name,
        make: make,
        model: model,
        plate: v.plateNumber,
        color: v.color,
        year: v.year,
        hasAc: v.hasAc,
        seats: v.seats,
      ),
    );
  }

  /// Selects an active vehicle in My Garage and updates local + backend state.
  Future<void> setActiveVehicle(String vehicleId) async {
    final uid = _driverProfile.userId;
    if (uid.isNotEmpty) {
      await _firestoreService.setActiveVehicle(uid, vehicleId);
    }
    DriverVehicle? chosen;
    _vehicles = _vehicles.map((v) {
      final active = v.id == vehicleId;
      if (active) chosen = v.copyWith(isActive: true);
      return v.copyWith(isActive: active);
    }).toList();
    if (chosen != null) {
      _mirrorVehicleToProfile(chosen!, vehicleCount: _vehicles.length);
      await _persistCockpitSnapshot(_driverProfile, explicitlyOffline: !_driverProfile.isOnline);
    }
    notifyListeners();
  }

  /// Authoritative withdrawable balance. Falls back to the locally-known figure
  /// only until the server responds.
  double get availablePayoutBalance =>
      _earnings?.availablePayoutBalance ?? _driverProfile.totalEarnings;

  /// Loads this driver's real profile and earnings.
  ///
  /// Returns false when the profile could not be loaded, so the cockpit can say
  /// so rather than showing an empty dashboard as if it were the truth.
  Future<bool> loadForUser(String userId) async {
    if (userId.isEmpty) return false;

    if (_driverProfile.userId.isNotEmpty && _driverProfile.userId != userId) {
      resetForAccountSwitch();
    }

    _isLoadingProfile = true;
    _profileError = null;
    await hydrateCockpitSnapshot(userId);
    notifyListeners();

    try {
      await _hydrateCnicVerifiedOnceCache(userId);
      final loaded = await _firestoreService.getDriverProfile(userId);
      if (loaded != null) {
        _driverProfile = loaded;
        _persistCnicVerifiedOnceIfNeeded();
        final uid = _driverProfile.userId;
        final nativeOverridden = await _checkNativeOfflineOverride(uid);
        final perUidOffline = await _storageService.getBoolFresh('driver_explicitly_offline_$uid');
        final legacyOffline = await _storageService.getBoolFresh('driver_explicitly_offline');
        final explicitlyOffline = nativeOverridden || (perUidOffline ?? legacyOffline ?? false);

        if (explicitlyOffline) {
          if (_driverProfile.isOnline) {
            _driverProfile = _driverService.setOnlineStatus(_driverProfile, false);
            unawaited(_firestoreService.setOnline(isOnline: false));
          }
          unawaited(LocationService().setDriverOnlineState(false, driverUid: uid));
          await _persistCockpitSnapshot(_driverProfile, explicitlyOffline: true);
        } else if (_driverProfile.vehicle.isConfigured && isCnicVerified) {
          if (_driverProfile.isOnline) {
            unawaited(LocationService().setDriverOnlineState(true, driverUid: uid));
          } else {
            final err = await _firestoreService.setOnline(
              isOnline: true,
              femalePassengersOnly: _driverProfile.femalePassengersOnly,
            );
            if (err == null) {
              _driverProfile = _driverService.setOnlineStatus(_driverProfile, true);
              unawaited(LocationService().setDriverOnlineState(true, driverUid: uid));
            }
          }
          await _persistCockpitSnapshot(_driverProfile, explicitlyOffline: false);
        } else {
          await _persistCockpitSnapshot(_driverProfile, explicitlyOffline: !_driverProfile.isOnline);
        }
        _isSyncingOnlineState = false;
      } else {
        // No driver record yet: keep the real identity but claim nothing else.
        _driverProfile = DriverProfile.empty(userId: userId);
        _isSyncingOnlineState = false;
      }

      _earnings = await _firestoreService.fetchEarnings();
      watchDocuments(userId);
      watchDriverVehicles(userId);
      return true;
    } catch (e) {
      debugPrint('[DriverProvider] loadForUser failed: $e');
      _profileError = 'We could not load your driver profile. Pull to retry.';
      return false;
    } finally {
      _isLoadingProfile = false;
      final waiters = List<Completer<void>>.from(_profileHydrationWaiters);
      _profileHydrationWaiters.clear();
      for (final c in waiters) {
        if (!c.isCompleted) c.complete();
      }
      notifyListeners();
    }
  }

  final List<Completer<void>> _profileHydrationWaiters = <Completer<void>>[];

  /// Waits briefly for an in-flight `loadForUser` / `cnic_verified_once_<uid>`
  /// hydration to settle before evaluating Go-Online CNIC gating.
  Future<void> ensureProfileHydrated({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (isCnicVerified) return;
    if (_driverProfile.userId.isNotEmpty) {
      await _hydrateCnicVerifiedOnceCache(_driverProfile.userId);
      if (isCnicVerified) return;
    }
    if (!_isLoadingProfile) return;
    final completer = Completer<void>();
    _profileHydrationWaiters.add(completer);
    try {
      await completer.future.timeout(timeout);
    } catch (_) {
      _profileHydrationWaiters.remove(completer);
    }
  }

  DriverProfile get driverProfile => _driverProfile;

  /// True if driver has an active 0% platform fee waiver.
  bool get isFeeWaiverActive => _driverProfile.isFeeWaiverActive;

  /// Active platform fee rate (0.0% if waiver is active, else standard 0.02).
  double get effectivePlatformFeeRate => _driverProfile.effectivePlatformFeeRate;

  /// True if captain unlocked the 5-Driver Referral Milestone badge.
  bool get isFoundingCaptain => _driverProfile.isFoundingCaptain;

  /// Redeems a launch promo code (e.g. `JHANG0`) or peer Captain Invite Code (`CAPT-482`).
  Future<Map<String, dynamic>> applyPromoCode(String code) async {
    final result = await _firestoreService.applyDriverPromoCode(code);
    if (result['success'] == true) {
      if (_driverProfile.userId.isNotEmpty) {
        await loadForUser(_driverProfile.userId);
      } else {
        notifyListeners();
      }
    }
    return result;
  }
  DriverProfile get driver => _driverProfile;
  bool get isOnline => _driverProfile.isOnline;
  double get totalEarnings => _driverProfile.totalEarnings;
  int get totalRides => _driverProfile.totalRides;
  bool get femalePassengersOnly => _driverProfile.femalePassengersOnly;
  bool get acceptsStandardCarRides => _driverProfile.acceptsStandardCarRides;
  bool get isGenderVerified => _driverProfile.isGenderVerified;
  String? get gender => _driverProfile.gender;

  /// Changes availability, server-side.
  ///
  /// Returns null on success, or a message explaining the refusal. Local state
  /// is only updated once the backend confirms, so the switch cannot show
  /// "online" when dispatch still considers the driver unavailable.
  Future<String?> toggleOnline(
    bool online, {
    double? latitude,
    double? longitude,
  }) async {
    final error = await _firestoreService.setOnline(
      isOnline: online,
      latitude: latitude,
      longitude: longitude,
      femalePassengersOnly: _driverProfile.femalePassengersOnly,
    );

    if (error == null) {
      _driverProfile = _driverService.setOnlineStatus(_driverProfile, online);
      _availabilityError = null;
      _isSyncingOnlineState = false;
      if (_driverProfile.userId.isNotEmpty) {
        unawaited(_storageService.setBool('driver_explicitly_offline_${_driverProfile.userId}', !online));
      }
      unawaited(_storageService.setBool('driver_explicitly_offline', !online));
      unawaited(LocationService().setDriverOnlineState(online, driverUid: _driverProfile.id));
      unawaited(_persistCockpitSnapshot(_driverProfile, explicitlyOffline: !online));
    } else {
      _availabilityError = error;
    }
    notifyListeners();
    return error;
  }

  /// Toggles female passengers only preference for verified female drivers.
  Future<String?> toggleFemalePassengersOnly(bool enabled) async {
    if (enabled) {
      final isFemale = _driverProfile.gender?.toLowerCase() == 'female';
      final isVerified = _driverProfile.isVerified || hasPassedAiVerification;
      if (!isFemale) {
        return 'Women Passengers Only mode is exclusively available for female drivers.';
      }
      if (!isVerified || !_driverProfile.isGenderVerified) {
        return 'Please complete CNIC / document verification to unlock Women Passengers Only mode.';
      }
    }

    final success = await _firestoreService.updateFemalePassengersOnly(
      _driverProfile.userId,
      enabled,
    );
    if (!success) {
      return 'Failed to update preference. Please check your network.';
    }

    _driverProfile = _driverProfile.copyWith(femalePassengersOnly: enabled);
    notifyListeners();
    return null;
  }

  /// Toggles preference to also accept standard 4-seat car ride requests for 7-seater drivers.
  Future<bool> setAcceptsStandardCarRides(bool accepts) async {
    final uid = _driverProfile.userId;
    if (uid.isNotEmpty) {
      await _firestoreService.updateAcceptsStandardCarRides(uid, accepts);
    }
    _driverProfile = _driverProfile.copyWith(acceptsStandardCarRides: accepts);
    notifyListeners();
    return true;
  }

  /// Updates Swift Cargo preferences (`acceptsCargo`, `hasDeliveryRack`) and syncs to Firestore.
  Future<bool> updateCargoSettings({
    bool? acceptsCargo,
    bool? hasDeliveryRack,
  }) async {
    final nextProfile = _driverProfile.copyWith(
      acceptsCargo: acceptsCargo ?? _driverProfile.acceptsCargo,
      hasDeliveryRack: hasDeliveryRack ?? _driverProfile.hasDeliveryRack,
      maxCargoWeightKg: null,
    );
    _driverProfile = nextProfile;
    notifyListeners();

    if (_driverProfile.userId.isNotEmpty) {
      try {
        await _firestoreService.saveDriverProfile(_driverProfile);
      } catch (e) {
        debugPrint('[DriverProvider] updateCargoSettings notice: $e');
      }
    }
    return true;
  }

  String? _availabilityError;
  String? get availabilityError => _availabilityError;

  void creditTripEarnings(double fare) {
    _driverProfile = _driverService.creditTripEarnings(_driverProfile, fare);
    notifyListeners();
  }

  // Payouts are requested through `DriverViewModel.requestPayout`, which calls
  // the backend ledger. There is no local equivalent on purpose.

  void updateProfile(DriverProfile profile) {
    _driverProfile = profile;
    notifyListeners();
  }

  // Document Verification Support
  final Map<String, DriverDocumentModel> _documentsByType = {};
  final Map<String, DateTime> _sessionVerifiedAt = {};
  StreamSubscription<List<DriverDocumentModel>>? _documentsSub;
  StreamSubscription<DriverProfile?>? _profileSub;
  bool _isUploadingDoc = false;
  bool _isTestDocumentsOverride = false;
  String? _docError;
  bool _lastErrorWasOffline = false;

  List<DriverDocumentModel> get documents =>
      List.unmodifiable(_documentsByType.values.toList());
  Map<String, DriverDocumentModel> get documentsByType =>
      Map.unmodifiable(_documentsByType);
  bool get isUploadingDoc => _isUploadingDoc;
  String? get docError => _docError;
  bool get lastErrorWasOffline => _lastErrorWasOffline;

  DriverDocumentModel? get cnicFrontDoc =>
      _documentsByType[DriverDocumentType.cnicFront.code];
  DriverDocumentModel? get cnicBackDoc =>
      _documentsByType[DriverDocumentType.cnicBack.code];
  DriverDocumentModel? get drivingLicenseDoc =>
      _documentsByType[DriverDocumentType.drivingLicense.code];

  String? get savedCnicNumber {
    final front = cnicFrontDoc?.extractedFields.idNumber?.trim();
    if (front != null && front.isNotEmpty) return front;
    final back = cnicBackDoc?.extractedFields.idNumber?.trim();
    if (back != null && back.isNotEmpty) return back;
    final prof = _driverProfile.cnicNumber?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get savedFullName {
    final front = cnicFrontDoc?.extractedFields.fullName?.trim();
    if (front != null && front.isNotEmpty) return front;
    final prof = _driverProfile.cnicFullName?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get savedFatherName {
    final front = cnicFrontDoc?.extractedFields.fatherName?.trim();
    if (front != null && front.isNotEmpty) return front;
    final prof = _driverProfile.cnicFatherName?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get savedExpiryDate {
    final front = cnicFrontDoc?.extractedFields.expiryDate?.trim();
    if (front != null && front.isNotEmpty) return front;
    final back = cnicBackDoc?.extractedFields.expiryDate?.trim();
    if (back != null && back.isNotEmpty) return back;
    final prof = _driverProfile.cnicExpiryDate?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get savedCnicFullName => savedFullName;
  String? get savedCnicFatherName => savedFatherName;

  String? get savedCnicGender {
    final front = cnicFrontDoc?.extractedFields.gender?.trim();
    if (front != null && front.isNotEmpty) return front.toLowerCase();
    final prof = _driverProfile.gender?.trim();
    return (prof != null && prof.isNotEmpty) ? prof.toLowerCase() : null;
  }

  String? get savedCnicDob {
    final front = cnicFrontDoc?.extractedFields.dateOfBirth?.trim();
    if (front != null && front.isNotEmpty) return front;
    final prof = _driverProfile.cnicDob?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get savedCnicExpiryDate {
    if (cnicFrontDoc?.extractedFields.isLifetime == true ||
        cnicBackDoc?.extractedFields.isLifetime == true) {
      return 'Lifetime';
    }
    return savedExpiryDate;
  }

  String? get savedCnicAddress => savedAddress;

  bool get hasAnyCnicData =>
      (savedCnicFullName?.isNotEmpty ?? false) ||
      (savedCnicFatherName?.isNotEmpty ?? false) ||
      (savedCnicNumber?.isNotEmpty ?? false) ||
      (savedCnicDob?.isNotEmpty ?? false) ||
      (savedCnicExpiryDate?.isNotEmpty ?? false) ||
      (savedCnicAddress?.isNotEmpty ?? false);

  String? get savedAddress {
    final back = cnicBackDoc?.extractedFields.address?.trim();
    if (back != null && back.isNotEmpty) return back;
    final prof = _driverProfile.cnicAddress?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  bool get cnicFrontVerified =>
      cnicFrontDoc?.isVerified == true ||
      _driverProfile.cnicFrontStatus?.toUpperCase() == 'VERIFIED';

  bool get cnicBackVerified =>
      cnicBackDoc?.isVerified == true ||
      _driverProfile.cnicBackStatus?.toUpperCase() == 'VERIFIED';

  bool get isCnicFrontVerified => cnicFrontVerified;

  bool get isCnicBackVerified => cnicBackVerified;

  bool get isCnicVerified =>
      (cnicFrontVerified && cnicBackVerified) ||
      _driverProfile.cnicStatus.toLowerCase() == 'verified' ||
      _driverProfile.isVerified ||
      (_cachedCnicVerifiedOnce &&
          _cachedCnicVerifiedUid == _driverProfile.userId &&
          _driverProfile.userId.isNotEmpty);

  Future<void> _hydrateCnicVerifiedOnceCache(String uid) async {
    if (uid.isEmpty) return;
    try {
      final cached = await _storageService.getBool('cnic_verified_once_$uid');
      if (cached == true &&
          (_cachedCnicVerifiedUid != uid || !_cachedCnicVerifiedOnce)) {
        _cachedCnicVerifiedUid = uid;
        _cachedCnicVerifiedOnce = true;
        notifyListeners();
      }
    } catch (_) {}
  }

  void _persistCnicVerifiedOnceIfNeeded() {
    final uid = _driverProfile.userId;
    if (uid.isEmpty) return;
    final verified = (cnicFrontVerified && cnicBackVerified) ||
        _driverProfile.cnicStatus.toLowerCase() == 'verified' ||
        _driverProfile.isVerified;
    if (verified) {
      _cachedCnicVerifiedUid = uid;
      _cachedCnicVerifiedOnce = true;
      unawaited(
        _storageService
            .setBool('cnic_verified_once_$uid', true)
            .catchError((Object _) => false),
      );
    }
  }

  bool get isLicenseVerified =>
      drivingLicenseDoc?.isVerified == true ||
      _driverProfile.licenseStatus == 'verified' ||
      _driverProfile.isVerified;

  bool get isVerifiedCaptain => isCnicVerified && isLicenseVerified;

  int get completedRidesCount => _driverProfile.totalRides;

  int get remainingGraceRides =>
      (kLicenseGraceMaxRides - completedRidesCount).clamp(0, kLicenseGraceMaxRides);

  int get remainingGraceDays {
    final started = _driverProfile.firstOnlineAt;
    if (started == null) return kLicenseGraceMaxDays;
    final elapsed = DateTime.now().difference(started).inDays;
    return (kLicenseGraceMaxDays - elapsed).clamp(0, kLicenseGraceMaxDays);
  }

  bool get isLicenseGraceExpired =>
      kEnableLicenseGracePeriod &&
      !isLicenseVerified &&
      (completedRidesCount >= kLicenseGraceMaxRides ||
          (_driverProfile.firstOnlineAt != null &&
              DateTime.now().difference(_driverProfile.firstOnlineAt!).inDays >=
                  kLicenseGraceMaxDays));

  String? get verifiedCnicNumber {
    for (final d in _documentsByType.values) {
      if ((d.type == DriverDocumentType.cnicFront ||
              d.type == DriverDocumentType.cnicBack) &&
          d.isVerified) {
        final raw = d.extractedFields.idNumber?.trim();
        if (raw != null && raw.isNotEmpty) return raw;
      }
    }
    final prof = _driverProfile.cnicNumber?.trim();
    return (prof != null && prof.isNotEmpty) ? prof : null;
  }

  String? get verifiedLicenseNumber {
    final lic = drivingLicenseDoc;
    if (lic != null && lic.isVerified) {
      final raw = lic.extractedFields.idNumber?.trim();
      if (raw != null && raw.isNotEmpty) return raw;
    }
    final prof = _driverProfile.licenseNumber.trim();
    return prof.isNotEmpty ? prof : null;
  }

  /// Human-readable breakdown of the two-tier verification & grace period.
  String get smartVerificationSummary {
    if (_driverProfile.isVerified || isVerifiedCaptain) {
      return 'Verified Captain — CNIC & Driving License Verified';
    }
    if (isCnicVerified && !isLicenseVerified) {
      return 'CNIC Verified • Add Driving License for Verified Captain Badge ($remainingGraceRides grace rides left)';
    }
    return 'CNIC Required to Go Online • Driving License Optional at Start';
  }

  /// Whether the driver's CNIC (Front & Back) and Driving License are verified.
  bool get hasPassedAiVerification {
    return (isCnicVerified && isLicenseVerified) || _driverProfile.isVerified;
  }

  /// Whether the driver has entered complete legal & visual vehicle information
  /// and passed official verification (if required) to safely receive ride requests.
  bool get canActAsDriver {
    return _driverProfile.vehicle.isConfigured &&
        (!AppConstants.kRequireDriverVerification ||
            _driverProfile.isVerified ||
            isCnicVerified);
  }

  /// Updates driver's vehicle legal and visual details and persists to Firestore.
  Future<bool> updateVehicleInfo(
    VehicleInfo vehicle, {
    String? licenseNumber,
  }) async {
    var uid = _driverProfile.userId;
    if (uid.isEmpty) {
      try {
        uid = FirebaseAuth.instance.currentUser?.uid ?? '';
      } catch (_) {}
    }

    _driverProfile = _driverProfile.copyWith(
      userId: uid.isNotEmpty ? uid : _driverProfile.userId,
      vehicle: vehicle,
      licenseNumber: licenseNumber ?? _driverProfile.licenseNumber,
    );
    notifyListeners();

    if (uid.isNotEmpty) {
      await _firestoreService.saveDriverProfile(_driverProfile);
      final synced = await _firestoreService.getDriverProfile(uid);
      if (synced != null) {
        _driverProfile = synced;
      }
      unawaited(_persistCockpitSnapshot(
        _driverProfile,
        explicitlyOffline: !_driverProfile.isOnline,
      ));
      notifyListeners();
    }
    return true;
  }

  bool _isWithinSessionProtectionWindow(String docCode, DriverDocumentModel? existing, DriverDocumentModel incoming) {
    if (existing == null || !existing.isVerified) return false;
    final verifiedAt = _sessionVerifiedAt[docCode];
    if (verifiedAt == null) return false;
    final withinWindow = DateTime.now().difference(verifiedAt) <= const Duration(seconds: 10);
    if (!withinWindow) return false;

    if (!incoming.isVerified) return true;
    if (incoming.updatedAt != null &&
        existing.updatedAt != null &&
        incoming.updatedAt!.isBefore(existing.updatedAt!)) {
      return true;
    }
    return false;
  }

  void watchDocuments(String driverId) {
    if (driverId.isEmpty || _isTestDocumentsOverride) return;
    _documentsSub?.cancel();
    _documentsSub = _firestoreService.streamDriverDocuments(driverId).listen((docs) {
      final now = DateTime.now();
      final incomingByCode = <String, DriverDocumentModel>{
        for (final d in docs) d.type.code: d,
      };

      // Monotonic merge: preserve recently verified local models against stale/empty snapshots
      final nextMap = <String, DriverDocumentModel>{};
      for (final entry in incomingByCode.entries) {
        final existing = _documentsByType[entry.key];
        if (_isWithinSessionProtectionWindow(entry.key, existing, entry.value)) {
          nextMap[entry.key] = existing!;
        } else {
          nextMap[entry.key] = entry.value;
        }
      }

      for (final entry in _documentsByType.entries) {
        if (!nextMap.containsKey(entry.key) && entry.value.isVerified) {
          final verifiedAt = _sessionVerifiedAt[entry.key];
          if (verifiedAt != null &&
              now.difference(verifiedAt) <= const Duration(seconds: 10)) {
            nextMap[entry.key] = entry.value;
          }
        }
      }

      _documentsByType
        ..clear()
        ..addAll(nextMap);

      if (_documentsByType.values.any((d) => d.isVerified) &&
          !_driverProfile.isVerified &&
          hasPassedAiVerification) {
        _driverProfile = _driverProfile.copyWith(isVerified: true);
      }
      if (cnicFrontVerified &&
          cnicBackVerified &&
          _driverProfile.cnicStatus != 'verified') {
        _driverProfile = _driverProfile.copyWith(
          cnicStatus: 'verified',
          cnicFrontStatus: 'VERIFIED',
          cnicBackStatus: 'VERIFIED',
        );
      }
      _persistCnicVerifiedOnceIfNeeded();
      notifyListeners();
    });

    _profileSub?.cancel();
    _profileSub = _firestoreService.streamDriverProfile(driverId).listen((profile) {
      if (profile == null) return;
      final hasRecentSessionVerify = _sessionVerifiedAt.values.any(
        (t) => DateTime.now().difference(t) <= const Duration(seconds: 10),
      );

      if (hasRecentSessionVerify) {
        _driverProfile = profile.copyWith(
          isVerified: profile.isVerified || _driverProfile.isVerified,
          cnicStatus: (profile.cnicStatus == 'verified' ||
                  _driverProfile.cnicStatus == 'verified')
              ? 'verified'
              : profile.cnicStatus,
          cnicNumber: (profile.cnicNumber != null && profile.cnicNumber!.isNotEmpty)
              ? profile.cnicNumber
              : _driverProfile.cnicNumber,
          cnicFullName: (profile.cnicFullName != null && profile.cnicFullName!.isNotEmpty)
              ? profile.cnicFullName
              : _driverProfile.cnicFullName,
          cnicFatherName: (profile.cnicFatherName != null && profile.cnicFatherName!.isNotEmpty)
              ? profile.cnicFatherName
              : _driverProfile.cnicFatherName,
          cnicDob: (profile.cnicDob != null && profile.cnicDob!.isNotEmpty)
              ? profile.cnicDob
              : _driverProfile.cnicDob,
          cnicExpiryDate: (profile.cnicExpiryDate != null && profile.cnicExpiryDate!.isNotEmpty)
              ? profile.cnicExpiryDate
              : _driverProfile.cnicExpiryDate,
          cnicAddress: (profile.cnicAddress != null && profile.cnicAddress!.isNotEmpty)
              ? profile.cnicAddress
              : _driverProfile.cnicAddress,
          cnicFrontUrl: (profile.cnicFrontUrl != null && profile.cnicFrontUrl!.isNotEmpty)
              ? profile.cnicFrontUrl
              : _driverProfile.cnicFrontUrl,
          cnicBackUrl: (profile.cnicBackUrl != null && profile.cnicBackUrl!.isNotEmpty)
              ? profile.cnicBackUrl
              : _driverProfile.cnicBackUrl,
          licenseNumber: profile.licenseNumber.isNotEmpty
              ? profile.licenseNumber
              : _driverProfile.licenseNumber,
        );
      } else {
        _driverProfile = profile;
      }
      _persistCnicVerifiedOnceIfNeeded();
      notifyListeners();
    });
  }

  Future<DriverDocumentModel?> uploadAndVerifyDocument({
    required DriverDocumentType type,
    required String imageBase64,
    Uint8List? rawBytes,
    String? imagePath,
    String? downloadUrl,
    String mimeType = 'image/jpeg',
    Map<String, String>? expectedData,
    bool? deviceSupportsOnDeviceMl,
    Map<String, dynamic>? onDeviceOcr,
    String? phoneNumber,
  }) async {
    final uid = _driverProfile.userId;
    if (uid.isEmpty) return null;

    _isUploadingDoc = true;
    _docError = null;
    _lastErrorWasOffline = false;
    notifyListeners();

    try {
      final doc = await _firestoreService.uploadAndVerifyDriverDocument(
        driverId: uid,
        type: type,
        imageBase64: imageBase64,
        rawBytes: rawBytes,
        imagePath: imagePath,
        downloadUrl: downloadUrl,
        mimeType: mimeType,
        expectedData: expectedData,
        deviceSupportsOnDeviceMl: deviceSupportsOnDeviceMl,
        onDeviceOcr: onDeviceOcr,
        phoneNumber: phoneNumber,
        expectedUid: uid,
      );

      _documentsByType[type.code] = doc;
      if (doc.isVerified) {
        _sessionVerifiedAt[type.code] = DateTime.now();
      }

      final extractedId = doc.extractedFields.idNumber?.trim();
      final isCnicSide = type == DriverDocumentType.cnicFront ||
          type == DriverDocumentType.cnicBack;
      final extractedCnic = isCnicSide ? extractedId : null;
      final extractedLic =
          type == DriverDocumentType.drivingLicense ? extractedId : null;

      _driverProfile = _driverProfile.copyWith(
        cnicStatus: isCnicVerified
            ? 'verified'
            : (isCnicSide && doc.isRejected
                ? 'rejected'
                : _driverProfile.cnicStatus),
        cnicFrontStatus: type == DriverDocumentType.cnicFront
            ? doc.status.code
            : _driverProfile.cnicFrontStatus,
        cnicBackStatus: type == DriverDocumentType.cnicBack
            ? doc.status.code
            : _driverProfile.cnicBackStatus,
        cnicNumber: (extractedCnic != null && extractedCnic.isNotEmpty)
            ? extractedCnic
            : _driverProfile.cnicNumber,
        cnicFullName: (type == DriverDocumentType.cnicFront &&
                doc.extractedFields.fullName != null &&
                doc.extractedFields.fullName!.trim().isNotEmpty)
            ? doc.extractedFields.fullName!.trim()
            : _driverProfile.cnicFullName,
        cnicFatherName: (type == DriverDocumentType.cnicFront &&
                doc.extractedFields.fatherName != null &&
                doc.extractedFields.fatherName!.trim().isNotEmpty)
            ? doc.extractedFields.fatherName!.trim()
            : _driverProfile.cnicFatherName,
        cnicDob: (type == DriverDocumentType.cnicFront &&
                doc.extractedFields.dateOfBirth != null &&
                doc.extractedFields.dateOfBirth!.trim().isNotEmpty)
            ? doc.extractedFields.dateOfBirth!.trim()
            : _driverProfile.cnicDob,
        cnicExpiryDate: (isCnicSide &&
                doc.extractedFields.expiryDate != null &&
                doc.extractedFields.expiryDate!.trim().isNotEmpty)
            ? doc.extractedFields.expiryDate!.trim()
            : _driverProfile.cnicExpiryDate,
        cnicAddress: (type == DriverDocumentType.cnicBack &&
                doc.extractedFields.address != null &&
                doc.extractedFields.address!.trim().isNotEmpty)
            ? doc.extractedFields.address!.trim()
            : _driverProfile.cnicAddress,
        cnicFrontUrl: (type == DriverDocumentType.cnicFront &&
                doc.downloadUrl != null &&
                doc.downloadUrl!.isNotEmpty)
            ? doc.downloadUrl
            : _driverProfile.cnicFrontUrl,
        cnicBackUrl: (type == DriverDocumentType.cnicBack &&
                doc.downloadUrl != null &&
                doc.downloadUrl!.isNotEmpty)
            ? doc.downloadUrl
            : _driverProfile.cnicBackUrl,
        licenseNumber: (extractedLic != null && extractedLic.isNotEmpty)
            ? extractedLic
            : _driverProfile.licenseNumber,
        isVerified: hasPassedAiVerification || _driverProfile.isVerified,
      );
      _persistCnicVerifiedOnceIfNeeded();

      // If this was a vehicle photo, also update local vehicle state
      final resolvedUrl = doc.downloadUrl ?? downloadUrl;
      if (resolvedUrl != null) {
        if (type == DriverDocumentType.vehicleFront) {
          _driverProfile = _driverProfile.copyWith(
            vehicle: _driverProfile.vehicle.copyWith(frontPhotoUrl: resolvedUrl),
          );
        } else if (type == DriverDocumentType.vehicleInterior) {
          _driverProfile = _driverProfile.copyWith(
            vehicle: _driverProfile.vehicle.copyWith(interiorPhotoUrl: resolvedUrl),
          );
        }
      }

      return doc;
    } catch (e) {
      _lastErrorWasOffline = NetworkConnectivityService.isNetworkException(e);
      _docError = _lastErrorWasOffline
          ? NetworkConnectivityService.toUserMessage(e)
          : 'Document verification failed: $e';
      return null;
    } finally {
      _isUploadingDoc = false;
      notifyListeners();
    }
  }

  Future<Map<String, dynamic>> saveEditedCnicDetails({
    String? fullName,
    String? fatherName,
    String? cnicNumber,
    String? gender,
    String? dateOfBirth,
    String? expiryDate,
    String? address,
  }) async {
    final uid = _driverProfile.userId;
    if (uid.isEmpty) {
      return {
        'success': false,
        'requiresAdminReview': false,
        'message': 'Driver profile is not loaded.',
      };
    }

    try {
      final res = await _firestoreService.saveEditedCnicDetails(
        driverId: uid,
        fullName: fullName,
        fatherName: fatherName,
        cnicNumber: cnicNumber,
        gender: gender,
        dateOfBirth: dateOfBirth,
        expiryDate: expiryDate,
        address: address,
      );

      final requiresReview = res['requiresAdminReview'] == true;
      final existingFront = cnicFrontDoc;
      if (existingFront != null) {
        final ef = existingFront.extractedFields;
        final updatedFront = existingFront.copyWith(
          status: requiresReview
              ? DocVerificationStatus.needsReview
              : existingFront.status,
          extractedFields: AiExtractedFields(
            fullName: (fullName != null && fullName.trim().isNotEmpty)
                ? fullName.trim()
                : ef.fullName,
            fatherName: (fatherName != null && fatherName.trim().isNotEmpty)
                ? fatherName.trim()
                : ef.fatherName,
            idNumber: (cnicNumber != null && cnicNumber.trim().isNotEmpty)
                ? cnicNumber.trim()
                : ef.idNumber,
            gender: (gender != null && gender.trim().isNotEmpty)
                ? gender.trim().toLowerCase()
                : ef.gender,
            dateOfBirth: (dateOfBirth != null && dateOfBirth.trim().isNotEmpty)
                ? dateOfBirth.trim()
                : ef.dateOfBirth,
            expiryDate: (expiryDate != null && expiryDate.trim().isNotEmpty)
                ? expiryDate.trim()
                : ef.expiryDate,
            isLifetime: ef.isLifetime,
            issueDate: ef.issueDate,
            presentAddress: (address != null && address.trim().isNotEmpty)
                ? address.trim()
                : ef.presentAddress,
            permanentAddress: (address != null && address.trim().isNotEmpty)
                ? address.trim()
                : ef.permanentAddress,
            vehiclePlate: ef.vehiclePlate,
          ),
          updatedAt: DateTime.now(),
        );
        _documentsByType[DriverDocumentType.cnicFront.code] = updatedFront;
        if (!requiresReview && updatedFront.isVerified) {
          _sessionVerifiedAt[DriverDocumentType.cnicFront.code] = DateTime.now();
        }
      }

      _driverProfile = _driverProfile.copyWith(
        cnicFullName: (fullName != null && fullName.trim().isNotEmpty)
            ? fullName.trim()
            : _driverProfile.cnicFullName,
        cnicFatherName: (fatherName != null && fatherName.trim().isNotEmpty)
            ? fatherName.trim()
            : _driverProfile.cnicFatherName,
        cnicNumber: (cnicNumber != null && cnicNumber.trim().isNotEmpty)
            ? cnicNumber.trim()
            : _driverProfile.cnicNumber,
        gender: (gender != null && gender.trim().isNotEmpty)
            ? gender.trim().toLowerCase()
            : _driverProfile.gender,
        cnicDob: (dateOfBirth != null && dateOfBirth.trim().isNotEmpty)
            ? dateOfBirth.trim()
            : _driverProfile.cnicDob,
        cnicExpiryDate: (expiryDate != null && expiryDate.trim().isNotEmpty)
            ? expiryDate.trim()
            : _driverProfile.cnicExpiryDate,
        cnicAddress: (address != null && address.trim().isNotEmpty)
            ? address.trim()
            : _driverProfile.cnicAddress,
        cnicStatus: requiresReview ? 'pending' : _driverProfile.cnicStatus,
        isVerified: requiresReview ? false : _driverProfile.isVerified,
      );
      notifyListeners();
      return res;
    } catch (e) {
      _lastErrorWasOffline = NetworkConnectivityService.isNetworkException(e);
      final msg = _lastErrorWasOffline
          ? NetworkConnectivityService.toUserMessage(e)
          : e.toString().replaceFirst('Exception: ', '');
      return {
        'success': false,
        'requiresAdminReview': false,
        'message': msg,
      };
    }
  }

  @override
  void dispose() {
    _documentsSub?.cancel();
    _profileSub?.cancel();
    _vehiclesSub?.cancel();
    super.dispose();
  }

  @visibleForTesting
  void setVehiclesForTesting(List<DriverVehicle> vehicles, {String? uid}) {
    _isTestDocumentsOverride = true;
    final resolvedUid = uid ?? (_driverProfile.userId.isNotEmpty ? _driverProfile.userId : 'test_uid');
    if (_driverProfile.userId.isEmpty) {
      _driverProfile = _driverProfile.copyWith(userId: resolvedUid);
    }
    _handleVehicleListUpdate(resolvedUid, vehicles);
  }

  @visibleForTesting
  void setDocumentsForTesting(List<DriverDocumentModel> docs) {
    _isTestDocumentsOverride = true;
    _documentsSub?.cancel();
    _profileSub?.cancel();
    _documentsByType
      ..clear()
      ..addEntries(docs.map((d) => MapEntry(d.type.code, d)));
    notifyListeners();
  }

  @visibleForTesting
  void setDriverProfileForTesting(DriverProfile profile) {
    _driverProfile = profile;
    notifyListeners();
  }
}
