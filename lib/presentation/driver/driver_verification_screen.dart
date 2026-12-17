import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart' show User;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';

import '../../core/network/network_connectivity_service.dart';
import '../../core/services/app_diagnostic_log_service.dart';
import '../common/app_diagnostic_ui.dart';
import '../common/inline_diagnostic_strip.dart';
import '../../services/auth_service.dart';
import '../../services/firestore/firestore_driver_service.dart';
import '../../services/native/native_media_service.dart';
import '../auth/phone_auth_screen.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/cnic_validator.dart';
import '../../core/utils/vehicle_validator.dart';
import '../../domain/models/driver_document_model.dart';
import '../../domain/models/vehicle_info_model.dart';
import '../../domain/models/vehicle_presets.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../services/referral_link_service.dart';
import '../common/ai_consent_dialog.dart';
import '../common/feedback_issue_sheet.dart';
import '../view_models/responsive_layout_helper.dart';

/// Screen allowing drivers to input vehicle legal and visual specifications,
/// upload official documents (CNIC, Driving License), and verify them immediately
/// via Google Gemini AI with persistent Firestore storage.
class DriverVerificationScreen extends StatefulWidget {
  final NetworkConnectivityService? connectivityService;
  final Directory? durableRootOverride;
  final Future<User?> Function({String? phoneNumber, String? expectedUid})?
      ensureAuthOverride;
  final Future<void> Function()? signInFlowOverride;

  const DriverVerificationScreen({
    super.key,
    this.connectivityService,
    this.durableRootOverride,
    this.ensureAuthOverride,
    this.signInFlowOverride,
  });

  /// Returns the badge label for the AI Verification Verdict modal.
  /// Never displays `"XX% Match"` on rejected documents.
  @visibleForTesting
  static String aiVerdictBadgeLabel(DriverDocumentModel doc) {
    if (doc.isVerified) {
      return '${(doc.confidence * 100).toInt()}% Match';
    }
    return doc.isRejected ? 'Scan Rejected' : 'Needs Clearer Photo';
  }

  @override
  State<DriverVerificationScreen> createState() =>
      _DriverVerificationScreenState();
}

