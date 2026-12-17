import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/providers/ride_provider.dart';
import 'package:swiftride/services/firestore/firestore_ride_service.dart';
import 'package:swiftride/services/ride_dispatch_service.dart';

class _TimeoutThenAcceptedDispatchService extends RideDispatchService {
  _TimeoutThenAcceptedDispatchService({super.rideService}) : super(firestore: null);

  @override
  Future<RideAcceptOutcome> acceptRide({
    required String rideId,
    required String driverName,
    required String vehicleInfo,
    double? acceptedFare,
    String? fallbackDemoDriverId,
    String? expectedPhone,
    void Function(bool)? onRequiresReauth,
    int? clockOffsetMs,
  }) async {
    lastAcceptErrorCode = 'deadline-exceeded';
    lastAcceptErrorMessage = 'Connection timed out while accepting ride.';
    return RideAcceptOutcome.error;
  }
}

void main() {
  test('acceptRideAtomically reconciles to accepted when server committed before timeout', () async {
    final committedRide = RideModel(
      id: 'ride_timeout_1',
      riderId: 'rider_1',
      driverId: 'driver_1',
      pickup: const LocationPoint(latitude: 31.27, longitude: 72.33, address: 'Pickup'),
      dropoff: const LocationPoint(latitude: 31.29, longitude: 72.35, address: 'Dropoff'),
      vehicleType: 'bike',
      offeredFare: 110,
      suggestedFare: 110,
      acceptedFare: 110,
      distanceKm: 4.2,
      durationMin: 12,
      pin: '1234',
      status: RideStatus.accepted,
      createdAt: DateTime.now(),
    );

    final firestore = FirestoreRideService();
    firestore.putMemoryRide(committedRide);

    final provider = RideProvider(
      firestore: firestore,
      dispatchService: _TimeoutThenAcceptedDispatchService(rideService: firestore),
    );

    final driver = DriverProfile(
      userId: 'driver_1',
      licenseNumber: 'LHR-9988',
      subscriptionExpiresAt: DateTime.now().add(const Duration(days: 30)),
      createdAt: DateTime.now(),
      vehicle: const VehicleInfo(
        make: 'Honda',
        model: 'CD 70',
        year: 2022,
        plate: 'JGB-292',
        color: 'Red',
      ),
      cnicStatus: 'verified',
    );

    final outcome = await provider.acceptRideAtomically(
      rideId: 'ride_timeout_1',
      driver: driver,
      driverName: 'Captain Test',
      acceptedFare: 110,
    );

    expect(outcome, RideAcceptOutcome.accepted);
    expect(provider.currentRide?.id, 'ride_timeout_1');
    expect(provider.currentRide?.status, RideStatus.accepted);
    expect(provider.errorLogs, isEmpty);

    provider.dispose();
  });
}
