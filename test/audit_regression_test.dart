import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/services/runtime_device_profiler.dart';
import 'package:swiftride/domain/models/ride_model.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/domain/models/vehicle_type.dart';
import 'package:swiftride/presentation/view_models/rider_view_model.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/services/ad_service.dart';

void main() {
  group('Audit Regression Tests', () {
    test('AuthProvider.switchRole preserves UserRole.both and hasBeenOnlineAsDriver across mode switches', () {
      final auth = AuthProvider();
      auth.updateUser(
        AppUser(
          id: 'uid_dual_1',
          fullName: 'Dual User',
          role: UserRole.passenger,
          createdAt: DateTime(2026, 1, 1),
        ),
      );

      auth.switchRole(UserRole.driver);
      expect(auth.activeRole, UserRole.driver);
      expect(auth.currentUser.role, UserRole.both);
      expect(auth.currentUser.hasBeenOnlineAsDriver, isTrue);

      auth.switchRole(UserRole.passenger);
      expect(auth.activeRole, UserRole.passenger);
      expect(auth.currentUser.role, UserRole.both);
      expect(auth.currentUser.hasBeenOnlineAsDriver, isTrue);
    });

    test('AdVisibilityPolicy shows bottom banner when Driver Mode is Online idle, hides when actively driving', () {
      expect(
        AdVisibilityPolicy.shouldShowAds(
          role: UserRole.driver,
          isDriverOnline: true,
        ),
        isTrue,
      );
      expect(
        AdVisibilityPolicy.shouldShowBottomBanner(
          role: UserRole.driver,
          isDriverOnline: true,
          isUtilityRoute: true,
        ),
        isTrue,
      );
      expect(
        AdVisibilityPolicy.shouldShowBottomBanner(
          role: UserRole.driver,
          isDriverOnline: true,
          isNavigationActive: true,
        ),
        isFalse,
      );
    });

    test('RiderViewModel ignores notifyListeners after dispose without throwing', () {
      final vm = RiderViewModel();
      vm.dispose();
      // Should be a safe no-op after dispose()
      expect(() => vm.notifyListeners(), returnsNormally);
    });

    test('VehiclePoolingProfile seat caps match VehicleType.seats across all vehicles', () {
      for (final type in VehicleType.values) {
        final profile = VehiclePoolingProfile.forVehicle(type);
        expect(profile.maxPassengerSeats, type.seats);
      }
    });

    test('RuntimeDeviceProfiler memory relief locks survival tier and clears cleanly for testing', () {
      final profiler = RuntimeDeviceProfiler.instance;
      profiler.resetForTesting();
      expect(profiler.tier, DevicePerformanceTier.ultra);
      profiler.didHaveMemoryPressure();
      expect(profiler.tier, DevicePerformanceTier.survival);
      expect(profiler.enableBackdropBlur, isFalse);
      profiler.resetForTesting();
      expect(profiler.tier, DevicePerformanceTier.ultra);
    });
  });
}
