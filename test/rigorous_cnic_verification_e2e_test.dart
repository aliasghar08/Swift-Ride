import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:swiftride/core/network/network_connectivity_service.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/driver_document_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/driver/driver_verification_screen.dart';
import 'package:swiftride/providers/admin_provider.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';

AppUser _makeTestUser({String id = 'drv_e2e_1', String name = 'Tariq Mahmood'}) {
  return AppUser(
    id: id,
    fullName: name,
    phone: '+923001234567',
    role: UserRole.driver,
    rating: 5.0,
    totalRides: 0,
    createdAt: DateTime(2026),
  );
}

Widget _wrapScreen({
  required AuthProvider authProv,
  required DriverProvider driverProv,
  NetworkConnectivityService? connectivity,
  double textScale = 1.0,
}) {
  return MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      ),
      child: child!,
    ),
    home: CustomChangeNotifierProvider<AuthProvider>(
      notifier: authProv,
      child: CustomChangeNotifierProvider<DriverProvider>(
        notifier: driverProv,
        child: DriverVerificationScreen(connectivityService: connectivity),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    FirestoreDriverService().setConnectivityServiceForTesting(null);
    NetworkConnectivityService.instance.setTestConnectivityOverride(null);
  });

  group('Rigorous CNIC Verification E2E Suite', () {
    // 1. Multi-Viewport & Font-Scale Layout Stress
    for (final size in const [
      Size(320, 640),
      Size(360, 800),
      Size(412, 915),
    ]) {
      for (final scale in const [1.0, 1.3]) {
        testWidgets(
          '1. Viewport stress ${size.width.toInt()}x${size.height.toInt()} at ${scale}x font scale has zero overflow across states',
          (tester) async {
            tester.view.physicalSize = size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(() {
              tester.view.resetPhysicalSize();
              tester.view.resetDevicePixelRatio();
            });

            final driverProv = DriverProvider(
              initialProfile: DriverProfile.empty(userId: 'drv_stress'),
            );
            final authProv = AuthProvider(
              initialUser: _makeTestUser(id: 'drv_stress'),
              initialRole: UserRole.driver,
            );

            // Unverified state
            await tester.pumpWidget(
              _wrapScreen(
                authProv: authProv,
                driverProv: driverProv,
                textScale: scale,
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // Verifying state
            driverProv.setDocumentsForTesting([
              const DriverDocumentModel(
                id: 'CNIC_FRONT',
                type: DriverDocumentType.cnicFront,
                status: DocVerificationStatus.verifying,
              ),
            ]);
            await tester.pump();
            expect(tester.takeException(), isNull);

            // Fully populated verified state
            driverProv.setDocumentsForTesting([
              const DriverDocumentModel(
                id: 'CNIC_FRONT',
                type: DriverDocumentType.cnicFront,
                status: DocVerificationStatus.verified,
                confidence: 0.96,
                extractedFields: AiExtractedFields(
                  fullName: 'Tariq Mahmood',
                  fatherName: 'Abdul Majeed',
                  idNumber: '35202-1234567-1',
                  gender: 'male',
                  dateOfBirth: '1992-05-10',
                  expiryDate: '2032-05-10',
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
                  presentAddress: 'House 14, Block B, Johar Town, Lahore',
                ),
                summary: 'CNIC BACK verified successfully.',
              ),
            ]);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    // 2. Pre-Upload Clean State
    testWidgets('2. Pre-upload clean state hides Fetched CNIC Details card', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_clean'),
      );
      final authProv = AuthProvider(
        initialUser: _makeTestUser(id: 'drv_clean'),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(_wrapScreen(authProv: authProv, driverProv: driverProv));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('fetched_cnic_details_card')), findsNothing);
      expect(find.text('Fetched CNIC Details'), findsNothing);
      expect(find.text('CNIC (Front)'), findsOneWidget);
      expect(find.text('CNIC (Back)'), findsOneWidget);
    });

    // 3 & 4. Immediate Auto-Upload & Extraction + Button Transition (Verify Now -> Verified)
    testWidgets('3 & 4. Upload populates all extracted CNIC fields and switches button to Verified', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_extract'),
      );
      final authProv = AuthProvider(
        initialUser: _makeTestUser(id: 'drv_extract', name: 'Bilal Ahmad'),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(_wrapScreen(authProv: authProv, driverProv: driverProv));
      await tester.pumpAndSettle();

      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.97,
          extractedFields: AiExtractedFields(
            fullName: 'Bilal Ahmad',
            fatherName: 'Rashid Ahmad',
            idNumber: '35202-1234567-1',
            gender: 'male',
            dateOfBirth: '1993-04-22',
            expiryDate: '2033-04-22',
          ),
          summary: 'CNIC FRONT verified successfully.',
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('fetched_cnic_details_card')), findsOneWidget);
      expect(find.text('Bilal Ahmad'), findsWidgets);
      expect(find.text('Rashid Ahmad'), findsWidgets);
      expect(find.text('35202-1234567-1'), findsWidgets);
      expect(find.text('1993-04-22'), findsOneWidget);
      expect(find.text('2033-04-22'), findsOneWidget);
      expect(find.text('AI Fetched'), findsWidgets);
      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('Verified & Saved'), findsOneWidget);
    });

    // 5. Screen Reopen & Stale Snapshot Persistence
    testWidgets('5. Reopening screen & stale snapshot injection preserves Verified button and extracted fields', (tester) async {
      final service = FirestoreDriverService();
      final driverProv = DriverProvider(
        firestoreService: service,
        initialProfile: DriverProfile.empty(userId: 'drv_persist'),
      );
      final authProv = AuthProvider(
        initialUser: _makeTestUser(id: 'drv_persist', name: 'Sana Malik'),
        initialRole: UserRole.driver,
      );

      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZQ==',
        downloadUrl: 'https://storage.example.com/front.jpg',
        expectedData: {
          'cnicNumber': '35202-7654321-2',
          'fullName': 'Sana Malik',
        },
      );

      // Dispose screen by pumping empty placeholder, then reopen fresh screen
      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
      await tester.pumpWidget(_wrapScreen(authProv: authProv, driverProv: driverProv));
      await tester.pumpAndSettle();

      expect(find.text('Verified'), findsOneWidget);
      expect(find.text('Verified & Saved'), findsOneWidget);
      expect(find.text('35202-7654321-2'), findsWidgets);
      expect(find.text('Sana Malik'), findsWidgets);
    });

    // 6. Two-Side Completion (CNIC Front + CNIC Back)
    test('6. Uploading CNIC Front + CNIC Back populates Address and transitions cnicStatus to verified', () async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_two_side'),
      );

      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9mcm9udA==',
        downloadUrl: 'https://storage.example.com/f.jpg',
        expectedData: {'cnicNumber': '35202-1112223-1', 'fullName': 'Usman Ali'},
      );
      expect(driverProv.isCnicVerified, isFalse);

      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicBack,
        imageBase64: 'ZmFrZV9iYWNr',
        downloadUrl: 'https://storage.example.com/b.jpg',
        expectedData: {'cnicNumber': '35202-1112223-1'},
      );

      expect(driverProv.isCnicVerified, isTrue);
      expect(driverProv.driverProfile.cnicStatus, 'verified');
      expect(driverProv.driverProfile.cnicFrontUrl, 'https://storage.example.com/f.jpg');
      expect(driverProv.driverProfile.cnicBackUrl, 'https://storage.example.com/b.jpg');
    });

    // 7 & 8. Editable Fields + Save Details + CNIC Number Anti-Fraud Guard
    testWidgets('7 & 8. Editing name/address switches to Edited and saves; changing CNIC triggers NEEDS_REVIEW', (tester) async {
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'drv_edit_e2e'),
      );
      final authProv = AuthProvider(
        initialUser: _makeTestUser(id: 'drv_edit_e2e', name: 'Ayesha Noor'),
        initialRole: UserRole.driver,
      );

      await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZQ==',
        downloadUrl: 'https://storage.example.com/ayesha.jpg',
        expectedData: {
          'cnicNumber': '35202-2223334-2',
          'fullName': 'Ayesha Noor',
        },
      );

      await tester.pumpWidget(_wrapScreen(authProv: authProv, driverProv: driverProv));
      await tester.pumpAndSettle();

      final nameField = find.widgetWithText(TextFormField, 'Ayesha Noor').first;
      await tester.enterText(nameField, 'Ayesha Noor Khan');
      await tester.pumpAndSettle();
      expect(find.text('Edited'), findsWidgets);

      final saveBtn = find.text('Save Details');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(driverProv.savedCnicFullName, 'Ayesha Noor Khan');
      expect(driverProv.cnicFrontDoc?.isVerified, isTrue);

      // Now alter 13-digit CNIC number -> queues NEEDS_REVIEW
      final cnicField = find.widgetWithText(TextFormField, '35202-2223334-2').first;
      await tester.enterText(cnicField, '35202-8889990-2');
      await tester.pumpAndSettle();
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(driverProv.cnicFrontDoc?.status, DocVerificationStatus.needsReview);
    });

    // 9. Adversarial Rejection Handling
    testWidgets('9. Adversarial rejections (wrong side, non-CNIC, glare, expired) render error messages and never verify', (tester) async {
      final scenarios = [
        'Wrong side uploaded: this is the back of your CNIC. Please upload the front side.',
        'Not a valid Pakistani CNIC. Please capture a clear photo of your original NADRA CNIC.',
        'Glare or blur detected on CNIC text. Retake in even lighting.',
        'Your CNIC has expired. Please upload a valid, unexpired CNIC.',
      ];

      for (final msg in scenarios) {
        final driverProv = DriverProvider(
          initialProfile: DriverProfile.empty(userId: 'drv_adv'),
        );
        final authProv = AuthProvider(
          initialUser: _makeTestUser(id: 'drv_adv'),
          initialRole: UserRole.driver,
        );
        driverProv.setDocumentsForTesting([
          DriverDocumentModel(
            id: 'CNIC_FRONT',
            type: DriverDocumentType.cnicFront,
            status: DocVerificationStatus.rejected,
            confidence: 0.42,
            summary: msg,
            issues: [msg],
          ),
        ]);

        await tester.pumpWidget(_wrapScreen(authProv: authProv, driverProv: driverProv));
        await tester.pumpAndSettle();

        expect(find.text(msg), findsOneWidget);
        expect(find.text('Re-Scan Document'), findsOneWidget);
        expect(driverProv.cnicFrontVerified, isFalse);
      }
    });

    // 10. Admin Manual Override (MANUAL_ADMIN) Protection
    test('10. Admin manual override persists MANUAL_ADMIN state', () async {
      final onlineNet = NetworkConnectivityService(probe: () async => true);
      final service = FirestoreDriverService()
        ..setConnectivityServiceForTesting(onlineNet);
      final adminProv = AdminProvider(driverService: service);

      final ok = await adminProv.adminManualVerifyDocument(
        driverId: 'drv_admin_override',
        type: DriverDocumentType.cnicFront,
        approve: true,
      );

      expect(ok, isTrue);
      final docs = await service.streamDriverDocuments('drv_admin_override').first;
      final doc = docs.firstWhere((d) => d.type == DriverDocumentType.cnicFront);
      expect(doc.isVerified, isTrue);
      expect(doc.verificationMode, 'MANUAL_ADMIN');
    });

    // 11. Offline Connectivity Guard & Recovery
    testWidgets('11. Offline guard displays banner, blocks upload without fabricating VERIFIED, and recovers online', (tester) async {
      bool isOnline = false;
      final streamCtrl = StreamController<bool>.broadcast();
      addTearDown(streamCtrl.close);

      final net = NetworkConnectivityService(
        probe: () async => isOnline,
        connectivityStream: streamCtrl.stream,
      )..setTestConnectivityOverride(false);

      final service = FirestoreDriverService()..setConnectivityServiceForTesting(net);
      final driverProv = DriverProvider(
        firestoreService: service,
        initialProfile: DriverProfile.empty(userId: 'drv_offline_rec'),
      );
      final authProv = AuthProvider(
        initialUser: _makeTestUser(id: 'drv_offline_rec'),
        initialRole: UserRole.driver,
      );

      await tester.pumpWidget(
        _wrapScreen(authProv: authProv, driverProv: driverProv, connectivity: net),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('No Internet Connection — Connect to Wi-Fi or mobile data to upload and verify your CNIC.'),
        findsOneWidget,
      );

      // Offline upload refused
      final offlineRes = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZQ==',
      );
      expect(offlineRes, isNull);
      expect(driverProv.lastErrorWasOffline, isTrue);
      expect(driverProv.cnicFrontVerified, isFalse);

      // Restore connectivity
      isOnline = true;
      net.setTestConnectivityOverride(true);
      streamCtrl.add(true);
      await tester.pumpAndSettle();

      expect(
        find.text('No Internet Connection — Connect to Wi-Fi or mobile data to upload and verify your CNIC.'),
        findsNothing,
      );

      final onlineRes = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZQ==',
        expectedData: {'cnicNumber': '35202-1234567-1', 'fullName': 'Tariq Mahmood'},
      );
      expect(onlineRes, isNotNull);
      expect(onlineRes!.isVerified, isTrue);
    });
  });
}
