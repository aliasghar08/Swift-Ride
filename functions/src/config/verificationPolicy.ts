/**
 * Central driver verification & driving license grace-period policy constants.
 * Mirrors `lib/core/config/app_config.dart` on the Flutter client.
 */
export const VERIFICATION_POLICY = {
  REQUIRE_CNIC_TO_GO_ONLINE: true,
  REQUIRE_LICENSE_AT_REGISTRATION: false,
  ENABLE_LICENSE_GRACE_PERIOD: true,
  LICENSE_GRACE_MAX_RIDES: 15,
  LICENSE_GRACE_MAX_DAYS: 14,
} as const;
