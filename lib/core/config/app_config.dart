/// Central driver verification & driving license grace-period policy flags.
///
/// Mirrors `functions/src/config/verificationPolicy.ts` so client UI,
/// local validation, and Cloud Functions enforce identical thresholds.
const bool kRequireCnicToGoOnline = true;
const bool kRequireLicenseAtRegistration = false;
const bool kEnableLicenseGracePeriod = true;
const int kLicenseGraceMaxRides = 15;
const int kLicenseGraceMaxDays = 14;

/// Gates verbose technical error details (stack snippets, codes) in the
/// in-Scaffold error log panel.
/// TODO: Flip to `false` before publishing to Google Play / App Store.
const bool kShowInAppErrorLogs = true;
