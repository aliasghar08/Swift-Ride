import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_khata_model.dart';
import 'package:swiftride/domain/models/driver_profile_model.dart';
import 'package:swiftride/domain/models/location_point_model.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/ride_status.dart';
import 'package:swiftride/domain/models/vehicle_info_model.dart';
import 'package:swiftride/presentation/common/digital_settlement_sheet.dart';

void main() {
  group('Digital Wallet Settlement & Khata', () {
    test('DriverProfile and RideModel serialize wallet and dual-confirmation fields', () {
      final profile = DriverProfile(
        userId: 'drv_w1',
        licenseNumber: 'LHR-1122',
        vehicle: const VehicleInfo(
          make: 'Suzuki',
          model: 'Alto',
          year: 2023,
          color: 'White',
          plate: 'LEB-1234',
        ),
        subscriptionExpiresAt: DateTime(2027, 1, 1),
        createdAt: DateTime(2026, 12, 16),
        raastId: 'PK36SCBL0000001123456702',
        jazzCashNumber: '03001234567',
        easyPaisaNumber: '03451234567',
        walletAccountTitle: 'Ali Asghar',
      );

      final parsedProfile = DriverProfile.fromMap(profile.toMap(), docId: 'drv_w1');
      expect(parsedProfile.raastId, 'PK36SCBL0000001123456702');
      expect(parsedProfile.jazzCashNumber, '03001234567');
      expect(parsedProfile.easyPaisaNumber, '03451234567');
      expect(parsedProfile.walletAccountTitle, 'Ali Asghar');

      final ride = RideModel(
        id: 'ride_w1',
        riderId: 'u1',
        pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'A'),
        dropoff: const LocationPoint(latitude: 31.47, longitude: 74.41, address: 'B'),
        distanceKm: 5.0,
        durationMin: 12.0,
        suggestedFare: 300,
        offeredFare: 300,
        acceptedFare: 300,
        paymentMethod: 'raast_qr',
        digitalPaymentConfirmedByPassenger: true,
        digitalPaymentConfirmedByDriver: false,
        pin: '1234',
        status: RideStatus.completed,
        createdAt: DateTime(2026, 12, 16),
      );

      final parsedRide = RideModel.fromMap(ride.toMap(), docId: ride.id);
      expect(parsedRide.paymentMethod, 'raast_qr');
      expect(parsedRide.digitalPaymentConfirmedByPassenger, isTrue);
      expect(parsedRide.digitalPaymentConfirmedByDriver, isFalse);
    });

    testWidgets('DigitalSettlementSheet renders fare, handle, and confirmation actions', (tester) async {
      var switchedToCash = false;
      var driverConfirmed = false;

      final profile = DriverProfile(
        userId: 'drv_w1',
        licenseNumber: 'LHR-1122',
        vehicle: const VehicleInfo(
          make: 'Suzuki',
          model: 'Alto',
          year: 2023,
          color: 'White',
          plate: 'LEB-1234',
        ),
        subscriptionExpiresAt: DateTime(2027, 1, 1),
        createdAt: DateTime(2026, 12, 16),
        jazzCashNumber: '03001234567',
        walletAccountTitle: 'Ali Asghar',
      );

      final ride = RideModel(
        id: 'ride_w1',
        riderId: 'u1',
        pickup: const LocationPoint(latitude: 31.52, longitude: 74.35, address: 'A'),
        dropoff: const LocationPoint(latitude: 31.47, longitude: 74.41, address: 'B'),
        distanceKm: 5.0,
        durationMin: 12.0,
        suggestedFare: 300,
        offeredFare: 300,
        acceptedFare: 300,
        paymentMethod: 'jazzcash',
        pin: '1234',
        status: RideStatus.completed,
        createdAt: DateTime(2026, 12, 16),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DigitalSettlementSheet(
              ride: ride,
              driverProfile: profile,
              isDriver: true,
              onDriverConfirmed: () => driverConfirmed = true,
              onSwitchToCash: () => switchedToCash = true,
            ),
          ),
        ),
      );

      expect(find.text('Digital Settlement • JazzCash'), findsOneWidget);
      expect(find.text('PKR 300'), findsOneWidget);
      expect(find.text('03001234567'), findsOneWidget);

      await tester.tap(find.text('Confirm Payment Received'));
      expect(driverConfirmed, isTrue);

      await tester.tap(find.text('Switch to Cash'));
      expect(switchedToCash, isTrue);
    });

    test('DriverDailyKhata separates digitalEarningsPkr from cash and applies 2% fee', () {
      var khata = DriverDailyKhata(date: DateTime(2026, 12, 16));
      khata = khata.addTrip(
        cashCollected: 500,
        fuelExpense: 100,
        maintenanceReserve: 40,
      );
      khata = khata.addTrip(
        cashCollected: 0,
        digitalCollected: 500,
        fuelExpense: 100,
        maintenanceReserve: 40,
      );

      expect(khata.totalGrossCashCollected, 500);
      expect(khata.digitalEarningsPkr, 500);
      expect(khata.totalGrossEarnings, 1000);
      expect(khata.platformCommission, 20.0); // 2% of 1000
      expect(khata.netCashProfit, 700.0); // 1000 - (200 + 80 + 20)
    });
  });
}
