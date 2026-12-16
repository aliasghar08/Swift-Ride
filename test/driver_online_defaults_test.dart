import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/driver_document_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/driver/widgets/cnic_required_dialog.dart';
import 'package:swiftride/presentation/driver/widgets/driver_status_credibility_dialog.dart';
import 'package:swiftride/presentation/view_models/driver_view_model.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';
import 'package:swiftride/services/native/native_storage_service.dart';

class FakeFirestoreDriverService implements FirestoreDriverService {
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
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Driver Online By Default & Persistence Tests', () {
    test('driver_explicitly_offline defaults to false', () async {
      final storage = NativeStorageService();
      await storage.remove('driver_explicitly_offline');
      final explicitlyOffline = await storage.getBool('driver_explicitly_offline') ?? false;
      expect(explicitlyOffline, isFalse);
    });

    test('checkAndAutoGoOnline keeps unverified driver offline without configured vehicle', () async {
      final storage = NativeStorageService();
      await storage.remove('driver_explicitly_offline');

      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_unverified').copyWith(
          isVerified: false,
        ),
      );

      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isFalse);
    });

    test('checkAndAutoGoOnline keeps unverified driver offline with configured vehicle when CNIC verification mandatory', () async {
      final storage = NativeStorageService();
      await storage.remove('driver_explicitly_offline');

      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_unverified_configured').copyWith(
          isVerified: false,
          cnicStatus: 'unverified',
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2022,
            plate: 'LEA-21-4567',
            color: 'White',
          ),
        ),
      );

      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isFalse);
    });

    test('checkAndAutoGoOnline transitions verified driver with configured vehicle online', () async {
      final storage = NativeStorageService();
      await storage.remove('driver_explicitly_offline');

      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_verified').copyWith(
          isVerified: true,
          cnicStatus: 'verified',
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2022,
            plate: 'LEA-21-4567',
            color: 'White',
          ),
        ),
      );

      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isTrue);

      final explicitlyOffline = await storage.getBool('driver_explicitly_offline');
      expect(explicitlyOffline, isFalse);
    });

    test('checkAndAutoGoOnline respects explicit offline toggle', () async {
      final storage = NativeStorageService();
      await storage.setBool('driver_explicitly_offline', true);

      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_offline').copyWith(
          isVerified: true,
          cnicStatus: 'verified',
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2022,
            plate: 'LEA-21-4567',
            color: 'White',
          ),
        ),
      );

      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isFalse);
    });

    testWidgets('DriverStatusCredibilityDialog (Turning ON) renders details and pops true on Got It', (tester) async {
      bool? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await DriverStatusCredibilityDialog.show(ctx, isGoingOnline: true);
                },
                child: const Text('Open ON Dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open ON Dialog'));
      await tester.pumpAndSettle();

      expect(find.text("You're Online & Ready for Offers"), findsOneWidget);
      expect(find.textContaining('Works Even When Closed'), findsOneWidget);
      expect(find.textContaining('Battery-Smart Standby'), findsOneWidget);
      expect(find.textContaining('98% Earnings Guarantee'), findsOneWidget);
      expect(find.textContaining('Full Control'), findsOneWidget);
      expect(find.byKey(const Key('driver_credibility_got_it_btn')), findsOneWidget);

      await tester.ensureVisible(find.byKey(const Key('driver_credibility_got_it_btn')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('driver_credibility_got_it_btn')));
      await tester.pumpAndSettle();

      expect(result, isTrue);
      expect(find.text("You're Online & Ready for Offers"), findsNothing);
    });

    testWidgets('DriverStatusCredibilityDialog (Turning OFF) pops false on Stay Online', (tester) async {
      bool? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await DriverStatusCredibilityDialog.show(ctx, isGoingOnline: false);
                },
                child: const Text('Open OFF Dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open OFF Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('Go Offline & Pause Offers?'), findsOneWidget);
      expect(find.textContaining('No Ride Alerts'), findsOneWidget);
      expect(find.textContaining('GPS Completely Stopped'), findsOneWidget);
      expect(find.textContaining('Manual Resume'), findsOneWidget);
      expect(find.byKey(const Key('driver_credibility_stay_online_btn')), findsOneWidget);
      expect(find.byKey(const Key('driver_credibility_confirm_offline_btn')), findsOneWidget);

      await tester.tap(find.byKey(const Key('driver_credibility_stay_online_btn')));
      await tester.pumpAndSettle();

      expect(result, isFalse);
      expect(find.text('Go Offline & Pause Offers?'), findsNothing);
    });

    testWidgets('DriverStatusCredibilityDialog (Turning OFF) pops true on Confirm Go Offline', (tester) async {
      bool? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  result = await DriverStatusCredibilityDialog.show(ctx, isGoingOnline: false);
                },
                child: const Text('Open OFF Dialog'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open OFF Dialog'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('driver_credibility_confirm_offline_btn')));
      await tester.pumpAndSettle();

      expect(result, isTrue);
      expect(find.text('Go Offline & Pause Offers?'), findsNothing);
    });

    test('Confirm Go Offline executes toggleOnline while Stay Online cancels', () async {
      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'driver_active').copyWith(
          isVerified: true,
          cnicStatus: 'verified',
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2022,
            plate: 'LEA-21-4567',
            color: 'White',
          ),
        ),
      );

      // 1. Go Online
      await viewModel.toggleOnline(driverProv: driverProv, locProv: locProv, online: true);
      expect(driverProv.isOnline, isTrue);

      // 2. Simulate Stay Online (result == false): toggleOnline is NOT called
      Future<void> handleUserOfflineConfirmation(bool confirmed) async {
        if (confirmed) {
          await viewModel.toggleOnline(driverProv: driverProv, locProv: locProv, online: false);
        }
      }

      await handleUserOfflineConfirmation(false);
      expect(driverProv.isOnline, isTrue); // Remained online!

      // 3. Simulate Confirm Go Offline (result == true): toggleOnline is called
      await handleUserOfflineConfirmation(true);
      expect(driverProv.isOnline, isFalse); // Successfully went offline!
    });

    test('Two-tier policy: CNIC-unverified driver is blocked from going online', () async {
      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_no_cnic').copyWith(
          cnicStatus: 'unverified',
          vehicle: const VehicleInfo(
            make: 'Suzuki',
            model: 'Alto',
            year: 2022,
            plate: 'JHG-2026',
            color: 'White',
          ),
        ),
      );

      final error = await viewModel.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );
      expect(error, isNotNull);
      expect(error, contains('CNIC'));
      expect(driverProv.isOnline, isFalse);
    });

    test('Two-tier policy: CNIC-verified driver without license can go online within 15-ride / 14-day grace period', () async {
      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_cnic_grace').copyWith(
          cnicStatus: 'verified',
          licenseStatus: 'unverified',
          totalRides: 4,
          firstOnlineAt: DateTime.now().subtract(const Duration(days: 3)),
          vehicle: const VehicleInfo(
            make: 'Suzuki',
            model: 'Alto',
            year: 2022,
            plate: 'JHG-2026',
            color: 'White',
          ),
        ),
      );

      expect(driverProv.isCnicVerified, isTrue);
      expect(driverProv.isLicenseVerified, isFalse);
      expect(driverProv.isLicenseGraceExpired, isFalse);
      expect(driverProv.remainingGraceRides, 11);

      final error = await viewModel.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );
      expect(error, isNull);
      expect(driverProv.isOnline, isTrue);
    });

    test('Two-tier policy: CNIC-verified driver without license is blocked after 15 rides or 14 days', () async {
      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      // Ride-count grace exhausted (15 rides)
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_grace_rides_expired').copyWith(
          cnicStatus: 'verified',
          licenseStatus: 'unverified',
          totalRides: 15,
          firstOnlineAt: DateTime.now().subtract(const Duration(days: 2)),
          vehicle: const VehicleInfo(
            make: 'Suzuki',
            model: 'Alto',
            year: 2022,
            plate: 'JHG-2026',
            color: 'White',
          ),
        ),
      );
      expect(driverProv.isLicenseGraceExpired, isTrue);
      final ridesError = await viewModel.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );
      expect(ridesError, contains('Driving License'));
      expect(driverProv.isOnline, isFalse);

      // Day-count grace exhausted (14 days)
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_grace_days_expired').copyWith(
          cnicStatus: 'verified',
          licenseStatus: 'unverified',
          totalRides: 1,
          firstOnlineAt: DateTime.now().subtract(const Duration(days: 15)),
          vehicle: const VehicleInfo(
            make: 'Suzuki',
            model: 'Alto',
            year: 2022,
            plate: 'JHG-2026',
            color: 'White',
          ),
        ),
      );
      expect(driverProv.isLicenseGraceExpired, isTrue);
      final daysError = await viewModel.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );
      expect(daysError, contains('Driving License'));
      expect(driverProv.isOnline, isFalse);
    });

    test('checkAndAutoGoOnline and toggleOnline succeed when CNIC_FRONT + CNIC_BACK are verified even if isVerified is false', () async {
      final viewModel = DriverViewModel();
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_cnic_only_auto').copyWith(
          isVerified: false,
          cnicStatus: 'pending',
          licenseStatus: 'unverified',
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'City',
            year: 2021,
            plate: 'LEA-21-1234',
            color: 'Silver',
          ),
        ),
      );
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
        ),
      ]);

      expect(driverProv.isCnicVerified, isTrue);
      expect(driverProv.driverProfile.isVerified, isFalse);

      await viewModel.checkAndAutoGoOnline(
        driverProv: driverProv,
        locProv: locProv,
      );
      expect(driverProv.isOnline, isTrue);
    });

    test('Manual-only offline persists per-UID flag and stays online until explicit toggleOnline(false)', () async {
      final storage = NativeStorageService();
      const uid = 'd_manual_offline_uid';
      await storage.remove('driver_explicitly_offline_$uid');
      await storage.remove('driver_explicitly_offline');

      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      final viewModel = DriverViewModel();
      final locProv = LocationProvider();

      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: uid).copyWith(
          isVerified: false,
          cnicStatus: 'verified',
          isOnline: false,
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'City',
            year: 2023,
            plate: 'LEA-23-7777',
            color: 'White',
          ),
        ),
      );

      // Default: not explicitly offline -> goes online automatically
      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isTrue);
      expect(await storage.getBool('driver_explicitly_offline_$uid'), isFalse);

      // Explicit toggle offline -> sets per-UID flag to true and stays offline on subsequent checks
      await viewModel.toggleOnline(driverProv: driverProv, locProv: locProv, online: false);
      expect(driverProv.isOnline, isFalse);
      expect(await storage.getBool('driver_explicitly_offline_$uid'), isTrue);

      await viewModel.checkAndAutoGoOnline(driverProv: driverProv, locProv: locProv);
      expect(driverProv.isOnline, isFalse);
    });

    test('ensureProfileHydrated resolves isCnicVerified from cnic_verified_once_<uid> cache', () async {
      final storage = NativeStorageService();
      const uid = 'd_cached_cnic_uid';
      await storage.setBool('cnic_verified_once_$uid', true);

      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: uid).copyWith(cnicStatus: 'unverified'),
      );

      expect(driverProv.isCnicVerified, isFalse);
      await driverProv.ensureProfileHydrated();
      expect(driverProv.isCnicVerified, isTrue);
    });

    testWidgets('CnicRequiredDialog auto-dismisses and invokes onAutoVerifiedProceed when isCnicVerified becomes true', (tester) async {
      final driverProv = DriverProvider(firestoreService: FakeFirestoreDriverService());
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_dialog_race').copyWith(cnicStatus: 'unverified'),
      );

      bool proceeded = false;
      await tester.pumpWidget(
        CustomChangeNotifierProvider<DriverProvider>(
          notifier: driverProv,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () => CnicRequiredDialog.show(
                    context,
                    cnicStatus: 'unverified',
                    onVerifyNow: () {},
                    onAutoVerifiedProceed: () => proceeded = true,
                  ),
                  child: const Text('Open Dialog'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Dialog'));
      await tester.pumpAndSettle();
      expect(find.text('One-Time CNIC Verification'), findsOneWidget);

      // Simulate late Firestore stream delivering verified CNIC status
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'd_dialog_race').copyWith(cnicStatus: 'verified'),
      );
      await tester.pumpAndSettle();

      expect(find.text('One-Time CNIC Verification'), findsNothing);
      expect(proceeded, isTrue);
    });
  });
}
