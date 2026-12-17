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

export function isDriverCnicCleared(driverData?: Record<string, unknown> | null): boolean {
  if (!driverData) return false;
  const cnicStatus = String(driverData.cnicStatus ?? '').trim().toLowerCase();
  if (cnicStatus === 'verified') return true;
  const frontStatus = String(driverData.cnicFrontStatus ?? '').trim().toLowerCase();
  const backStatus = String(driverData.cnicBackStatus ?? '').trim().toLowerCase();
  if (frontStatus === 'verified' && backStatus === 'verified') return true;
  return driverData.isVerified === true;
}

export function isDriverLicenseCleared(driverData?: Record<string, unknown> | null): boolean {
  if (!driverData) return false;
  return String(driverData.licenseStatus ?? '').trim().toLowerCase() === 'verified';
}
