import 'dart:async';
import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart' hide AuthProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/domain/models/user_model.dart';
import 'package:swiftride/domain/models/user_role.dart';
import 'package:swiftride/providers/auth_provider.dart';
import 'package:swiftride/services/auth_service.dart';
import 'package:swiftride/services/firestore/firestore_user_service.dart';
import 'package:swiftride/services/native/native_storage_service.dart';

class _FakeUser implements User {
  @override
  final String uid;
  @override
  final String? phoneNumber;
  @override
  final bool isAnonymous = false;

  _FakeUser({required this.uid, this.phoneNumber});

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAuthService implements AuthService {
  final StreamController<User?> _controller = StreamController<User?>.broadcast();
  User? _currentUser;

  _FakeAuthService({User? initialUser}) : _currentUser = initialUser;

  @override
  Stream<User?> get authStateChanges => _controller.stream;

  @override
  User? get currentFirebaseUser => _currentUser;

  @override
  bool get isAuthenticated => _currentUser != null;

  void emit(User? user) {
    _currentUser = user;
    _controller.add(user);
  }

  Future<void> close() => _controller.close();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryStorage extends NativeStorageService {
  final Map<String, String> _store = {};

  _MemoryStorage({Map<String, String>? initial}) {
    if (initial != null) _store.addAll(initial);
  }

  @override
  Future<String?> getString(String key) async => _store[key];

  @override
  Future<bool> setString(String key, String value) async {
    _store[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _store.remove(key);
    return true;
  }
}

class _FakeUserService implements FirestoreUserService {
  final Map<String, AppUser> users = {};

  @override
  Future<AppUser?> getUser(String uid) async => users[uid];

  @override
  Future<void> saveUser(AppUser user) async {
    users[user.id] = user;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final cachedUser = AppUser(
    id: 'uid_cached_1',
    fullName: 'Test Captain',
    phone: '+923001234567',
    role: UserRole.driver,
    rating: 5.0,
    totalRides: 10,
    createdAt: DateTime(2026, 1, 1),
  );

  test('cold-start null debounces before marking requiresReauth', () async {
    final authService = _FakeAuthService();
    final storage = _MemoryStorage(initial: {
      'cached_user_profile': jsonEncode(cachedUser.toMap()),
    });
    final userService = _FakeUserService();
    final provider = AuthProvider(
      authService: authService,
      userService: userService,
      storage: storage,
    )
      ..coldStartNullGrace = const Duration(milliseconds: 80)
      ..enableColdStartDebounceInTests = true;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    authService.emit(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.requiresReauth, isFalse);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(provider.requiresReauth, isTrue);
    expect(provider.isAuthenticated, isFalse);

    provider.dispose();
    await authService.close();
  });

  test('cold-start null cancelled when valid user arrives in grace window', () async {
    final authService = _FakeAuthService();
    final storage = _MemoryStorage(initial: {
      'cached_user_profile': jsonEncode(cachedUser.toMap()),
    });
    final userService = _FakeUserService()..users['uid_cached_1'] = cachedUser;
    final provider = AuthProvider(
      authService: authService,
      userService: userService,
      storage: storage,
    )
      ..coldStartNullGrace = const Duration(milliseconds: 120)
      ..enableColdStartDebounceInTests = true;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    authService.emit(null);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    authService.emit(_FakeUser(uid: 'uid_cached_1', phoneNumber: '+923001234567'));
    await Future<void>.delayed(const Duration(milliseconds: 150));

    expect(provider.requiresReauth, isFalse);
    expect(provider.isAuthenticated, isTrue);

    provider.dispose();
    await authService.close();
  });

  test('session loss after seen user immediately marks requiresReauth', () async {
    final authService = _FakeAuthService();
    final storage = _MemoryStorage(initial: {
      'cached_user_profile': jsonEncode(cachedUser.toMap()),
    });
    final userService = _FakeUserService()..users['uid_cached_1'] = cachedUser;
    final provider = AuthProvider(
      authService: authService,
      userService: userService,
      storage: storage,
    )
      ..coldStartNullGrace = const Duration(milliseconds: 200)
      ..enableColdStartDebounceInTests = true;

    await Future<void>.delayed(const Duration(milliseconds: 20));
    authService.emit(_FakeUser(uid: 'uid_cached_1', phoneNumber: '+923001234567'));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.requiresReauth, isFalse);

    authService.emit(null);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(provider.requiresReauth, isTrue);
    expect(provider.isAuthenticated, isFalse);

    provider.dispose();
    await authService.close();
  });
}
