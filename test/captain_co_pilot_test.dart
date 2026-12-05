import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/demand_hotspot_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/driver/widgets/captain_co_pilot_sheet.dart';
import 'package:swiftride/presentation/view_models/driver_view_model.dart';
import 'package:swiftride/providers/driver_provider.dart';
import 'package:swiftride/services/firestore/firestore_driver_service.dart';

class _FakeFirestoreDriverService implements FirestoreDriverService {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    CaptainCoPilotService.instance.cloudCallerForTesting = null;
    CaptainCoPilotService.instance.consentCheckerForTesting = null;
  });

  group('CaptainCoPilotService Zone Ranking & Heuristic Fallback', () {
    test('Ranks nearby high-demand hotspots above distant ones by net opportunity',
        () {
      final now = DateTime.now();
      final hotspots = [
        DemandHotspot(
          cellId: 'far_cell',
          lat: 31.3800,
          lng: 72.4200,
          demandScore: 0.65,
          surgeMultiplier: 1.2,
          requestCount: 3,
          driverCount: 1,
          radiusM: 650,
          updatedAt: now,
          expiresAt: now.add(const Duration(minutes: 10)),
        ),
        DemandHotspot(
          cellId: 'near_hot',
          lat: 31.2700,
          lng: 72.3200,
          demandScore: 0.90,
          surgeMultiplier: 1.5,
          requestCount: 8,
          driverCount: 1,
          radiusM: 650,
          updatedAt: now,
          expiresAt: now.add(const Duration(minutes: 10)),
        ),
      ];

      final advice = CaptainCoPilotService.buildLocalHeuristicAdvice(
        driverLat: 31.2681,
        driverLng: 72.3181,
        vehicleType: VehicleType.car,
        weeklyCompletedRides: 5,
        autoAcceptEnabled: false,
        hotspots: hotspots,
      );

      expect(advice.recommendedZones.length, 2);
      expect(advice.recommendedZones.first.requestCountOrLabel, isTrue);
      expect(
        advice.recommendedZones.first.distanceKm,
        lessThan(advice.recommendedZones.last.distanceKm),
      );
      expect(advice.romanUrduVoiceScript, contains('sawariyan'));
    });

    test('Falls back to local heuristic when AI consent is disabled', () async {
      bool cloudCalled = false;
      CaptainCoPilotService.instance.consentCheckerForTesting = () async => false;
      CaptainCoPilotService.instance.cloudCallerForTesting = (_) async {
        cloudCalled = true;
        return {};
      };

      final advice = await CaptainCoPilotService.instance.fetchAdvice(
        driverLat: 31.2681,
        driverLng: 72.3181,
        vehicleType: VehicleType.bike,
        isOnline: true,
        weeklyCompletedRides: 10,
        autoAcceptEnabled: false,
      );

      expect(cloudCalled, isFalse);
      expect(advice.source, 'heuristic');
      expect(advice.recommendedZones, isNotEmpty);
      expect(advice.actionItems, isNotEmpty);
    });
  });

  group('CaptainCoPilotSheet Widget & 1-Tap Action Tests', () {
    testWidgets(
        'Shows inline opt-in when consent disabled, triggers 1-tap navigation, Auto-Accept, and Voice',
        (tester) async {
      CaptainCoPilotService.instance.consentCheckerForTesting = () async => false;

      final vm = DriverViewModel();
      final driverProv = DriverProvider(
        firestoreService: _FakeFirestoreDriverService(),
      );
      driverProv.setDriverProfileForTesting(
        DriverProfile.empty(userId: 'cap_1').copyWith(
          isVerified: true,
          weeklyCompletedRides: 11,
          vehicle: const VehicleInfo(
            make: 'Honda',
            model: 'CD 70',
            year: 2023,
            plate: 'JHG-23-101',
            color: 'Red',
            type: 'bike',
          ),
        ),
      );

      CoPilotRecommendedZone? navigatedZone;
      String? spokenText;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () {
                  CaptainCoPilotSheet.show(
                    context,
                    viewModel: vm,
                    driverProvider: driverProv,
                    driverLat: 31.2681,
                    driverLng: 72.3181,
                    isOnline: true,
                    onNavigateToZone: (z) => navigatedZone = z,
                    onSpeakVoice: (text) => spokenText = text,
                  );
                },
                child: const Text('Open Co-Pilot'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Co-Pilot'));
      await tester.pumpAndSettle();

      // Inline opt-in card is visible
      expect(find.byKey(const Key('copilot_inline_opt_in_card')), findsOneWidget);
      expect(find.text('Enable AI Co-Pilot'), findsOneWidget);

      // 1-Tap Roman Urdu Voice ("Sunein")
      await tester.tap(find.byKey(const Key('copilot_voice_sunein_btn')));
      await tester.pump();
      expect(spokenText, isNotNull);
      expect(spokenText, contains('sawariyan'));

      // 1-Tap Auto-Accept action
      expect(vm.autoAcceptAiValuedRides, isFalse);
      await tester.ensureVisible(find.byKey(const Key('copilot_action_1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('copilot_action_1')));
      await tester.pump();
      expect(vm.autoAcceptAiValuedRides, isTrue);

      // 1-Tap Go Now navigation closes sheet and returns selected zone
      await tester.ensureVisible(find.byKey(const Key('copilot_go_now_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('copilot_go_now_0')));
      await tester.pumpAndSettle();
      expect(navigatedZone, isNotNull);
      expect(find.byKey(const Key('captain_co_pilot_sheet')), findsNothing);

      vm.dispose();
    });
  });
}

extension on CoPilotRecommendedZone {
  bool get requestCountOrLabel => name.contains('8 requests');
}
