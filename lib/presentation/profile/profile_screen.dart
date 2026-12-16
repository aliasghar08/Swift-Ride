import 'dart:io';
import 'package:flutter/material.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../domain/models/user_role.dart';
import '../../providers/auth_provider.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../services/driver_khata_service.dart';
import '../../services/native/native_media_service.dart';
import '../driver/driver_verification_screen.dart';
import '../driver/widgets/driver_khata_sheet.dart';
import '../driver/widgets/vehicle_garage_sheet.dart';

class ProfileScreen extends StatefulWidget {
  const ProfileScreen({super.key});

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _raastCtrl = TextEditingController();
  final _jazzCashCtrl = TextEditingController();
  final _easyPaisaCtrl = TextEditingController();
  bool _savingProfile = false;
  bool _deletingAccount = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
      _nameCtrl.text = auth.currentUser.fullName;
      _emailCtrl.text = auth.currentUser.email ?? '';
      _raastCtrl.text = auth.currentUser.raastId ?? '';
      _jazzCashCtrl.text = auth.currentUser.jazzCashNumber ?? '';
      _easyPaisaCtrl.text = auth.currentUser.easyPaisaNumber ?? '';
    });
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _raastCtrl.dispose();
    _jazzCashCtrl.dispose();
    _easyPaisaCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickAndUploadAvatar(
    AuthProvider auth,
    String source,
  ) async {
    try {
      final path = await NativeMediaService.instance.pickImage(
        source: source,
        maxDimension: 800,
        jpegQuality: 85,
      );
      if (path == null || path.isEmpty) return;
      final bytes = await File(path).readAsBytes();
      await auth.uploadProfilePhoto(bytes, mimeType: 'image/jpeg');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile photo updated')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update photo: $e')),
        );
      }
    }
  }

  void _showAvatarOptions(AuthProvider auth) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.camera_alt_rounded),
              title: const Text('Take Photo'),
              onTap: () {
                Navigator.pop(ctx);
                _pickAndUploadAvatar(auth, 'camera');
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_rounded),
              title: const Text('Choose from Gallery'),
              onTap: () {
                Navigator.pop(ctx);
                _pickAndUploadAvatar(auth, 'gallery');
              },
            ),
            if (auth.currentUser.photoUrl != null)
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: AppTheme.sunsetCoral,
                ),
                title: const Text(
                  'Remove Photo',
                  style: TextStyle(color: AppTheme.sunsetCoral),
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  await auth.removeProfilePhoto();
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Profile photo removed')),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _saveProfile(AuthProvider auth) async {
    setState(() => _savingProfile = true);
    try {
      await auth.updateUserProfile(
        fullName: _nameCtrl.text,
        email: _emailCtrl.text,
        raastId: _raastCtrl.text,
        jazzCashNumber: _jazzCashCtrl.text,
        easyPaisaNumber: _easyPaisaCtrl.text,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Profile saved')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<void> _confirmDeleteAccount(AuthProvider auth) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete Account'),
        content: const Text(
          'This will permanently erase your profile, avatar, ride history, and active sessions. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.sunsetCoral,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete Account'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _deletingAccount = true);
    try {
      await auth.deleteAccount();
      if (mounted) {
        Navigator.of(context).popUntil((r) => r.isFirst);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not delete account: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _deletingAccount = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = CustomChangeNotifierProvider.of<AuthProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final user = auth.currentUser;
    final c = AppColors.of(context);
    final initials = user.fullName.trim().isNotEmpty
        ? user.fullName.trim()[0].toUpperCase()
        : 'S';
    final isCaptain =
        user.role == UserRole.driver || user.role == UserRole.both;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Profile'),
        backgroundColor: Colors.transparent,
        elevation: 0,
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: ListView(
            padding: const EdgeInsets.all(16),
        children: [
          // 1. Avatar Header with live upload progress ring
          Center(
            child: ValueListenableBuilder<double?>(
              valueListenable: auth.avatarUploadProgress,
              builder: (_, progress, __) {
                return Stack(
                  alignment: Alignment.center,
                  children: [
                    GestureDetector(
                      key: const Key('profile_avatar_tap'),
                      onTap: () => _showAvatarOptions(auth),
                      child: CircleAvatar(
                        radius: 48,
                        backgroundColor: AppTheme.primaryBlue.withValues(alpha: 0.16),
                        backgroundImage: user.photoUrl != null &&
                                user.photoUrl!.startsWith('http')
                            ? NetworkImage(user.photoUrl!)
                            : null,
                        child: user.photoUrl == null
                            ? Text(
                                initials,
                                style: const TextStyle(
                                  fontSize: 32,
                                  fontWeight: FontWeight.w800,
                                  color: AppTheme.primaryBlue,
                                ),
                              )
                            : null,
                      ),
                    ),
                    if (progress != null)
                      SizedBox(
                        width: 104,
                        height: 104,
                        child: CircularProgressIndicator(
                          value: progress,
                          strokeWidth: 3.5,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: CircleAvatar(
                        radius: 16,
                        backgroundColor: AppTheme.primaryBlue,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          iconSize: 16,
                          color: Colors.white,
                          icon: const Icon(Icons.camera_alt_rounded),
                          onPressed: () => _showAvatarOptions(auth),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.star_rounded, color: AppTheme.amberWarning, size: 18),
              const SizedBox(width: 4),
              Text(
                '${user.rating.toStringAsFixed(1)} • ${user.totalRides} trips',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: c.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),

          // 2. Editable Identity Card
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const Key('profile_name_field'),
                    controller: _nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Full Name',
                      prefixIcon: Icon(Icons.person_outline_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('profile_email_field'),
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email (Optional)',
                      prefixIcon: Icon(Icons.email_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Icon(
                        user.phone.isNotEmpty
                            ? Icons.verified_rounded
                            : Icons.phone_android_rounded,
                        color: user.phone.isNotEmpty
                            ? AppTheme.emeraldGreen
                            : AppTheme.amberWarning,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Phone: ${user.phone.isNotEmpty ? user.phone : "Not set"}',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (user.phone.isNotEmpty)
                        const Chip(label: Text('Verified'))
                      else
                        Flexible(
                          child: TextButton(
                            key: const Key('profile_link_phone_btn'),
                            onPressed: () =>
                                Navigator.of(context).pushNamed('/login'),
                            child: const Text(
                              'Link Phone',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (user.linkedProviders.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: user.linkedProviders
                          .map(
                            (p) => Chip(
                              avatar: Icon(
                                p == 'google'
                                    ? Icons.g_mobiledata_rounded
                                    : (p == 'apple'
                                        ? Icons.apple_rounded
                                        : Icons.phone_rounded),
                                size: 16,
                              ),
                              label: Text(
                                p[0].toUpperCase() + p.substring(1),
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  ElevatedButton(
                    key: const Key('profile_save_btn'),
                    onPressed: _savingProfile ? null : () => _saveProfile(auth),
                    child: _savingProfile
                        ? const SizedBox(
                            height: 18,
                            width: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Save Changes'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),

          // 3. Role & Captain Readiness
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded),
                  title: const Text('Active Mode'),
                  subtitle: Text(
                    auth.activeRole == UserRole.driver ? 'Captain' : 'Passenger',
                  ),
                  trailing: Switch(
                    value: auth.activeRole == UserRole.driver,
                    onChanged: (toDriver) {
                      auth.switchRole(
                        toDriver ? UserRole.driver : UserRole.rider,
                      );
                    },
                  ),
                ),
                if (isCaptain) ...[
                  const Divider(height: 1),
                  ListTile(
                    key: const Key('profile_cnic_status_tile'),
                    leading: Icon(
                      driverProv.isCnicVerified
                          ? Icons.verified_user_rounded
                          : Icons.badge_outlined,
                      color: driverProv.isCnicVerified
                          ? AppTheme.emeraldGreen
                          : AppTheme.amberWarning,
                    ),
                    title: const Text('CNIC Verification'),
                    subtitle: Text(
                      driverProv.isCnicVerified ? 'Verified' : 'Action Required',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const DriverVerificationScreen(),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.directions_car_outlined),
                    title: const Text('My Garage'),
                    subtitle: Text(
                      '${driverProv.driverProfile.vehicle.color} ${driverProv.driverProfile.vehicle.make} ${driverProv.driverProfile.vehicle.model} • ${driverProv.driverProfile.vehicle.plate}',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => VehicleGarageSheet.show(
                      context,
                      driverId: user.id,
                      hasActiveRide: false,
                      isOnline: driverProv.driverProfile.isOnline,
                    ),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.account_balance_wallet_outlined),
                    title: const Text('Daily Khata'),
                    subtitle: Text(
                      'PKR ${DriverKhataService().todayKhata.totalGrossEarnings.round()} today',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => DriverKhataSheet.show(context),
                  ),
                  if ((CustomChangeNotifierProvider.maybeOf<LocationProvider>(
                              context)
                          ?.activeRegion
                          .supportsPakistaniWallets ??
                      true)) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Column(
                        children: [
                          TextField(
                            controller: _raastCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Raast ID / IBAN (Optional)',
                              hintText: 'PKXX XXXX XXXX XXXX',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _jazzCashCtrl,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'JazzCash Number (Optional)',
                              hintText: '03XX XXXXXXX',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _easyPaisaCtrl,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'EasyPaisa Number (Optional)',
                              hintText: '03XX XXXXXXX',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),

          // 4. Sign Out & Delete Account
          OutlinedButton.icon(
            onPressed: () async {
              await auth.signOut();
              if (context.mounted) {
                Navigator.of(context).popUntil((r) => r.isFirst);
              }
            },
            icon: const Icon(Icons.logout_rounded),
            label: const Text('Sign Out'),
          ),
          const SizedBox(height: 8),
          TextButton.icon(
            key: const Key('profile_delete_account_btn'),
            onPressed:
                _deletingAccount ? null : () => _confirmDeleteAccount(auth),
            icon: const Icon(
              Icons.delete_forever_rounded,
              color: AppTheme.sunsetCoral,
            ),
            label: const Text(
              'Delete Account',
              style: TextStyle(color: AppTheme.sunsetCoral),
            ),
          ),
        ],
      ),
        ),
      ),
    );
  }
}
