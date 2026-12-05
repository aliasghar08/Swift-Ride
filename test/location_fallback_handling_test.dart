import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/presentation/common/location_fallback_prompt.dart';
import 'package:swiftride/presentation/rider/address_search_screen.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/location_service.dart';
import 'package:swiftride/services/native/native_channel_constants.dart';
import 'package:swiftride/services/native/native_storage_service.dart';

class _FakeLocationService extends LocationService {
  final StreamController<LocationUpdate> _controller =
      StreamController<LocationUpdate>.broadcast();

  bool? mockPermissionStatus = true;
  OemLocationDiagnostics mockDiagnostics = const OemLocationDiagnostics();
  LocationFetchResult mockFetchResult =
      const LocationFetchResult(LocationFetchStatus.ok);
  bool promptAccuracyCalled = false;
  bool openAppSettingsCalled = false;
  bool openLocationSettingsCalled = false;

  @override
  Stream<LocationUpdate> get locationStream => _controller.stream;

  @override
  Future<bool?> permissionStatus() async => mockPermissionStatus;

  @override
  Future<bool> checkPermission() async => mockPermissionStatus ?? false;

  @override
  Future<OemLocationDiagnostics> getLocationDiagnostics() async =>
      mockDiagnostics;

  @override
  Future<LocationFetchResult> fetchCurrentPositionDetailed() async =>
      mockFetchResult;

  @override
  Future<bool> promptLocationAccuracy() async {
    promptAccuracyCalled = true;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    openAppSettingsCalled = true;
    return true;
  }

  @override
  Future<bool> openLocationSettings() async {
    openLocationSettingsCalled = true;
    return true;
  }

  @override
  void dispose() {
    _controller.close();
    super.dispose();
  }
}

class _LifecycleRecoveryHost extends StatefulWidget {
  final LocationProvider locationProvider;
  const _LifecycleRecoveryHost({required this.locationProvider});

  @override
  State<_LifecycleRecoveryHost> createState() => _LifecycleRecoveryHostState();
}

