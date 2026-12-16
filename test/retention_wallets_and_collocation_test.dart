import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/driver_khata_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/presentation/common/exact_change_dialog.dart';
import 'package:swiftride/services/driver_khata_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Pakistani Digital Wallets & Khata Split', () {
    test('AppUser serializes raastId, jazzCashNumber, and easyPaisaNumber cleanly', () {
      final user = AppUser(
        id: 'cap_1',
        fullName: 'Captain Tariq',
        phone: '+923087502250',
        role: UserRole.driver,
        createdAt: DateTime(2026, 12, 16),
        raastId: 'PK36SCBL0000001123456702',
        jazzCashNumber: '03011112222',
        easyPaisaNumber: '03451112222',
      );

      final map = user.toMap();
      expect(map['raastId'], 'PK36SCBL0000001123456702');
      expect(map['jazzCashNumber'], '03011112222');
      expect(map['easyPaisaNumber'], '03451112222');

      final roundtrip = AppUser.fromMap(map, docId: 'cap_1');
      expect(roundtrip.raastId, 'PK36SCBL0000001123456702');
      expect(roundtrip.jazzCashNumber, '03011112222');
      expect(roundtrip.easyPaisaNumber, '03451112222');
    });

    test('DriverDailyKhata tracks totalDigitalCollected separately from totalGrossCashCollected', () async {
      final service = DriverKhataService();
      await service.resetToday();

      await service.recordCompletedTrip(
        cashCollected: 300,
        fuelExpense: 80,
        maintenanceReserve: 20,
      );
      final updated = await service.recordCompletedTrip(
        cashCollected: 0,
        digitalCollected: 450,
        fuelExpense: 100,
        maintenanceReserve: 25,
      );

      expect(updated.totalGrossCashCollected, 300);
      expect(updated.totalDigitalCollected, 450);
      expect(updated.totalGrossEarnings, 750);

      final roundtrip = DriverDailyKhata.fromMap(updated.toMap());
      expect(roundtrip.totalGrossCashCollected, 300);
      expect(roundtrip.totalDigitalCollected, 450);
    });

    testWidgets('ExactChangeDialog renders Raast QR / Wallet tab in PK and hides it outside PK', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      ExactChangeResult? confirmed;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ExactChangeDialog(
              fare: 450,
              supportsPakistaniWallets: true,
              raastId: 'PK36SCBL0000001123456702',
              jazzCashNumber: '03011112222',
              easyPaisaNumber: '03451112222',
              onConfirm: (res) async => confirmed = res,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Cash Notes'), findsOneWidget);
      expect(find.text('Raast QR / Wallet'), findsOneWidget);

      await tester.tap(find.text('Raast QR / Wallet'));
      await tester.pumpAndSettle();

      expect(find.text('PK36SCBL0000001123456702'), findsOneWidget);
      expect(find.text('03011112222'), findsOneWidget);
      expect(find.text('03451112222'), findsOneWidget);

      await tester.ensureVisible(
        find.text('Confirm Digital Payment Received'),
      );
      await tester.tap(find.text('Confirm Digital Payment Received'));
      await tester.pumpAndSettle();
      expect(confirmed?.paymentMethod, 'DIGITAL_WALLET');

      // Outside PK -> Pakistani wallet tab is hidden
      await tester.pumpWidget(
        const MaterialApp(
          key: ValueKey('outside_pk'),
          home: Scaffold(
            body: ExactChangeDialog(
              fare: 20,
              supportsPakistaniWallets: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Raast QR / Wallet'), findsNothing);
    });
  });
}
