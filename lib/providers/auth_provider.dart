import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import '../core/services/app_diagnostic_log_service.dart';
import '../domain/models/user_model.dart';
import '../domain/models/user_role.dart';
import '../services/auth_service.dart';
import '../services/firebase_storage_service.dart';
import '../services/firestore/firestore_user_service.dart';
import '../services/native/native_storage_service.dart';
import '../services/push_notification_service.dart';

/// Production-ready Auth & Role Provider managing the active session with
/// Firebase Phone Authentication, Firestore user profile persistence, and NativeStorageService.
class AuthProvider extends ChangeNotifier {
  static const String _cachedProfileKey = 'cached_user_profile';

  final NativeStorageService _storage;
  final AuthService _authService;
  final FirestoreUserService _firestoreUserService;

  AppUser _currentUser;
  UserRole _activeRole;
  bool _isLoading = false;
  String? _authError;
  String? _verificationId;
  int? _resendToken;
  int _signOutGeneration = 0;
  StreamSubscription<User?>? _authSubscription;
  bool _needsPhoneVerification = false;
  String? _verificationMaskedPhone;
  String? _verificationTargetUid;
  int _sessionGeneration = 0;

  int get sessionGeneration => _sessionGeneration;

  AuthProvider({
    AppUser? initialUser,
    UserRole initialRole = UserRole.passenger,
    AuthService? authService,
    FirestoreUserService? userService,
    NativeStorageService? storage,
  }) : _currentUser = initialUser ?? AppUser.guest(),
       _activeRole = initialRole,
       _authService = authService ?? AuthService(),
       _firestoreUserService = userService ?? FirestoreUserService(),
       _storage = storage ?? NativeStorageService() {
    _loadPersistedRole();
    _initAuthListener();
  }

  Future<void> _persistCurrentUser() async {
    try {
      if (_currentUser.phone.isNotEmpty ||
          (_currentUser.id.isNotEmpty &&
              !_currentUser.id.startsWith('guest'))) {
        await _storage.setString(
          _cachedProfileKey,
          jsonEncode(_currentUser.toMap()),
        );
      }
    } catch (e) {
      debugPrint('[AuthProvider] Failed to persist user profile: $e');
    }
  }

  AppUser get currentUser => _currentUser;
  UserRole get activeRole => _activeRole;
  bool get isLoading => _isLoading;
  String? get authError => _authError;
  String? get verificationId => _verificationId;
  int? get resendToken => _resendToken;
  int get signOutGeneration => _signOutGeneration;
  bool get needsPhoneVerification => _needsPhoneVerification;
  bool _requiresReauth = false;
  bool get requiresReauth => _requiresReauth;
  bool _hasSeenFirebaseUser = false;
  Timer? _coldStartNullTimer;
  @visibleForTesting
  Duration coldStartNullGrace = const Duration(seconds: 4);
  @visibleForTesting
  bool enableColdStartDebounceInTests = false;
  String? get verificationMaskedPhone => _verificationMaskedPhone;
  String? get verificationTargetUid => _verificationTargetUid;

  void markRequiresReauth([bool value = true]) {
    if (_requiresReauth == value) return;
    _requiresReauth = value;
    notifyListeners();
  }

  void clearPhoneVerificationNotice() {
    _needsPhoneVerification = false;
    _verificationMaskedPhone = null;
    _verificationTargetUid = null;
    notifyListeners();
  }

  bool get isAuthenticated =>
      !_requiresReauth &&
      (_authService.isAuthenticated ||
          _currentUser.phone.isNotEmpty ||
          (_currentUser.id.isNotEmpty && !_currentUser.id.startsWith('guest')));

  AuthService get authService => _authService;
  FirestoreUserService get firestoreUserService => _firestoreUserService;

