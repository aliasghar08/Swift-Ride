import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:swiftride/core/network/network_connectivity_service.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/domain/models/driver_document_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/common/ai_consent_dialog.dart'
    as ai_consent;
import 'package:swiftride/presentation/driver/driver_verification_screen.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/auth_service.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';

class _FakeUser implements User {
  @override
  final String uid;
  @override
  final String? phoneNumber;
  @override
  final String? email;

  int forceRefreshCalls = 0;
  bool throwOnForceRefresh;
  String? cachedToken;

  _FakeUser({
    required this.uid,
    this.phoneNumber,
    this.email,
    this.throwOnForceRefresh = false,
    this.cachedToken = 'fresh_id_token_123',
  });

  @override
  Future<String?> getIdToken([bool forceRefresh = false]) async {
    if (forceRefresh) {
      forceRefreshCalls++;
      if (throwOnForceRefresh) {
        throw FirebaseAuthException(
          code: 'network-request-failed',
          message: 'Transient network error',
        );
      }
      return 'refreshed_token_$forceRefreshCalls';
    }
    return cachedToken;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeFirebaseAuth implements FirebaseAuth {
  User? _currentUser;
  final Stream<User?> _authStream;

  _FakeFirebaseAuth({
    User? initialUser,
    Stream<User?>? authStream,
  })  : _currentUser = initialUser,
        _authStream = authStream ?? const Stream<User?>.empty();

  @override
  User? get currentUser => _currentUser;

  set currentUser(User? user) => _currentUser = user;

  @override
  Stream<User?> authStateChanges() => _authStream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    NetworkConnectivityService.instance.setTestConnectivityOverride(true);
    ai_consent.AiConsentDialog.consentNotifier.value = true;
    final prefs = await ai_consent.SharedPreferences.getInstance();
    await prefs.setBool(ai_consent.AiConsentDialog.consentKey, true);
  });

  tearDown(() {
    NetworkConnectivityService.instance.setTestConnectivityOverride(null);
  });

