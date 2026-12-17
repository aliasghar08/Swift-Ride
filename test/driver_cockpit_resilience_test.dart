import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/utils/error_log_redactor.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/core/theme/app_theme.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/driver_vehicle_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/common/in_scaffold_error_log_banner.dart';
import 'package:swiftride/presentation/driver/driver_dashboard_screen.dart';
import 'package:swiftride/services/native/native_map_view.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/driver_service.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';
import 'package:swiftride/services/native/native_location_service.dart';
import 'package:swiftride/services/native/native_storage_service.dart';

class _FakeNativeLocationService extends NativeLocationService {
  Map<String, dynamic>? onlineState;

  @override
  Future<Map<String, dynamic>?> getDriverOnlineState() async => onlineState;
}

class _SlowFakeFirestoreDriverService extends Fake implements FirestoreDriverService {
  int setActiveVehicleCalls = 0;

  @override
  Future<DriverProfile?> getDriverProfile(String driverId) async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return null;
  }

  @override
  Future<String?> setOnline({
    required bool isOnline,
    double? latitude,
    double? longitude,
    bool? femalePassengersOnly,
  }) async {
    return null;
  }

  @override
  Future<void> setActiveVehicle(String uid, String vehicleId) async {
    setActiveVehicleCalls++;
  }
}

