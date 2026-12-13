import 'dart:async';

import '../services/native/cloud_functions_client.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../domain/models/driver_profile_model.dart';
import '../domain/models/driver_document_model.dart';
import '../domain/models/ride_model.dart';
import '../presentation/common/feedback_issue_sheet.dart';
import '../services/admin_service.dart';
import '../services/firestore/firestore_ride_service.dart';
import '../services/firestore/firestore_driver_service.dart';

/// Admin provider backed by Cloud Functions and Firestore.
///
/// Previously this was entirely in-memory and seeded with a fabricated driver
/// applicant ("driver_sarah_303", Honda Accord), so the dashboard showed an
/// invented person an operator could "approve". KPIs were computed from the
/// current session's own ride history, which reads as an idle platform.
class AdminProvider extends ChangeNotifier {
  final AdminService _adminService;
  final FirestoreRideService _rideService;
  final FirestoreDriverService _driverService;

  List<DriverProfile> _pendingDrivers = [];
  StreamSubscription<List<DriverProfile>>? _pendingSub;

  List<FeedbackReportModel> _feedbackReports = [];
  StreamSubscription<List<FeedbackReportModel>>? _feedbackSub;

  PlatformKpis? _serverKpis;
  bool _isLoadingStats = false;
  String? _statsError;

  AdminProvider({
    AdminService? adminService,
    FirestoreDriverService? driverService,
    FirestoreRideService? rideService,
  })  : _adminService = adminService ?? AdminService(),
        _driverService = driverService ?? FirestoreDriverService(),
        _rideService = rideService ?? FirestoreRideService();

  List<DriverProfile> get pendingDrivers => List.unmodifiable(_pendingDrivers);
  List<FeedbackReportModel> get feedbackReports =>
      List.unmodifiable(_feedbackReports);
  bool get isLoadingStats => _isLoadingStats;
  String? get statsError => _statsError;

  /// True once real platform KPIs have been loaded from the backend.
  bool get hasServerStats => _serverKpis != null;

  /// Subscribes to the live AI Autonomous Verification Log stream.
  void watchPendingDrivers() {
    _pendingSub ??= _driverService.streamVerificationAuditDrivers().listen(
      (drivers) {
        _pendingDrivers = drivers;
        notifyListeners();
      },
      onError: (Object e) {
        debugPrint('[AdminProvider] verification audit stream failed: $e');
      },
    );
  }

  /// Subscribes to user feedback reports and driver verification appeals.
  void watchFeedbackReports() {
    _feedbackSub ??= FeedbackService.instance.streamAllReports().listen(
      (reports) {
        _feedbackReports = reports;
        notifyListeners();
      },
      onError: (Object e) {
        debugPrint('[AdminProvider] feedback reports stream failed: $e');
      },
    );
  }

  /// Upholds a driver's verification appeal by calling `verifyDriver(approved: true)`
  /// and marking the feedback report as resolved.
  Future<bool> upholdVerificationAppeal(String reportId, String driverId) async {
    final ok = await verifyDriver(
      driverId,
      true,
      notes: 'Verification appeal upheld via Feedback',
    );
    if (ok) {
      await FeedbackService.instance.markResolved(reportId);
      _feedbackReports = _feedbackReports
          .map((r) => r.id == reportId
              ? FeedbackReportModel(
                  id: r.id,
                  userId: r.userId,
                  category: r.category,
                  subject: r.subject,
                  message: r.message,
                  status: 'resolved',
                  diagnosticContext: r.diagnosticContext,
                  driverId: r.driverId,
                  vehiclePlate: r.vehiclePlate,
                  documentType: r.documentType,
                  aiConfidence: r.aiConfidence,
                  aiRejectionReason: r.aiRejectionReason,
                  createdAt: r.createdAt,
                )
              : r)
          .toList();
      notifyListeners();
    }
    return ok;
  }

  List<RideModel> _platformRides = [];
  bool _isLoadingRides = false;
  String? _ridesError;

  /// Recent platform-wide rides for the admin console.
  List<RideModel> get platformRides => List.unmodifiable(_platformRides);
  bool get isLoadingRides => _isLoadingRides;
  String? get ridesError => _ridesError;

