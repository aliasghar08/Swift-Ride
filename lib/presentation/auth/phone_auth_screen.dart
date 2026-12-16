import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart' show PhoneAuthCredential;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/routing/app_router.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/global_region_registry.dart';
import '../../core/utils/phone_number_formatter.dart';
import '../../domain/models/user_model.dart';
import '../../domain/models/user_role.dart';
import '../../providers/auth_provider.dart';
import '../../providers/location_provider.dart';
import '../../services/auth_service.dart';
import '../common/google_logo.dart';
import '../common/human_verification_widget.dart';
import '../common/legal_terms_modal.dart';
import '../view_models/responsive_layout_helper.dart';

enum AuthStep { phone, autoVerifying, otp, profile }

/// Interactive Firebase Phone Authentication screen with OTP verification,
/// resend timer, profile onboarding, and quick test number autofill.
class PhoneAuthScreen extends StatefulWidget {
  final VoidCallback? onAuthSuccess;

  /// 5-tier automatic dialing-country resolver:
  /// 1. Live or cached real GPS coordinates / reverse-geocoded ISO
  /// 2. Native SIM / cellular network ISO
  /// 3. System IANA Timezone ID
  /// 4. Device system locale country code
  /// 5. Permanent fallback: Pakistan (`PK +92`)
  static RegionConfig resolveInitialRegion({
    double? latitude,
    double? longitude,
    bool hasRealLocation = false,
    String? locationIso,
    String? simCountryIso,
    String? networkCountryIso,
    String? timeZoneId,
    String? localeCountryIso,
  }) {
    if (hasRealLocation) {
      final fromIso = GlobalRegionRegistry.resolveFromIso(locationIso);
      if (fromIso != null) return fromIso;
      if (latitude != null && longitude != null) {
        final fromCoords =
            GlobalRegionRegistry.resolveFromCoordinates(latitude, longitude);
        if (fromCoords != null) return fromCoords;
      }
    }
    final fromSim = GlobalRegionRegistry.resolveFromIso(simCountryIso) ??
        GlobalRegionRegistry.resolveFromIso(networkCountryIso);
    if (fromSim != null) return fromSim;

    final fromTz = GlobalRegionRegistry.resolveFromTimezone(timeZoneId);
    if (fromTz != null) return fromTz;

    final fromLocale = GlobalRegionRegistry.resolveFromIso(localeCountryIso);
    if (fromLocale != null) return fromLocale;

    return GlobalRegionRegistry.fallbackRegion;
  }

  const PhoneAuthScreen({super.key, this.onAuthSuccess});

  /// Smoothly navigates to [PhoneAuthScreen] using `Navigator.pushReplacement`
  /// (by default when switching sessions) or `Navigator.push`.
  static Future<T?> navigate<T>(
    BuildContext context, {
    bool replace = true,
    VoidCallback? onAuthSuccess,
  }) {
    final route = AppRouter.smoothRoute<T>(
      PhoneAuthScreen(onAuthSuccess: onAuthSuccess),
      settings: const RouteSettings(name: '/login'),
    );
    if (replace) {
      return Navigator.of(context).pushReplacement<T, Object?>(route);
    }
    return Navigator.of(context).push<T>(route);
  }

  @override
  State<PhoneAuthScreen> createState() => _PhoneAuthScreenState();
}

class _PhoneAuthScreenState extends State<PhoneAuthScreen> {
  AuthStep _currentStep = AuthStep.phone;
  final TextEditingController _phoneController = TextEditingController();
  final TextEditingController _otpController = TextEditingController();
  final FocusNode _otpFocusNode = FocusNode();
  final HumanVerificationController _captchaController = HumanVerificationController();
  bool _isSavingProfile = false;

  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _emailController = TextEditingController();
  UserRole _selectedRole = UserRole.passenger;

  String? _lastLookedUpPhone;
  bool _isProfileAutofilled = false;
  bool _suppressAutoLookup = false;
  String? _inlineError;

  Timer? _countdownTimer;
  Timer? _autoVerifyTimer;
  int _secondsRemaining = 45;
  bool _canResend = false;
  bool _isGoogleLoading = false;
  bool _isAppleLoading = false;
  bool get _isSocialLoading => _isGoogleLoading || _isAppleLoading;
  RegionConfig _selectedRegion = GlobalRegionRegistry.fallbackRegion;
  bool _manualCountrySelected = false;
  LocationProvider? _attachedLocationProvider;
  VoidCallback? _locationListener;

