import { describe, it, expect } from 'vitest';
import { isDriverCnicCleared, isDriverLicenseCleared } from '../src/config/verificationPolicy';
import { REQUIRE_CNIC_VERIFICATION, REQUIRE_LICENSE_VERIFICATION } from '../src/config/constants';

describe('Optional-License Verification Policy', () => {
  it('enforces CNIC verification while keeping Driving License optional', () => {
    expect(REQUIRE_CNIC_VERIFICATION).toBe(true);
    expect(REQUIRE_LICENSE_VERIFICATION).toBe(false);
  });

  it('clears a CNIC-verified driver even when isVerified=false, verificationStatus=PENDING, and licenseStatus=unverified', () => {
    const liveDoc = {
      cnicStatus: 'verified',
      cnicFrontStatus: 'VERIFIED',
      cnicBackStatus: 'VERIFIED',
      licenseStatus: 'unverified',
      isVerified: false,
      verificationStatus: 'PENDING',
    };
    expect(isDriverCnicCleared(liveDoc)).toBe(true);
    expect(isDriverLicenseCleared(liveDoc)).toBe(false);
  });

  it('clears a driver when front and back CNIC statuses are uppercase VERIFIED even if cnicStatus is stale', () => {
    const doc = {
      cnicStatus: 'pending',
      cnicFrontStatus: 'VERIFIED',
      cnicBackStatus: 'VERIFIED',
      isVerified: false,
    };
    expect(isDriverCnicCleared(doc)).toBe(true);
  });

  it('rejects unverified drivers missing both cnicStatus and verified front/back', () => {
    expect(isDriverCnicCleared({ cnicStatus: 'pending', cnicFrontStatus: 'VERIFIED', cnicBackStatus: 'PENDING', isVerified: false })).toBe(false);
    expect(isDriverCnicCleared(null)).toBe(false);
  });
});
