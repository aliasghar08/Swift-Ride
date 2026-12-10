/// Central driver verification & driving license grace-period policy flags.
///
/// Mirrors `functions/src/config/verificationPolicy.ts` so client UI,
/// local validation, and Cloud Functions enforce identical thresholds.
const bool kRequireCnicToGoOnline = true;
const bool kRequireLicenseAtRegistration = false;
const bool kEnableLicenseGracePeriod = true;
const int kLicenseGraceMaxRides = 15;
const int kLicenseGraceMaxDays = 14;