  Future<void> _loadPersistedRole() async {
    // 1. Restore cached user profile to instantly remember the signed-in session
    try {
      final profileJson = await _storage.getString(_cachedProfileKey);
      if (profileJson != null && profileJson.isNotEmpty) {
        final map = jsonDecode(profileJson) as Map<String, dynamic>;
        final restored = AppUser.fromMap(map);
        if (restored.phone.isNotEmpty ||
            (restored.id.isNotEmpty && !restored.id.startsWith('guest'))) {
          _currentUser = restored;
          _activeRole = restored.role;
          final activeFbUser = Firebase.apps.isNotEmpty
              ? FirebaseAuth.instance.currentUser
              : null;
          if (activeFbUser != null &&
              !activeFbUser.isAnonymous &&
              activeFbUser.uid == restored.id) {
            unawaited(_firestoreUserService.saveUser(restored));
          }
          notifyListeners();
        }
      }
    } catch (e) {
      debugPrint('[AuthProvider] Error restoring cached user profile: $e');
    }

    // 2. Restore active role selection
    final roleStr = await _storage.getString('active_user_role');
    if (roleStr != null) {
      if (roleStr == 'driver' && _activeRole != UserRole.driver) {
        _activeRole = UserRole.driver;
        notifyListeners();
      } else if (roleStr == 'admin' && _activeRole != UserRole.admin) {
        if (_currentUser.role == UserRole.admin) {
          _activeRole = UserRole.admin;
          notifyListeners();
        } else {
          _activeRole = UserRole.passenger;
          _storage.setString('active_user_role', 'passenger');
          notifyListeners();
        }
      } else if ((roleStr == 'passenger' || roleStr == 'rider') &&
          _activeRole != UserRole.passenger) {
        _activeRole = UserRole.passenger;
        notifyListeners();
      }
    }
  }

  void _initAuthListener() {
    _authSubscription = _authService.authStateChanges.listen((user) async {
      if (user != null && !user.isAnonymous) {
        _hasSeenFirebaseUser = true;
        _coldStartNullTimer?.cancel();
        unawaited(AppDiagnosticLogService.instance.syncRemoteConfig());
        _coldStartNullTimer = null;
        _requiresReauth = false;
        try {
          final profile = await _firestoreUserService.getUser(user.uid);
          if (profile != null &&
              (profile.phone.isNotEmpty ||
                  (profile.id.isNotEmpty && !profile.id.startsWith('guest')))) {
            _currentUser = profile;
            final savedRole = await _storage.getString('active_user_role');
            if (savedRole != null && savedRole.isNotEmpty) {
              if (savedRole == 'driver') {
                _activeRole = UserRole.driver;
              } else if (savedRole == 'admin' &&
                  profile.role == UserRole.admin) {
                _activeRole = UserRole.admin;
              } else {
                _activeRole = UserRole.passenger;
              }
            } else {
              _activeRole = profile.role;
            }
            _persistCurrentUser();
            notifyListeners();
          } else if (user.phoneNumber != null && user.phoneNumber!.isNotEmpty) {
            _currentUser = _currentUser.copyWith(
              id: user.uid,
              phone: user.phoneNumber,
            );
            _persistCurrentUser();
            notifyListeners();
          } else if (user.email != null && user.email!.isNotEmpty) {
            _currentUser = _currentUser.copyWith(
              id: user.uid,
              email: user.email,
              fullName: user.displayName ?? _currentUser.fullName,
              photoUrl: user.photoURL,
            );
            _persistCurrentUser();
            notifyListeners();
          }
        } catch (e) {
          debugPrint(
            '[AuthProvider] Error loading user profile on auth change: $e',
          );
        }
      } else {
        final hasCachedProfile = _currentUser.phone.isNotEmpty ||
            (_currentUser.id.isNotEmpty && !_currentUser.id.startsWith('guest'));
        if (!hasCachedProfile) return;

        if (_hasSeenFirebaseUser) {
          _coldStartNullTimer?.cancel();
          _coldStartNullTimer = null;
          if (!_requiresReauth) {
            debugPrint(
              '[AUTH_DIAG] STALE_CACHE_NO_SESSION reason=session_lost cachedUid=${_currentUser.id}',
            );
            AppDiagnosticLogService.instance.logWarning(
              tag: DiagnosticTag.auth,
              code: 'session-lost',
              shortMessage: 'Firebase session lost; re-authentication required.',
            );
            _requiresReauth = true;
            notifyListeners();
          }
        } else if (Firebase.apps.isNotEmpty || enableColdStartDebounceInTests) {
          _coldStartNullTimer ??= Timer(coldStartNullGrace, () {
            _coldStartNullTimer = null;
            final stillNoUser = Firebase.apps.isEmpty
                ? _authService.currentFirebaseUser == null
                : FirebaseAuth.instance.currentUser == null;
            if (stillNoUser && !_requiresReauth) {
              debugPrint(
                '[AUTH_DIAG] STALE_CACHE_NO_SESSION reason=cold_start_timeout cachedUid=${_currentUser.id}',
              );
              AppDiagnosticLogService.instance.logWarning(
                tag: DiagnosticTag.auth,
                code: 'cold-start-timeout',
                shortMessage: 'Auth session cold-start timed out; sign-in required.',
              );
              _requiresReauth = true;
              notifyListeners();
            }
          });
        }
      }
    });
  }