  group('Driver Verification Auth & Split-Brain Recovery Tests', () {
    test('Scenario A: Cold-start race where authStateChanges emits null then User 200ms later', () async {
      final controller = StreamController<User?>.broadcast();
      addTearDown(controller.close);
      final fakeAuth = _FakeFirebaseAuth(
        initialUser: null,
        authStream: controller.stream,
      );
      final hydratedUser = _FakeUser(
        uid: 'uid_cold_start_1',
        phoneNumber: '+923087502250',
      );

      final future = AuthService.ensureFirebaseUserForUpload(
        phoneNumber: '+923087502250',
        expectedUid: 'uid_cold_start_1',
        authOverride: fakeAuth,
      );

      // First event is null (native persistence still hydrating), then User 200ms later
      controller.add(null);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      fakeAuth.currentUser = hydratedUser;
      controller.add(hydratedUser);

      final resolved = await future;
      expect(resolved, isNotNull);
      expect(resolved!.uid, 'uid_cold_start_1');
      expect(hydratedUser.forceRefreshCalls, 1);
    });

    testWidgets('Scenario B: Split-brain state (cached profile with null FirebaseAuth) marks requiresReauth and recovers after PhoneAuthScreen', (tester) async {
      final cachedUser = AppUser(
        id: 'uid_reinstall_1',
        phone: '+923087502250',
        fullName: 'Cached Driver',
        role: UserRole.driver,
        createdAt: DateTime.now(),
      );
      final authProv = AuthProvider(
        initialUser: cachedUser,
        initialRole: UserRole.driver,
      );
      expect(authProv.isAuthenticated, isTrue);

      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'uid_reinstall_1'),
      );

      User? activeFbUser;
      final restoredFbUser = _FakeUser(
        uid: 'uid_reinstall_1',
        phoneNumber: '+923087502250',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: CustomMultiProvider(
            providers: [
              (child) => CustomChangeNotifierProvider<AuthProvider>(
                    notifier: authProv,
                    child: child,
                  ),
              (child) => CustomChangeNotifierProvider<DriverProvider>(
                    notifier: driverProv,
                    child: child,
                  ),
            ],
            child: DriverVerificationScreen(
              ensureAuthOverride: ({phoneNumber, expectedUid}) async =>
                  activeFbUser,
              signInFlowOverride: () async {
                activeFbUser = restoredFbUser;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Split-brain detected: AuthProvider.requiresReauth == true and warning shown
      expect(authProv.requiresReauth, isTrue);
      expect(authProv.isAuthenticated, isFalse);
      expect(find.text('Please sign in to verify your CNIC.'), findsOneWidget);

      // Complete sign-in and return to DriverVerificationScreen
      final dynamic state = tester.state(find.byType(DriverVerificationScreen));
      await state.openPhoneSignInForTesting();
      await tester.pumpAndSettle();

      expect(authProv.requiresReauth, isFalse);
      expect(authProv.isAuthenticated, isTrue);
      expect(state.isAuthMissingForTesting, isFalse);
      expect(find.text('Please sign in to verify your CNIC.'), findsNothing);
    });

    test('Scenario C: Google/Apple signed-in driver (phoneNumber == null, email != null) succeeds without requiring phoneNumber', () async {
      final googleUser = _FakeUser(
        uid: 'uid_google_driver_1',
        phoneNumber: null,
        email: 'driver@gmail.com',
      );
      final service = FirestoreDriverService();

      final doc = await service.uploadAndVerifyDriverDocument(
        driverId: 'stale_local_id',
        type: DriverDocumentType.cnicFront,
        imageBase64: 'ZmFrZV9pbWFnZQ==',
        downloadUrl: 'https://storage.example.com/cnic_front.jpg',
        phoneNumber: null,
        expectedUid: 'uid_google_driver_1',
        ensureAuthOverride: ({phoneNumber, expectedUid}) async => googleUser,
      );

      expect(doc, isNotNull);
      expect(doc.status, DocVerificationStatus.verified);
    });

    test('Scenario D: Reviewer demo login (+923001234567) triggers demo fallback when currentUser is null', () async {
      final fakeAuth = _FakeFirebaseAuth(initialUser: null);
      final demoUser = _FakeUser(
        uid: 'uid_demo_reviewer',
        phoneNumber: '+923001234567',
      );
      var demoFallbackCalled = false;

      final resolved = await AuthService.ensureFirebaseUserForUpload(
        phoneNumber: '+923001234567',
        authOverride: fakeAuth,
        demoSignInOverride: (phone) async {
          demoFallbackCalled = true;
          expect(phone, '+923001234567');
          return demoUser;
        },
      );

      expect(demoFallbackCalled, isTrue);
      expect(resolved?.uid, 'uid_demo_reviewer');
      expect(demoUser.forceRefreshCalls, 1);
    });

    test('Scenario E: Expired ID token calls getIdToken(true) and falls back cleanly on transient network error if cached token exists', () async {
      final userOk = _FakeUser(uid: 'uid_refresh_1');
      final fakeAuth1 = _FakeFirebaseAuth(initialUser: userOk);
      final res1 = await AuthService.ensureFirebaseUserForUpload(
        authOverride: fakeAuth1,
      );
      expect(res1?.uid, 'uid_refresh_1');
      expect(userOk.forceRefreshCalls, 1);

      final userTransientErr = _FakeUser(
        uid: 'uid_refresh_2',
        throwOnForceRefresh: true,
        cachedToken: 'valid_cached_token',
      );
      final fakeAuth2 = _FakeFirebaseAuth(initialUser: userTransientErr);
      final res2 = await AuthService.ensureFirebaseUserForUpload(
        authOverride: fakeAuth2,
      );
      expect(res2?.uid, 'uid_refresh_2');
      expect(userTransientErr.forceRefreshCalls, 1);
    });

    testWidgets('Scenario F: Tapping Sign In on SnackBar -> completing sign-in -> returning clears banner and preserves Ready to Verify image', (tester) async {
      final tempRoot = Directory.systemTemp.createTempSync('kyc_reauth_f_');
      addTearDown(() {
        if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
      });
      final cacheDir = Directory('${tempRoot.path}/cache')..createSync();
      final durableRoot = Directory('${tempRoot.path}/files')..createSync();
      final image = img.Image(width: 100, height: 60);
      img.fill(image, color: img.ColorRgb8(10, 90, 180));
      final pickedFile = File('${cacheDir.path}/front_reauth.jpg')
        ..writeAsBytesSync(img.encodeJpg(image));

      final user = AppUser(
        id: 'uid_snack_1',
        phone: '+923087502250',
        fullName: 'Snack Driver',
        role: UserRole.driver,
        createdAt: DateTime.now(),
      );
      final authProv = AuthProvider(initialUser: user, initialRole: UserRole.driver);
      final driverProv = DriverProvider(
        initialProfile: DriverProfile.empty(userId: 'uid_snack_1'),
      );

      User? activeFbUser;
      final restoredUser = _FakeUser(uid: 'uid_snack_1', phoneNumber: '+923087502250');

      await tester.pumpWidget(
        MaterialApp(
          home: CustomMultiProvider(
            providers: [
              (child) => CustomChangeNotifierProvider<AuthProvider>(
                    notifier: authProv,
                    child: child,
                  ),
              (child) => CustomChangeNotifierProvider<DriverProvider>(
                    notifier: driverProv,
                    child: child,
                  ),
            ],
            child: DriverVerificationScreen(
              durableRootOverride: durableRoot,
              ensureAuthOverride: ({phoneNumber, expectedUid}) async =>
                  activeFbUser,
              signInFlowOverride: () async {
                activeFbUser = restoredUser;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final dynamic state = tester.state(find.byType(DriverVerificationScreen));
      await tester.runAsync(() async {
        await state.selectPickedFileForTesting(
          DriverDocumentType.cnicFront,
          pickedFile.path,
        );
      });
      await tester.pump();
      expect(find.text('Ready to Verify'), findsOneWidget);

      // Tap Verify Now while unauthenticated -> shows SnackBar with Sign In action
      await tester.runAsync(() async {
        await state.verifyDocumentForTesting(
          DriverDocumentType.cnicFront,
          driverProv,
          authProv,
        );
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Please sign in to verify your CNIC.'), findsAtLeastNWidgets(1));
      expect(find.text('Sign In'), findsAtLeastNWidgets(1));

      // Tap Sign In on the SnackBar (or button) -> completes signInFlowOverride
      await tester.tap(find.text('Sign In').last);
      await tester.pumpAndSettle();

      // Banner cleared AND selected CNIC image preserved ('Ready to Verify')
      expect(state.isAuthMissingForTesting, isFalse);
      expect(find.text('Please sign in to verify your CNIC.'), findsNothing);
      expect(find.text('Ready to Verify'), findsOneWidget);
    });
  });
}
