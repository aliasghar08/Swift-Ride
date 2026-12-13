import 'dart:async';
import 'dart:io';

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
import 'package:swiftride/services/native/cloud_functions_client.dart';

void main() {
  group('NetworkConnectivityService Tests', () {
    test('Detects SocketException, TimeoutException, NoInternetException, and unavailable AppFunctionException', () {
      expect(
        NetworkConnectivityService.isNetworkException(const SocketException('No route to host')),
        isTrue,
      );
      expect(
        NetworkConnectivityService.isNetworkException(TimeoutException('Timed out')),
        isTrue,
      );
      expect(
        NetworkConnectivityService.isNetworkException(const NoInternetException()),
        isTrue,
      );
      expect(
        NetworkConnectivityService.isNetworkException(
          const AppFunctionException(code: 'unavailable', message: 'Service unavailable'),
        ),
        isTrue,
      );
      expect(
        NetworkConnectivityService.toUserMessage(const SocketException('Failed host lookup')),
        'No internet connection available. Please connect to Wi-Fi or mobile data and try again.',
      );
    });

    test('Injectable probe returns offline=false cleanly', () async {
      final offlineNet = NetworkConnectivityService(
        probe: () async => false,
      );
      expect(await offlineNet.hasInternetConnection(), isFalse);
      expect(offlineNet.lastKnownOnline, isFalse);
    });
  });

  group('Offline Guard in Upload & Verification Pipeline', () {
    tearDown(() {
      FirestoreDriverService().setConnectivityServiceForTesting(null);
      NetworkConnectivityService.instance.setTestConnectivityOverride(null);
    });

    test('DriverProvider.uploadAndVerifyDocument refuses offline upload and never fabricates VERIFIED', () async {
      final offlineNet = NetworkConnectivityService(probe: () async => false);
      final service = FirestoreDriverService()
        ..setConnectivityServiceForTesting(offlineNet);
      final driverProv = DriverProvider(
        firestoreService: service,
        initialProfile: DriverProfile.empty(userId: 'drv_offline_1'),
      );

      final result = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9pbWFnZQ==',
      );

      expect(result, isNull);
      expect(driverProv.lastErrorWasOffline, isTrue);
      expect(driverProv.docError, contains('Internet is unavailable'));
      expect(driverProv.cnicFrontDoc, isNull);
      expect(driverProv.isCnicVerified, isFalse);
    });

    test('AdminProvider.adminManualVerifyDocument returns false when offline', () async {
      final offlineNet = NetworkConnectivityService(probe: () async => false);
      final service = FirestoreDriverService()
        ..setConnectivityServiceForTesting(offlineNet);
      final adminProv = AdminProvider(driverService: service);

      final ok = await adminProv.adminManualVerifyDocument(
        driverId: 'drv_offline_admin',
        type: DriverDocumentType.cnicFront,
        approve: true,
      );

      expect(ok, isFalse);
    });

    testWidgets('DriverVerificationScreen renders offline banner while preserving cached Verified & Saved CNIC badge', (tester) async {
      final offlineNet = NetworkConnectivityService(
        probe: () async => false,
        connectivityStream: Stream<bool>.value(false),
      )..setTestConnectivityOverride(false);

      final driverProv = DriverProvider(
        initialProfile: DriverProfile(
          userId: 'drv_cached_1',
          licenseNumber: '',
          vehicle: DriverProfile.empty(userId: 'drv_cached_1').vehicle,
          cnicStatus: 'pending',
          cnicNumber: '35202-1234567-1',
          cnicFullName: 'Zainab Bibi',
          cnicFrontStatus: 'VERIFIED',
          subscriptionExpiresAt: DateTime(2027),
          createdAt: DateTime(2026),
        ),
      );
      driverProv.setDocumentsForTesting([
        const DriverDocumentModel(
          id: 'CNIC_FRONT',
          type: DriverDocumentType.cnicFront,
          status: DocVerificationStatus.verified,
          confidence: 0.95,
          verificationMode: 'AUTONOMOUS_AI',
          extractedFields: AiExtractedFields(
            fullName: 'Zainab Bibi',
            idNumber: '35202-1234567-1',
          ),
          summary: 'CNIC FRONT verified successfully.',
        ),
      ]);

      final authProv = AuthProvider(
        initialUser: AppUser(
          id: 'drv_cached_1',
          fullName: 'Zainab Bibi',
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
              child: DriverVerificationScreen(connectivityService: offlineNet),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('No Internet Connection — Connect to Wi-Fi or mobile data to upload and verify your CNIC.'),
        findsOneWidget,
      );
      expect(find.text('Verified & Saved'), findsOneWidget);
      expect(find.text('35202-1234567-1'), findsWidgets);
    });
  });

  group('Online Single-Side CNIC Persistence & Manual Override Tests', () {
    tearDown(() {
      FirestoreDriverService().setConnectivityServiceForTesting(null);
      NetworkConnectivityService.instance.setTestConnectivityOverride(null);
    });

    test('Online single-side CNIC_FRONT upload persists extracted fields and survives without reverting', () async {
      final onlineNet = NetworkConnectivityService(probe: () async => true);
      final service = FirestoreDriverService()
        ..setConnectivityServiceForTesting(onlineNet);
      final driverProv = DriverProvider(
        firestoreService: service,
        initialProfile: DriverProfile.empty(userId: 'drv_online_1'),
      );

      final doc = await driverProv.uploadAndVerifyDocument(
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9pbWFnZQ==',
        downloadUrl: 'https://storage.example.com/cnic_front_online.jpg',
        expectedData: {
          'cnicNumber': '35202-1234567-1',
          'fullName': 'Hamza Tariq',
        },
      );

      expect(doc, isNotNull);
      expect(doc!.isVerified, isTrue);
      expect(driverProv.lastErrorWasOffline, isFalse);
      expect(driverProv.savedCnicNumber, '35202-1234567-1');
      expect(driverProv.savedFullName, 'Hamza Tariq');
      expect(driverProv.driverProfile.cnicFrontUrl, 'https://storage.example.com/cnic_front_online.jpg');
    });

    test('Online AdminProvider.adminManualVerifyDocument persists MANUAL_ADMIN state', () async {
      final onlineNet = NetworkConnectivityService(probe: () async => true);
      final service = FirestoreDriverService()
        ..setConnectivityServiceForTesting(onlineNet);
      final adminProv = AdminProvider(driverService: service);

      final ok = await adminProv.adminManualVerifyDocument(
        driverId: 'drv_online_admin',
        type: DriverDocumentType.cnicBack,
        approve: true,
      );

      expect(ok, isTrue);
      final docs = await service.streamDriverDocuments('drv_online_admin').first;
      final backDoc = docs.firstWhere((d) => d.type == DriverDocumentType.cnicBack);
      expect(backDoc.isVerified, isTrue);
      expect(backDoc.verificationMode, 'MANUAL_ADMIN');
    });
  });
}