  /// Sends an SMS OTP code to [phoneNumber].
  Future<void> sendOtp({
    required String phoneNumber,
    void Function(String verificationId, int? resendToken)? onCodeSent,
    void Function(String error)? onError,
    void Function(PhoneAuthCredential credential)? onAutoVerified,
    void Function(String verificationId)? onAutoRetrievalTimeout,
    String? verificationToken,
  }) async {
    _isLoading = true;
    _authError = null;
    notifyListeners();

    await _authService.sendOtp(
      phoneNumber: phoneNumber,
      forceResendingToken: _resendToken,
      verificationToken: verificationToken,
      onCodeSent: (vId, token) {
        _verificationId = vId;
        _resendToken = token;
        _isLoading = false;
        notifyListeners();
        onCodeSent?.call(vId, token);
      },
      onError: (errMsg) {
        _authError = errMsg;
        _isLoading = false;
        notifyListeners();
        onError?.call(errMsg);
      },
      onAutoVerified: (credential) async {
        _isLoading = false;
        notifyListeners();
        onAutoVerified?.call(credential);
      },
      onAutoRetrievalTimeout: (vId) {
        onAutoRetrievalTimeout?.call(vId);
      },
    );
  }

  /// Signs in directly with a [PhoneAuthCredential] from auto-retrieval and updates the profile.
  Future<UserCredential?> signInWithCredential(
    PhoneAuthCredential credential, {
    String? phoneNumber,
    String? fullName,
    String? email,
    UserRole? role,
  }) async {
    _isLoading = true;
    _authError = null;
    notifyListeners();

    try {
      final userCred = await _authService.signInWithCredential(credential);
      final phone = phoneNumber ?? userCred?.user?.phoneNumber ?? '';
      if (phone.isNotEmpty) {
        await _authService.registerTrustedDevice(phone);
      }

      final cleanDigits = phone.replaceAll(RegExp(r'[^0-9]'), '');
      final uid =
          userCred?.user?.uid ??
          'user_${cleanDigits.isNotEmpty ? cleanDigits : DateTime.now().millisecondsSinceEpoch}';

      final resolvedRole = role ?? _activeRole;
      final resolvedEmail = (email != null && email.trim().isNotEmpty)
          ? email.trim()
          : _currentUser.email;
      final updatedUser = await _authService.syncUserProfile(
        uid: uid,
        phone: phone,
        fullName: (fullName != null && fullName.trim().isNotEmpty)
            ? fullName.trim()
            : (_currentUser.fullName.isNotEmpty &&
                      _currentUser.fullName != 'Guest User'
                  ? _currentUser.fullName
                  : 'SwiftRide User'),
        email: resolvedEmail,
        defaultRole: resolvedRole,
      );

      _currentUser = updatedUser;
      _activeRole = updatedUser.role;
      _storage.setString('active_user_role', _activeRole.name);
      _persistCurrentUser();
      _isLoading = false;
      notifyListeners();
      return userCred;
    } catch (e) {
      _isLoading = false;
      final errMsg = e is FirebaseAuthException
          ? (e.message ?? e.code)
          : e.toString();
      _authError = errMsg;
      notifyListeners();
      rethrow;
    }
  }