class _LifecycleRecoveryHostState extends State<_LifecycleRecoveryHost>
    with WidgetsBindingObserver {
  bool _promptOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (widget.locationProvider.issueType != LocationIssueType.none) {
        _showPrompt();
      }
    });
  }

  void _showPrompt() {
    if (_promptOpen || !mounted) return;
    _promptOpen = true;
    LocationFallbackPrompt.show(
      context,
      locationProvider: widget.locationProvider,
    ).whenComplete(() {
      _promptOpen = false;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.locationProvider.issueType != LocationIssueType.none) {
      widget.locationProvider.evaluateLocationState().then((issue) {
        if (issue == LocationIssueType.none && _promptOpen && mounted) {
          Navigator.of(context).maybePop();
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CustomChangeNotifierProvider<LocationProvider>(
      notifier: widget.locationProvider,
      child: const Scaffold(body: SizedBox.shrink()),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await NativeStorageService().clear();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel(NativeChannelConstants.locationChannel),
      null,
    );
  });

  group('Legacy Android Diagnostics & MethodChannel Error Mapping', () {
    test('Parses legacy Android LOCATION_MODE and Play Services fields', () {
      final diag = OemLocationDiagnostics.fromMap({
        'manufacturer': 'samsung',
        'model': 'SM-J701F',
        'sdkInt': 27,
        'isLocationEnabled': true,
        'isDeviceOnlyMode': true,
        'isGooglePlayServicesAvailable': false,
        'isPermissionPermanentlyDenied': false,
        'gpsProviderEnabled': true,
        'networkProviderEnabled': false,
        'hasFineLocation': true,
        'hasCoarseLocation': true,
        'isApproximateOnly': false,
      });

      expect(diag.sdkInt, 27);
      expect(diag.isDeviceOnlyMode, isTrue);
      expect(diag.isGooglePlayServicesAvailable, isFalse);
      expect(diag.isLocationCompletelyDisabled, isFalse);
    });

    test('Maps LOCATION_SERVICES_DISABLED PlatformException to serviceDisabled',
        () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(NativeChannelConstants.locationChannel),
        (MethodCall call) async {
          if (call.method ==
              NativeChannelConstants.methodCheckLocationPermissions) {
            return true;
          }
          if (call.method ==
              NativeChannelConstants.methodGetCurrentLocation) {
            throw PlatformException(
              code: 'LOCATION_SERVICES_DISABLED',
              message: 'Location services are turned off.',
            );
          }
          return null;
        },
      );

      final service = LocationService();
      final result = await service.fetchCurrentPositionDetailed();
      expect(result.status, LocationFetchStatus.serviceDisabled);
      service.dispose();
    });

    test('Maps GPS_HARDWARE_TIMEOUT PlatformException to timeout', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel(NativeChannelConstants.locationChannel),
        (MethodCall call) async {
          if (call.method ==
              NativeChannelConstants.methodCheckLocationPermissions) {
            return true;
          }
          if (call.method ==
              NativeChannelConstants.methodGetCurrentLocation) {
            throw PlatformException(
              code: 'GPS_HARDWARE_TIMEOUT',
              message: 'No GPS fix within 12s.',
            );
          }
          return null;
        },
      );

      final service = LocationService();
      final result = await service.fetchCurrentPositionDetailed();
      expect(result.status, LocationFetchStatus.timeout);
      service.dispose();
    });
  });

  group('LocationFallbackPrompt Cause-Specific Rendering & Actions', () {
    testWidgets(
        'serviceDisabled shows Turn On Location and Enter Location Manually',
        (tester) async {
      final fake = _FakeLocationService()
        ..mockDiagnostics = const OemLocationDiagnostics(
          isLocationEnabled: false,
          gpsProviderEnabled: false,
          networkProviderEnabled: false,
        );
      final locProv = LocationProvider(locationService: fake, autoStart: false);
      await locProv.evaluateLocationState();

      expect(locProv.issueType, LocationIssueType.serviceDisabled);

      bool manualTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationFallbackPrompt(
              issue: locProv.currentIssue,
              onTurnOnLocation: () async {
                await locProv.promptLocationAccuracy();
              },
              onEnterManually: () {
                manualTapped = true;
              },
            ),
          ),
        ),
      );

      expect(find.text('Turn On Location'), findsOneWidget);
      expect(find.text('Enter Location Manually'), findsOneWidget);
      expect(
        find.textContaining('Location is turned off on your phone'),
        findsOneWidget,
      );

      await tester.tap(find.text('Turn On Location'));
      await tester.pump();
      expect(fake.promptAccuracyCalled, isTrue);

      await tester.tap(find.text('Enter Location Manually'));
      await tester.pump();
      expect(manualTapped, isTrue);
      locProv.dispose();
    });

    testWidgets(
        'permissionDenied and permissionPermanentlyDenied render distinct actions',
        (tester) async {
      final fake = _FakeLocationService()..mockPermissionStatus = false;
      final locProv = LocationProvider(locationService: fake, autoStart: false);
      await locProv.evaluateLocationState();

      expect(locProv.issueType, LocationIssueType.permissionDenied);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationFallbackPrompt(
              issue: locProv.currentIssue,
              onAllowLocation: () async {},
              onEnterManually: () {},
            ),
          ),
        ),
      );

      expect(find.text('Allow Location'), findsOneWidget);
      expect(find.text('Enter Location Manually'), findsOneWidget);
      expect(
        find.textContaining('Location permission is required'),
        findsOneWidget,
      );

      // Now permanently denied
      fake.mockDiagnostics = const OemLocationDiagnostics(
        isPermissionPermanentlyDenied: true,
      );
      await locProv.evaluateLocationState();
      expect(locProv.issueType, LocationIssueType.permissionPermanentlyDenied);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LocationFallbackPrompt(
              issue: locProv.currentIssue,
              onOpenAppSettings: () async {
                await locProv.openAppSettings();
              },
              onEnterManually: () {},
            ),
          ),
        ),
      );

      expect(find.text('Open App Settings'), findsOneWidget);
      expect(find.text('Enter Location Manually'), findsOneWidget);
      expect(
        find.textContaining('Location permission is blocked in your phone settings'),
        findsOneWidget,
      );

      await tester.tap(find.text('Open App Settings'));
      await tester.pump();
      expect(fake.openAppSettingsCalled, isTrue);
      locProv.dispose();
    });

    testWidgets(
        'hardwareOrTimeout explains cause and opens AddressSearchScreen manually',
        (tester) async {
      final fake = _FakeLocationService()
        ..mockFetchResult =
            const LocationFetchResult(LocationFetchStatus.timeout);
      final locProv = LocationProvider(locationService: fake, autoStart: false);
      await locProv.evaluateLocationState();

      expect(locProv.issueType, LocationIssueType.hardwareOrTimeout);

      await tester.pumpWidget(
        CustomChangeNotifierProvider<LocationProvider>(
          notifier: locProv,
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: LocationFallbackPrompt(
                  issue: locProv.currentIssue,
                  onRetryGps: () async {},
                  onEnterManually: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const AddressSearchScreen(
                          title: 'Set Pickup Location',
                          isPickup: true,
                          autoFocusSearch: true,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );

      expect(
        find.textContaining('Location is not working on your phone right now'),
        findsOneWidget,
      );
      expect(find.text('Enter Location Manually'), findsOneWidget);
      expect(find.text('Try GPS Again'), findsOneWidget);

      await tester.tap(find.text('Enter Location Manually'));
      await tester.pumpAndSettle();

      expect(find.byType(AddressSearchScreen), findsOneWidget);
      expect(find.text('Choose on Map'), findsOneWidget);
      locProv.dispose();
    });

    testWidgets(
        'Auto-recovers and dismisses prompt when AppLifecycleState.resumed fires',
        (tester) async {
      final fake = _FakeLocationService()
        ..mockDiagnostics = const OemLocationDiagnostics(
          isLocationEnabled: false,
          gpsProviderEnabled: false,
          networkProviderEnabled: false,
        );
      final locProv = LocationProvider(locationService: fake, autoStart: false);
      await locProv.evaluateLocationState();
      expect(locProv.issueType, LocationIssueType.serviceDisabled);

      await tester.pumpWidget(
        MaterialApp(
          home: _LifecycleRecoveryHost(locationProvider: locProv),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('location_fallback_prompt')), findsOneWidget);

      // Simulate user enabling Location in Phone Settings and returning to app
      fake.mockDiagnostics = const OemLocationDiagnostics(
        isLocationEnabled: true,
        gpsProviderEnabled: true,
        networkProviderEnabled: true,
      );
      fake.mockFetchResult = const LocationFetchResult(
        LocationFetchStatus.ok,
        NativeLocationPoint(latitude: 31.2785, longitude: 72.3317),
      );

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      // Drain the 2.5s reverse-geocode timeout timer started by refreshAddress.
      await tester.pump(const Duration(seconds: 3));

      expect(locProv.issueType, LocationIssueType.none);
      expect(locProv.hasResolvedRealLocation, isTrue);
      expect(find.byKey(const Key('location_fallback_prompt')), findsNothing);
      locProv.dispose();
    });
  });
}
