import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/services/native/native_storage_service.dart';
import 'package:swiftride/services/offline_trip_milestone_queue.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OfflineTripMilestoneQueue & Local PIN Vault', () {
    test('verifies 4-digit PIN locally via cached snapshot and locks out after 5 invalid attempts', () async {
      var now = DateTime(2026, 12, 16, 14, 0, 0);
      final storage = NativeStorageService();
      final queue = OfflineTripMilestoneQueue(
        storage: storage,
        now: () => now,
      );
      await queue.bindUser('driver_pin_test');
      await queue.clearAll();

      final ride = RideModel(
        id: 'ride_pin_1',
        riderId: 'rider_1',
        driverId: 'driver_pin_test',
        pickup: const LocationPoint(
          latitude: 31.5204,
          longitude: 74.3587,
          address: 'Liberty',
        ),
        dropoff: const LocationPoint(
          latitude: 31.4700,
          longitude: 74.4100,
          address: 'DHA',
        ),
        distanceKm: 8.5,
        durationMin: 18.0,
        suggestedFare: 450,
        offeredFare: 450,
        acceptedFare: 450,
        status: RideStatus.accepted,
        pin: '4829',
        createdAt: now,
      );

      await queue.cacheActiveRideSnapshot('driver_pin_test', ride);

      // Wrong PIN 5 times triggers 60s lockout
      for (var i = 0; i < 4; i++) {
        final bad = await queue.verifyPinLocally('ride_pin_1', '0000', uid: 'driver_pin_test');
        expect(bad.isValid, isFalse);
        expect(bad.isLockedOut, isFalse);
      }
      final fifth = await queue.verifyPinLocally('ride_pin_1', '0000', uid: 'driver_pin_test');
      expect(fifth.isValid, isFalse);
      expect(fifth.isLockedOut, isTrue);

      // Even the right PIN is blocked during the 60s lockout window
      final blocked = await queue.verifyPinLocally('ride_pin_1', '4829', uid: 'driver_pin_test');
      expect(blocked.isValid, isFalse);
      expect(blocked.isLockedOut, isTrue);

      // Advancing past 60s unlocks and verifies locally
      now = now.add(const Duration(seconds: 65));
      final ok = await queue.verifyPinLocally('ride_pin_1', '4829', uid: 'driver_pin_test');
      expect(ok.isValid, isTrue);
      expect(ok.isLockedOut, isFalse);
    });

    test('persists milestones across instance restart and replays strictly in FIFO order', () async {
      final storage = NativeStorageService();
      final q1 = OfflineTripMilestoneQueue(storage: storage);
      await q1.bindUser('driver_fifo_test');
      await q1.clearAll();

      await q1.enqueue(QueuedTripMilestone(
        rideId: 'r_fifo',
        driverId: 'driver_fifo_test',
        action: 'DRIVER_ARRIVED',
        clientTimestampMs: 1000,
      ));
      await q1.enqueue(QueuedTripMilestone(
        rideId: 'r_fifo',
        driverId: 'driver_fifo_test',
        action: 'IN_PROGRESS',
        enteredPin: '1234',
        clientTimestampMs: 2000,
      ));
      await q1.enqueue(QueuedTripMilestone(
        rideId: 'r_fifo',
        driverId: 'driver_fifo_test',
        action: 'ARRIVED_AT_STOP',
        stopIndex: 0,
        clientTimestampMs: 3000,
      ));
      await q1.enqueue(QueuedTripMilestone(
        rideId: 'r_fifo',
        driverId: 'driver_fifo_test',
        action: 'COMPLETE_STOP',
        stopIndex: 0,
        clientTimestampMs: 4000,
      ));
      await q1.enqueue(QueuedTripMilestone(
        rideId: 'r_fifo',
        driverId: 'driver_fifo_test',
        action: 'COMPLETED',
        clientTimestampMs: 5000,
      ));

      // Simulate app restart with a brand new queue instance reading from storage
      final q2 = OfflineTripMilestoneQueue(storage: storage);
      await q2.bindUser('driver_fifo_test');
      expect(q2.pendingCount, 5);

      final replayed = <String>[];
      final synced = await q2.flushQueue(
        executor: (m) async {
          replayed.add(
            m.stopIndex != null ? '${m.action}:${m.stopIndex}' : m.action,
          );
          return m.action == 'DRIVER_ARRIVED'
              ? MilestoneReplayOutcome.alreadySynced
              : MilestoneReplayOutcome.synced;
        },
      );

      expect(synced, 5);
      expect(q2.pendingCount, 0);
      expect(replayed, [
        'DRIVER_ARRIVED',
        'IN_PROGRESS',
        'ARRIVED_AT_STOP:0',
        'COMPLETE_STOP:0',
        'COMPLETED',
      ]);
    });
  });
}
