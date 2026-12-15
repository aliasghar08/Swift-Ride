import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/constants/app_constants.dart';
import 'package:swiftride/core/utils/cnic_validator.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/driver_vehicle_model.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/driver/widgets/cnic_required_dialog.dart';
import 'package:swiftride/presentation/driver/widgets/vehicle_garage_sheet.dart';
import 'package:swiftride/presentation/view_models/driver_view_model.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';
import 'package:swiftride/services/ml/cloud_document_scanner_service.dart';

void main() {
  group('CnicValidator', () {
    test('formats 13 raw digits into XXXXX-XXXXXXX-X', () {
      expect(CnicValidator.format('3320212345671'), '33202-1234567-1');
      expect(CnicValidator.normalize('3320212345671'), '33202-1234567-1');
      expect(CnicValidator.validate('33202-1234567-1'), isNull);
    });

    test('rejects dummy, repeated, and malformed CNICs', () {
      expect(CnicValidator.normalize('00000-0000000-0'), isNull);
      expect(CnicValidator.normalize('11111-1111111-1'), isNull);
      expect(CnicValidator.normalize('12345-1234567-1'), isNull);
      expect(CnicValidator.normalize('2222222222222'), isNull);
      expect(CnicValidator.validate('12345'), isNotNull);
      expect(CnicValidator.validate('00000-0000000-0'), isNotNull);
    });
  });

  group('CloudDocumentExtractionResult', () {
    test('maps structured Gemini extraction payload cleanly', () {
      final result = CloudDocumentExtractionResult.fromMap({
        'docType': 'cnic_front',
        'extractedFields': {
          'cnicNumber': '33202-1234567-1',
          'fullName': 'Ali Raza',
          'expiryDate': '2030-05-01',
        },
        'fieldConfidence': {
          'cnicNumber': 0.96,
          'fullName': 0.92,
        },
        'confidence': 0.94,
        'isPhysicalCard': true,
        'isExpired': false,
        'qualityWarning': null,
      });

      expect(result.docType, 'cnic_front');
      expect(result.extractedFields['cnicNumber'], '33202-1234567-1');
      expect(result.fieldConfidence['cnicNumber'], 0.96);
      expect(result.isPhysicalCard, isTrue);
      expect(result.isExpired, isFalse);
    });
  });

  group('Mandatory CNIC Verification Gate', () {
    test('kRequireDriverVerification is enabled', () {
      expect(AppConstants.kRequireDriverVerification, isTrue);
    });

    test('DriverViewModel.toggleOnline blocks unverified CNIC drivers', () async {
      final driverProv = DriverProvider();
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'drv_1').copyWith(
          cnicStatus: 'unverified',
          isVerified: false,
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2021,
            plate: 'LEA-2021',
            color: 'White',
          ),
        ),
      );
      final locProv = LocationProvider();
      final vm = DriverViewModel();

      final error = await vm.toggleOnline(
        driverProv: driverProv,
        locProv: locProv,
        online: true,
      );

      expect(error, isNotNull);
      expect(error, contains('CNIC'));
      expect(driverProv.isOnline, isFalse);
    });

    testWidgets('CnicRequiredDialog renders 3-step guide and triggers Verify CTA',
        (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CnicRequiredDialog(
              cnicStatus: 'unverified',
              onVerifyNow: () => tapped = true,
            ),
          ),
        ),
      );

      expect(find.text('One-Time CNIC Verification'), findsOneWidget);
      expect(find.text('Upload Clear Front & Back'), findsOneWidget);
      expect(find.text('Instant AI Extraction'), findsOneWidget);
      expect(find.text('Verified Once & Unlocked'), findsOneWidget);

      await tester.tap(find.text('Verify CNIC Now'));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
    });
  });

  group('Multi-Vehicle My Garage', () {
    test('adding and switching vehicles mirrors active specs onto DriverProfile',
        () async {
      final service = FirestoreDriverService();
      const uid = 'driver_garage_test';

      await service.saveDriverProfile(
        DriverProfile.empty(userId: uid).copyWith(
          cnicStatus: 'verified',
          isVerified: true,
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'Civic',
            year: 2020,
            plate: 'ICT-100',
            color: 'Black',
          ),
        ),
      );

      final v1Id = await service.addDriverVehicle(
        uid,
        const DriverVehicle(
          id: '',
          vehicleType: VehicleType.car,
          makeModel: 'Toyota Corolla',
          plateNumber: 'LEA-2021',
          color: 'White',
          year: 2021,
          hasAc: true,
          seats: 4,
        ),
      );

      final v2Id = await service.addDriverVehicle(
        uid,
        const DriverVehicle(
          id: '',
          vehicleType: VehicleType.sevenSeater,
          makeModel: 'Suzuki APV',
          plateNumber: 'LHR-8899',
          color: 'Silver',
          year: 2022,
          hasAc: true,
          seats: 6,
        ),
      );

      expect(v1Id, isNotEmpty);
      expect(v2Id, isNotEmpty);

      await service.setActiveVehicle(uid, v2Id);
      final updated = await service.getDriverProfile(uid);
      expect(updated, isNotNull);
      expect(updated!.activeVehicleId, v2Id);
      expect(updated.vehicle.type, 'sevenSeater');
      expect(updated.vehicle.plate, 'LHR-8899');
      expect(updated.vehicle.seats, 6);
    });

    testWidgets('VehicleGarageSheet locks switching during active ride',
        (tester) async {
      final service = FirestoreDriverService();
      const uid = 'driver_sheet_lock';

      await service.addDriverVehicle(
        uid,
        const DriverVehicle(
          id: 'v1',
          vehicleType: VehicleType.car,
          makeModel: 'Toyota Corolla',
          plateNumber: 'LEA-4455',
          color: 'White',
          year: 2021,
          hasAc: true,
          seats: 4,
        ),
      );
      await service.addDriverVehicle(
        uid,
        const DriverVehicle(
          id: 'v2',
          vehicleType: VehicleType.bike,
          makeModel: 'Honda CD70',
          plateNumber: 'JHG-778',
          color: 'Red',
          year: 2023,
          hasAc: false,
          seats: 1,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VehicleGarageSheet(
              driverId: uid,
              hasActiveRide: true,
              isOnline: true,
              driverService: service,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Finish your active ride before switching vehicles.'),
        findsOneWidget,
      );
      expect(find.text('Toyota Corolla (2021)'), findsOneWidget);
      expect(find.text('Honda CD70 (2023)'), findsOneWidget);

      final useButton = tester.widget<ElevatedButton>(
        find.widgetWithText(ElevatedButton, 'Use This Vehicle'),
      );
      expect(useButton.onPressed, isNull);
    });
  });
}