  /// Verifies entered OTP [smsCode] against active verification ID and signs in.
  Future<bool> verifyOtp({
    required String smsCode,
    required String phoneNumber,
    String? fullName,
    String? email,
    UserRole? role,
    void Function()? onSuccess,
    void Function(String error)? onError,
  }) async {
    final vId = _verificationId;
    if (vId == null && _authService.isAuthenticated == false) {
      const err =
          'No active verification ID found. Please request an OTP first.';
      _authError = err;
      notifyListeners();
      onError?.call(err);
      return false;
    }

    _isLoading = true;
    _authError = null;
    notifyListeners();

    try {
      final credential = await _authService.verifyOtpAndSignIn(
        verificationId: vId ?? '',
        smsCode: smsCode,
        phoneNumber: phoneNumber,
      );

      final signedInUser = credential?.user ?? _authService.currentUser;
      if (signedInUser == null && Firebase.apps.isNotEmpty) {
        throw FirebaseAuthException(
          code: 'unauthenticated',
          message: 'Verification did not create an active Firebase session. Please request a new OTP.',
        );
      }

      // Resolve valid UID from credential, active session, or phone identity (tests only)
      final cleanDigits = phoneNumber.replaceAll(RegExp(r'[^0-9]'), '');
      final fallbackUid = Firebase.apps.isEmpty
          ? (cleanDigits.isNotEmpty
              ? 'user_$cleanDigits'
              : 'user_${DateTime.now().millisecondsSinceEpoch}')
          : '';

      final uid = signedInUser?.uid ?? fallbackUid;
      if (uid.isEmpty) {
        throw FirebaseAuthException(
          code: 'unauthenticated',
          message: 'Verification did not create an active Firebase session. Please request a new OTP.',
        );
      }

      final resolvedRole = role ?? _activeRole;
      final resolvedEmail = (email != null && email.trim().isNotEmpty)
          ? email.trim()
          : _currentUser.email;

      final updatedUser = await _authService.syncUserProfile(
        uid: uid,
        phone: phoneNumber,
        fullName: (fullName != null && fullName.trim().isNotEmpty)
            ? fullName.trim()
            : (_currentUser.fullName.isNotEmpty &&
                      _currentUser.fullName != 'Guest User'
                  ? _currentUser.fullName
                  : 'SwiftRide User'),
        email: resolvedEmail,
        defaultRole: resolvedRole,
      );

      _currentUser = updatedUser;
      _activeRole = updatedUser.role;
      _storage.setString('active_user_role', _activeRole.name);
      _persistCurrentUser();
      _isLoading = false;
      notifyListeners();
      onSuccess?.call();
      return true;
    } catch (e) {
      _isLoading = false;
      final errMsg = e is FirebaseAuthException
          ? (e.message ?? e.code)
          : e.toString();
      _authError = errMsg;
      notifyListeners();
      onError?.call(errMsg);
      return false;
    }
  }

