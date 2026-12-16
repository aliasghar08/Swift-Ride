import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:swiftride/services/ml/on_device_cnic_ocr_service.dart';

import 'package:swiftride/core/network/network_connectivity_service.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/presentation/common/ai_consent_dialog.dart'
    as ai_consent;
import 'package:swiftride/services/native/native_media_service.dart';
import 'package:swiftride/core/utils/vehicle_validator.dart';
import 'package:swiftride/domain/models/driver_document_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/ride_offer_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/common/feedback_issue_sheet.dart';
import 'package:swiftride/presentation/driver/driver_verification_screen.dart';
import 'package:swiftride/presentation/driver/widgets/cnic_required_dialog.dart';
import 'package:swiftride/providers/admin_provider.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';

void main() {
  group('Driver Document Domain & Model Tests', () {
    test('DriverDocumentType mappings and serialization', () {
      expect(DriverDocumentType.cnicFront.code, 'CNIC_FRONT');
      expect(DriverDocumentType.cnicBack.code, 'CNIC_BACK');
      expect(DriverDocumentType.drivingLicense.code, 'DRIVING_LICENSE');
      expect(DriverDocumentType.vehicleRegistration.code, 'VEHICLE_REGISTRATION');
      expect(DriverDocumentType.vehicleFront.code, 'VEHICLE_FRONT');
      expect(DriverDocumentType.vehicleInterior.code, 'VEHICLE_INTERIOR');

      expect(DriverDocumentTypeX.fromCode('CNIC_FRONT'), DriverDocumentType.cnicFront);
      expect(DriverDocumentTypeX.fromCode('cnic_back'), DriverDocumentType.cnicBack);
      expect(DriverDocumentTypeX.fromCode('DRIVING_LICENSE'), DriverDocumentType.drivingLicense);
      expect(DriverDocumentTypeX.fromCode('VEHICLE_REGISTRATION'), DriverDocumentType.vehicleRegistration);
      expect(DriverDocumentTypeX.fromCode('VEHICLE_FRONT'), DriverDocumentType.vehicleFront);
      expect(DriverDocumentTypeX.fromCode('VEHICLE_INTERIOR'), DriverDocumentType.vehicleInterior);
      expect(DriverDocumentTypeX.fromCode('UNKNOWN'), DriverDocumentType.cnicFront);
    });

    test('VehicleInfo.isConfigured checks for non-placeholder legal details', () {
      const placeholderVehicle = VehicleInfo(
        make: '',
        model: '',
        year: 0,
        plate: '',
        color: '',
      );
      expect(placeholderVehicle.isConfigured, isFalse);

      const defaultPlaceholder = VehicleInfo(
        make: 'Toyota',
        model: 'Camry',
        year: 2022,
        plate: 'SWIFT-101',
        color: 'Silver',
      );
      expect(defaultPlaceholder.isConfigured, isFalse);

      const configuredVehicle = VehicleInfo(
        make: 'Suzuki',
        model: 'Alto',
        year: 2021,
        plate: 'LEA-21-4567',
        color: 'White',
      );
      expect(configuredVehicle.isConfigured, isTrue);
    });

    test('DocVerificationStatus mappings', () {
      expect(DocVerificationStatus.pending.code, 'PENDING');
      expect(DocVerificationStatus.verifying.code, 'VERIFYING');
      expect(DocVerificationStatus.verified.code, 'VERIFIED');
      expect(DocVerificationStatus.needsReview.code, 'NEEDS_REVIEW');
      expect(DocVerificationStatus.rejected.code, 'REJECTED');

      expect(DocVerificationStatusX.fromCode('VERIFIED'), DocVerificationStatus.verified);
      expect(DocVerificationStatusX.fromCode('NEEDS_REVIEW'), DocVerificationStatus.needsReview);
      expect(DocVerificationStatusX.fromCode('REJECTED'), DocVerificationStatus.rejected);
      expect(DocVerificationStatusX.fromCode('INVALID'), DocVerificationStatus.pending);
    });

    test('AiExtractedFields serialization and hasAnyField getter', () {
      const emptyFields = AiExtractedFields();
      expect(emptyFields.hasAnyField, isFalse);

      const fields = AiExtractedFields(
        fullName: 'Muhammad Ali',
        idNumber: '35201-1234567-1',
        expiryDate: '2028-12-31',
        issueDate: '2018-12-31',
        vehiclePlate: 'LEA-24-1234',
      );
      expect(fields.hasAnyField, isTrue);

      final map = fields.toMap();
      expect(map['fullName'], 'Muhammad Ali');
      expect(map['idNumber'], '35201-1234567-1');

      final deserialized = AiExtractedFields.fromMap(map);
      expect(deserialized.fullName, 'Muhammad Ali');
      expect(deserialized.idNumber, '35201-1234567-1');
      expect(deserialized.expiryDate, '2028-12-31');
    });

    test('DriverDocumentModel serialization from and to map', () {
      final doc = DriverDocumentModel(
        id: 'CNIC_FRONT',
        type: DriverDocumentType.cnicFront,
        status: DocVerificationStatus.verified,
        confidence: 0.95,
        summary: 'CNIC matches Pakistani standard NADRA format.',
        extractedFields: const AiExtractedFields(
          fullName: 'Ali Asghar',
          idNumber: '35202-9876543-1',
        ),
        issues: const [],
      );

      final map = doc.toMap();
      expect(map['documentType'], 'CNIC_FRONT');
      expect(map['status'], 'VERIFIED');
      expect(map['confidence'], 0.95);
      expect(map['isVerified'], isTrue);

      final deserialized = DriverDocumentModel.fromMap(map, 'CNIC_FRONT');
      expect(deserialized.type, DriverDocumentType.cnicFront);
      expect(deserialized.status, DocVerificationStatus.verified);
      expect(deserialized.confidence, 0.95);
      expect(deserialized.extractedFields.fullName, 'Ali Asghar');
      expect(deserialized.extractedFields.idNumber, '35202-9876543-1');
    });
  });

  group('DriverProvider AI Verification Evaluation Tests', () {
    test('hasPassedAiVerification requires CNIC front and Driving license verified >= 0.80', () {
      final driverProv = DriverProvider();

      // Initially no documents -> false
      expect(driverProv.hasPassedAiVerification, isFalse);

      // Only CNIC Front verified -> still false (license needed)
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.92,
        ),
      ]);
      expect(driverProv.hasPassedAiVerification, isFalse);

      // CNIC Front (0.92) + License flagged for review (0.65) -> false
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.92,
        ),
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.needsReview,
          confidence: 0.65,
        ),
      ]);
      expect(driverProv.hasPassedAiVerification, isFalse);

      // CNIC Front and Driving License without Vehicle Registration -> still false
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.92,
        ),
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.verified,
          confidence: 0.88,
        ),
      ]);
      expect(driverProv.hasPassedAiVerification, isFalse);

      // CNIC Front, CNIC Back, and Driving License all verified -> true (Vehicle Registration not required)
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.92,
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.91,
        ),
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.verified,
          confidence: 0.88,
        ),
      ]);
      expect(driverProv.hasPassedAiVerification, isTrue);

      // canActAsDriver requires both verified documents AND configured vehicle
      expect(driverProv.canActAsDriver, isFalse);

      driverProv.setDriverProfileForTesting(
        driverProv.driverProfile.copyWith(
          vehicle: const VehicleInfo(
            make: 'Toyota',
            model: 'Corolla',
            year: 2022,
            plate: 'ICT-22-999',
            color: 'White',
          ),
        ),
      );
      expect(driverProv.canActAsDriver, isTrue);
    });
  });

  group('DriverVerificationScreen Widget Rendering Tests', () {
    testWidgets('Renders DriverVerificationScreen header, vehicle details card, and all document cards', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'test_driver_101',
          phone: '+923001234567',
          fullName: 'Test Driver',
          role: UserRole.driver,
          rating: 5.0,
          totalRides: 0,
          createdAt: DateTime.now(),
        ),
        initialRole: UserRole.driver,
      );

      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'test_driver_101'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Check header and titles
      expect(find.text('Driver Verification'), findsOneWidget);
      expect(
        find.text('CNIC Required to Go Online • Driving License Optional at Start'),
        findsOneWidget,
      );
      expect(find.text('Step 1: Vehicle Details — Required to Go Online'), findsOneWidget);
      expect(find.text('Identity & Captain Verification'), findsOneWidget);

      // Check vehicle details fields & save button
      expect(find.text('Save Vehicle Details'), findsOneWidget);
      expect(find.text('Vehicle Make'), findsOneWidget);
      expect(find.text('Vehicle Model'), findsOneWidget);
      expect(find.text('Registration Plate #'), findsOneWidget);

      // Check simplified CNIC + Driving License sections (no Vehicle Registration)
      expect(find.text('1. Pakistani CNIC (Front & Back)'), findsOneWidget);
      expect(find.text('2. Driving License'), findsOneWidget);
      expect(find.text('CNIC (Front)'), findsOneWidget);
      expect(find.text('CNIC (Back)'), findsOneWidget);
      expect(find.text('Driving License'), findsNWidgets(2));
      expect(find.text('Vehicle Registration'), findsNothing);
      expect(find.text('Vehicle Front (Plate Visible)'), findsNothing);
      expect(find.text('Vehicle Interior (Cabin & Seats)'), findsNothing);

      // Check action buttons exist
      expect(find.text('Camera'), findsWidgets);
      expect(find.text('Gallery'), findsWidgets);
    });

    test('VehicleValidator.validateLicenseNumber blocks gibberish like UFJFJFJ', () {
      expect(VehicleValidator.validateLicenseNumber('UFJFJFJ'), isNotNull);
      expect(VehicleValidator.validateLicenseNumber('AAAAAA'), isNotNull);
      expect(VehicleValidator.validateLicenseNumber('PK-DL-12345'), isNull);
    });

    test('DriverProfile.fromMap parses autonomous AI verification audit fields', () {
      final profile = DriverProfile.fromMap({
        'userId': 'cap_1',
        'licenseNumber': 'PK-DL-12345',
        'isVerified': true,
        'verificationStatus': 'VERIFIED',
        'verificationMode': 'AUTONOMOUS_AI',
        'aiConfidence': 0.96,
        'rejectionReason': null,
      });
      expect(profile.isVerified, isTrue);
      expect(profile.verificationStatus, 'VERIFIED');
      expect(profile.verificationMode, 'AUTONOMOUS_AI');
      expect(profile.aiConfidence, 0.96);
      expect(profile.rejectionReason, isNull);
    });

    testWidgets('Rejected document shows Re-Scan Document and opens pre-filled Appeal via Feedback', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'cap_appeal_1',
          phone: '+923001234567',
          fullName: 'Bilal Captain',
          role: UserRole.driver,
          createdAt: DateTime.now(),
        ),
        initialRole: UserRole.driver,
      );
      final driverProv = DriverProvider();
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.rejected,
          confidence: 0.62,
          summary: 'Glare obscured license number.',
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.rejected,
          confidence: 0.62,
          summary: 'Glare obscured license number.',
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Re-Scan Document'), findsOneWidget);
      expect(find.text('Appeal via Feedback'), findsOneWidget);
      expect(find.text('Glare obscured license number.'), findsOneWidget);

      await tester.ensureVisible(find.text('Appeal via Feedback'));
      await tester.tap(find.text('Appeal via Feedback'));
      await tester.pumpAndSettle();

      expect(find.text('Appeal Verification Decision'), findsOneWidget);
      expect(find.text('Driver Verification Appeal — Driving License'), findsOneWidget);
      expect(find.textContaining('Driver UID: cap_appeal_1'), findsOneWidget);
      expect(find.textContaining('AI Rejection Reason: Glare obscured license number.'), findsOneWidget);
    });

    test('FeedbackService submits Verification Appeal and marks resolved in memory', () async {
      final report = await FeedbackService.instance.submitReport(
        userId: 'cap_1',
        category: 'Verification Appeal',
        subject: 'Driver Verification Appeal — CNIC (Front)',
        message: 'Original card photo, please review.',
        driverId: 'cap_1',
        vehiclePlate: 'LEA-2021',
        documentType: 'CNIC_FRONT',
        aiConfidence: 0.74,
        aiRejectionReason: 'Glare detected',
      );
      expect(report.isVerificationAppeal, isTrue);
      expect(report.isResolved, isFalse);

      await FeedbackService.instance.markResolved(report.id);
      final updated = FeedbackService.instance.memoryReports.firstWhere((r) => r.id == report.id);
      expect(updated.isResolved, isTrue);
    });

    test('DriverProvider requires only CNIC Front & Back + Driving License and builds smartVerificationSummary', () {
      final driverProv = DriverProvider();
      expect(driverProv.hasPassedAiVerification, isFalse);
      expect(
        driverProv.smartVerificationSummary,
        'CNIC Required to Go Online • Driving License Optional at Start',
      );

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.95,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
      ]);
      expect(driverProv.cnicFrontVerified, isTrue);
      expect(driverProv.isCnicVerified, isFalse);
      expect(
        driverProv.smartVerificationSummary,
        'CNIC Required to Go Online • Driving License Optional at Start',
      );

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.95,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
      ]);
      expect(driverProv.isCnicVerified, isTrue);
      expect(driverProv.hasPassedAiVerification, isFalse);
      expect(
        driverProv.smartVerificationSummary,
        'CNIC Verified • Add Driving License for Verified Captain Badge (15 grace rides left)',
      );

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.95,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
        const DriverDocumentModel(
          id: 'DRIVING_LICENSE',
          type: DriverDocumentType.drivingLicense,
          status: DocVerificationStatus.verified,
          confidence: 0.96,
          extractedFields: AiExtractedFields(idNumber: 'PK-DL-99887'),
        ),
      ]);
      expect(driverProv.hasPassedAiVerification, isTrue);
      expect(
        driverProv.smartVerificationSummary,
        'Verified Captain — CNIC & Driving License Verified',
      );
    });

    testWidgets('DriverVerificationScreen hides Vehicle Registration and locks verified CNIC cards', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'cap_persist_1',
          phone: '+923001234567',
          fullName: 'Ali Captain',
          role: UserRole.driver,
          createdAt: DateTime.now(),
        ),
        initialRole: UserRole.driver,
      );
      final driverProv = DriverProvider();
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.95,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(idNumber: '33202-1234567-1'),
        ),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('1. Pakistani CNIC (Front & Back)'), findsOneWidget);
      expect(find.text('Required to Go Online'), findsOneWidget);
      expect(find.text('2. Driving License'), findsOneWidget);
      expect(find.text('Optional at Start • Unlocks Verified Captain Badge'), findsOneWidget);
      expect(find.text('Vehicle Registration'), findsNothing);
      expect(find.text('Verified & Saved'), findsNWidgets(2));
      expect(
        find.text('CNIC Verified • Add Driving License for Verified Captain Badge (15 grace rides left)'),
        findsOneWidget,
      );
    });

    test('RideOffer parses two-tier verificationTier and isVerifiedCaptain badge flags', () {
      final captainOffer = RideOffer.fromMap({
        'id': 'offer_1',
        'rideId': 'ride_1',
        'driverId': 'drv_1',
        'driverName': 'Captain Ali',
        'counterFare': 250,
        'etaMinutes': 4,
        'isCnicVerified': true,
        'isLicenseVerified': true,
        'verificationTier': 'verified_captain',
      });
      expect(captainOffer.isCnicVerified, isTrue);
      expect(captainOffer.isLicenseVerified, isTrue);
      expect(captainOffer.verificationTier, 'verified_captain');
      expect(captainOffer.isVerifiedCaptain, isTrue);

      final cnicOnlyOffer = RideOffer.fromMap({
        'id': 'offer_2',
        'rideId': 'ride_1',
        'driverId': 'drv_2',
        'driverName': 'Captain Bilal',
        'counterFare': 230,
        'etaMinutes': 6,
        'isCnicVerified': true,
        'isLicenseVerified': false,
        'verificationTier': 'cnic_verified',
      });
      expect(cnicOnlyOffer.isCnicVerified, isTrue);
      expect(cnicOnlyOffer.isLicenseVerified, isFalse);
      expect(cnicOnlyOffer.verificationTier, 'cnic_verified');
      expect(cnicOnlyOffer.isVerifiedCaptain, isFalse);
    });
  });

  group('NADRA CNIC Immediate Persistence & Monotonic Hydration Tests', () {
    test('Uploading CNIC Front alone immediately stores cnicNumber, cnicFullName, cnicFrontUrl, and CNIC_FRONT VERIFIED', () async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_nadra_1'),
      );

      final doc = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9pbWFnZV9ieXRlcw==',
        downloadUrl: 'https://storage.example.com/cnic_front.jpg',
        expectedData: {
          'cnicNumber': '33202-1234567-1',
          'fullName': 'Tariq Mahmood',
        },
      );

      expect(doc, isNotNull);
      expect(doc!.isVerified, isTrue);
      expect(driverProv.cnicFrontDoc?.status, DocVerificationStatus.verified);
      expect(driverProv.savedCnicNumber, '33202-1234567-1');
      expect(driverProv.savedFullName, 'Tariq Mahmood');
      expect(driverProv.driverProfile.cnicNumber, '33202-1234567-1');
      expect(driverProv.driverProfile.cnicFullName, 'Tariq Mahmood');
      expect(driverProv.driverProfile.cnicFrontUrl, 'https://storage.example.com/cnic_front.jpg');
      expect(driverProv.driverProfile.cnicFrontStatus, 'VERIFIED');
      // Only front uploaded so far -> cnicStatus is not yet fully verified
      expect(driverProv.isCnicVerified, isFalse);
    });

    test('Uploading CNIC Back stores cnicBackUrl and transitions isCnicVerified to true when matching CNIC Front', () async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_nadra_2'),
      );

      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9mcm9udA==',
        downloadUrl: 'https://storage.example.com/cnic_front.jpg',
        expectedData: {
          'cnicNumber': '35201-7654321-3',
          'fullName': 'Bilal Ahmed',
        },
      );

      final backDoc = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicBack,
        imageBase64: 'ZmFrZV9iYWNr',
        downloadUrl: 'https://storage.example.com/cnic_back.jpg',
        expectedData: {
          'cnicNumber': '35201-7654321-3',
        },
      );

      expect(backDoc, isNotNull);
      expect(backDoc!.isVerified, isTrue);
      expect(driverProv.cnicBackDoc?.status, DocVerificationStatus.verified);
      expect(driverProv.driverProfile.cnicBackUrl, 'https://storage.example.com/cnic_back.jpg');
      expect(driverProv.driverProfile.cnicStatus, 'verified');
      expect(driverProv.isCnicVerified, isTrue);
    });

    testWidgets('DriverVerificationScreen hydrates saved CNIC number, full name, and Verified & Saved badge without reverting', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile(
          userId: 'drv_hydrate_1',
          licenseNumber: 'LHR-998877',
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'Civic',
            year: 2022,
            plate: 'LEA-2022',
            color: 'White',
          ),
          cnicStatus: 'pending',
          cnicNumber: '33202-1234567-1',
          cnicFullName: 'Usman Khan',
          cnicFrontStatus: 'VERIFIED',
          subscriptionExpiresAt: DateTime(2027),
          createdAt: DateTime(2026),
        ),
      );
      driverProv.setDocumentsForTesting([
        DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.96,
          verificationMode: 'AUTONOMOUS_AI',
          extractedFields: const AiExtractedFields(
            fullName: 'Usman Khan',
            fatherName: 'Akram Khan',
            idNumber: '33202-1234567-1',
            expiryDate: '2030-05-01',
          ),
          summary: 'CNIC FRONT verified successfully.',
        ),
      ]);

      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'drv_hydrate_1',
          fullName: 'Usman Khan',
          phone: '+923001234567',
          role: UserRole.driver,
          rating: 5.0,
          totalRides: 0,
          createdAt: DateTime(2026),
        ),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('33202-1234567-1'), findsWidgets);
      expect(find.text('Usman Khan'), findsWidgets);
      expect(find.text('Verified & Saved'), findsOneWidget);
      expect(find.text('Father/Husband: Akram Khan'), findsOneWidget);
    });

    testWidgets('Wrong-side / non-CNIC rejection renders clear prompt and Re-Scan Document button', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_reject_1'),
      );
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.rejected,
          confidence: 0.45,
          summary: 'Wrong side uploaded: this is the back of your CNIC. Please upload the front side.',
          issues: ['Wrong side uploaded: this is the back of your CNIC. Please upload the front side.'],
        ),
      ]);

      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'drv_reject_1',
          fullName: 'Test Driver',
          phone: '+923001112233',
          role: UserRole.driver,
          rating: 5.0,
          totalRides: 0,
          createdAt: DateTime(2026),
        ),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Wrong side uploaded: this is the back of your CNIC. Please upload the front side.'),
        findsOneWidget,
      );
      expect(find.text('Re-Scan Document'), findsOneWidget);
    });

    test('AdminProvider.adminManualVerifyDocument persists MANUAL_ADMIN state', () async {
      final service = FirestoreDriverService();
      final adminProv = AdminProvider(driverService: service);

      final ok = await adminProv.adminManualVerifyDocument(
        driverId: 'drv_manual_1',
        type: DriverDocumentType.cnicFront,
        approve: true,
      );

      expect(ok, isTrue);
      final docs = await service.streamDriverDocuments('drv_manual_1').first;
      final cnicFront = docs.firstWhere((d) => d.type == DriverDocumentType.cnicFront);
      expect(cnicFront.isVerified, isTrue);
      expect(cnicFront.verificationMode, 'MANUAL_ADMIN');
    });

    testWidgets('Upload-first flow hides Fetched CNIC Details before upload and reveals editable card after extraction', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_upload_first_1'),
      );
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'drv_upload_first_1',
          fullName: 'Sara Khan',
          phone: '+923001234567',
          role: UserRole.driver,
          rating: 5.0,
          totalRides: 0,
          createdAt: DateTime(2026),
        ),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Before any CNIC upload: Fetched CNIC Details card is hidden; CNIC Front & Back cards appear
      expect(find.byKey(const Key('fetched_cnic_details_card')), findsNothing);
      expect(find.text('Fetched CNIC Details'), findsNothing);
      expect(find.text('CNIC (Front)'), findsOneWidget);
      expect(find.text('CNIC (Back)'), findsOneWidget);

      // Simulate CNIC Front upload + AI extraction
      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9jbmFj',
        downloadUrl: 'https://storage.example.com/cnic_front.jpg',
        expectedData: {
          'cnicNumber': '35202-1234567-2',
          'fullName': 'Sara Khan',
        },
      );
      await tester.pumpAndSettle();

      // Fetched CNIC Details card is now revealed with editable fields and Save Details button
      expect(find.byKey(const Key('fetched_cnic_details_card')), findsOneWidget);
      expect(find.text('Fetched CNIC Details'), findsOneWidget);
      expect(find.text('Save Details'), findsOneWidget);
      expect(find.text('35202-1234567-2'), findsWidgets);
      expect(find.text('Sara Khan'), findsWidgets);

      // Edit Full Name -> badge switches to Edited, Save Details preserves VERIFIED
      final fullNameField = find.widgetWithText(TextFormField, 'Sara Khan').first;
      await tester.enterText(fullNameField, 'Sara Akram Khan');
      await tester.pumpAndSettle();
      expect(find.text('Edited'), findsWidgets);

      final saveRes = await driverProv.saveEditedCnicDetails(
        fullName: 'Sara Akram Khan',
        cnicNumber: '35202-1234567-2',
        address: 'House 12, Gulberg III, Lahore',
      );
      expect(saveRes['success'], isTrue);
      expect(saveRes['requiresAdminReview'], isFalse);
      expect(driverProv.cnicFrontDoc?.isVerified, isTrue);

      // Altering 13-digit CNIC number triggers conflict review (NEEDS_REVIEW)
      final conflictRes = await driverProv.saveEditedCnicDetails(
        cnicNumber: '35202-9999999-2',
      );
      expect(conflictRes['success'], isTrue);
      expect(conflictRes['requiresAdminReview'], isTrue);
      expect(driverProv.cnicFrontDoc?.status, DocVerificationStatus.needsReview);
    });

    testWidgets('360x800 mobile viewport has zero overflow, populates all extracted CNIC fields, and switches button to Verified', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_360_test'),
      );
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'drv_360_test',
          fullName: 'Ali Raza',
          phone: '+923001234567',
          role: UserRole.driver,
          rating: 5.0,
          totalRides: 0,
          createdAt: DateTime(2026),
        ),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Camera'), findsNWidgets(3));
      expect(find.text('Gallery'), findsNWidgets(3));

      // Hydrate verified CNIC Front + Back fields
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.96,
          extractedFields: AiExtractedFields(
            fullName: 'Ali Raza',
            fatherName: 'Muhammad Tariq',
            idNumber: '35202-1234567-1',
            gender: 'male',
            dateOfBirth: '1994-03-15',
            expiryDate: '2031-03-15',
          ),
          summary: 'CNIC FRONT verified successfully.',
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(
            idNumber: '35202-1234567-1',
            presentAddress: 'House 42, Model Town, Lahore',
          ),
          summary: 'CNIC BACK verified successfully.',
        ),
      ]);
      await tester.pumpAndSettle();

      // Zero RenderFlex overflows
      expect(tester.takeException(), isNull);

      // Actual extracted values appear inside the inputs
      expect(find.text('Ali Raza'), findsWidgets);
      expect(find.text('Muhammad Tariq'), findsWidgets);
      expect(find.text('35202-1234567-1'), findsWidgets);
      expect(find.text('1994-03-15'), findsOneWidget);
      expect(find.text('2031-03-15'), findsOneWidget);
      expect(find.text('House 42, Model Town, Lahore'), findsOneWidget);

      // Verified button state replaces Verify Now on both CNIC cards
      expect(find.text('Verified'), findsNWidgets(2));
      expect(find.text('Replace Photo'), findsNWidgets(2));
    });

    testWidgets('Rejected AI verdict displays Scan Rejected instead of 93% Match', (
      tester,
    ) async {
      const rejectedDoc = DriverDocumentModel(
        id: 'CNIC_FRONT',
        type: DriverDocumentType.cnicFront,
        status: DocVerificationStatus.rejected,
        confidence: 0.93,
        issues: ['Could not read a valid 13-digit Pakistani CNIC number from CNIC Front.'],
        summary: 'CNIC Front scan rejected.',
      );

      expect(
        DriverVerificationScreen.aiVerdictBadgeLabel(rejectedDoc),
        equals('Scan Rejected'),
      );
      expect(
        DriverVerificationScreen.aiVerdictBadgeLabel(rejectedDoc),
        isNot(contains('93% Match')),
      );

      const verifiedDoc = DriverDocumentModel(
        id: 'CNIC_FRONT',
        type: DriverDocumentType.cnicFront,
        status: DocVerificationStatus.verified,
        confidence: 0.93,
      );
      expect(
        DriverVerificationScreen.aiVerdictBadgeLabel(verifiedDoc),
        equals('93% Match'),
      );
    });

    test('OnDeviceCnicOcrService validates pre-upload image dimensions and rejects tiny/missing files', () async {
      final ocr = OnDeviceCnicOcrService.instance;

      final missingRes = await ocr.analyze('/tmp/does_not_exist_cnic.jpg');
      expect(missingRes.hasValidDimensions, isFalse);
      expect(missingRes.fallbackReason, equals('file_not_found'));

      final tmpFile = File('${Directory.systemTemp.path}/swiftride_valid_cnic_test.jpg');
      addTearDown(() async {
        if (await tmpFile.exists()) await tmpFile.delete();
      });
      final testImg = img.Image(width: 640, height: 400);
      img.fill(testImg, color: img.ColorRgb8(240, 245, 240));
      await tmpFile.writeAsBytes(img.encodeJpg(testImg, quality: 92));

      final validRes = await ocr.analyze(tmpFile.path, expectedSide: 'front');
      expect(validRes.hasValidDimensions, isTrue);
      expect(validRes.width, equals(640));
      expect(validRes.height, equals(400));
      expect(validRes.ocrEngine, equals('self_trained_onnx_cloud'));
    });

    testWidgets('Shows 1/2 CNIC Front Verified banner and unlocks isCnicVerified only when both sides are verified', (tester) async {
      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'cap_cnic_progress_1',
          phone: '+923001234567',
          fullName: 'Muhammad Hanif',
          role: UserRole.driver,
          createdAt: DateTime.now(),
        ),
        initialRole: UserRole.driver,
      );
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'cap_cnic_progress_1'),
      );
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(
            idNumber: '33202-4819273-5',
            fullName: 'Muhammad Hanif',
          ),
        ),
      ]);

      expect(driverProv.isCnicFrontVerified, isTrue);
      expect(driverProv.isCnicBackVerified, isFalse);
      expect(driverProv.isCnicVerified, isFalse);

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<AuthProvider>(
            notifier: authProv,
            child: CustomChangeNotifierProvider<DriverProvider>(
              notifier: driverProv,
              child: const DriverVerificationScreen(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('CNIC Front Verified (1/2) • Verify CNIC Back to Go Online'),
        findsOneWidget,
      );

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.94,
          extractedFields: AiExtractedFields(
            idNumber: '33202-4819273-5',
            fullName: 'Muhammad Hanif',
          ),
        ),
        const DriverDocumentModel(
          id: 'CNIC_BACK',
          type: DriverDocumentType.cnicBack,
          status: DocVerificationStatus.verified,
          confidence: 0.91,
          extractedFields: AiExtractedFields(
            idNumber: '33202-4819273-5',
            presentAddress: 'Satellite Town, Jhang',
          ),
        ),
      ]);
      await tester.pumpAndSettle();

      expect(driverProv.isCnicBackVerified, isTrue);
      expect(driverProv.isCnicVerified, isTrue);
      expect(
        find.text('2/2 CNIC Verified • Ready to Go Online'),
        findsOneWidget,
      );
    });

    testWidgets('CnicRequiredDialog renders one-time upload-first copy and is a no-op when isCnicVerified is true', (tester) async {
      final unverifiedProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'cap_unverified_1'),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomChangeNotifierProvider<DriverProvider>(
            notifier: unverifiedProv,
            child: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () {
                    CnicRequiredDialog.show(
                      ctx,
                      cnicStatus: 'unverified',
                      onVerifyNow: () {},
                    );
                  },
                  child: const Text('Show CNIC Dialog'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Show CNIC Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('One-Time CNIC Verification'), findsOneWidget);
      expect(find.text('Upload Clear Front & Back'), findsOneWidget);
      expect(find.text('Instant AI Extraction'), findsOneWidget);
      expect(find.text('Verified Once & Unlocked'), findsOneWidget);
      expect(find.text('Enter 13-Digit CNIC'), findsNothing);

      // Dismiss dialog
      await tester.tap(find.text('Later'));
      await tester.pumpAndSettle();

      // Now verify CNIC (Front + Back) while isVerified remains false
      unverifiedProv.setDocumentsForTesting([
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
      expect(unverifiedProv.isCnicVerified, isTrue);
      expect(unverifiedProv.driverProfile.isVerified, isFalse);

      // Calling CnicRequiredDialog.show should be a safe no-op
      await tester.tap(find.text('Show CNIC Dialog'));
      await tester.pumpAndSettle();

      expect(find.text('One-Time CNIC Verification'), findsNothing);
      expect(find.text('Upload Clear Front & Back'), findsNothing);
    });
  });

  group('KYC Cache-Eviction Survival & Missing-File Recovery Tests', () {
    Future<void> grantAiConsentForTest() async {
      ai_consent.AiConsentDialog.consentNotifier.value = true;
      final prefs = await ai_consent.SharedPreferences.getInstance();
      await prefs.setBool(ai_consent.AiConsentDialog.consentKey, true);
      NetworkConnectivityService.instance.setTestConnectivityOverride(true);
    }

    Widget buildScreenHost({
      required AuthProvider auth,
      required DriverProvider driverProv,
      required Directory durableRoot,
    }) {
      return MaterialApp(
        home: CustomMultiProvider(
          providers: [
            (child) => CustomChangeNotifierProvider<AuthProvider>(
                  notifier: auth,
                  child: child,
                ),
            (child) => CustomChangeNotifierProvider<DriverProvider>(
                  notifier: driverProv,
                  child: child,
                ),
          ],
          child: DriverVerificationScreen(
            durableRootOverride: durableRoot,
          ),
        ),
      );
    }

    testWidgets('Cache-Eviction Survival: copies picked cache file to durable kyc_pending and verifies even after cache file is deleted', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await grantAiConsentForTest();
      final tempRoot = Directory.systemTemp.createTempSync('kyc_cache_evict_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final cacheDir = Directory('${tempRoot.path}/cache')..createSync();
      final durableRoot = Directory('${tempRoot.path}/files')..createSync();

      final image = img.Image(width: 120, height: 80);
      img.fill(image, color: img.ColorRgb8(20, 120, 220));
      final cacheFile = File('${cacheDir.path}/swiftride_media_test.jpg')
        ..writeAsBytesSync(img.encodeJpg(image));

      final user = AppUser(
        id: 'drv_cache_1',
        phone: '+923001234567',
        fullName: 'Tariq Mahmood',
        role: UserRole.driver,
        createdAt: DateTime.now(),
      );
      final auth = AuthProvider(initialUser: user, initialRole: UserRole.driver);
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_cache_1'),
      );

      await tester.pumpWidget(
        buildScreenHost(
          auth: auth,
          driverProv: driverProv,
          durableRoot: durableRoot,
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(DriverVerificationScreen));
      await tester.runAsync(() async {
        await state.selectPickedFileForTesting(
          DriverDocumentType.cnicFront,
          cacheFile.path,
        );
      });
      await tester.pump();

      final durableFile = File(
        '${durableRoot.path}/kyc_pending/swiftride_media_test.jpg',
      );
      expect(durableFile.existsSync(), isTrue);
      expect(find.text('Ready to Verify'), findsOneWidget);

      // Simulate OS / Infinix memory cleaner purging the volatile /cache/ file
      cacheFile.deleteSync();
      expect(cacheFile.existsSync(), isFalse);

      // Tap Verify Now -> should succeed using durable kyc_pending copy without PathNotFoundException
      await tester.runAsync(() async {
        await state.verifyDocumentForTesting(
          DriverDocumentType.cnicFront,
          driverProv,
          auth,
        );
      });
      await tester.pump();

      expect(driverProv.cnicFrontDoc, isNotNull);
      expect(driverProv.docError, isNull);
    });

    test('FirestoreDriverService.uploadAndVerifyDriverDocument throws clean StateError on deleted file', () async {
      NetworkConnectivityService.instance.setTestConnectivityOverride(true);
      final service = FirestoreDriverService();

      await expectLater(
        () => service.uploadAndVerifyDriverDocument(
          driverId: 'drv_missing_1',
          type: DriverDocumentType.cnicFront,
          imageBase64: '',
          imagePath: '/nonexistent/cache/swiftride_media_deleted.jpg',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('Selected photo is no longer available on device'),
          ),
        ),
      );
    });

    testWidgets('Missing-File Graceful Recovery: resets Ready to Verify and shows friendly message without PathNotFoundException', (tester) async {
      await grantAiConsentForTest();
      final tempRoot = Directory.systemTemp.createTempSync('kyc_missing_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final durableRoot = Directory('${tempRoot.path}/files')..createSync();
      final deletedFile = File('${tempRoot.path}/cache/deleted_cnic.jpg')
        ..createSync(recursive: true)
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);

      final user = AppUser(
        id: 'drv_missing_ui_1',
        phone: '+923001234567',
        fullName: 'Tariq Mahmood',
        role: UserRole.driver,
        createdAt: DateTime.now(),
      );
      final auth = AuthProvider(initialUser: user, initialRole: UserRole.driver);
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_missing_ui_1'),
      );

      await tester.pumpWidget(
        buildScreenHost(
          auth: auth,
          driverProv: driverProv,
          durableRoot: durableRoot,
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(DriverVerificationScreen));
      state.setRawSelectedFileForTesting(
        DriverDocumentType.cnicFront,
        deletedFile,
      );
      await tester.pump();
      expect(find.text('Ready to Verify'), findsOneWidget);

      // Now delete the file right before tapping Verify Now
      deletedFile.deleteSync();

      await tester.runAsync(() async {
        await state.verifyDocumentForTesting(
          DriverDocumentType.cnicFront,
          driverProv,
          auth,
        );
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Ready to Verify'), findsNothing);
      expect(
        find.text(
          'Selected photo is no longer available on device. Please select it again.',
        ),
        findsAtLeastNWidgets(1),
      );
    });

    testWidgets('Lifecycle Resume & Double-Tap Resilience: clears deleted file on resume and guards concurrent Verify Now taps', (tester) async {
      await grantAiConsentForTest();
      final tempRoot = Directory.systemTemp.createTempSync('kyc_lifecycle_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final cacheDir = Directory('${tempRoot.path}/cache')..createSync();
      final durableRoot = Directory('${tempRoot.path}/files')..createSync();

      final ephemeralFile = File('${cacheDir.path}/ephemeral.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xD9]);

      final user = AppUser(
        id: 'drv_life_1',
        phone: '+923001234567',
        fullName: 'Tariq Mahmood',
        role: UserRole.driver,
        createdAt: DateTime.now(),
      );
      final auth = AuthProvider(initialUser: user, initialRole: UserRole.driver);
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_life_1'),
      );

      await tester.pumpWidget(
        buildScreenHost(
          auth: auth,
          driverProv: driverProv,
          durableRoot: durableRoot,
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(DriverVerificationScreen));
      state.setRawSelectedFileForTesting(
        DriverDocumentType.cnicFront,
        ephemeralFile,
      );
      await tester.pump();
      expect(find.text('Ready to Verify'), findsOneWidget);

      // Delete the unpersisted file, then simulate AppLifecycleState.resumed
      ephemeralFile.deleteSync();
      await tester.runAsync(() async {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Ready to Verify'), findsNothing);
      expect(
        find.text(
          'Selected photo is no longer available on device. Please select it again.',
        ),
        findsAtLeastNWidgets(1),
      );

      // Now persist a valid file and fire rapid double-tap verification calls
      final image = img.Image(width: 100, height: 60);
      img.fill(image, color: img.ColorRgb8(50, 180, 90));
      final validFile = File('${cacheDir.path}/valid_double_tap.jpg')
        ..writeAsBytesSync(img.encodeJpg(image));

      await tester.runAsync(() async {
        await state.selectPickedFileForTesting(
          DriverDocumentType.cnicFront,
          validFile.path,
        );
      });
      await tester.pump();

      await tester.runAsync(() async {
        final f1 = state.verifyDocumentForTesting(
          DriverDocumentType.cnicFront,
          driverProv,
          auth,
        );
        final f2 = state.verifyDocumentForTesting(
          DriverDocumentType.cnicFront,
          driverProv,
          auth,
        );
        await Future.wait<void>([f1, f2]);
      });
      await tester.pump();

      expect(driverProv.cnicFrontDoc, isNotNull);
      // Cleanup helper coverage
      await NativeMediaService.instance.deleteDurableFileIfExists(null);
    });
  });
}