void main() {
  test('hydrates ONLINE + bike summary immediately per-UID and respects native Go Offline', () async {
    final storage = NativeStorageService();
    await storage.clear();

    const uidA = 'driver_uid_a';
    const uidB = 'driver_uid_b';
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await storage.setString(
      DriverProvider.cockpitSnapshotKey(uidA),
      jsonEncode({
        'isOnline': true,
        'explicitlyOffline': false,
        'activeVehicleId': 'legacy_JGB292',
        'vehicleType': 'bike',
        'vehicleLabel': 'Honda CD 70',
        'vehiclePlate': 'JGB-292',
        'updatedAtMs': nowMs,
      }),
    );

    final nativeLoc = _FakeNativeLocationService();
    final provider = DriverProvider(
      driverService: DriverService(),
      firestoreService: _SlowFakeFirestoreDriverService(),
      storageService: storage,
      nativeLocationService: nativeLoc,
    );

    await provider.hydrateCockpitSnapshot(uidA);
    expect(provider.isOnline, isTrue);
    expect(provider.isSyncingOnlineState, isTrue);
    expect(provider.driverProfile.vehicle.type, 'bike');
    expect(provider.driverProfile.vehicle.plate, 'JGB-292');
    expect(provider.driverProfile.activeVehicleId, 'legacy_JGB292');

    // Account switch to UID B must not leak UID A's ONLINE state
    await provider.hydrateCockpitSnapshot(uidB);
    expect(provider.isOnline, isFalse);
    expect(provider.driverProfile.vehicle.plate, isEmpty);

    // Re-hydrate UID A and simulate Android notification "Go Offline" with newer timestamp
    await provider.hydrateCockpitSnapshot(uidA);
    expect(provider.isOnline, isTrue);
    nativeLoc.onlineState = {
      'isOnline': false,
      'driverUid': uidA,
      'updatedAtMs': nowMs + 5000,
    };
    await provider.reconcileNativeOnlineStateOnResume();
    expect(provider.isOnline, isFalse);
    expect(provider.isSyncingOnlineState, isFalse);
  });

  testWidgets('InScaffoldErrorLogBanner shows Open My Garage button on NO_VEHICLE_CONFIGURED without overflow on 360x800',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);

    var garageOpened = false;
    final entry = RideErrorLogEntry(
      timestamp: DateTime(2026, 12, 17, 22, 0),
      action: 'acceptRideAtomically',
      code: 'failed-precondition',
      message: 'NO_VEHICLE_CONFIGURED: Please select an active vehicle in My Garage before submitting offers.',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Stack(
            children: [
              Positioned(
                top: 74,
                left: 16,
                right: 16,
                child: InScaffoldErrorLogBanner(
                  entries: [entry],
                  onClear: () {},
                  onOpenGarage: () => garageOpened = true,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('Open My Garage'), findsOneWidget);
    await tester.tap(find.text('Open My Garage'));
    await tester.pump();
    expect(garageOpened, isTrue);
    expect(tester.takeException(), isNull);
  });

  test('DriverProvider auto-selects sole vehicle without looping', () async {
    final storage = NativeStorageService();
    await storage.clear();
    final fakeFs = _SlowFakeFirestoreDriverService();
    final provider = DriverProvider(
      driverService: DriverService(),
      firestoreService: fakeFs,
      storageService: storage,
      nativeLocationService: _FakeNativeLocationService(),
    );

    const sole = DriverVehicle(
      id: 'legacy_JGB292',
      vehicleType: VehicleType.bike,
      makeModel: 'Honda CD 70',
      plateNumber: 'JGB-292',
      color: 'Blue',
      year: 1997,
      hasAc: false,
      seats: 1,
      isActive: false,
    );

    provider.setVehiclesForTesting([sole], uid: '3TREASA09JOpC5AVwv0M35mDDtB3');
    await Future<void>.delayed(Duration.zero);

    expect(provider.hasSingleVehicle, isTrue);
    expect(provider.activeVehicle?.id, 'legacy_JGB292');
    expect(provider.driverProfile.activeVehicleId, 'legacy_JGB292');
    expect(provider.driverProfile.acceptsStandardCarRides, isFalse);
    expect(fakeFs.setActiveVehicleCalls, 1);

    // Re-emitting the same sole vehicle must not trigger another setActiveVehicle call
    provider.setVehiclesForTesting([sole], uid: '3TREASA09JOpC5AVwv0M35mDDtB3');
    await Future<void>.delayed(Duration.zero);
    expect(fakeFs.setActiveVehicleCalls, 1);
  });

  for (final size in const [Size(320, 568), Size(360, 800)]) {
    for (final brightness in const [Brightness.dark, Brightness.light]) {
      testWidgets(
        'DriverDashboardScreen renders 4 tabs, always-visible single-vehicle card, and zero NativePlatformMap on ${size.width.toInt()}x${size.height.toInt()} (${brightness.name})',
        (tester) async {
          tester.view.physicalSize = size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);

          final storage = NativeStorageService();
          await storage.clear();
          final provider = DriverProvider(
            driverService: DriverService(),
            firestoreService: _SlowFakeFirestoreDriverService(),
            storageService: storage,
            nativeLocationService: _FakeNativeLocationService(),
          );
          const soleBike = DriverVehicle(
            id: 'legacy_JGB292',
            vehicleType: VehicleType.bike,
            makeModel: 'Honda CD 70',
            plateNumber: 'JGB-292',
            color: 'Blue',
            year: 1997,
            hasAc: false,
            seats: 1,
            isActive: true,
          );
          provider.setVehiclesForTesting([soleBike], uid: '3TREASA09JOpC5AVwv0M35mDDtB3');

          await tester.pumpWidget(
            MaterialApp(
              theme: brightness == Brightness.dark ? AppTheme.darkTheme : AppTheme.lightTheme,
              home: CustomChangeNotifierProvider<DriverProvider>(
                notifier: provider,
                child: const Scaffold(
                  body: DriverDashboardScreen(),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // Zero NativePlatformMapView widgets
          expect(find.byType(NativePlatformMapView), findsNothing);

          // Overview tab shows always-visible single-vehicle selector card
          expect(find.text('Active • Auto-selected (only vehicle in garage)'), findsOneWidget);
          expect(find.text('Honda CD 70 (1997)'), findsWidgets);
          expect(find.text('JGB-292'), findsWidgets);
          expect(find.text('1 Passenger Seat'), findsWidgets);
          expect(find.text('No AC'), findsWidgets);
          expect(find.text('Bike / Moto'), findsWidgets);

          // Switch to Garage tab
          await tester.tap(find.text('Garage'));
          await tester.pumpAndSettle();
          expect(find.text('My Garage (1 of 5 vehicles)'), findsOneWidget);
          expect(find.text('Active • Auto-selected'), findsOneWidget);
          expect(find.text('Honda CD 70 (1997)'), findsWidgets);

          // Switch to Earnings tab
          await tester.tap(find.text('Earnings'));
          await tester.pumpAndSettle();
          expect(find.text('Balance & Payouts'), findsOneWidget);

          // Switch to Account tab
          await tester.tap(find.text('Account'));
          await tester.pumpAndSettle();
          expect(find.text('Verification & Documents'), findsOneWidget);

          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