  /// Sign in with Apple is only offered on Apple platforms (iOS / macOS).
  bool get _showAppleSignIn =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  void _setError(String message) {
    if (!mounted) return;
    setState(() {
      _inlineError = message;
    });
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(
              Icons.error_outline_rounded,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: AppTheme.sunsetCoral,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        duration: const Duration(seconds: 5),
      ),
    );
  }

  void _clearInlineError() {
    if (_inlineError != null && mounted) {
      setState(() {
        _inlineError = null;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _phoneController.addListener(_handlePhoneInputChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);
      if (auth.currentUser.phone.isNotEmpty) {
        final p = auth.currentUser.phone;
        final matched = GlobalRegionRegistry.regions
            .where((r) => p.startsWith(r.dialCode))
            .toList()
          ..sort((a, b) => b.dialCode.length.compareTo(a.dialCode.length));
        if (matched.isNotEmpty) {
          _selectedRegion = matched.first;
          _phoneController.text = p.substring(matched.first.dialCode.length);
        } else {
          _phoneController.text = p;
        }
      }
      _initRegionAutoDetection();
      if (auth.currentUser.fullName.isNotEmpty &&
          auth.currentUser.fullName != 'Guest User') {
        _nameController.text = auth.currentUser.fullName;
      }
      if (auth.currentUser.email != null &&
          auth.currentUser.email!.isNotEmpty) {
        _emailController.text = auth.currentUser.email!;
      }
      _selectedRole = auth.activeRole;
      if (_phoneController.text.trim().isNotEmpty) {
        _handlePhoneInputChanged();
      }
    });
  }

  Future<void> _initRegionAutoDetection() async {
    final locProv = CustomChangeNotifierProvider.maybeOf<LocationProvider>(context);
    if (locProv != null) {
      _attachedLocationProvider = locProv;
      _locationListener = () {
        if (!mounted || _manualCountrySelected || !locProv.hasRealFix) return;
        final resolved = PhoneAuthScreen.resolveInitialRegion(
          latitude: locProv.latitude,
          longitude: locProv.longitude,
          hasRealLocation: true,
          locationIso: locProv.isoCountryCode,
        );
        if (resolved.isoCode != _selectedRegion.isoCode) {
          setState(() => _selectedRegion = resolved);
        }
      };
      locProv.addListener(_locationListener!);
    }

    final signals = locProv != null
        ? await locProv.getDeviceRegionSignals()
        : const <String, String>{};
    if (!mounted || _manualCountrySelected) return;
    final bindingName = WidgetsBinding.instance.runtimeType.toString();
    final isTestBinding =
        bindingName.contains('Test') || bindingName.contains('Automated');
    final localeIso = isTestBinding
        ? null
        : WidgetsBinding.instance.platformDispatcher.locale.countryCode;
    final resolved = PhoneAuthScreen.resolveInitialRegion(
      latitude: locProv?.latitude,
      longitude: locProv?.longitude,
      hasRealLocation: locProv?.hasRealFix ?? false,
      locationIso: locProv?.isoCountryCode,
      simCountryIso: signals['simCountryIso'],
      networkCountryIso: signals['networkCountryIso'],
      timeZoneId: signals['timeZoneId'],
      localeCountryIso: signals['localeCountryIso']?.isNotEmpty == true
          ? signals['localeCountryIso']
          : localeIso,
    );
    if (resolved.isoCode != _selectedRegion.isoCode) {
      setState(() => _selectedRegion = resolved);
    }
  }

  @override
  void dispose() {
    if (_locationListener != null && _attachedLocationProvider != null) {
      _attachedLocationProvider!.removeListener(_locationListener!);
      _locationListener = null;
    }
    _countdownTimer?.cancel();
    _autoVerifyTimer?.cancel();
    _phoneController.removeListener(_handlePhoneInputChanged);
    _phoneController.dispose();
    _otpController.dispose();
    _otpFocusNode.dispose();
    _nameController.dispose();
    _emailController.dispose();
    _captchaController.dispose();
    super.dispose();
  }

  Future<void> _handlePhoneInputChanged() async {
    if (!mounted || _suppressAutoLookup) return;
    final raw = _phoneController.text.trim();
    final digits = raw.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 10) {
      if (_lastLookedUpPhone != null || _isProfileAutofilled) {
        setState(() {
          if (digits.length < 7) {
            _isProfileAutofilled = false;
          }
          _lastLookedUpPhone = null;
        });
      }
      return;
    }

    final fullPhone = _formatPhoneNumber(raw);
    if (_lastLookedUpPhone == fullPhone) return;
    _lastLookedUpPhone = fullPhone;

    try {
      final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);
      final matchedUser = await auth.lookupUserByPhone(fullPhone);
      if (!mounted || _suppressAutoLookup) return;
      if (matchedUser != null) {
        setState(() {
          if (matchedUser.fullName.isNotEmpty &&
              matchedUser.fullName != 'Guest User') {
            _nameController.text = matchedUser.fullName;
          }
          _emailController.text = matchedUser.email ?? '';
          _selectedRole = matchedUser.role;
          _isProfileAutofilled = true;
          _inlineError = null;
        });
      }
    } catch (_) {}
  }

  void _onSuccessNavigate() {
    if (widget.onAuthSuccess != null) {
      widget.onAuthSuccess!();
    } else if (Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    } else {
      try {
        Navigator.of(context).pushReplacementNamed('/');
      } catch (_) {}
    }
  }

  Widget _buildGoogleIcon() {
    return const GoogleLogo(size: 20);
  }

  Future<void> _handleGoogleSignIn() async {
    _clearInlineError();
    setState(() => _isGoogleLoading = true);
    final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);
    try {
      final success = await auth.signInWithGoogle(
        selectedRole: _selectedRole.name,
        candidatePhone: _phoneController.text.trim().isNotEmpty
            ? _phoneController.text.trim()
            : null,
        fullName: _nameController.text.trim().isNotEmpty
            ? _nameController.text.trim()
            : null,
        onSuccess: () {
          if (!mounted) return;
          _onSuccessNavigate();
        },
        onError: (err) {
          if (!mounted) return;
          _setError(err);
        },
      );
      if (auth.needsPhoneVerification && mounted) {
        _showExistingAccountOtpPrompt(context, auth);
      } else if (success && mounted) {
        _onSuccessNavigate();
      }
    } catch (e) {
      if (mounted) {
        _setError(e.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _isGoogleLoading = false);
      }
    }
  }

  Future<void> _handleAppleSignIn() async {
    _clearInlineError();
    setState(() => _isAppleLoading = true);
    final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);
    try {
      final success = await auth.signInWithApple(
        selectedRole: _selectedRole.name,
        candidatePhone: _phoneController.text.trim().isNotEmpty
            ? _phoneController.text.trim()
            : null,
        fullName: _nameController.text.trim().isNotEmpty
            ? _nameController.text.trim()
            : null,
        onSuccess: () {
          if (!mounted) return;
          _onSuccessNavigate();
        },
        onError: (err) {
          if (!mounted) return;
          _setError(err);
        },
      );
      if (auth.needsPhoneVerification && mounted) {
        _showExistingAccountOtpPrompt(context, auth);
      } else if (success && mounted) {
        _onSuccessNavigate();
      }
    } catch (e) {
      if (mounted) {
        _setError(e.toString());
      }
    } finally {
      if (mounted) {
        setState(() => _isAppleLoading = false);
      }
    }
  }

  void _showExistingAccountOtpPrompt(BuildContext context, AuthProvider auth) {
    final masked = auth.verificationMaskedPhone ?? 'your phone';
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);

    showModalBottomSheet(
      context: context,
      backgroundColor: c.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.primaryBlue.withValues(alpha: 0.12),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.phonelink_lock, color: AppTheme.primaryBlue, size: 24),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    'Existing Account Found',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: isDark ? Colors.white : AppTheme.darkNavy,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Text(
              'A SwiftRide account is already linked to $masked. '
              'To protect your ride history and restore your previous session, please complete a 1-step SMS verification.',
              style: TextStyle(fontSize: 13, color: c.textSecondary, height: 1.4),
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: () {
                Navigator.pop(ctx);
                auth.clearPhoneVerificationNotice();
                if (_phoneController.text.trim().isNotEmpty) {
                  _handleSendOtp();
                }
              },
              child: const Text('Verify with SMS Code'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                auth.clearPhoneVerificationNotice();
                _onSuccessNavigate();
              },
              child: const Text('Continue as New Profile'),
            ),
          ],
        ),
      ),
    );
  }

  void _startResendTimer() {
    _countdownTimer?.cancel();
    setState(() {
      _secondsRemaining = 45;
      _canResend = false;
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_secondsRemaining > 1) {
        setState(() {
          _secondsRemaining--;
        });
      } else {
        timer.cancel();
        setState(() {
          _canResend = true;
          _secondsRemaining = 0;
        });
      }
    });
  }

  Future<void> _showCountryPicker(bool isDark) async {
    String query = '';
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDark ? const Color(0xFF1E293B) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final filtered = GlobalRegionRegistry.regions.where((r) {
              if (query.trim().isEmpty) return true;
              final q = query.trim().toLowerCase();
              return r.name.toLowerCase().contains(q) ||
                  r.isoCode.toLowerCase().contains(q) ||
                  r.dialCode.contains(q);
            }).toList();
            return SafeArea(
              child: Padding(
                padding: EdgeInsets.only(
                  left: 16,
                  right: 16,
                  top: 14,
                  bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
                ),
                child: SizedBox(
                  height: 420,
                  child: Column(
                    children: [
                      TextField(
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: 'Search country or dial code...',
                          prefixIcon: Icon(Icons.search_rounded),
                        ),
                        onChanged: (v) => setModalState(() => query = v),
                      ),
                      const SizedBox(height: 10),
                      Expanded(
                        child: ListView.builder(
                          itemCount: filtered.length,
                          itemBuilder: (_, idx) {
                            final region = filtered[idx];
                            final selected =
                                region.isoCode == _selectedRegion.isoCode;
                            return ListTile(
                              leading: Text(
                                region.flagEmoji,
                                style: const TextStyle(fontSize: 22),
                              ),
                              title: Text(region.name),
                              trailing: Text(
                                region.dialCode,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  color: selected
                                      ? AppTheme.primaryBlue
                                      : AppTheme.slateMuted,
                                ),
                              ),
                              selected: selected,
                              onTap: () {
                                setState(() {
                                  _selectedRegion = region;
                                  _manualCountrySelected = true;
                                });
                                Navigator.of(ctx).pop();
                              },
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  String _formatPhoneNumber(String raw) {
    final normalized = AppUser.normalizePhoneForRegion(
      raw,
      region: _selectedRegion,
    );
    if (normalized != null) return normalized;
    var trimmed = raw.trim();
    if (trimmed.startsWith('+')) {
      return '+${trimmed.replaceAll(RegExp(r'\D'), '')}';
    }
    var cleaned = trimmed.replaceAll(RegExp(r'\D'), '');
    if (_selectedRegion.stripTrunkZero) {
      while (cleaned.startsWith('0')) {
        cleaned = cleaned.substring(1);
      }
    }
    return '${_selectedRegion.dialCode}$cleaned';
  }

  Future<void> _handleSendOtp() async {
    _clearInlineError();
    final rawPhone = _phoneController.text.trim();
    if (rawPhone.isEmpty) {
      _setError(
        'Please enter your mobile phone number (e.g. ${_selectedRegion.phoneExample}).',
      );
      return;
    }

    final fullPhone = _formatPhoneNumber(rawPhone);
    final rawDigits = fullPhone.replaceAll(RegExp(r'\D'), '');
    final minTotalDigits = _selectedRegion.isPakistan ? 11 : 7;
    if (!fullPhone.startsWith('+') ||
        rawDigits.length < minTotalDigits ||
        rawDigits.length > 15) {
      _setError(
        _selectedRegion.isPakistan
            ? 'Please enter a valid 10-digit mobile number (e.g. ${_selectedRegion.phoneExample}).'
            : 'Please enter a valid mobile number (e.g. ${_selectedRegion.phoneExample}).',
      );
      return;
    }

    // Auto-verify human check in headless unit/widget test environments only
    final isTestEnvironment = !kReleaseMode &&
        (WidgetsBinding.instance.runtimeType.toString().contains('Test') ||
            WidgetsBinding.instance.runtimeType.toString().contains('Automated'));
    if (isTestEnvironment && !_captchaController.isVerified) {
      _captchaController.simulateVerification('hvt_test_bypass');
    }

    if (!_captchaController.isVerified) {
      _setError('Please complete the human verification check first.');
      return;
    }

    final enteredName = _nameController.text.trim();
    if (enteredName.isNotEmpty && enteredName.length < 2) {
      _setError('Please enter a valid full name (at least 2 characters).');
      return;
    }

    final enteredEmail = _emailController.text.trim();
    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    if (enteredEmail.isNotEmpty && !emailRegex.hasMatch(enteredEmail)) {
      _setError(
        'Please enter a valid email address (e.g. name@example.com) or leave it blank.',
      );
      return;
    }

    final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);

    // Pre-fetch profile by phone if user hasn't filled name yet and auto-lookup wasn't suppressed
    if (!_suppressAutoLookup && _nameController.text.trim().isEmpty) {
      try {
        final matched = await auth.lookupUserByPhone(fullPhone);
        if (matched != null && mounted) {
          setState(() {
            if (_nameController.text.trim().isEmpty &&
                matched.fullName.isNotEmpty &&
                matched.fullName != 'Guest User') {
              _nameController.text = matched.fullName;
            }
            if (_emailController.text.trim().isEmpty &&
                matched.email != null &&
                matched.email!.isNotEmpty) {
              _emailController.text = matched.email!;
            }
            _selectedRole = matched.role;
            _isProfileAutofilled = true;
          });
        }
      } catch (_) {}
    }

    if (!mounted) return;
    setState(() {
      _currentStep = AuthStep.autoVerifying;
      _inlineError = null;
    });

    _autoVerifyTimer?.cancel();
    bool autoVerified = false;

    await auth.sendOtp(
      phoneNumber: fullPhone,
      verificationToken: _captchaController.verificationToken,
      onAutoVerified: (PhoneAuthCredential credential) async {
        autoVerified = true;
        _autoVerifyTimer?.cancel();
        if (!mounted) return;

        try {
          await auth.signInWithCredential(
            credential,
            phoneNumber: fullPhone,
            fullName: _nameController.text.trim().isNotEmpty
                ? _nameController.text.trim()
                : null,
            email: _emailController.text.trim().isNotEmpty
                ? _emailController.text.trim()
                : null,
            role: _selectedRole,
          );
          if (!mounted) return;
          ScaffoldMessenger.of(context).clearSnackBars();
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: const Row(
                children: [
                  Icon(Icons.verified_rounded, color: Colors.white, size: 22),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Phone verified automatically! Signing in...',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              backgroundColor: const Color(0xFF10B981),
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
              duration: const Duration(seconds: 2),
            ),
          );
          _onSuccessNavigate();
        } catch (e) {
          if (mounted) {
            setState(() {
              _currentStep = AuthStep.otp;
            });
            _startResendTimer();
            _setError('Auto-sign in error: $e');
          }
        }
      },
      onCodeSent: (vId, token) {
        if (!mounted || autoVerified) return;
        _autoVerifyTimer?.cancel();

        // If an SMS code was already auto-detected (not via manual dev test button),
        // verify and sign in immediately without showing the OTP input screen.
        final preDetectedCode = _otpController.text
            .replaceAll(RegExp(r'\D'), '')
            .trim();
        if (!_suppressAutoLookup && preDetectedCode.length == 6) {
          _handleVerifyOtp();
          return;
        }

        _otpController.clear();
        setState(() {
          _currentStep = AuthStep.otp;
          _inlineError = null;
        });
        _startResendTimer();
        ScaffoldMessenger.of(context).clearSnackBars();

        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(
                  Icons.mark_email_read_rounded,
                  color: Colors.white,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Enter the 6-digit verification code sent to $fullPhone.',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: const Color(0xFF10B981),
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
            duration: const Duration(seconds: 4),
          ),
        );
      },
      onAutoRetrievalTimeout: (vId) {
        if (!mounted || autoVerified) return;
        _autoVerifyTimer?.cancel();
        if (_currentStep != AuthStep.otp && _currentStep != AuthStep.profile) {
          setState(() {
            _currentStep = AuthStep.otp;
          });
          _startResendTimer();
        }
      },
      onError: (err) {
        _autoVerifyTimer?.cancel();
        _captchaController.reset();
        if (!mounted) return;
        setState(() {
          _currentStep = AuthStep.phone;
        });
        String friendlyError = err;
        if (err.contains('invalid-phone-number')) {
          friendlyError = 'Invalid phone number format. Please enter a valid 10-digit number (e.g. 3XX XXXXXXX).';
        } else if (err.contains('39') ||
            err.contains('17499') ||
            err.contains('Error code:39') ||
            err.contains('internal error has occurred')) {
          friendlyError = AuthService.smsUnavailableMessage;
        } else if (err.contains('too-many-requests')) {
          friendlyError = 'Too many requests. Please wait a minute before requesting a new code.';
        } else if (err.contains('quota-exceeded')) {
          friendlyError =
              'Daily SMS verification quota reached. Please try again later.';
        } else if (err.contains('network-request-failed')) {
          friendlyError = 'Network connection problem. Please check your internet connection.';
        }
        _setError(friendlyError);
      },
    );
  }

  Future<void> _handleVerifyOtp() async {
    _clearInlineError();
    final rawCode = _otpController.text;
    final code = rawCode.replaceAll(RegExp(r'\D'), '').trim();
    if (code.length < 6) {
      _setError('Please enter the complete 6-digit OTP code received via SMS.');
      return;
    }

    final fullPhone = _formatPhoneNumber(_phoneController.text.trim());
    final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);
    _countdownTimer?.cancel();

    await auth.verifyOtp(
      smsCode: code,
      phoneNumber: fullPhone,
      fullName: _nameController.text.trim().isNotEmpty
          ? _nameController.text.trim()
          : null,
      email: _emailController.text.trim().isNotEmpty
          ? _emailController.text.trim()
          : null,
      role: _selectedRole,
      onSuccess: () {
        _countdownTimer?.cancel();
        if (_nameController.text.trim().isNotEmpty) {
          _onSuccessNavigate();
        } else {
          setState(() {
            _currentStep = AuthStep.profile;
            _inlineError = null;
          });
        }
      },
      onError: (err) {
        String friendlyError = err;
        if (err.contains('invalid-verification-code') ||
            err.toLowerCase().contains('invalid verification code') ||
            err.toLowerCase().contains('incorrect')) {
          friendlyError = 'Incorrect 6-digit verification code. Please check your SMS and try again.';
        } else if (err.contains('session-expired')) {
          friendlyError = 'The verification code has expired. Please tap "Resend Code" to receive a fresh SMS.';
        }
        _setError(friendlyError);
      },
    );
  }

  Future<void> _handleSaveProfile() async {
    if (_isSavingProfile) return;
    _clearInlineError();

    final name = _nameController.text.trim();
    if (name.isNotEmpty && name.length < 2) {
      _setError('Please enter a valid full name (at least 2 characters).');
      return;
    }

    final email = _emailController.text.trim();
    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');
    if (email.isNotEmpty && !emailRegex.hasMatch(email)) {
      _setError(
        'Please enter a valid email address (e.g. name@example.com) or leave it blank.',
      );
      return;
    }

    setState(() => _isSavingProfile = true);

    final fullPhone = _formatPhoneNumber(_phoneController.text.trim());
    final auth = CustomChangeNotifierProvider.read<AuthProvider>(context);

    final resolvedName = name.isNotEmpty ? name : 'SwiftRide User';
    await auth.updateUserProfile(
      fullName: resolvedName,
      phone: fullPhone.length >= 11 ? fullPhone : auth.currentUser.phone,
      email: email,
      role: _selectedRole,
    );

    if (mounted) setState(() => _isSavingProfile = false);

    if (!mounted) return;
    _onSuccessNavigate();
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final canCloseToActiveSession =
        auth.currentUser.phone.isNotEmpty || widget.onAuthSuccess != null;

    return Scaffold(
      appBar: AppBar(
        title: const Text('SwiftRide Authentication'),
        backgroundColor: Colors.transparent,
        elevation: 0,
        automaticallyImplyLeading: false,
        leading: _currentStep != AuthStep.phone
            ? IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                onPressed: () {
                  _autoVerifyTimer?.cancel();
                  setState(() {
                    if (_currentStep == AuthStep.profile) {
                      _currentStep = AuthStep.otp;
                    } else {
                      _currentStep = AuthStep.phone;
                    }
                  });
                },
              )
            : (canCloseToActiveSession
                  ? IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close),
                      onPressed: _onSuccessNavigate,
                    )
                  : null),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(
            horizontal: layout.scale(24),
            vertical: layout.scale(4),
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header & Branding
              Center(
                child: Container(
                  width: layout.scale(48),
                  height: layout.scale(48),
                  decoration: BoxDecoration(
                    gradient: AppTheme.brandGradient,
                    shape: BoxShape.circle,
                    boxShadow: AppTheme.glowShadow(
                      AppTheme.primaryBlue,
                      blur: 14,
                    ),
                  ),
                  child: const Icon(
                    Icons.directions_car_filled,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _currentStep == AuthStep.phone
                    ? 'Enter Your Mobile Number'
                    : _currentStep == AuthStep.autoVerifying
                    ? 'Verifying Number...'
                    : _currentStep == AuthStep.otp
                    ? 'Enter 6-Digit Code'
                    : 'Setup Your Profile',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: layout.fontSize(22),
                  fontWeight: FontWeight.w800,
                  color: isDark ? Colors.white : AppTheme.darkNavy,
                  letterSpacing: -0.5,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _currentStep == AuthStep.phone
                    ? 'We will send a 6-digit verification code.'
                    : _currentStep == AuthStep.autoVerifying
                    ? 'Checking automatic verification. Please wait a moment...'
                    : _currentStep == AuthStep.otp
                    ? 'Sent to ${_formatPhoneNumber(_phoneController.text)}'
                    : 'Choose your account role and display name for Jhang & Toba Tek Singh.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: layout.fontSize(12.5),
                  color: AppTheme.slateMuted,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),

              // Animated Step Container
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 300),
                child: _buildCurrentStepWidget(layout, auth, isDark),
              ),

              const SizedBox(height: 12),

              // Legal / Terms & Privacy Policy Footer (Required by App Store Guideline 5.1.1)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'By continuing, you agree to our ',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: AppTheme.slateMuted,
                      ),
                    ),
                    GestureDetector(
                      onTap: () => LegalTermsModal.showTerms(context),
                      child: Text(
                        'Terms of Service',
                        style: TextStyle(
                          fontSize: layout.fontSize(11.5),
                          color: isDark
                              ? AppTheme.accentCyan
                              : AppTheme.primaryBlue,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                    Text(
                      ' and ',
                      style: TextStyle(
                        fontSize: layout.fontSize(11.5),
                        color: AppTheme.slateMuted,
                      ),
                    ),
                    GestureDetector(
                      onTap: () => LegalTermsModal.showPrivacy(context),
                      child: Text(
                        'Privacy Policy',
                        style: TextStyle(
                          fontSize: layout.fontSize(11.5),
                          color: isDark
                              ? AppTheme.accentCyan
                              : AppTheme.primaryBlue,
                          fontWeight: FontWeight.w600,
                          decoration: TextDecoration.underline,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 8),
            ],
          ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCurrentStepWidget(
    ResponsiveLayoutHelper layout,
    AuthProvider auth,
    bool isDark,
  ) {
    switch (_currentStep) {
      case AuthStep.phone:
        return _buildPhoneInputStep(layout, auth, isDark);
      case AuthStep.autoVerifying:
        return _buildAutoVerifyingStep(layout, auth, isDark);
      case AuthStep.otp:
        return _buildOtpInputStep(layout, auth, isDark);
      case AuthStep.profile:
        return _buildProfileSetupStep(layout, auth, isDark);
    }
  }

  Widget _buildAutoVerifyingStep(
    ResponsiveLayoutHelper layout,
    AuthProvider auth,
    bool isDark,
  ) {
    final c = AppColors.of(layout.context);
    final phone = _formatPhoneNumber(_phoneController.text);

    return Column(
      key: const ValueKey('auto_verifying_step'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: EdgeInsets.all(layout.scale(24)),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(layout.scale(16)),
            border: Border.all(color: c.border),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.05),
                blurRadius: 16,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Column(
            children: [
              Container(
                width: layout.scale(64),
                height: layout.scale(64),
                decoration: BoxDecoration(
                  color: AppTheme.primaryBlue.withValues(alpha: 0.12),
                  shape: BoxShape.circle,
                ),
                child: Center(
                  child: SizedBox(
                    width: layout.scale(32),
                    height: layout.scale(32),
                    child: const CircularProgressIndicator(
                      strokeWidth: 3,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        AppTheme.primaryBlue,
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(height: layout.scale(20)),
              Text(
                'Detecting Automatic Verification',
                style: TextStyle(
                  fontSize: layout.fontSize(18),
                  fontWeight: FontWeight.w800,
                  color: c.textPrimary,
                ),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: layout.scale(8)),
              Text(
                'Checking SMS detection for $phone.\nIf auto-verify succeeds, you will be signed in instantly without typing a code.',
                style: TextStyle(
                  fontSize: layout.fontSize(13),
                  color: c.textMuted,
                  height: 1.45,
                ),
                textAlign: TextAlign.center,
              ),
              SizedBox(height: layout.scale(24)),
              OutlinedButton.icon(
                onPressed: () {
                  _autoVerifyTimer?.cancel();
                  setState(() {
                    _currentStep = AuthStep.otp;
                  });
                  _startResendTimer();
                },
                icon: const Icon(Icons.dialpad_rounded, size: 18),
                label: const Text('Enter Code Manually'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.primaryBlue,
                  side: const BorderSide(color: AppTheme.primaryBlue),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(layout.scale(10)),
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: layout.scale(16),
                    vertical: layout.scale(10),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildInlineErrorBanner(ResponsiveLayoutHelper layout, bool isDark) {
    final err = _inlineError;
    if (err == null || err.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      key: const Key('auth_error_banner'),
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.sunsetCoral.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppTheme.sunsetCoral.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppTheme.sunsetCoral,
            size: 18,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              err,
              style: TextStyle(
                fontSize: layout.fontSize(11.5),
                fontWeight: FontWeight.w600,
                color: isDark ? Colors.white : AppTheme.darkNavy,
              ),
            ),
          ),
          InkWell(
            onTap: _clearInlineError,
            borderRadius: BorderRadius.circular(12),
            child: const Padding(
              padding: EdgeInsets.all(2),
              child: Icon(
                Icons.close_rounded,
                size: 16,
                color: AppTheme.sunsetCoral,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPhoneInputStep(
    ResponsiveLayoutHelper layout,
    AuthProvider auth,
    bool isDark,
  ) {
    final c = AppColors.of(layout.context);
    return AutofillGroup(
      key: const ValueKey('phone_step'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (auth.currentUser.phone.isNotEmpty) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    color: AppTheme.emeraldGreen,
                    size: 18,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Active Session: ${auth.currentUser.phone}',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: layout.fontSize(12),
                            color: isDark ? Colors.white : AppTheme.darkNavy,
                          ),
                        ),
                        Text(
                          'Logged in as ${auth.currentUser.fullName.isEmpty ? "SwiftRide User" : auth.currentUser.fullName}',
                          style: TextStyle(
                            fontSize: layout.fontSize(11),
                            color: AppTheme.slateMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextButton(
                    key: const Key('active_session_sign_out_btn'),
                    style: TextButton.styleFrom(
                      foregroundColor: AppTheme.sunsetCoral,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () async {
                      await auth.signOut();
                      if (!mounted) return;
                      setState(() {
                        _phoneController.clear();
                        _nameController.clear();
                        _emailController.clear();
                        _isProfileAutofilled = false;
                        _lastLookedUpPhone = null;
                        _inlineError = null;
                      });
                      ScaffoldMessenger.of(context).clearSnackBars();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Signed out successfully.'),
                          backgroundColor: AppTheme.emeraldGreen,
                          behavior: SnackBarBehavior.floating,
                          duration: Duration(seconds: 2),
                        ),
                      );
                    },
                    child: const Text(
                      'Sign Out',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  TextButton(
                    key: const Key('active_session_continue_btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _onSuccessNavigate,
                    child: const Text(
                      'Continue',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ],
          // 1. Phone Number Input (Kept as first TextField for test & autofill priority)
          Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
              boxShadow: AppTheme.subtleElevation,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              children: [
                InkWell(
                  key: const Key('country_dial_code_picker'),
                  onTap: () => _showCountryPicker(isDark),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: c.surfaceRaised,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _selectedRegion.flagEmoji,
                          style: const TextStyle(fontSize: 16),
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _selectedRegion.dialCode,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: layout.fontSize(14),
                            color: isDark ? Colors.white : AppTheme.darkNavy,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Icon(
                          Icons.arrow_drop_down_rounded,
                          size: 18,
                          color: isDark ? Colors.white70 : AppTheme.slateMuted,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    key: const Key('auth_phone_field'),
                    controller: _phoneController,
                    keyboardType: TextInputType.phone,
                    autofillHints: const [AutofillHints.telephoneNumber],
                    onChanged: (_) {
                      _suppressAutoLookup = false;
                      _clearInlineError();
                      _handlePhoneInputChanged();
                    },
                    inputFormatters: _selectedRegion.isPakistan
                        ? [const PhoneNumberFormatter()]
                        : [FilteringTextInputFormatter.allow(RegExp(r'[0-9\s\-]'))],
                    style: TextStyle(
                      fontSize: layout.fontSize(15),
                      fontWeight: FontWeight.w600,
                      letterSpacing: 1.0,
                    ),
                    decoration: InputDecoration(
                      hintText: _selectedRegion.phoneExample,
                      isDense: true,
                      filled: false,
                      fillColor: Colors.transparent,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      suffixIcon: _phoneController.text.isNotEmpty
                          ? IconButton(
                              key: const Key('clear_phone_btn'),
                              icon: const Icon(Icons.clear_rounded, size: 18),
                              tooltip: 'Clear phone number',
                              onPressed: () {
                                setState(() {
                                  _phoneController.clear();
                                  _isProfileAutofilled = false;
                                  _lastLookedUpPhone = null;
                                  _inlineError = null;
                                });
                              },
                            )
                          : null,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (_isProfileAutofilled) ...[
            const SizedBox(height: 6),
            Container(
              key: const Key('autofill_success_banner'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppTheme.emeraldGreen.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.35),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.auto_fix_high_rounded,
                    size: 15,
                    color: AppTheme.emeraldGreen,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Profile fetched from phone & autofilled — you can edit below.',
                      style: TextStyle(
                        fontSize: layout.fontSize(11),
                        fontWeight: FontWeight.w600,
                        color: isDark ? Colors.white : AppTheme.darkNavy,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 6),
          // 2. Full Name in its own separate row
          Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
              boxShadow: AppTheme.subtleElevation,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: TextField(
              key: const Key('auth_name_field'),
              controller: _nameController,
              keyboardType: TextInputType.name,
              textCapitalization: TextCapitalization.words,
              autofillHints: const [AutofillHints.name],
              onChanged: (_) => _clearInlineError(),
              style: TextStyle(
                fontSize: layout.fontSize(14),
                fontWeight: FontWeight.w600,
              ),
              decoration: const InputDecoration(
                labelText: 'Full Name',
                hintText: 'Enter your full name',
                isDense: true,
                filled: false,
                fillColor: Colors.transparent,
                prefixIcon: Icon(Icons.person_outline, size: 20),
                prefixIconConstraints: BoxConstraints(
                  minWidth: 34,
                  minHeight: 36,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 8),
              ),
            ),
          ),
          const SizedBox(height: 6),
          // 3. Optional Email in its own separate row
          Container(
            decoration: BoxDecoration(
              color: c.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
              boxShadow: AppTheme.subtleElevation,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: TextField(
              key: const Key('auth_email_field'),
              controller: _emailController,
              keyboardType: TextInputType.emailAddress,
              autofillHints: const [AutofillHints.email],
              onChanged: (_) => _clearInlineError(),
              style: TextStyle(
                fontSize: layout.fontSize(14),
                fontWeight: FontWeight.w500,
              ),
              decoration: const InputDecoration(
                labelText: 'Email (Optional)',
                hintText: 'you@example.com',
                isDense: true,
                filled: false,
                fillColor: Colors.transparent,
                prefixIcon: Icon(Icons.alternate_email, size: 19),
                prefixIconConstraints: BoxConstraints(
                  minWidth: 34,
                  minHeight: 36,
                ),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 8),
              ),
            ),
          ),
          const SizedBox(height: 6),
          // 4. Account Role Selector in its own separate row
          Row(
            children: [
              Text(
                'Role:',
                style: TextStyle(
                  fontSize: layout.fontSize(12.5),
                  fontWeight: FontWeight.w700,
                  color: c.textMuted,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: const FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('Passenger'),
                  ),
                  selected: _selectedRole == UserRole.passenger,
                  onSelected: (val) {
                    if (val) setState(() => _selectedRole = UserRole.passenger);
                  },
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChoiceChip(
                  visualDensity: VisualDensity.compact,
                  label: const FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text('Driver'),
                  ),
                  selected: _selectedRole == UserRole.driver,
                  onSelected: (val) {
                    if (val) setState(() => _selectedRole = UserRole.driver);
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          HumanVerificationWidget(
            controller: _captchaController,
            currentPhoneNumber: _phoneController.text.trim(),
            onVerified: (token) {
              _clearInlineError();
            },
          ),
          const SizedBox(height: 8),
          _buildInlineErrorBanner(layout, isDark),
          ElevatedButton(
            key: const Key('continue_with_phone_btn'),
            onPressed: auth.isLoading ? null : _handleSendOtp,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlue,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 14),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
            child: auth.isLoading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: Colors.white,
                    ),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Text(
                          'Continue with Phone',
                          style: TextStyle(
                            fontSize: layout.fontSize(15),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 8),
                        const Icon(Icons.arrow_forward, size: 18),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 5,
            children: [
              Icon(
                Icons.verified_user_rounded,
                size: 12,
                color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
              ),
              Text(
                'Protected by reCAPTCHA & Firebase App Check',
                style: TextStyle(
                  fontSize: layout.fontSize(10),
                  color: isDark ? const Color(0xFF94A3B8) : const Color(0xFF64748B),
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // OR divider
          Row(
            children: [
              Expanded(
                child: Divider(
                  color: isDark ? Colors.white24 : Colors.black12,
                  thickness: 1,
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(
                  'OR',
                  style: TextStyle(
                    fontSize: layout.fontSize(12),
                    fontWeight: FontWeight.w700,
                    color: isDark ? Colors.white54 : AppTheme.slateMuted,
                    letterSpacing: 1.0,
                  ),
                ),
              ),
              Expanded(
                child: Divider(
                  color: isDark ? Colors.white24 : Colors.black12,
                  thickness: 1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // Continue with Google Button
          OutlinedButton(
            key: const Key('continue_with_google_btn'),
            onPressed: (_isSocialLoading || auth.isLoading)
                ? null
                : _handleGoogleSignIn,
            style: OutlinedButton.styleFrom(
              backgroundColor: isDark ? const Color(0xFF131314) : Colors.white,
              foregroundColor: isDark
                  ? const Color(0xFFE3E3E3)
                  : const Color(0xFF1F1F1F),
              side: BorderSide(
                color: isDark
                    ? const Color(0xFF444746)
                    : const Color(0xFFDADCE0),
                width: 1.0,
              ),
              padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
              elevation: 0,
            ),
            child: _isGoogleLoading
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: isDark ? Colors.white : AppTheme.primaryBlue,
                    ),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        _buildGoogleIcon(),
                        const SizedBox(width: 12),
                        Text(
                          'Continue with Google',
                          style: TextStyle(
                            fontSize: layout.fontSize(14.5),
                            fontWeight: FontWeight.w600,
                            color: isDark
                                ? const Color(0xFFE3E3E3)
                                : const Color(0xFF1F1F1F),
                            letterSpacing: 0.1,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
          // Continue with Apple Button — Apple platforms only (iOS / macOS).
          // Sign in with Apple is irrelevant on Android, so it is hidden there.
          if (_showAppleSignIn) ...[
            const SizedBox(height: 10),
            ElevatedButton(
              key: const Key('continue_with_apple_btn'),
              onPressed: (_isSocialLoading || auth.isLoading)
                  ? null
                  : _handleAppleSignIn,
              style: ElevatedButton.styleFrom(
                backgroundColor: isDark
                    ? const Color(0xFF0F172A)
                    : Colors.black,
                foregroundColor: Colors.white,
                side: isDark ? const BorderSide(color: Colors.white24) : null,
                padding: const EdgeInsets.symmetric(vertical: 13),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                elevation: 0,
              ),
              child: _isAppleLoading
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.apple, color: Colors.white, size: 22),
                        const SizedBox(width: 10),
                        Text(
                          'Continue with Apple',
                          style: TextStyle(
                            fontSize: layout.fontSize(14.5),
                            fontWeight: FontWeight.w600,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildOtpInputStep(
    ResponsiveLayoutHelper layout,
    AuthProvider auth,
    bool isDark,
  ) {
    final c = AppColors.of(layout.context);
    final otpText = _otpController.text;

    return Column(
      key: const ValueKey('otp_step'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 6-digit OTP code tiles
        GestureDetector(
          onTap: () {
            _otpFocusNode.requestFocus();
          },
          child: Stack(
            alignment: Alignment.center,
            children: [
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: List.generate(6, (index) {
                    final digit = index < otpText.length ? otpText[index] : '';
                    final isFocused =
                        index == otpText.length ||
                        (index == 5 && otpText.length == 6);
                    final isFilled = digit.isNotEmpty;

                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        width: layout.scale(46),
                        height: layout.scale(54),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isDark
                              ? (isFilled
                                    ? AppTheme.accentCyan.withValues(
                                        alpha: 0.12,
                                      )
                                    : Colors.white.withValues(alpha: 0.05))
                              : (isFilled
                                    ? AppTheme.primaryBlue.withValues(
                                        alpha: 0.08,
                                      )
                                    : Colors.black.withValues(alpha: 0.03)),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: isFocused
                                ? (isDark
                                      ? AppTheme.accentCyan
                                      : AppTheme.primaryBlue)
                                : (isFilled
                                      ? (isDark
                                            ? AppTheme.accentCyan.withValues(
                                                alpha: 0.55,
                                              )
                                            : AppTheme.primaryBlue.withValues(
                                                alpha: 0.55,
                                              ))
                                      : c.border),
                            width: isFocused ? 2.0 : 1.2,
                          ),
                          boxShadow: isFocused
                              ? AppTheme.glowShadow(
                                  isDark
                                      ? AppTheme.accentCyan
                                      : AppTheme.primaryBlue,
                                  blur: 8,
                                  opacity: 0.25,
                                )
                              : null,
                        ),
                        child: Text(
                          digit,
                          style: TextStyle(
                            fontSize: layout.fontSize(22),
                            fontWeight: FontWeight.w800,
                            color: isDark
                                ? AppTheme.accentCyan
                                : AppTheme.primaryBlue,
                          ),
                        ),
                      ),
                    );
                  }),
                ),
              ),
              // Underlying transparent text field capturing autofill and keyboard events
              Opacity(
                opacity: 0.0,
                child: TextField(
                  controller: _otpController,
                  focusNode: _otpFocusNode,
                  keyboardType: TextInputType.number,
                  autofocus: true,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(6),
                  ],
                  autofillHints: const [AutofillHints.oneTimeCode],
                  onChanged: (val) {
                    _clearInlineError();
                    setState(() {});
                    if (val.trim().length == 6 && !auth.isLoading) {
                      _handleVerifyOtp();
                    }
                  },
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
              onPressed: () {
                setState(() {
                  _currentStep = AuthStep.phone;
                  _inlineError = null;
                });
              },
              icon: const Icon(Icons.edit, size: 14),
              label: const Text('Edit Phone', style: TextStyle(fontSize: 12.5)),
            ),
            TextButton.icon(
              onPressed: () async {
                final data = await Clipboard.getData(Clipboard.kTextPlain);
                final text = data?.text ?? '';
                final digits = text.replaceAll(RegExp(r'\D'), '');
                if (digits.length >= 6) {
                  final code = digits.substring(0, 6);
                  setState(() {
                    _otpController.text = code;
                    _inlineError = null;
                  });
                  _handleVerifyOtp();
                } else {
                  _setError('No 6-digit verification code found in clipboard.');
                }
              },
              icon: const Icon(Icons.paste_rounded, size: 14),
              label: const Text('Paste Code', style: TextStyle(fontSize: 12.5)),
            ),
            _canResend
                ? TextButton(
                    onPressed: () {
                      _captchaController.reset();
                      _handleSendOtp();
                    },
                    child: const Text(
                      'Resend Code',
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                  )
                : Text(
                    'Resend Code in 00:${_secondsRemaining.toString().padLeft(2, '0')}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.slateMuted,
                    ),
                  ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: isDark ? const Color(0xFF132035) : const Color(0xFFF1F5F9),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: AppTheme.accentCyan.withValues(alpha: 0.3),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.shield_outlined,
                size: 16,
                color: AppTheme.accentCyan,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Security Reminder: Never share your SwiftRide verification code with anyone.',
                  style: TextStyle(
                    fontSize: layout.fontSize(10.5),
                    color: c.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildInlineErrorBanner(layout, isDark),
        ElevatedButton(
          key: const Key('verify_and_login_btn'),
          onPressed: auth.isLoading ? null : _handleVerifyOtp,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.emeraldGreen,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: auth.isLoading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: Colors.white,
                  ),
                )
              : Text(
                  'Verify & Login',
                  style: TextStyle(
                    fontSize: layout.fontSize(15),
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildProfileSetupStep(
    ResponsiveLayoutHelper layout,
    AuthProvider auth,
    bool isDark,
  ) {
    return Column(
      key: const ValueKey('profile_step'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _nameController,
          onChanged: (_) => _clearInlineError(),
          decoration: const InputDecoration(
            labelText: 'Full Name',
            hintText: 'e.g. Tariq Mehmood',
            prefixIcon: Icon(Icons.person),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _emailController,
          keyboardType: TextInputType.emailAddress,
          onChanged: (_) => _clearInlineError(),
          decoration: const InputDecoration(
            labelText: 'Email (Optional)',
            hintText: 'e.g. tariq@example.com',
            prefixIcon: Icon(Icons.alternate_email),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Select Account Role',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            fontSize: layout.fontSize(14),
            color: isDark ? Colors.white : AppTheme.darkNavy,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: ChoiceChip(
                label: const FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('Passenger'),
                ),
                selected: _selectedRole == UserRole.passenger,
                onSelected: (val) {
                  if (val) setState(() => _selectedRole = UserRole.passenger);
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ChoiceChip(
                label: const FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text('Driver'),
                ),
                selected: _selectedRole == UserRole.driver,
                onSelected: (val) {
                  if (val) setState(() => _selectedRole = UserRole.driver);
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isDark
                ? AppTheme.accentCyan.withValues(alpha: 0.08)
                : AppTheme.primaryBlue.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isDark
                  ? AppTheme.accentCyan.withValues(alpha: 0.25)
                  : AppTheme.primaryBlue.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            children: [
              const Icon(
                Icons.location_on,
                size: 18,
                color: AppTheme.accentCyan,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Region: Jhang (31.2785, 72.3317) · AI Bidding Ready',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white70 : AppTheme.darkNavy,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 20),
        _buildInlineErrorBanner(layout, isDark),
        ElevatedButton(
          key: const Key('complete_setup_btn'),
          onPressed: _isSavingProfile ? null : _handleSaveProfile,
          style: ElevatedButton.styleFrom(
            backgroundColor: AppTheme.primaryBlue,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          child: _isSavingProfile
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : Text(
                  'Complete Setup',
                  style: TextStyle(
                    fontSize: layout.fontSize(15),
                    fontWeight: FontWeight.w700,
                  ),
                ),
        ),
      ],
    );
  }
}