class _DriverVerificationScreenState extends State<DriverVerificationScreen>
    with WidgetsBindingObserver {
  static const String _staleFileMessage =
      'Selected photo is no longer available on device. Please select it again.';

  final Map<DriverDocumentType, File?> _selectedFiles = {};
  final Map<DriverDocumentType, bool> _isVerifyingType = {};
  bool _initialized = false;
  DriverProvider? _listeningDriverProv;
  StreamSubscription<bool>? _connectivitySub;
  bool _isOnline = true;
  String? _staleFileWarning;
  String? _verificationError;
  bool _isAuthMissing = false;

  NetworkConnectivityService get _connectivity =>
      widget.connectivityService ?? NetworkConnectivityService.instance;

  late final TextEditingController _makeController;
  late final TextEditingController _modelController;
  late final TextEditingController _plateController;
  late final TextEditingController _yearController;
  late final TextEditingController _colorController;
  late final TextEditingController _licenseController;
  late final TextEditingController _promoController;
  late final TextEditingController _cnicNumberController;
  late final TextEditingController _cnicFullNameController;
  late final TextEditingController _cnicFatherNameController;
  late final TextEditingController _cnicDobController;
  late final TextEditingController _cnicExpiryController;
  late final TextEditingController _cnicAddressController;
  String _cnicGender = 'male';
  final Set<String> _editedCnicFields = {};
  final GlobalKey<FormState> _cnicDetailsFormKey = GlobalKey<FormState>();
  bool _isSavingCnicDetails = false;
  String? _extractedCnicFront;
  String? _extractedCnicBack;
  String? _scanQualityWarning;
  bool _isApplyingPromo = false;
  String? _promoMessage;
  bool _isPromoSuccess = false;

  String _vehicleType = 'car';
  bool _hasAc = true;
  int _seats = 4;
  bool _isSavingVehicle = false;
  final Set<DriverDocumentType> _unlockedDocs = {};
  String? _vehicleSaveSuccess;
  String? _vehicleSaveError;

  @override
  void initState() {
    super.initState();
    _makeController = TextEditingController();
    _modelController = TextEditingController();
    _plateController = TextEditingController();
    _yearController = TextEditingController();
    _colorController = TextEditingController();
    _licenseController = TextEditingController();
    _promoController = TextEditingController();
    _cnicNumberController = TextEditingController();
    _cnicFullNameController = TextEditingController();
    _cnicFatherNameController = TextEditingController();
    _cnicDobController = TextEditingController();
    _cnicExpiryController = TextEditingController();
    _cnicAddressController = TextEditingController();
    _isOnline = _connectivity.lastKnownOnline;
    _connectivitySub = _connectivity.watchConnectivity().listen((online) {
      if (mounted && _isOnline != online) {
        setState(() => _isOnline = online);
      }
    });
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_checkAuthStatusOnOpen());
    });
  }

  Future<void> _checkAuthStatusOnOpen() async {
    if (!mounted) return;
    var firebaseReady = false;
    try {
      firebaseReady = Firebase.apps.isNotEmpty;
    } catch (_) {}
    if (!firebaseReady && widget.ensureAuthOverride == null) return;
    AuthProvider? auth;
    try {
      auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    } catch (_) {}
    final user = widget.ensureAuthOverride != null
        ? await widget.ensureAuthOverride!(
            phoneNumber: auth?.currentUser.phone,
            expectedUid: auth?.currentUser.id,
          )
        : await AuthService.ensureFirebaseUserForUpload(
            phoneNumber: auth?.currentUser.phone,
            expectedUid: auth?.currentUser.id,
          );
    if (!mounted) return;
    auth?.markRequiresReauth(user == null);
    setState(() {
      _isAuthMissing = user == null;
    });
    if (user != null) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
    }
  }

  Future<void> _openPhoneSignIn() async {
    if (!mounted) return;
    if (widget.signInFlowOverride != null) {
      await widget.signInFlowOverride!();
    } else {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (routeCtx) => PhoneAuthScreen(
            onAuthSuccess: () {
              if (Navigator.of(routeCtx).canPop()) {
                Navigator.of(routeCtx).pop();
              }
            },
          ),
        ),
      );
    }
    if (mounted) {
      await _checkAuthStatusOnOpen();
    }
  }

  @visibleForTesting
  bool get isAuthMissingForTesting => _isAuthMissing;

  @visibleForTesting
  Future<void> openPhoneSignInForTesting() => _openPhoneSignIn();

  void _showSignInRequiredPrompt() {
    if (!mounted) return;
    setState(() => _isAuthMissing = true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Please sign in to verify your CNIC.'),
        backgroundColor: AppTheme.sunsetCoral,
        action: SnackBarAction(
          label: 'Sign In',
          textColor: Colors.white,
          onPressed: _openPhoneSignIn,
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_validateSelectedFilesOnDisk());
    }
  }

  Future<void> _validateSelectedFilesOnDisk() async {
    final missingTypes = <DriverDocumentType>[];
    for (final entry in _selectedFiles.entries.toList()) {
      final file = entry.value;
      if (file != null && !await file.exists()) {
        missingTypes.add(entry.key);
      }
    }
    if (missingTypes.isEmpty || !mounted) return;
    setState(() {
      for (final t in missingTypes) {
        _selectedFiles[t] = null;
      }
      _staleFileWarning = _staleFileMessage;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(_staleFileMessage),
        backgroundColor: AppTheme.sunsetCoral,
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _listeningDriverProv?.removeListener(_hydrateControllersFromProvider);
    _makeController.dispose();
    _modelController.dispose();
    _plateController.dispose();
    _yearController.dispose();
    _colorController.dispose();
    _licenseController.dispose();
    _promoController.dispose();
    _cnicNumberController.dispose();
    _cnicFullNameController.dispose();
    _cnicFatherNameController.dispose();
    _cnicDobController.dispose();
    _cnicExpiryController.dispose();
    _cnicAddressController.dispose();
    super.dispose();
  }

  void _hydrateControllersFromProvider() {
    final driverProv = _listeningDriverProv;
    if (!mounted || driverProv == null) return;
    final hydratedCnic = driverProv.savedCnicNumber;
    if (!_editedCnicFields.contains('cnicNumber') &&
        hydratedCnic != null &&
        hydratedCnic.isNotEmpty) {
      final formatted = CnicValidator.format(hydratedCnic);
      if (_cnicNumberController.text != formatted) {
        _cnicNumberController.text = formatted;
      }
    }
    final hydratedName = driverProv.savedCnicFullName;
    if (!_editedCnicFields.contains('fullName') &&
        hydratedName != null &&
        hydratedName.isNotEmpty &&
        _cnicFullNameController.text != hydratedName) {
      _cnicFullNameController.text = hydratedName;
    }
    final hydratedFather = driverProv.savedCnicFatherName;
    if (!_editedCnicFields.contains('fatherName') &&
        hydratedFather != null &&
        hydratedFather.isNotEmpty &&
        _cnicFatherNameController.text != hydratedFather) {
      _cnicFatherNameController.text = hydratedFather;
    }
    final hydratedDob = driverProv.savedCnicDob;
    if (!_editedCnicFields.contains('dob') &&
        hydratedDob != null &&
        hydratedDob.isNotEmpty &&
        _cnicDobController.text != hydratedDob) {
      _cnicDobController.text = hydratedDob;
    }
    final hydratedExpiry = driverProv.savedCnicExpiryDate;
    if (!_editedCnicFields.contains('expiryDate') &&
        hydratedExpiry != null &&
        hydratedExpiry.isNotEmpty &&
        _cnicExpiryController.text != hydratedExpiry) {
      _cnicExpiryController.text = hydratedExpiry;
    }
    final hydratedAddress = driverProv.savedCnicAddress;
    if (!_editedCnicFields.contains('address') &&
        hydratedAddress != null &&
        hydratedAddress.isNotEmpty &&
        _cnicAddressController.text != hydratedAddress) {
      _cnicAddressController.text = hydratedAddress;
    }
    final hydratedGender = driverProv.savedCnicGender;
    if (!_editedCnicFields.contains('gender') &&
        hydratedGender != null &&
        (hydratedGender == 'male' || hydratedGender == 'female') &&
        _cnicGender != hydratedGender) {
      _cnicGender = hydratedGender;
    }
    final hydratedLic = driverProv.verifiedLicenseNumber;
    if (_licenseController.text.trim().isEmpty &&
        hydratedLic != null &&
        hydratedLic.isNotEmpty &&
        hydratedLic != 'PK-DL-VERIFIED') {
      _licenseController.text = hydratedLic;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    if (_listeningDriverProv != driverProv) {
      _listeningDriverProv?.removeListener(_hydrateControllersFromProvider);
      _listeningDriverProv = driverProv;
      driverProv.addListener(_hydrateControllersFromProvider);
    }
    if (!_initialized) {
      _initialized = true;
      final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
      final uid = auth.currentUser.id;
      if (uid.isNotEmpty) {
        driverProv.watchDocuments(uid);
      }

      final driver = driverProv.driverProfile;
      final v = driver.vehicle;
      if (v.make.isNotEmpty && v.make != 'Toyota') {
        _makeController.text = v.make;
      }
      if (v.model.isNotEmpty && v.model != 'Camry') {
        _modelController.text = v.model;
      }
      if (v.plate.isNotEmpty &&
          v.plate != 'SWIFT-101' &&
          v.plate != 'ABC-1234') {
        _plateController.text = v.plate;
      }
      if (v.year >= 1995) {
        _yearController.text = v.year.toString();
      }
      if (v.color.isNotEmpty && v.color != 'Silver') {
        _colorController.text = v.color;
      }
      if ((driver.licenseNumber.isNotEmpty &&
              driver.licenseNumber != 'PK-DL-VERIFIED') ||
          (driverProv.verifiedLicenseNumber ?? '').isNotEmpty) {
        _licenseController.text =
            driver.licenseNumber.isNotEmpty &&
                driver.licenseNumber != 'PK-DL-VERIFIED'
            ? driver.licenseNumber
            : driverProv.verifiedLicenseNumber!;
      }
      final hydratedCnic = driverProv.savedCnicNumber ?? driver.cnicNumber;
      if ((hydratedCnic ?? '').isNotEmpty) {
        _cnicNumberController.text = CnicValidator.format(hydratedCnic);
      }
      if ((driverProv.savedCnicFullName ?? '').isNotEmpty) {
        _cnicFullNameController.text = driverProv.savedCnicFullName!;
      } else if ((driver.cnicFullName ?? '').isNotEmpty) {
        _cnicFullNameController.text = driver.cnicFullName!;
      }
      if ((driverProv.savedCnicFatherName ?? '').isNotEmpty) {
        _cnicFatherNameController.text = driverProv.savedCnicFatherName!;
      }
      if ((driverProv.savedCnicDob ?? '').isNotEmpty) {
        _cnicDobController.text = driverProv.savedCnicDob!;
      }
      if ((driverProv.savedCnicExpiryDate ?? '').isNotEmpty) {
        _cnicExpiryController.text = driverProv.savedCnicExpiryDate!;
      }
      if ((driverProv.savedCnicAddress ?? '').isNotEmpty) {
        _cnicAddressController.text = driverProv.savedCnicAddress!;
      }
      if (driverProv.savedCnicGender == 'male' ||
          driverProv.savedCnicGender == 'female') {
        _cnicGender = driverProv.savedCnicGender!;
      }
      _vehicleType = v.type;
      _hasAc = v.hasAc;
      _seats = v.seats > 0
          ? v.seats
          : (v.type == 'sevenSeater'
                ? 6
                : (v.type == 'bike' ? 1 : (v.type == 'rikshaw' ? 3 : 4)));
      _checkPendingReferralCode(driverProv);
    }
  }

  Future<void> _checkPendingReferralCode(DriverProvider driverProv) async {
    final driver = driverProv.driverProfile;
    if (driver.referredByCode != null && driver.referredByCode!.isNotEmpty) {
      return;
    }
    final pending = await ReferralLinkService()
        .checkAndCaptureInitialReferralCode();
    if (pending != null && pending.isNotEmpty && mounted) {
      if (_promoController.text.isEmpty) {
        setState(() {
          _promoController.text = pending;
          _promoMessage = 'Captain code $pending detected from referral link!';
        });
      }
    }
  }

  Future<void> _saveVehicleDetails(DriverProvider driverProv) async {
    final make = _makeController.text.trim();
    final model = _modelController.text.trim();
    final plate = VehicleValidator.normalizeLicensePlate(_plateController.text);
    final year = int.tryParse(_yearController.text.trim()) ?? 0;
    final color = _colorController.text.trim();
    final license = VehicleValidator.normalizeLicenseNumber(
      _licenseController.text,
    );

    final makeModelErr = VehicleValidator.validateMakeModel(
      make: make,
      model: model,
    );
    if (makeModelErr != null) {
      setState(() {
        _vehicleSaveError = makeModelErr;
        _vehicleSaveSuccess = null;
      });
      return;
    }

    final plateErr = VehicleValidator.validateLicensePlate(plate);
    if (plateErr != null) {
      setState(() {
        _vehicleSaveError = plateErr;
        _vehicleSaveSuccess = null;
      });
      return;
    }

    final yearErr = VehicleValidator.validateModelYear(year);
    if (yearErr != null) {
      setState(() {
        _vehicleSaveError = yearErr;
        _vehicleSaveSuccess = null;
      });
      return;
    }

    final colorErr = VehicleValidator.validateColor(color);
    if (colorErr != null) {
      setState(() {
        _vehicleSaveError = colorErr;
        _vehicleSaveSuccess = null;
      });
      return;
    }

    if (license.isNotEmpty) {
      final licenseErr = VehicleValidator.validateLicenseNumber(license);
      if (licenseErr != null) {
        setState(() {
          _vehicleSaveError = licenseErr;
          _vehicleSaveSuccess = null;
        });
        return;
      }
    }

    setState(() {
      _isSavingVehicle = true;
      _vehicleSaveError = null;
      _vehicleSaveSuccess = null;
    });

    final enforcedSeats = VehicleValidator.getCategorySeats(_vehicleType);
    final allowsAc = VehicleValidator.getCategoryAllowsAc(_vehicleType);
    final enforcedAc = allowsAc ? _hasAc : false;

    _seats = enforcedSeats;
    _hasAc = enforcedAc;

    final updatedVehicle = VehicleInfo(
      make: make,
      model: model,
      year: year,
      plate: plate,
      color: color,
      type: _vehicleType,
      hasAc: enforcedAc,
      seats: _seats,
    );

    final ok = await driverProv.updateVehicleInfo(
      updatedVehicle,
      licenseNumber: license.isNotEmpty ? license : null,
    );

    if (mounted) {
      setState(() {
        _isSavingVehicle = false;
        if (ok) {
          _vehicleSaveSuccess = 'Vehicle details saved successfully! You can now go online immediately.';
          _vehicleSaveError = null;
        } else {
          _vehicleSaveError =
              'Failed to save vehicle details. Please try again.';
        }
      });
    }
  }

  Future<void> _pickImage(
    DriverDocumentType type,
    String source,
    DriverProvider driverProv,
    AuthProvider auth,
  ) async {
    try {
      final isIdDoc = type == DriverDocumentType.cnicFront ||
          type == DriverDocumentType.cnicBack ||
          type == DriverDocumentType.drivingLicense;
      final path = await NativeMediaService.instance.pickImage(
        source: source,
        maxDimension: isIdDoc ? 1800 : 1600,
        jpegQuality: isIdDoc ? 92 : 85,
      );
      if (path != null && mounted) {
        await _persistAndSelectPickedFile(type, path);
        if (mounted) {
          await _verifyWithAi(type, driverProv, auth);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not open camera/gallery: $e'),
            backgroundColor: AppTheme.sunsetCoral,
          ),
        );
      }
    }
  }

  Future<void> _persistAndSelectPickedFile(
    DriverDocumentType type,
    String sourcePath,
  ) async {
    final previousFile = _selectedFiles[type];
    final durableFile = await NativeMediaService.instance.persistPickedFile(
      sourcePath,
      durableRootOverride: widget.durableRootOverride,
    );
    if (previousFile != null && previousFile.path != durableFile.path) {
      await NativeMediaService.instance.deleteDurableFileIfExists(previousFile);
    }
    if (!mounted) return;
    setState(() {
      _selectedFiles[type] = durableFile;
      _staleFileWarning = null;
      _unlockedDocs.remove(type);
    });
  }

  @visibleForTesting
  Future<void> selectPickedFileForTesting(
    DriverDocumentType type,
    String sourcePath,
  ) =>
      _persistAndSelectPickedFile(type, sourcePath);

  @visibleForTesting
  void setRawSelectedFileForTesting(DriverDocumentType type, File file) {
    if (!mounted) return;
    setState(() {
      _selectedFiles[type] = file;
      _staleFileWarning = null;
    });
  }

  @visibleForTesting
  Future<void> verifyDocumentForTesting(
    DriverDocumentType type,
    DriverProvider driverProv,
    AuthProvider auth,
  ) =>
      _verifyWithAi(type, driverProv, auth);

  Widget _buildCnicProgressBanner(
    DriverProvider driverProv,
    ResponsiveLayoutHelper layout,
    dynamic c,
  ) {
    final frontOk = driverProv.isCnicFrontVerified;
    final backOk = driverProv.isCnicBackVerified;
    final bothOk = driverProv.isCnicVerified || (frontOk && backOk);

    final Color accent;
    final IconData icon;
    final String text;

    if (bothOk) {
      accent = AppTheme.emeraldGreen;
      icon = Icons.verified_rounded;
      text = '2/2 CNIC Verified • Ready to Go Online';
    } else if (frontOk && !backOk) {
      accent = AppTheme.primaryBlue;
      icon = Icons.info_outline_rounded;
      text = 'CNIC Front Verified (1/2) • Verify CNIC Back to Go Online';
    } else if (!frontOk && backOk) {
      accent = AppTheme.primaryBlue;
      icon = Icons.info_outline_rounded;
      text = 'CNIC Back Verified (1/2) • Verify CNIC Front to Go Online';
    } else {
      accent = AppTheme.amberWarning;
      icon = Icons.badge_outlined;
      text = '0/2 CNIC Verified • Upload Front & Back to Go Online';
    }

    return Container(
      key: const Key('cnic_progress_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: accent.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, color: accent, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                fontSize: layout.fontSize(12.5),
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFetchedCnicDetailsCard(
    DriverProvider driverProv,
    dynamic c,
    bool isDark,
    ResponsiveLayoutHelper layout,
  ) {
    final driver = driverProv.driverProfile;
    final isAnyCnicVerified =
        driverProv.cnicFrontVerified ||
        driverProv.cnicBackVerified ||
        driver.cnicStatus == 'verified';
    final status = isAnyCnicVerified ? 'verified' : driver.cnicStatus;
    final hasMismatch =
        _extractedCnicFront != null &&
        _extractedCnicBack != null &&
        _extractedCnicFront != _extractedCnicBack;

    final Color statusColor = switch (status) {
      'verified' => AppTheme.emeraldGreen,
      'rejected' => AppTheme.sunsetCoral,
      'pending' => AppTheme.primaryBlue,
      _ => AppTheme.amberWarning,
    };

    return Container(
      key: const Key('fetched_cnic_details_card'),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: statusColor.withValues(alpha: 0.45)),
      ),
      child: Form(
        key: _cnicDetailsFormKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.badge_rounded, color: statusColor, size: 22),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Fetched CNIC Details',
                    style: TextStyle(
                      fontSize: layout.fontSize(15.5),
                      fontWeight: FontWeight.w800,
                      color: c.textPrimary,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    status.toUpperCase(),
                    style: TextStyle(
                      color: statusColor,
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Review or edit the details extracted from your CNIC and tap Save Details.',
              style: TextStyle(
                fontSize: layout.fontSize(12),
                color: c.textSecondary,
              ),
            ),
            if (status == 'rejected' &&
                (driver.cnicRejectionReason?.isNotEmpty ?? false)) ...[
              const SizedBox(height: 8),
              Text(
                'Rejected: ${driver.cnicRejectionReason}',
                style: const TextStyle(
                  color: AppTheme.sunsetCoral,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
            if (_scanQualityWarning != null) ...[
              const SizedBox(height: 8),
              InlineDiagnosticStrip(
                level: AppLogLevel.warning,
                code: 'scan-quality',
                message: _scanQualityWarning!,
                onDismiss: () => setState(() => _scanQualityWarning = null),
              ),
            ],
            if (_verificationError != null) ...[
              const SizedBox(height: 8),
              InlineDiagnosticStrip(
                level: AppLogLevel.error,
                code: 'verification-error',
                message: _verificationError!,
                onDismiss: () => setState(() => _verificationError = null),
              ),
            ],
            if (_isAuthMissing) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'Please sign in to verify your CNIC.',
                      style: TextStyle(
                        color: AppTheme.sunsetCoral,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _openPhoneSignIn,
                    child: const Text('Sign In'),
                  ),
                ],
              ),
            ],
            if (_staleFileWarning != null) ...[
              const SizedBox(height: 8),
              InlineDiagnosticStrip(
                level: AppLogLevel.warning,
                code: 'stale-file',
                message: _staleFileWarning!,
                onDismiss: () => setState(() => _staleFileWarning = null),
              ),
            ],
            if (hasMismatch) ...[
              const SizedBox(height: 8),
              const Text(
                'Warning: CNIC Front and CNIC Back numbers do not match.',
                style: TextStyle(
                  color: AppTheme.sunsetCoral,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            const SizedBox(height: 14),
            _buildCnicFieldHeader(
              'Full Name',
              'fullName',
              _cnicFullNameController.text,
              c,
              layout,
            ),
            TextFormField(
              controller: _cnicFullNameController,
              onChanged: (_) => setState(() => _editedCnicFields.add('fullName')),
              decoration: const InputDecoration(
                hintText: 'Full Name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            _buildCnicFieldHeader(
              "Father's / Husband's Name",
              'fatherName',
              _cnicFatherNameController.text,
              c,
              layout,
            ),
            TextFormField(
              controller: _cnicFatherNameController,
              onChanged: (_) => setState(() => _editedCnicFields.add('fatherName')),
              decoration: const InputDecoration(
                hintText: "Father's / Husband's Name",
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Builder(
              builder: (ctx) {
                final isPakistan =
                    CustomChangeNotifierProvider.maybeOf<LocationProvider>(ctx)
                            ?.activeRegion
                            .isPakistan ??
                        true;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCnicFieldHeader(
                      isPakistan
                          ? '13-Digit CNIC Number'
                          : "Government ID / Driver's License Number",
                      'cnicNumber',
                      _cnicNumberController.text,
                      c,
                      layout,
                    ),
                    TextFormField(
                      controller: _cnicNumberController,
                      keyboardType:
                          isPakistan ? TextInputType.number : TextInputType.text,
                      inputFormatters:
                          isPakistan ? [CnicTextInputFormatter()] : const [],
                      autovalidateMode: AutovalidateMode.onUserInteraction,
                      validator: (val) {
                        if (isPakistan) return CnicValidator.validate(val);
                        final clean = val?.trim() ?? '';
                        if (clean.isEmpty) {
                          return "Government ID / Driver's License number is required";
                        }
                        if (!RegExp(r'^[A-Za-z0-9\-]{5,20}$').hasMatch(clean)) {
                          return 'Enter 5–20 alphanumeric characters';
                        }
                        return null;
                      },
                      onChanged: (_) =>
                          setState(() => _editedCnicFields.add('cnicNumber')),
                      decoration: InputDecoration(
                        hintText: isPakistan
                            ? 'XXXXX-XXXXXXX-X'
                            : 'e.g. DL-9482710',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Gender',
                  style: TextStyle(
                    fontSize: layout.fontSize(13),
                    fontWeight: FontWeight.w600,
                    color: c.textPrimary,
                  ),
                ),
                ChoiceChip(
                  label: const Text('Male'),
                  selected: _cnicGender == 'male',
                  onSelected: (_) => setState(() {
                    _cnicGender = 'male';
                    _editedCnicFields.add('gender');
                  }),
                ),
                ChoiceChip(
                  label: const Text('Female'),
                  selected: _cnicGender == 'female',
                  onSelected: (_) => setState(() {
                    _cnicGender = 'female';
                    _editedCnicFields.add('gender');
                  }),
                ),
                if ((driverProv.savedCnicGender ?? '').isNotEmpty ||
                    _editedCnicFields.contains('gender'))
                  _cnicFieldStatusChip('gender'),
              ],
            ),
            const SizedBox(height: 12),
            _buildCnicFieldHeader(
              'Date of Birth',
              'dob',
              _cnicDobController.text,
              c,
              layout,
            ),
            TextFormField(
              controller: _cnicDobController,
              onChanged: (_) => setState(() => _editedCnicFields.add('dob')),
              decoration: const InputDecoration(
                hintText: 'YYYY-MM-DD',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            _buildCnicFieldHeader(
              'Expiry Date',
              'expiryDate',
              _cnicExpiryController.text,
              c,
              layout,
            ),
            TextFormField(
              controller: _cnicExpiryController,
              onChanged: (_) =>
                  setState(() => _editedCnicFields.add('expiryDate')),
              decoration: const InputDecoration(
                hintText: 'YYYY-MM-DD / Lifetime',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            _buildCnicFieldHeader(
              'Address',
              'address',
              _cnicAddressController.text,
              c,
              layout,
            ),
            TextFormField(
              controller: _cnicAddressController,
              maxLines: 3,
              minLines: 2,
              onChanged: (_) => setState(() => _editedCnicFields.add('address')),
              decoration: const InputDecoration(
                hintText: 'Present / Permanent Address',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 14),
            ElevatedButton.icon(
              onPressed: _isSavingCnicDetails
                  ? null
                  : () => _handleSaveEditedCnicDetails(driverProv),
              icon: _isSavingCnicDetails
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_rounded, size: 18),
              label: Text(_isSavingCnicDetails ? 'Saving...' : 'Save Details'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCnicFieldHeader(
    String label,
    String fieldKey,
    String currentValue,
    dynamic c,
    ResponsiveLayoutHelper layout,
  ) {
    final showBadge =
        currentValue.trim().isNotEmpty || _editedCnicFields.contains(fieldKey);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: layout.fontSize(12.5),
                fontWeight: FontWeight.w700,
                color: c.textPrimary,
              ),
            ),
          ),
          if (showBadge) _cnicFieldStatusChip(fieldKey),
        ],
      ),
    );
  }

  Widget _cnicFieldStatusChip(String fieldKey) {
    final isEdited = _editedCnicFields.contains(fieldKey);
    final color = isEdited ? AppTheme.amberWarning : AppTheme.emeraldGreen;
    return Chip(
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: VisualDensity.compact,
      backgroundColor: color.withValues(alpha: 0.16),
      label: Text(
        isEdited ? 'Edited' : 'AI Fetched',
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }

  Future<void> _handleSaveEditedCnicDetails(DriverProvider driverProv) async {
    if (!(_cnicDetailsFormKey.currentState?.validate() ?? true)) {
      return;
    }
    setState(() => _isSavingCnicDetails = true);
    try {
      final res = await driverProv.saveEditedCnicDetails(
        fullName: _cnicFullNameController.text.trim(),
        fatherName: _cnicFatherNameController.text.trim(),
        cnicNumber:
            CnicValidator.normalize(_cnicNumberController.text) ??
            _cnicNumberController.text.trim(),
        gender: _cnicGender,
        dateOfBirth: _cnicDobController.text.trim(),
        expiryDate: _cnicExpiryController.text.trim(),
        address: _cnicAddressController.text.trim(),
      );
      if (!mounted) return;
      final ok = res['success'] == true;
      final needsReview = res['requiresAdminReview'] == true;
      final msg =
          (res['message'] as String?) ??
          (ok ? 'CNIC details saved successfully.' : 'Failed to save CNIC details.');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: !ok
              ? AppTheme.sunsetCoral
              : (needsReview ? AppTheme.amberWarning : AppTheme.emeraldGreen),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isSavingCnicDetails = false);
      }
    }
  }

  Future<void> _showOfflineErrorDialog(
    DriverDocumentType type,
    DriverProvider driverProv,
    AuthProvider auth,
  ) async {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          'Internet connection unavailable. Please check your Wi-Fi or mobile data and try again.',
        ),
        backgroundColor: AppTheme.sunsetCoral,
        action: SnackBarAction(
          label: 'Retry',
          textColor: Colors.white,
          onPressed: () {
            if (_selectedFiles[type] != null) {
              _verifyWithAi(type, driverProv, auth);
            }
          },
        ),
      ),
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.wifi_off_rounded, color: AppTheme.sunsetCoral),
            SizedBox(width: 8),
            Expanded(child: Text('No Internet Connection')),
          ],
        ),
        content: const Text(
          'Internet connection unavailable. Please check your Wi-Fi or mobile data and try again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
          ElevatedButton(
            onPressed: () {
              Navigator.of(ctx).pop();
              if (mounted && _selectedFiles[type] != null) {
                _verifyWithAi(type, driverProv, auth);
              }
            },
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Future<void> _verifyWithAi(
    DriverDocumentType type,
    DriverProvider driverProv,
    AuthProvider auth,
  ) async {
    if (_isVerifyingType[type] == true) return;
    final online = await _connectivity.hasInternetConnection();
    if (!online) {
      if (mounted) {
        setState(() => _isOnline = false);
        await _showOfflineErrorDialog(type, driverProv, auth);
      }
      return;
    }

    final file = _selectedFiles[type];
    if (file == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Please select or capture a photo first.'),
            backgroundColor: AppTheme.sunsetCoral,
          ),
        );
      }
      return;
    }

    if (!await file.exists()) {
      if (mounted) {
        setState(() {
          _selectedFiles[type] = null;
          _staleFileWarning = _staleFileMessage;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(_staleFileMessage),
            backgroundColor: AppTheme.sunsetCoral,
          ),
        );
      }
      return;
    }

    if (!mounted) return;
    final consented = await AiConsentDialog.ensureConsent(context);
    if (!consented || !mounted) return;
    if (_isVerifyingType[type] == true) return;

    var firebaseReady = false;
    try {
      firebaseReady = Firebase.apps.isNotEmpty;
    } catch (_) {}
    if (firebaseReady || widget.ensureAuthOverride != null) {
      final fbUser = widget.ensureAuthOverride != null
          ? await widget.ensureAuthOverride!(
              phoneNumber: auth.currentUser.phone,
              expectedUid: auth.currentUser.id,
            )
          : await AuthService.ensureFirebaseUserForUpload(
              phoneNumber: auth.currentUser.phone,
              expectedUid: auth.currentUser.id,
            );
      if (fbUser == null) {
        auth.markRequiresReauth(true);
        _showSignInRequiredPrompt();
        return;
      }
      auth.markRequiresReauth(false);
      if (mounted && _isAuthMissing) {
        setState(() => _isAuthMissing = false);
      }
    }

    setState(() {
      _isVerifyingType[type] = true;
    });

    try {
      final bytes = await file.readAsBytes();
      final base64Image = base64Encode(bytes);
      final lowerPath = file.path.toLowerCase();
      final mimeType = lowerPath.endsWith('.png')
          ? 'image/png'
          : lowerPath.endsWith('.webp')
              ? 'image/webp'
              : 'image/jpeg';

      final user = auth.currentUser;
      final driver = driverProv.driverProfile;

      final expected = <String, String>{
        'fullName': _cnicFullNameController.text.trim().isNotEmpty
            ? _cnicFullNameController.text.trim()
            : user.fullName,
        if (_cnicNumberController.text.trim().isNotEmpty)
          'cnicNumber':
              CnicValidator.normalize(_cnicNumberController.text) ??
              _cnicNumberController.text.trim(),
        'licenseNumber': _licenseController.text.trim().isNotEmpty
            ? _licenseController.text.trim()
            : driver.licenseNumber,
        'vehiclePlate': _plateController.text.trim().isNotEmpty
            ? _plateController.text.trim().toUpperCase()
            : driver.vehicle.plate,
        'vehicleModel': _modelController.text.trim().isNotEmpty
            ? '${_makeController.text.trim()} ${_modelController.text.trim()}'
                  .trim()
            : driver.vehicle.model,
      };

      final resultDoc = await driverProv.uploadAndVerifyDocument(
        type: type,
        imageBase64: base64Image,
        rawBytes: bytes,
        imagePath: file.path,
        mimeType: mimeType,
        expectedData: expected,
        phoneNumber: auth.currentUser.phone,
      );

      if (mounted) {
        setState(() {
          _isVerifyingType[type] = false;
          if (resultDoc != null && resultDoc.isVerified) {
            _scanQualityWarning = null;
            _staleFileWarning = null;
            _selectedFiles[type] = null;
            final ef = resultDoc.extractedFields;
            final extractedId = ef.idNumber;
            if ((type == DriverDocumentType.cnicFront ||
                    type == DriverDocumentType.cnicBack) &&
                extractedId != null &&
                extractedId.isNotEmpty) {
              final formatted = CnicValidator.format(extractedId);
              _cnicNumberController.text = formatted;
              _editedCnicFields.remove('cnicNumber');
              if (type == DriverDocumentType.cnicFront) {
                _extractedCnicFront = formatted;
              } else {
                _extractedCnicBack = formatted;
              }
            }
            if (type == DriverDocumentType.cnicFront) {
              if (ef.fullName != null && ef.fullName!.trim().isNotEmpty) {
                _cnicFullNameController.text = ef.fullName!.trim();
                _editedCnicFields.remove('fullName');
              }
              if (ef.fatherName != null && ef.fatherName!.trim().isNotEmpty) {
                _cnicFatherNameController.text = ef.fatherName!.trim();
                _editedCnicFields.remove('fatherName');
              }
              if (ef.dateOfBirth != null && ef.dateOfBirth!.trim().isNotEmpty) {
                _cnicDobController.text = ef.dateOfBirth!.trim();
                _editedCnicFields.remove('dob');
              }
              if (ef.isLifetime) {
                _cnicExpiryController.text = 'Lifetime';
                _editedCnicFields.remove('expiryDate');
              } else if (ef.expiryDate != null && ef.expiryDate!.trim().isNotEmpty) {
                _cnicExpiryController.text = ef.expiryDate!.trim();
                _editedCnicFields.remove('expiryDate');
              }
              if (ef.gender == 'male' || ef.gender == 'female') {
                _cnicGender = ef.gender!;
                _editedCnicFields.remove('gender');
              }
            }
            if (type == DriverDocumentType.cnicBack &&
                ef.address != null &&
                ef.address!.trim().isNotEmpty) {
              _cnicAddressController.text = ef.address!.trim();
              _editedCnicFields.remove('address');
            }
          } else if (resultDoc != null && resultDoc.isRejected) {
            _scanQualityWarning = resultDoc.summary;
          }
        });

        if (resultDoc != null && resultDoc.isVerified) {
          unawaited(NativeMediaService.instance.deleteDurableFileIfExists(file));
        }

        if (resultDoc != null) {
          _showAiResultSheet(resultDoc);
        } else if (driverProv.lastErrorWasOffline) {
          setState(() => _isOnline = false);
          await _showOfflineErrorDialog(type, driverProv, auth);
        } else if (driverProv.docError != null &&
            driverProv.docError!.isNotEmpty) {
          setState(() => _verificationError = driverProv.docError);
          AppFeedback.showError(
            context,
            tag: DiagnosticTag.sync,
            code: 'doc-verify-failed',
            message: driverProv.docError!,
            screen: 'DriverVerificationScreen',
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isVerifyingType[type] = false;
        });
        if (e is DriverAuthRequiredException) {
          _showSignInRequiredPrompt();
        } else if (NetworkConnectivityService.isNetworkException(e)) {
          setState(() => _isOnline = false);
          await _showOfflineErrorDialog(type, driverProv, auth);
        } else {
          final msg = 'Verification failed: $e';
          setState(() => _verificationError = msg);
          AppFeedback.showError(
            context,
            tag: DiagnosticTag.sync,
            code: 'doc-verify-exception',
            message: msg,
            screen: 'DriverVerificationScreen',
          );
        }
      }
    }
  }

  void _showAiResultSheet(DriverDocumentModel doc) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    showModalBottomSheet(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) {
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            layout.scale(20),
            layout.scale(16),
            layout.scale(20),
            layout.scale(28),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 44,
                  height: 4,
                  decoration: BoxDecoration(
                    color: c.textMuted.withValues(alpha: 0.3),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: doc.isVerified
                          ? AppTheme.emeraldGreen.withValues(alpha: 0.15)
                          : AppTheme.amberWarning.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      doc.isVerified
                          ? Icons.verified_user_rounded
                          : Icons.warning_amber_rounded,
                      color: doc.isVerified
                          ? AppTheme.emeraldGreen
                          : AppTheme.amberWarning,
                      size: 26,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'AI Verification Verdict',
                          style: TextStyle(
                            fontSize: layout.fontSize(16),
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                        Text(
                          doc.type.displayName,
                          style: TextStyle(
                            fontSize: layout.fontSize(13),
                            color: c.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: doc.isVerified
                          ? AppTheme.emeraldGreen
                          : (doc.isRejected
                                ? AppTheme.sunsetCoral
                                : AppTheme.amberWarning),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      DriverVerificationScreen.aiVerdictBadgeLabel(doc),
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E293B)
                      : const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: isDark ? Colors.white12 : Colors.black12,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      doc.summary.isNotEmpty
                          ? doc.summary
                          : 'Document analyzed with Gemini 3.8 Flash.',
                      style: TextStyle(
                        fontSize: layout.fontSize(14),
                        height: 1.4,
                        color: c.textPrimary,
                      ),
                    ),
                    if (doc.extractedFields.idNumber != null) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Extracted Document ID: ${doc.extractedFields.idNumber}',
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.primaryBlue,
                        ),
                      ),
                    ],
                    if (doc.extractedFields.expiryDate != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        'Expiry Date: ${doc.extractedFields.expiryDate}',
                        style: TextStyle(
                          fontSize: layout.fontSize(12.5),
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (doc.issues.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text(
                  'Identified Issues:',
                  style: TextStyle(
                    fontSize: layout.fontSize(13),
                    fontWeight: FontWeight.w700,
                    color: AppTheme.sunsetCoral,
                  ),
                ),
                const SizedBox(height: 4),
                for (final issue in doc.issues)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '• $issue',
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: c.textSecondary,
                      ),
                    ),
                  ),
              ],
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () => Navigator.of(ctx).pop(),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primaryBlue,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Text('Got It'),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatusPill({
    required String label,
    required bool verified,
    required Color mutedColor,
  }) {
    final color = verified ? AppTheme.emeraldGreen : mutedColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            verified ? Icons.check_circle_rounded : Icons.schedule_rounded,
            size: 13,
            color: color,
          ),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final c = AppColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final driver = driverProv.driverProfile;

    final isAllVerified =
        driver.isVerified || driverProv.hasPassedAiVerification;

    return Scaffold(
      backgroundColor: c.canvas,
      appBar: AppBar(
        title: Text(
          'Driver Verification',
          style: TextStyle(
            fontSize: layout.fontSize(17),
            fontWeight: FontWeight.w800,
          ),
        ),
        backgroundColor: c.surface,
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.all(layout.horizontalPadding),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_isOnline) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: AppTheme.sunsetCoral.withValues(alpha: 0.55),
                  ),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.wifi_off_rounded,
                      color: AppTheme.sunsetCoral,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'No Internet Connection — Connect to Wi-Fi or mobile data to upload and verify your CNIC.',
                        style: TextStyle(
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.w700,
                          color: AppTheme.sunsetCoral,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final ok = await _connectivity.hasInternetConnection();
                        if (mounted) {
                          setState(() => _isOnline = ok);
                        }
                      },
                      child: const Text('Retry'),
                    ),
                  ],
                ),
              ),
            ],
            // Status Header Banner
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: isAllVerified
                      ? [
                          AppTheme.emeraldGreen.withValues(alpha: 0.2),
                          AppTheme.accentCyan.withValues(alpha: 0.15),
                        ]
                      : [
                          AppTheme.primaryBlue.withValues(alpha: 0.2),
                          AppTheme.accentCyan.withValues(alpha: 0.1),
                        ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: isAllVerified
                      ? AppTheme.emeraldGreen.withValues(alpha: 0.4)
                      : AppTheme.primaryBlue.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isAllVerified
                          ? AppTheme.emeraldGreen
                          : AppTheme.primaryBlue,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      isAllVerified ? Icons.check : Icons.shield_outlined,
                      color: Colors.white,
                      size: 24,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          isAllVerified
                              ? 'Verified Captain — CNIC & Driving License Verified'
                              : driverProv.smartVerificationSummary,
                          style: TextStyle(
                            fontSize: layout.fontSize(14.5),
                            fontWeight: FontWeight.w800,
                            color: c.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            _buildStatusPill(
                              label: 'CNIC Front',
                              verified:
                                  driverProv.cnicFrontVerified ||
                                  driver.cnicStatus == 'verified',
                              mutedColor: c.textMuted,
                            ),
                            _buildStatusPill(
                              label: 'CNIC Back',
                              verified:
                                  driverProv.cnicBackVerified ||
                                  driver.cnicStatus == 'verified',
                              mutedColor: c.textMuted,
                            ),
                            _buildStatusPill(
                              label: 'Driving License',
                              verified:
                                  driverProv.isLicenseVerified ||
                                  driver.isVerified,
                              mutedColor: c.textMuted,
                            ),
                          ],
                        ),
                        if ((driverProv.verifiedCnicNumber ?? '').isNotEmpty ||
                            (driverProv.verifiedLicenseNumber ?? '')
                                .isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            [
                              if ((driverProv.verifiedCnicNumber ?? '')
                                  .isNotEmpty)
                                'CNIC: ${driverProv.verifiedCnicNumber}',
                              if ((driverProv.verifiedLicenseNumber ?? '')
                                  .isNotEmpty)
                                'License: ${driverProv.verifiedLicenseNumber}',
                            ].join(' • '),
                            style: TextStyle(
                              fontSize: layout.fontSize(12),
                              fontWeight: FontWeight.w600,
                              color: AppTheme.emeraldGreen,
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          isAllVerified
                              ? 'All required documents verified. You have the official Verified Captain badge on passenger offer cards.'
                              : (driver.vehicle.isConfigured
                                    ? 'Vehicle details saved! Upload your CNIC (Front & Back) and Driving License below to earn your Verified badge.'
                                    : 'Save your vehicle details and verify CNIC + Driving License below.'),
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            color: c.textSecondary,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            _buildPromoCodeCard(
              layout: layout,
              c: c,
              isDark: isDark,
              driverProv: driverProv,
            ),
            const SizedBox(height: 20),

            Text(
              'Step 1: Vehicle Details — Required to Go Online',
              style: TextStyle(
                fontSize: layout.fontSize(16),
                fontWeight: FontWeight.w800,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Save your vehicle details below to immediately unlock your Online toggle and start receiving rides.',
              style: TextStyle(
                fontSize: layout.fontSize(12.5),
                color: c.textSecondary,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),

            _buildVehicleDetailsCard(
              layout: layout,
              c: c,
              isDark: isDark,
              driverProv: driverProv,
            ),
            const SizedBox(height: 24),

            // Document Verification Section
            Text(
              'Identity & Captain Verification',
              style: TextStyle(
                fontSize: layout.fontSize(16),
                fontWeight: FontWeight.w800,
                color: c.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Import or capture a photo of your CNIC (Front & Back) and Driving License. AI verifies and saves them to your profile automatically.',
              style: TextStyle(
                fontSize: layout.fontSize(12.5),
                color: c.textSecondary,
                height: 1.35,
              ),
            ),
            const SizedBox(height: 10),

            // Badge Preview Card
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: isDark
                    ? AppTheme.accentTeal.withValues(alpha: 0.1)
                    : AppTheme.emeraldGreen.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    child: const Icon(
                      Icons.verified_user_rounded,
                      color: AppTheme.emeraldGreen,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              'Verified Captain Badge',
                              style: TextStyle(
                                fontSize: layout.fontSize(13.5),
                                fontWeight: FontWeight.w700,
                                color: c.textPrimary,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: AppTheme.emeraldGreen,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: const Text(
                                'TRUST BOOST',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Passengers see a "Verified" badge next to your name and counter-offers, boosting acceptance rates.',
                          style: TextStyle(
                            fontSize: layout.fontSize(11.5),
                            color: c.textSecondary,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Section 1: Pakistani CNIC (Front & Back) — Upload-First Flow
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '1. Pakistani CNIC (Front & Back)',
                  style: TextStyle(
                    fontSize: layout.fontSize(15),
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.amberWarning.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    'Required to Go Online',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.amberWarning,
                    ),
                  ),
                ),
              ],
            ),
            if (_isAuthMissing) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: AppTheme.sunsetCoral.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Please sign in to verify your CNIC.',
                        style: TextStyle(
                          color: AppTheme.sunsetCoral,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _openPhoneSignIn,
                      child: const Text('Sign In'),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            _buildCnicProgressBanner(driverProv, layout, c),
            const SizedBox(height: 10),
            _buildDocCard(
              type: DriverDocumentType.cnicFront,
              layout: layout,
              c: c,
              isDark: isDark,
              driverProv: driverProv,
              auth: auth,
            ),
            const SizedBox(height: 14),

            _buildDocCard(
              type: DriverDocumentType.cnicBack,
              layout: layout,
              c: c,
              isDark: isDark,
              driverProv: driverProv,
              auth: auth,
            ),
            if (driverProv.hasAnyCnicData) ...[
              const SizedBox(height: 14),
              _buildFetchedCnicDetailsCard(driverProv, c, isDark, layout),
            ],
            const SizedBox(height: 20),

            // Section 2: Driving License
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '2. Driving License',
                  style: TextStyle(
                    fontSize: layout.fontSize(15),
                    fontWeight: FontWeight.w800,
                    color: c.textPrimary,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    'Optional at Start • Unlocks Verified Captain Badge',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w700,
                      color: AppTheme.emeraldGreen,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _buildDocCard(
              type: DriverDocumentType.drivingLicense,
              layout: layout,
              c: c,
              isDark: isDark,
              driverProv: driverProv,
              auth: auth,
            ),
            const SizedBox(height: 24),

            // AI Compliance & Security Footer Note
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isDark ? Colors.white12 : Colors.black12,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.lock_outline_rounded,
                    size: 20,
                    color: AppTheme.emeraldGreen,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'All documents are encrypted with TLS 1.3 and verified using Google Gemini AI. Documents are never shared publicly or sold.',
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: c.textMuted,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildPromoCodeCard({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
    required DriverProvider driverProv,
  }) {
    final driver = driverProv.driverProfile;
    final isWaiverActive = driver.isFeeWaiverActive;
    final hasReferredBy =
        driver.referredByCode != null && driver.referredByCode!.isNotEmpty;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isWaiverActive
              ? AppTheme.emeraldGreen.withValues(alpha: 0.4)
              : (isDark ? Colors.white12 : Colors.black12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isWaiverActive
                      ? AppTheme.emeraldGreen.withValues(alpha: 0.15)
                      : AppTheme.accentTeal.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  isWaiverActive
                      ? Icons.verified_rounded
                      : Icons.card_giftcard_rounded,
                  color: isWaiverActive
                      ? AppTheme.emeraldGreen
                      : AppTheme.accentTeal,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Have a Captain Invite or Launch Code?',
                      style: TextStyle(
                        fontSize: layout.fontSize(14),
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isWaiverActive
                          ? '0% Fee Active (${driver.waiverDaysRemaining} days remaining)'
                          : 'Get 30 days of 0% platform fee (keep 100% of your fares)',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: isWaiverActive
                            ? AppTheme.emeraldGreen
                            : c.textSecondary,
                        fontWeight: isWaiverActive
                            ? FontWeight.w600
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (isWaiverActive || hasReferredBy) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: AppTheme.emeraldGreen,
                    size: 16,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      hasReferredBy
                          ? 'Applied code: ${driver.referredByCode} — 0% Fee Tier Active'
                          : '0% Platform Fee Active — You keep 100% of earnings!',
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: AppTheme.emeraldGreen,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ] else ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _promoController,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      hintText: 'e.g. JHANG0, CAPTAIN0 or peer code',
                      hintStyle: TextStyle(
                        fontSize: layout.fontSize(12.5),
                        color: c.textSecondary.withValues(alpha: 0.6),
                      ),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide(
                          color: isDark ? Colors.white24 : Colors.black26,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: const BorderSide(
                          color: AppTheme.accentTeal,
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ElevatedButton(
                  onPressed: _isApplyingPromo
                      ? null
                      : () async {
                          final code = _promoController.text.trim();
                          if (code.isEmpty) return;
                          setState(() {
                            _isApplyingPromo = true;
                            _promoMessage = null;
                          });
                          final res = await driverProv.applyPromoCode(code);
                          if (!mounted) return;
                          setState(() {
                            _isApplyingPromo = false;
                            _promoMessage = res['message'] as String?;
                            _isPromoSuccess = res['success'] == true;
                          });
                          if (_isPromoSuccess) {
                            _promoController.clear();
                            ReferralLinkService().clearPendingReferralCode();
                          }
                        },
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.accentTeal,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 13,
                    ),
                  ),
                  child: _isApplyingPromo
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Text(
                          'Apply',
                          style: TextStyle(
                            fontSize: layout.fontSize(13),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
              ],
            ),
            if (_promoMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _promoMessage!,
                style: TextStyle(
                  fontSize: layout.fontSize(12),
                  fontWeight: FontWeight.w600,
                  color: _isPromoSuccess
                      ? AppTheme.emeraldGreen
                      : AppTheme.sunsetCoral,
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildVehicleDetailsCard({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
    required DriverProvider driverProv,
  }) {
    final isConfigured = driverProv.driverProfile.vehicle.isConfigured;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isConfigured
              ? AppTheme.emeraldGreen.withValues(alpha: 0.35)
              : (isDark ? Colors.white12 : Colors.black12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color:
                      (isConfigured
                              ? AppTheme.emeraldGreen
                              : AppTheme.primaryBlue)
                          .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  _vehicleType == 'bike'
                      ? Icons.two_wheeler_rounded
                      : (_vehicleType == 'rikshaw'
                            ? Icons.electric_rickshaw_rounded
                            : (_vehicleType == 'sevenSeater'
                                  ? Icons.airport_shuttle_rounded
                                  : Icons.directions_car_rounded)),
                  color: isConfigured
                      ? AppTheme.emeraldGreen
                      : AppTheme.primaryBlue,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Vehicle Details',
                      style: TextStyle(
                        fontSize: layout.fontSize(15),
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      isConfigured
                          ? '${driverProv.driverProfile.vehicle.summary} · Ready to Drive'
                          : 'Enter make, model, plate, color & specs to go online',
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                decoration: BoxDecoration(
                  color:
                      (isConfigured
                              ? AppTheme.emeraldGreen
                              : AppTheme.amberWarning)
                          .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  isConfigured ? 'Ready' : 'Required',
                  style: TextStyle(
                    color: isConfigured
                        ? AppTheme.emeraldGreen
                        : AppTheme.amberWarning,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Vehicle Type Selector
          Text(
            'Vehicle Category',
            style: TextStyle(
              fontSize: layout.fontSize(12.5),
              fontWeight: FontWeight.w700,
              color: c.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildCategoryChip(
                label: 'Car (4 Seats)',
                icon: Icons.directions_car_rounded,
                selected: _vehicleType == 'car',
                c: c,
                onTap: () {
                  setState(() {
                    _vehicleType = 'car';
                    _seats = VehicleValidator.getCategorySeats('car');
                    _hasAc = VehicleValidator.getCategoryAllowsAc('car')
                        ? _hasAc
                        : false;
                  });
                },
              ),
              const SizedBox(width: 8),
              _buildCategoryChip(
                label: '7-Seater / MPV',
                icon: Icons.airport_shuttle_rounded,
                selected: _vehicleType == 'sevenSeater',
                c: c,
                onTap: () {
                  setState(() {
                    _vehicleType = 'sevenSeater';
                    _seats = VehicleValidator.getCategorySeats('sevenSeater');
                    _hasAc = VehicleValidator.getCategoryAllowsAc('sevenSeater')
                        ? _hasAc
                        : false;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _buildCategoryChip(
                label: 'Bike / Moto',
                icon: Icons.two_wheeler_rounded,
                selected: _vehicleType == 'bike',
                c: c,
                onTap: () {
                  setState(() {
                    _vehicleType = 'bike';
                    _seats = VehicleValidator.getCategorySeats('bike');
                    _hasAc = false;
                  });
                },
              ),
              const SizedBox(width: 8),
              _buildCategoryChip(
                label: 'Auto Rikshaw',
                icon: Icons.electric_rickshaw_rounded,
                selected: _vehicleType == 'rikshaw',
                c: c,
                onTap: () {
                  setState(() {
                    _vehicleType = 'rikshaw';
                    _seats = VehicleValidator.getCategorySeats('rikshaw');
                    _hasAc = false;
                  });
                },
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Make & Model Row
          Row(
            children: [
              Expanded(
                child: _buildInputField(
                  controller: _makeController,
                  label: 'Vehicle Make',
                  hint: _vehicleType == 'bike'
                      ? 'Honda, United'
                      : (_vehicleType == 'sevenSeater'
                            ? 'Changan, Suzuki'
                            : 'Toyota, Suzuki'),
                  layout: layout,
                  c: c,
                  isDark: isDark,
                  onChanged: (val) => setState(() {}),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildInputField(
                  controller: _modelController,
                  label: 'Vehicle Model',
                  hint: _vehicleType == 'bike'
                      ? 'CD 70, 125'
                      : (_vehicleType == 'sevenSeater'
                            ? 'Karvaan, Every, BR-V'
                            : 'Corolla, Alto'),
                  layout: layout,
                  c: c,
                  isDark: isDark,
                  onChanged: (val) => setState(() {}),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Popular Suggestions',
            style: TextStyle(
              fontSize: layout.fontSize(11),
              fontWeight: FontWeight.w600,
              color: c.textMuted,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: VehiclePresets.modelsFor(_vehicleType).map((preset) {
              final spaceIdx = preset.indexOf(' ');
              final make = spaceIdx > 0
                  ? preset.substring(0, spaceIdx)
                  : preset;
              final model = spaceIdx > 0 ? preset.substring(spaceIdx + 1) : '';
              final isSelected =
                  _makeController.text.trim().toLowerCase() ==
                      make.toLowerCase() &&
                  _modelController.text.trim().toLowerCase() ==
                      model.toLowerCase();
              return ActionChip(
                label: Text(preset),
                backgroundColor: isSelected
                    ? AppTheme.primaryBlue.withValues(alpha: 0.15)
                    : null,
                side: BorderSide(
                  color: isSelected ? AppTheme.primaryBlue : c.border,
                ),
                labelStyle: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                  color: isSelected ? AppTheme.primaryBlue : c.textSecondary,
                ),
                onPressed: () {
                  setState(() {
                    _makeController.text = make;
                    _modelController.text = model;
                  });
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 12),

          // Plate & Year Row
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInputField(
                      controller: _plateController,
                      label: 'Registration Plate #',
                      hint: 'LEA-2021 / JHG-412',
                      layout: layout,
                      c: c,
                      isDark: isDark,
                      textCapitalization: TextCapitalization.characters,
                      onChanged: (val) => setState(() {}),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: VehiclePresets.platePrefixes.map((prefix) {
                        final isPrefix = _plateController.text
                            .toUpperCase()
                            .startsWith(prefix);
                        return ActionChip(
                          label: Text(prefix),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 0,
                          ),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: isPrefix
                              ? AppTheme.primaryBlue.withValues(alpha: 0.15)
                              : null,
                          side: BorderSide(
                            color: isPrefix ? AppTheme.primaryBlue : c.border,
                          ),
                          labelStyle: TextStyle(
                            fontSize: 10.5,
                            fontWeight: isPrefix
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isPrefix
                                ? AppTheme.primaryBlue
                                : c.textSecondary,
                          ),
                          onPressed: () {
                            setState(() {
                              final cur = _plateController.text
                                  .trim()
                                  .toUpperCase();
                              if (cur.isEmpty) {
                                _plateController.text = prefix;
                              } else if (cur.contains('-')) {
                                final suffix = cur.substring(
                                  cur.indexOf('-') + 1,
                                );
                                _plateController.text = '$prefix$suffix';
                              } else {
                                _plateController.text = '$prefix$cur';
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInputField(
                      controller: _yearController,
                      label: 'Model Year',
                      hint: '2022',
                      layout: layout,
                      c: c,
                      isDark: isDark,
                      keyboardType: TextInputType.number,
                      onChanged: (val) => setState(() {}),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: [
                        ...VehiclePresets.modelYears.take(4).map((yr) {
                          final isSelected =
                              _yearController.text.trim() == yr.toString();
                          return ActionChip(
                            label: Text('$yr'),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 0,
                            ),
                            visualDensity: VisualDensity.compact,
                            backgroundColor: isSelected
                                ? AppTheme.primaryBlue.withValues(alpha: 0.15)
                                : null,
                            side: BorderSide(
                              color: isSelected
                                  ? AppTheme.primaryBlue
                                  : c.border,
                            ),
                            labelStyle: TextStyle(
                              fontSize: 10.5,
                              fontWeight: isSelected
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                              color: isSelected
                                  ? AppTheme.primaryBlue
                                  : c.textSecondary,
                            ),
                            onPressed: () {
                              setState(() {
                                _yearController.text = yr.toString();
                              });
                            },
                          );
                        }),
                        ActionChip(
                          label: const Text('More...'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 0,
                          ),
                          visualDensity: VisualDensity.compact,
                          side: BorderSide(color: c.border),
                          labelStyle: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: AppTheme.primaryBlue,
                          ),
                          onPressed: () =>
                              _showYearPickerModal(context, layout, c, isDark),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Color & License Row
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInputField(
                      controller: _colorController,
                      label: 'Vehicle Color',
                      hint: 'White, Silver, Black',
                      layout: layout,
                      c: c,
                      isDark: isDark,
                      onChanged: (val) => setState(() {}),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: VehiclePresets.colors.take(6).map((swatch) {
                        final isSelected =
                            _colorController.text.trim().toLowerCase() ==
                            swatch.name.toLowerCase();
                        return ActionChip(
                          avatar: Container(
                            width: 10,
                            height: 10,
                            decoration: BoxDecoration(
                              color: swatch.color,
                              shape: BoxShape.circle,
                              border: Border.all(
                                color: isDark ? Colors.white30 : Colors.black26,
                                width: 0.8,
                              ),
                            ),
                          ),
                          label: Text(swatch.name),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 0,
                          ),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: isSelected
                              ? AppTheme.primaryBlue.withValues(alpha: 0.15)
                              : null,
                          side: BorderSide(
                            color: isSelected ? AppTheme.primaryBlue : c.border,
                          ),
                          labelStyle: TextStyle(
                            fontSize: 10.5,
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected
                                ? AppTheme.primaryBlue
                                : c.textSecondary,
                          ),
                          onPressed: () {
                            setState(() {
                              _colorController.text = swatch.name;
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildInputField(
                      controller: _licenseController,
                      label: 'Driving License #',
                      hint: 'PK-DL-XXXXXXX',
                      layout: layout,
                      c: c,
                      isDark: isDark,
                      textCapitalization: TextCapitalization.characters,
                      onChanged: (val) => setState(() {}),
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 4,
                      runSpacing: 4,
                      children: VehiclePresets.licensePrefixes.map((prefix) {
                        final isPrefix = _licenseController.text
                            .toUpperCase()
                            .startsWith(prefix);
                        return ActionChip(
                          label: Text(prefix),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 0,
                          ),
                          visualDensity: VisualDensity.compact,
                          backgroundColor: isPrefix
                              ? AppTheme.primaryBlue.withValues(alpha: 0.15)
                              : null,
                          side: BorderSide(
                            color: isPrefix ? AppTheme.primaryBlue : c.border,
                          ),
                          labelStyle: TextStyle(
                            fontSize: 10.5,
                            fontWeight: isPrefix
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isPrefix
                                ? AppTheme.primaryBlue
                                : c.textSecondary,
                          ),
                          onPressed: () {
                            setState(() {
                              final cur = _licenseController.text
                                  .trim()
                                  .toUpperCase();
                              if (cur.isEmpty) {
                                _licenseController.text = prefix;
                              } else if (cur.contains('-')) {
                                final lastHyphen = cur.lastIndexOf('-');
                                final suffix = cur.substring(lastHyphen + 1);
                                _licenseController.text = '$prefix$suffix';
                              } else {
                                _licenseController.text = '$prefix$cur';
                              }
                            });
                          },
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
            ],
          ),

          if (_vehicleType == 'car' || _vehicleType == 'sevenSeater') ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Air Conditioning (AC)',
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.w600,
                          color: c.textPrimary,
                        ),
                      ),
                      Text(
                        _hasAc ? 'AC Comfort Tier' : 'Non-AC Economy',
                        style: TextStyle(
                          fontSize: layout.fontSize(11),
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch.adaptive(
                  value: _hasAc,
                  onChanged: (val) => setState(() => _hasAc = val),
                  activeTrackColor: AppTheme.emeraldGreen,
                ),
              ],
            ),
          ],

          if (_vehicleSaveError != null) ...[
            const SizedBox(height: 10),
            Text(
              _vehicleSaveError!,
              style: TextStyle(
                color: AppTheme.sunsetCoral,
                fontSize: layout.fontSize(12),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],

          if (_vehicleSaveSuccess != null) ...[
            const SizedBox(height: 10),
            Text(
              _vehicleSaveSuccess!,
              style: TextStyle(
                color: AppTheme.emeraldGreen,
                fontSize: layout.fontSize(12),
                fontWeight: FontWeight.w600,
              ),
            ),
          ],

          const SizedBox(height: 14),
          ElevatedButton.icon(
            onPressed: _isSavingVehicle
                ? null
                : () => _saveVehicleDetails(driverProv),
            icon: _isSavingVehicle
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: Colors.white,
                    ),
                  )
                : const Icon(Icons.check_rounded, size: 18),
            label: Text(
              _isSavingVehicle ? 'Saving Details...' : 'Save Vehicle Details',
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlue,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCategoryChip({
    required String label,
    required IconData icon,
    required bool selected,
    required AppColors c,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: selected
                ? AppTheme.primaryBlue
                : c.border.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: selected ? AppTheme.primaryBlue : c.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? Colors.white : c.textSecondary,
              ),
              const SizedBox(height: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : c.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInputField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
    TextInputType keyboardType = TextInputType.text,
    TextCapitalization textCapitalization = TextCapitalization.words,
    ValueChanged<String>? onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: layout.fontSize(11.5),
            fontWeight: FontWeight.w700,
            color: c.textSecondary,
          ),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          keyboardType: keyboardType,
          textCapitalization: textCapitalization,
          onChanged: onChanged,
          style: TextStyle(
            fontSize: layout.fontSize(13),
            color: c.textPrimary,
            fontWeight: FontWeight.w600,
          ),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: layout.fontSize(12),
              color: c.textMuted,
            ),
            isDense: true,
            filled: true,
            fillColor: isDark
                ? const Color(0xFF1E293B)
                : const Color(0xFFF8FAFC),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 10,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: c.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(
                color: AppTheme.primaryBlue,
                width: 1.5,
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _showYearPickerModal(
    BuildContext context,
    ResponsiveLayoutHelper layout,
    AppColors c,
    bool isDark,
  ) {
    showModalBottomSheet(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        final years = VehiclePresets.modelYears;
        return SafeArea(
          child: SizedBox(
            height: 350,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Select Model Year',
                        style: TextStyle(
                          fontSize: layout.fontSize(16),
                          fontWeight: FontWeight.w700,
                          color: c.textPrimary,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.pop(ctx),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: years.length,
                    itemBuilder: (ctx, index) {
                      final yr = years[index];
                      final isSelected =
                          _yearController.text.trim() == yr.toString();
                      return ListTile(
                        title: Text(
                          yr.toString(),
                          style: TextStyle(
                            fontWeight: isSelected
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: isSelected
                                ? AppTheme.primaryBlue
                                : c.textPrimary,
                          ),
                        ),
                        trailing: isSelected
                            ? const Icon(
                                Icons.check_circle_rounded,
                                color: AppTheme.primaryBlue,
                              )
                            : null,
                        onTap: () {
                          setState(() {
                            _yearController.text = yr.toString();
                          });
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildDocCard({
    required DriverDocumentType type,
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
    required DriverProvider driverProv,
    required AuthProvider auth,
  }) {
    final savedDoc = driverProv.documents.firstWhere(
      (d) => d.type == type,
      orElse: () => DriverDocumentModel(
        id: type.code,
        type: type,
        status: driverProv.driverProfile.isVerified
            ? DocVerificationStatus.verified
            : DocVerificationStatus.pending,
      ),
    );

    var localFile = _selectedFiles[type];
    if (localFile != null && !localFile.existsSync()) {
      localFile = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedFiles[type] != null) {
          setState(() {
            _selectedFiles[type] = null;
            _staleFileWarning = _staleFileMessage;
          });
        }
      });
    }
    final isVerifying = _isVerifyingType[type] ?? false;

    Color statusColor;
    String statusLabel;
    IconData statusIcon;

    if (isVerifying) {
      statusColor = AppTheme.primaryBlue;
      statusLabel = 'Verifying...';
      statusIcon = Icons.autorenew_rounded;
    } else {
      switch (savedDoc.status) {
        case DocVerificationStatus.verified:
          statusColor = AppTheme.emeraldGreen;
          statusLabel = 'Verified';
          statusIcon = Icons.check_circle_rounded;
          break;
        case DocVerificationStatus.verifying:
          statusColor = AppTheme.primaryBlue;
          statusLabel = 'Verifying...';
          statusIcon = Icons.autorenew_rounded;
          break;
        case DocVerificationStatus.needsReview:
          statusColor = AppTheme.amberWarning;
          statusLabel = 'Needs Review';
          statusIcon = Icons.warning_amber_rounded;
          break;
        case DocVerificationStatus.rejected:
          statusColor = AppTheme.sunsetCoral;
          statusLabel = 'Rejected';
          statusIcon = Icons.cancel_rounded;
          break;
        case DocVerificationStatus.pending:
          statusColor = localFile != null ? AppTheme.primaryBlue : c.textMuted;
          statusLabel = localFile != null ? 'Ready to Verify' : 'Not Uploaded';
          statusIcon = localFile != null
              ? Icons.file_upload_outlined
              : Icons.radio_button_unchecked;
          break;
      }
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: savedDoc.isVerified
              ? AppTheme.emeraldGreen.withValues(alpha: 0.35)
              : (isDark ? Colors.white12 : Colors.black12),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(statusIcon, color: statusColor, size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      type.displayName,
                      style: TextStyle(
                        fontSize: layout.fontSize(15),
                        fontWeight: FontWeight.w700,
                        color: c.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      type.description,
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    savedDoc.isVerified && !isVerifying
                        ? 'Verified & Saved'
                        : statusLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: statusColor,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (localFile != null && !savedDoc.isVerified) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: isDark
                    ? const Color(0xFF1E293B)
                    : const Color(0xFFF8FAFC),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  const Icon(Icons.image, size: 18, color: AppTheme.accentCyan),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      localFile.path.split('/').last,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        color: c.textPrimary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: isVerifying
                        ? null
                        : () {
                            final oldFile = _selectedFiles[type];
                            setState(() {
                              _selectedFiles[type] = null;
                            });
                            unawaited(
                              NativeMediaService.instance
                                  .deleteDurableFileIfExists(oldFile),
                            );
                          },
                    child: const Text('Change'),
                  ),
                ],
              ),
            ),
          ],
          if (savedDoc.isVerified &&
              (savedDoc.extractedFields.hasAnyField ||
                  (savedDoc.downloadUrl != null &&
                      savedDoc.downloadUrl!.isNotEmpty))) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.auto_awesome_rounded,
                        size: 16,
                        color: AppTheme.emeraldGreen,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          savedDoc.extractedFields.idNumber != null
                              ? 'AI Extracted: ${savedDoc.extractedFields.idNumber} (${(savedDoc.confidence * 100).toInt()}% confidence)'
                              : 'Verified & Saved (${(savedDoc.confidence * 100).toInt()}% confidence)',
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            fontWeight: FontWeight.w600,
                            color: AppTheme.emeraldGreen,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (savedDoc.extractedFields.fullName != null &&
                      savedDoc.extractedFields.fullName!.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      'Name: ${savedDoc.extractedFields.fullName}',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                  if (savedDoc.extractedFields.fatherName != null &&
                      savedDoc.extractedFields.fatherName!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Father/Husband: ${savedDoc.extractedFields.fatherName}',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: c.textPrimary,
                      ),
                    ),
                  ],
                  if (savedDoc.extractedFields.expiryDate != null &&
                      savedDoc.extractedFields.expiryDate!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Expiry: ${savedDoc.extractedFields.expiryDate}',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                  if (savedDoc.extractedFields.address != null &&
                      savedDoc.extractedFields.address!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      'Address: ${savedDoc.extractedFields.address}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                  if (savedDoc.downloadUrl != null &&
                      savedDoc.downloadUrl!.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        savedDoc.downloadUrl!,
                        height: 80,
                        width: double.infinity,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => const SizedBox.shrink(),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (savedDoc.status == DocVerificationStatus.rejected) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.sunsetCoral.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.sunsetCoral.withValues(alpha: 0.35),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: AppTheme.sunsetCoral,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          (savedDoc.summary.isNotEmpty
                                  ? savedDoc.summary
                                  : null) ??
                              'AI rejected this scan. Retake a clear, glare-free photo of the original card.',
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            fontWeight: FontWeight.w600,
                            color: AppTheme.sunsetCoral,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: isVerifying
                              ? null
                              : () => _pickImage(
                                  type,
                                  'camera',
                                  driverProv,
                                  auth,
                                ),
                          icon: const Icon(
                            Icons.document_scanner_rounded,
                            size: 16,
                          ),
                          label: const Text('Re-Scan Document'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppTheme.sunsetCoral,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            final reason = savedDoc.summary.isNotEmpty
                                ? savedDoc.summary
                                : 'AI rejected this scan.';
                            final plate =
                                driverProv
                                    .driverProfile
                                    .vehicle
                                    .plate
                                    .isNotEmpty
                                ? driverProv.driverProfile.vehicle.plate
                                : _plateController.text.trim();
                            final pct = (savedDoc.confidence * 100).round();
                            final diag =
                                'Driver UID: ${auth.currentUser.id}\n'
                                'Vehicle Plate: ${plate.isNotEmpty ? plate : "N/A"}\n'
                                'Document Type: ${type.displayName} (${type.code})\n'
                                'AI Confidence Score: $pct%\n'
                                'AI Rejection Reason: $reason';
                            FeedbackIssueSheet.show(
                              context,
                              userId: auth.currentUser.id,
                              initialCategory: 'Verification Appeal',
                              initialSubject:
                                  'Driver Verification Appeal — ${type.displayName}',
                              diagnosticContext: diag,
                              driverId: auth.currentUser.id,
                              vehiclePlate: plate,
                              documentType: type.code,
                              aiConfidence: savedDoc.confidence,
                              aiRejectionReason: reason,
                            );
                          },
                          icon: const Icon(Icons.flag_outlined, size: 16),
                          label: const Text('Appeal via Feedback'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppTheme.primaryBlue,
                            side: BorderSide(
                              color: AppTheme.primaryBlue.withValues(
                                alpha: 0.5,
                              ),
                            ),
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 14),
          if (savedDoc.isVerified && !_unlockedDocs.contains(type)) ...[
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.lock_outline_rounded,
                      size: 16,
                      color: AppTheme.emeraldGreen,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        'Saved & locked on your profile',
                        style: TextStyle(
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.w600,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    ),
                  ],
                ),
                TextButton(
                  onPressed: () => setState(() => _unlockedDocs.add(type)),
                  child: const Text('Replace Photo'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: null,
                icon: const Icon(
                  Icons.verified_rounded,
                  size: 18,
                  color: AppTheme.emeraldGreen,
                ),
                label: const Text('Verified'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 48),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  disabledForegroundColor: AppTheme.emeraldGreen,
                  disabledBackgroundColor: AppTheme.emeraldGreen.withValues(alpha: 0.14),
                  side: BorderSide(
                    color: AppTheme.emeraldGreen.withValues(alpha: 0.55),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ),
          ] else
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: isVerifying
                            ? null
                            : () => _pickImage(type, 'camera', driverProv, auth),
                        icon: const Icon(Icons.camera_alt_outlined, size: 18),
                        label: const Text(
                          'Camera',
                          maxLines: 1,
                          softWrap: false,
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: isVerifying
                            ? null
                            : () => _pickImage(type, 'gallery', driverProv, auth),
                        icon: const Icon(Icons.photo_library_outlined, size: 18),
                        label: const Text(
                          'Gallery',
                          maxLines: 1,
                          softWrap: false,
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                if (localFile != null ||
                    isVerifying ||
                    savedDoc.status == DocVerificationStatus.verifying ||
                    savedDoc.isRejected) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      onPressed: (isVerifying || localFile == null)
                          ? null
                          : () => _verifyWithAi(type, driverProv, auth),
                      icon: (isVerifying ||
                              savedDoc.status == DocVerificationStatus.verifying)
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.auto_awesome, size: 18),
                      label: Text(
                        (isVerifying ||
                                savedDoc.status == DocVerificationStatus.verifying)
                            ? 'Uploading & Verifying...'
                            : (savedDoc.isRejected ? 'Re-Verify' : 'Verify Now'),
                      ),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size(double.infinity, 48),
                        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                        backgroundColor: AppTheme.primaryBlue,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}