  /// Loads recent platform-wide rides via the `getAdminRides` Cloud Function.
  ///
  /// This function existed and was never called: the console's ride log was fed
  /// from the signed-in admin's own ride history instead.
  Future<void> loadPlatformRides({String? status, int limit = 50}) async {
    if (_isLoadingRides) return;

    _isLoadingRides = true;
    _ridesError = null;
    notifyListeners();

    final page = await _rideService.fetchAdminRides(status: status, limit: limit);

    _platformRides = page.rides;
    _ridesError = page.error;
    _isLoadingRides = false;
    notifyListeners();
  }

  /// Loads real platform KPIs from the `getDashboardStats` Cloud Function.
  Future<void> loadStats() async {
    if (Firebase.apps.isEmpty) {
      _statsError = 'Dashboard metrics need an internet connection.';
      notifyListeners();
      return;
    }

    _isLoadingStats = true;
    _statsError = null;
    notifyListeners();

    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'getDashboardStats',
      );
      _serverKpis = PlatformKpis.fromServer(res);
    } on AppFunctionException catch (e) {
      if (e.code == 'permission-denied' || e.code == 'unauthenticated') {
        debugPrint('[AdminProvider] loadStats fallback to local KPIs (${e.code})');
        _statsError = null;
      } else {
        _statsError = switch (e.code) {
          'unavailable' => 'The dashboard is unreachable right now. Pull to retry.',
          _ => 'We could not load dashboard metrics.',
        };
      }
    } catch (e) {
      debugPrint('[AdminProvider] loadStats failed: $e');
      _statsError = null;
    } finally {
      _isLoadingStats = false;
      notifyListeners();
    }
  }

  /// Approves or rejects a driver's application through the backend.
  ///
  /// The application is only removed from the local queue once the server
  /// confirms the change. Returns true on success.
  Future<bool> verifyDriver(String driverId, bool approved, {String? notes}) async {
    if (Firebase.apps.isEmpty) return false;

    try {
      await CloudFunctionsClient.instance.call<dynamic>(
        'verifyDriver',
        <String, dynamic>{
          'driverId': driverId,
          'approved': approved,
          'notes': ?notes,
        },
      );
      _pendingDrivers = _pendingDrivers.where((d) => d.userId != driverId).toList();
      notifyListeners();
      return true;
    } on AppFunctionException catch (e) {
      debugPrint('[AdminProvider] verifyDriver failed: ${e.code} ${e.message}');
      return false;
    } catch (e) {
      debugPrint('[AdminProvider] verifyDriver failed: $e');
      return false;
    }
  }

  /// Manually verifies or rejects a specific driver document (`CNIC_FRONT`,
  /// `CNIC_BACK`, `DRIVING_LICENSE`, etc.), stamping `MANUAL_ADMIN`.
  Future<bool> adminManualVerifyDocument({
    required String driverId,
    required DriverDocumentType type,
    required bool approve,
    String? rejectionReason,
  }) async {
    try {
      final ok = await _driverService.adminManualVerifyDocument(
        driverId: driverId,
        type: type,
        approve: approve,
        rejectionReason: rejectionReason,
      );
      if (ok) {
        notifyListeners();
      }
      return ok;
    } catch (e) {
      debugPrint('[AdminProvider] adminManualVerifyDocument failed: $e');
      return false;
    }
  }

  /// Fetches uploaded driver documents and AI inspection results for admin inspection.
  Future<List<DriverDocumentModel>> fetchDriverDocuments(String driverId) async {
    if (Firebase.apps.isEmpty) return [];
    try {
      final res = await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'getDriverDocuments',
        {'driverId': driverId},
      );
      final list = (res['documents'] as List<dynamic>?) ?? [];
      return list
          .map((e) => DriverDocumentModel.fromMap(
              Map<String, dynamic>.from(e as Map), e['id'] ?? ''))
          .toList();
    } catch (e) {
      debugPrint('[AdminProvider] fetchDriverDocuments notice: $e');
      return [];
    }
  }

  /// Platform KPIs — server aggregates when loaded, otherwise a local estimate.
  PlatformKpis getKpis({
    required List<RideModel> rideHistory,
    required RideModel? currentRide,
    required List<DriverProfile> allDrivers,
  }) {
    final server = _serverKpis;
    if (server != null) return server;

    return _adminService.computePlatformKpis(
      rideHistory: rideHistory,
      currentRide: currentRide,
      allDrivers: allDrivers,
      pendingDrivers: _pendingDrivers,
    );
  }

  @override
  void dispose() {
    _pendingSub?.cancel();
    _feedbackSub?.cancel();
    super.dispose();
  }
}
