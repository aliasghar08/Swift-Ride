import 'package:flutter/material.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../providers/admin_provider.dart';
import '../../services/native/cloud_functions_client.dart';

/// Admin Fleet, Verification & Campaign Operations Console.
class AdminOperationsScreen extends StatefulWidget {
  const AdminOperationsScreen({super.key});

  @override
  State<AdminOperationsScreen> createState() => _AdminOperationsScreenState();
}

class _AdminOperationsScreenState extends State<AdminOperationsScreen> {
  final TextEditingController _petrolController = TextEditingController(text: '260');
  final TextEditingController _dieselController = TextEditingController(text: '272');
  final Map<String, bool> _campaigns = {
    'JHANG0': true,
    'CAPTAIN0': true,
    'FIRST50': true,
  };
  bool _savingConfig = false;

  @override
  void dispose() {
    _petrolController.dispose();
    _dieselController.dispose();
    super.dispose();
  }

  Future<void> _saveConfig() async {
    setState(() => _savingConfig = true);
    try {
      await CloudFunctionsClient.instance.call<Map<String, dynamic>>(
        'adminUpdateConfigAndCampaigns',
        <String, dynamic>{
          'petrolPkrPerLiter': double.tryParse(_petrolController.text.trim()) ?? 260,
          'dieselPkrPerLiter': double.tryParse(_dieselController.text.trim()) ?? 272,
          'promoCampaigns': {
            for (final e in _campaigns.entries) e.key: {'enabled': e.value},
          },
        },
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Fuel rates & promo campaigns updated.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Update notice: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingConfig = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final adminProv = CustomChangeNotifierProvider.of<AdminProvider>(context);
    final activeRides = adminProv.platformRides.where((r) => !r.isCargo).length;
    final activeCargo = adminProv.platformRides.where((r) => r.isCargo).length;
    final onlineCaptains = adminProv.pendingDrivers.where((d) => d.isOnline).length;

    return Scaffold(
      backgroundColor: c.canvas,
      appBar: AppBar(
        title: const Text('Operations Console'),
        backgroundColor: c.surface,
        foregroundColor: c.textPrimary,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Live Marketplace Pulse',
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                _pulseCard(c, 'Active Rides', '$activeRides', AppTheme.primaryBlue),
                const SizedBox(width: 8),
                _pulseCard(c, 'Swift Cargo', '$activeCargo', AppTheme.amberWarning),
                const SizedBox(width: 8),
                _pulseCard(c, 'Online Captains', '$onlineCaptains', AppTheme.emeraldGreen),
              ],
            ),
            const SizedBox(height: 18),
            Text(
              'CNIC & License Review Queue',
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            if (adminProv.pendingDrivers.isEmpty)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  'No flagged driver verifications pending review.',
                  style: TextStyle(color: c.textSecondary, fontSize: 13),
                ),
              )
            else
              for (final d in adminProv.pendingDrivers.take(5))
                Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: c.surface,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              d.cnicFullName ?? d.userId,
                              style: TextStyle(
                                color: c.textPrimary,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              'CNIC: ${d.cnicStatus} • License: ${d.licenseStatus}',
                              style: TextStyle(color: c.textSecondary, fontSize: 12),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.check_circle_rounded, color: AppTheme.emeraldGreen),
                        onPressed: () => adminProv.verifyDriver(d.userId, true),
                      ),
                      IconButton(
                        icon: const Icon(Icons.cancel_rounded, color: AppTheme.sunsetCoral),
                        onPressed: () => adminProv.verifyDriver(d.userId, false),
                      ),
                    ],
                  ),
                ),
            const SizedBox(height: 18),
            Text(
              'Fuel Rates & Promo Campaigns',
              style: TextStyle(
                color: c.textPrimary,
                fontSize: 16,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 8),
            Material(
              color: c.surface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
                side: BorderSide(color: c.border),
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _petrolController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Petrol (PKR/L)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _dieselController,
                            keyboardType: TextInputType.number,
                            decoration: const InputDecoration(
                              labelText: 'Diesel (PKR/L)',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    for (final code in _campaigns.keys)
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: Text('Promo: $code', style: TextStyle(color: c.textPrimary)),
                        value: _campaigns[code] ?? false,
                        onChanged: (v) => setState(() => _campaigns[code] = v),
                      ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _savingConfig ? null : _saveConfig,
                        child: Text(_savingConfig ? 'Saving...' : 'Save Rates & Campaigns'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _pulseCard(AppColors c, String label, String value, Color accent) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: accent.withValues(alpha: 0.4)),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: TextStyle(
                color: accent,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              textAlign: TextAlign.center,
              style: TextStyle(color: c.textSecondary, fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}