  /// Authenticates using Google Sign-In and persists user profile.
  Future<bool> signInWithGoogle({
    required String selectedRole,
    String? fullName,
    String? candidatePhone,
    void Function()? onSuccess,
    void Function(String error)? onError,
  }) async {
    _isLoading = true;
    _authError = null;
    _needsPhoneVerification = false;
    _verificationMaskedPhone = null;
    _verificationTargetUid = null;
    notifyListeners();

    try {
      final user = await _authService.signInWithGoogle(
        selectedRole: selectedRole,
        fullName: fullName,
        candidatePhone: candidatePhone,
      );

      final lastSession = _authService.lastSocialSessionResult;
      if (lastSession?.action == SocialSessionAction.needsPhoneVerification) {
        _needsPhoneVerification = true;
        _verificationMaskedPhone = lastSession?.maskedPhone;
        _verificationTargetUid = lastSession?.targetUid;
      }

      if (user == null) {
        // User cancelled flow without error
        return false;
      }

      _currentUser = user;
      _activeRole = user.role;
      _sessionGeneration++;
      _storage.setString('active_user_role', _activeRole.name);
      _persistCurrentUser();
      if (lastSession?.action == SocialSessionAction.restoredSession) {
        try {
          await PushNotificationService.instance.initialize(
            onNotificationTap: (_) {},
          );
        } catch (_) {}
      }
      onSuccess?.call();
      return true;
    } catch (e) {
      final errMsg = e is FirebaseAuthException
          ? (e.message ?? e.code)
          : e.toString();
      _authError = errMsg;
      onError?.call(errMsg);
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Authenticates using Apple Sign-In and persists user profile.
  Future<bool> signInWithApple({
    required String selectedRole,
    String? fullName,
    String? candidatePhone,
    void Function()? onSuccess,
    void Function(String error)? onError,
  }) async {
    _isLoading = true;
    _authError = null;
    _needsPhoneVerification = false;
    _verificationMaskedPhone = null;
    _verificationTargetUid = null;
    notifyListeners();

    try {
      final user = await _authService.signInWithApple(
        selectedRole: selectedRole,
        fullName: fullName,
        candidatePhone: candidatePhone,
      );

      final lastSession = _authService.lastSocialSessionResult;
      if (lastSession?.action == SocialSessionAction.needsPhoneVerification) {
        _needsPhoneVerification = true;
        _verificationMaskedPhone = lastSession?.maskedPhone;
        _verificationTargetUid = lastSession?.targetUid;
      }

      if (user == null) {
        // User cancelled flow without error
        return false;
      }

      _currentUser = user;
      _activeRole = user.role;
      _sessionGeneration++;
      _storage.setString('active_user_role', _activeRole.name);
      _persistCurrentUser();
      if (lastSession?.action == SocialSessionAction.restoredSession) {
        try {
          await PushNotificationService.instance.initialize(
            onNotificationTap: (_) {},
          );
        } catch (_) {}
      }
      onSuccess?.call();
      return true;
    } catch (e) {
      final errMsg = e is FirebaseAuthException
          ? (e.message ?? e.code)
          : e.toString();
      _authError = errMsg;
      onError?.call(errMsg);
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Automatically looks up user profile info by [phoneNumber] from local cache or Firestore
  /// so the login/signup form can autofill Name, Email, and Role while keeping them editable.
  Future<AppUser?> lookupUserByPhone(String phoneNumber) async {
    final digits = phoneNumber.replaceAll(RegExp(r'\D'), '');
    if (digits.length < 9) return null;

    final tail = digits.substring(digits.length - 9);

    // 1. Check current user in memory
    final currentDigits = _currentUser.phone.replaceAll(RegExp(r'\D'), '');
    if (currentDigits.length >= 9 &&
        currentDigits.substring(currentDigits.length - 9) == tail &&
        _currentUser.fullName.isNotEmpty &&
        _currentUser.fullName != 'Guest User') {
      return _currentUser;
    }

    // 2. Query FirestoreUserService (memory cache + Firestore `users` collection)
    final fromFirestore = await _firestoreUserService.getUserByPhone(
      phoneNumber,
    );
    if (fromFirestore != null) {
      return fromFirestore;
    }

    // 3. Fallback: check cached profile in NativeStorageService
    try {
      final profileJson = _storage.peekStringSync(_cachedProfileKey);
      if (profileJson != null && profileJson.isNotEmpty) {
        final map = jsonDecode(profileJson) as Map<String, dynamic>;
        final cachedUser = AppUser.fromMap(map);
        final cachedDigits = cachedUser.phone.replaceAll(RegExp(r'\D'), '');
        if (cachedDigits.length >= 9 &&
            cachedDigits.substring(cachedDigits.length - 9) == tail &&
            cachedUser.fullName.isNotEmpty &&
            cachedUser.fullName != 'Guest User') {
          return cachedUser;
        }
      }
    } catch (_) {}

    return null;
  }

  /// Sign out the current user session while remembering registered phone profiles.
  Future<void> signOut() async {
    _isLoading = true;
    _authError = null;
    notifyListeners();
    try {
      // Ensure any profile edits made during the session are indexed by phone before signing out
      if (_currentUser.phone.isNotEmpty &&
          _currentUser.fullName.isNotEmpty &&
          _currentUser.fullName != 'Guest User') {
        try {
          await _firestoreUserService
              .saveUser(_currentUser)
              .timeout(
                const Duration(milliseconds: 1000),
                onTimeout: () => null,
              );
        } catch (e) {
          debugPrint(
            '[AuthProvider] Could not save user profile prior to logout: $e',
          );
        }
      }
      try {
        await _authService.signOut();
      } catch (e) {
        debugPrint('[AuthProvider] Error in authService.signOut: $e');
      }
      try {
        unawaited(
          PushNotificationService.instance.removeCurrentTokenOnLogout(),
        );
      } catch (_) {}
      try {
        unawaited(_storage.remove(_cachedProfileKey));
      } catch (_) {}
      _verificationId = null;
      _resendToken = null;
      _currentUser = AppUser(
        id: 'guest_${DateTime.now().millisecondsSinceEpoch}',
        fullName: 'Guest User',
        phone: '',
        role: UserRole.passenger,
        rating: 5.0,
        totalRides: 0,
        createdAt: DateTime.now(),
      );
      _activeRole = UserRole.passenger;
      _signOutGeneration++;
      try {
        unawaited(_storage.setString('active_user_role', 'passenger'));
      } catch (_) {}
    } catch (e) {
      _authError = e.toString();
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  /// Permanently deletes the active user profile and credentials,
  /// resetting the session cleanly to guest state.
  /// Complies with Apple App Store Review Guideline 5.1.1(v).
  Future<bool> deleteAccount() async {
    _isLoading = true;
    _authError = null;
    notifyListeners();

    try {
      if (_currentUser.id.isNotEmpty) {
        await _firestoreUserService.deleteUser(_currentUser.id);
      }
      await _authService.deleteAccount();
      unawaited(_storage.remove(_cachedProfileKey));
      _verificationId = null;
      _resendToken = null;
      _currentUser = AppUser(
        id: 'guest_${DateTime.now().millisecondsSinceEpoch}',
        fullName: 'Guest User',
        phone: '',
        role: UserRole.passenger,
        rating: 5.0,
        totalRides: 0,
        createdAt: DateTime.now(),
      );
      _activeRole = UserRole.passenger;
      _signOutGeneration++;
      unawaited(PushNotificationService.instance.removeCurrentTokenOnLogout());
      unawaited(_storage.setString('active_user_role', 'passenger'));
      unawaited(_storage.remove('driver_daily_khata'));
      return true;
    } catch (e) {
      final errMsg = e is FirebaseAuthException
          ? (e.message ?? e.code)
          : e.toString();
      _authError = errMsg;
      return false;
    } finally {
      _isLoading = false;
      notifyListeners();
    }
  }

  void clearError() {
    _authError = null;
    notifyListeners();
  }

  void setVerificationId(String id, int? token) {
    _verificationId = id;
    _resendToken = token;
    notifyListeners();
  }

  void switchRole(UserRole role) {
    if (_activeRole == role && _currentUser.role == role) return;
    _activeRole = role;
    final becameDriver =
        _currentUser.hasBeenOnlineAsDriver ||
        role == UserRole.driver ||
        _currentUser.role == UserRole.driver ||
        _currentUser.role == UserRole.both;
    final persistedRole = _currentUser.role == UserRole.admin
        ? UserRole.admin
        : (becameDriver ? UserRole.both : role);
    _currentUser = _currentUser.copyWith(
      role: persistedRole,
      hasBeenOnlineAsDriver: becameDriver,
    );
    _storage.setString('active_user_role', role.name);
    _persistCurrentUser();
    notifyListeners();

    // Sync dual-role preservation to Firestore without stripping driver capability
    if (_currentUser.id.isNotEmpty) {
      _firestoreUserService.saveUser(_currentUser).catchError((e) {
        debugPrint('[AuthProvider] Failed to sync role to Firestore: $e');
      });
    }

    // Force-refresh ID token so custom claims ('driver' / 'both') propagate immediately
    try {
      if (Firebase.apps.isNotEmpty) {
        unawaited(
          FirebaseAuth.instance.currentUser?.getIdToken(true).catchError((_) => null),
        );
      }
    } catch (_) {}
  }

  void updateUser(AppUser user) {
    _currentUser = user;
    _persistCurrentUser();
    notifyListeners();
  }

  Future<void> updateFullName(String fullName) async {
    await updateUserProfile(fullName: fullName);
  }

  final ValueNotifier<double?> avatarUploadProgress = ValueNotifier<double?>(null);

  /// Uploads a new profile photo to Firebase Storage and updates the user profile.
  Future<String> uploadProfilePhoto(
    Uint8List bytes, {
    String mimeType = 'image/jpeg',
  }) async {
    final uid = _currentUser.id;
    if (uid.isEmpty) throw StateError('No user signed in');
    avatarUploadProgress.value = 0.05;
    try {
      final storage = FirebaseStorageService();
      final url = await storage.uploadUserProfilePhoto(
        userId: uid,
        bytes: bytes,
        mimeType: mimeType,
        onProgress: (p) => avatarUploadProgress.value = p.clamp(0.05, 1.0),
      );
      if (Firebase.apps.isNotEmpty) {
        try {
          await FirebaseAuth.instance.currentUser?.updatePhotoURL(url);
        } catch (_) {}
      }
      await updateUserProfile(photoUrl: url);
      return url;
    } finally {
      avatarUploadProgress.value = null;
    }
  }

  /// Deletes the user's profile avatar from Firebase Storage and clears `photoUrl`.
  Future<void> removeProfilePhoto() async {
    final uid = _currentUser.id;
    if (uid.isEmpty) return;
    await FirebaseStorageService().deleteFile('users/$uid/avatar.jpg');
    if (Firebase.apps.isNotEmpty) {
      try {
        await FirebaseAuth.instance.currentUser?.updatePhotoURL(null);
      } catch (_) {}
    }
    await updateUserProfile(clearPhotoUrl: true);
  }

  /// Updates user profile fields (name, phone, optional email, photoUrl, and role) across
  /// in-memory state, native storage cache, and Cloud Firestore.
  Future<void> updateUserProfile({
    String? fullName,
    String? phone,
    String? email,
    String? photoUrl,
    bool clearPhotoUrl = false,
    UserRole? role,
    String? raastId,
    String? jazzCashNumber,
    String? easyPaisaNumber,
  }) async {
    final nextName = (fullName != null && fullName.trim().isNotEmpty)
        ? fullName.trim()
        : _currentUser.fullName;
    final nextPhone = (phone != null && phone.trim().isNotEmpty)
        ? (AppUser.normalizePhone(phone.trim()) ?? phone.trim())
        : _currentUser.phone;
    final nextEmail = email != null
        ? (email.trim().isEmpty ? null : email.trim())
        : _currentUser.email;
    final nextRole = role ?? _currentUser.role;
    final nextPhoto = clearPhotoUrl ? null : (photoUrl ?? _currentUser.photoUrl);
    final nextRaast = raastId != null
        ? (raastId.trim().isEmpty ? null : raastId.trim())
        : _currentUser.raastId;
    final nextJazzCash = jazzCashNumber != null
        ? (jazzCashNumber.trim().isEmpty ? null : jazzCashNumber.trim())
        : _currentUser.jazzCashNumber;
    final nextEasyPaisa = easyPaisaNumber != null
        ? (easyPaisaNumber.trim().isEmpty ? null : easyPaisaNumber.trim())
        : _currentUser.easyPaisaNumber;

    _currentUser = _currentUser.copyWith(
      id: _currentUser.id.isNotEmpty
          ? _currentUser.id
          : (Firebase.apps.isEmpty
              ? 'user_${nextPhone.replaceAll(RegExp(r'\D'), '')}'
              : (FirebaseAuth.instance.currentUser?.uid ?? '')),
      fullName: nextName,
      phone: nextPhone,
      email: nextEmail,
      role: nextRole,
      photoUrl: nextPhoto,
      clearPhotoUrl: clearPhotoUrl,
      raastId: nextRaast,
      jazzCashNumber: nextJazzCash,
      easyPaisaNumber: nextEasyPaisa,
    );
    if (role != null) {
      _activeRole = role;
      _storage.setString('active_user_role', role.name);
    }
    _persistCurrentUser();
    try {
      await _firestoreUserService.saveUser(_currentUser);
    } catch (e) {
      debugPrint(
        '[AuthProvider] Failed to save updated user profile to Firestore: $e',
      );
    }
    notifyListeners();
  }

  void incrementRidesCount() {
    _currentUser = _currentUser.copyWith(
      totalRides: _currentUser.totalRides + 1,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    _coldStartNullTimer?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }
}
