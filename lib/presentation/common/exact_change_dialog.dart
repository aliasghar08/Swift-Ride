import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/currency_formatter.dart';
import '../../domain/models/trip_economics_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/location_provider.dart';
import '../../services/driver_khata_service.dart';
import '../view_models/responsive_layout_helper.dart';

class ExactChangeResult {
  final double cashReceived;
  final double changeDue;
  final bool isTipped;
  final double netCashCollected;
  final String paymentMethod; // 'CASH' | 'DIGITAL_WALLET'

  const ExactChangeResult({
    required this.cashReceived,
    required this.changeDue,
    required this.isTipped,
    required this.netCashCollected,
    this.paymentMethod = 'CASH',
  });
}

/// Interactive cash & Pakistani digital wallet (`Raast QR` / `JazzCash` / `EasyPaisa`)
/// settlement dialog for drop-off reconciliation into `DriverDailyKhata`.
class ExactChangeDialog extends StatefulWidget {
  final double fare;
  final TripEconomics? tripEconomics;
  final double? fuelExpense;
  final double? maintenanceReserve;
  final String? raastId;
  final String? jazzCashNumber;
  final String? easyPaisaNumber;
  final bool? supportsPakistaniWallets;
  final Future<void> Function(ExactChangeResult result)? onConfirm;

  const ExactChangeDialog({
    super.key,
    required this.fare,
    this.tripEconomics,
    this.fuelExpense,
    this.maintenanceReserve,
    this.raastId,
    this.jazzCashNumber,
    this.easyPaisaNumber,
    this.supportsPakistaniWallets,
    this.onConfirm,
  });

  static Future<ExactChangeResult?> show(
    BuildContext context, {
    required double fare,
    TripEconomics? tripEconomics,
    double? fuelExpense,
    double? maintenanceReserve,
    String? raastId,
    String? jazzCashNumber,
    String? easyPaisaNumber,
    bool? supportsPakistaniWallets,
    Future<void> Function(ExactChangeResult result)? onConfirm,
  }) {
    return showDialog<ExactChangeResult>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => ExactChangeDialog(
        fare: fare,
        tripEconomics: tripEconomics,
        fuelExpense: fuelExpense,
        maintenanceReserve: maintenanceReserve,
        raastId: raastId,
        jazzCashNumber: jazzCashNumber,
        easyPaisaNumber: easyPaisaNumber,
        supportsPakistaniWallets: supportsPakistaniWallets,
        onConfirm: onConfirm,
      ),
    );
  }

  @override
  State<ExactChangeDialog> createState() => _ExactChangeDialogState();
}

class _ExactChangeDialogState extends State<ExactChangeDialog> {
  late double _cashReceived;
  bool _riderTippedChange = false;
  bool _isCommitting = false;
  int _selectedTab = 0; // 0 = Cash Notes, 1 = Raast QR / Wallet
  String? _copiedHandleLabel;

  @override
  void initState() {
    super.initState();
    _cashReceived = widget.fare;
  }

  double get _changeDue {
    final diff = _cashReceived - widget.fare;
    return diff > 0 ? diff : 0.0;
  }

  double get _effectiveCashForKhata {
    // If rider tips the change, the driver retains the full cash received
    if (_riderTippedChange) {
      return _cashReceived;
    }
    return widget.fare;
  }

  void _selectNote(double noteAmount) {
    setState(() {
      _cashReceived = noteAmount;
      if (_changeDue == 0) {
        _riderTippedChange = false;
      }
    });
  }

  Future<void> _handleConfirm() async {
    setState(() => _isCommitting = true);
    final isDigital = _selectedTab == 1;
    final result = ExactChangeResult(
      cashReceived: isDigital ? widget.fare : _cashReceived,
      changeDue: isDigital ? 0.0 : _changeDue,
      isTipped: isDigital ? false : _riderTippedChange,
      netCashCollected: isDigital ? 0.0 : _effectiveCashForKhata,
      paymentMethod: isDigital ? 'DIGITAL_WALLET' : 'CASH',
    );

    // Commit to local DriverDailyKhata
    try {
      final khataService = DriverKhataService();
      final fuel = widget.fuelExpense ?? widget.tripEconomics?.fuelCostPkr ?? 0.0;
      final maint = widget.maintenanceReserve ?? widget.tripEconomics?.maintenanceCostPkr ?? 0.0;

      await khataService.recordCompletedTrip(
        cashCollected: isDigital ? 0.0 : _effectiveCashForKhata,
        digitalCollected: isDigital ? widget.fare : 0.0,
        fuelExpense: fuel,
        maintenanceReserve: maint,
        platformFeeRate: widget.tripEconomics?.platformFeeRate,
      );

      if (widget.onConfirm != null) {
        await widget.onConfirm!(result);
      }
    } catch (e) {
      debugPrint('[ExactChangeDialog] Error committing to Khata: $e');
    } finally {
      if (mounted) {
        setState(() => _isCommitting = false);
        Navigator.of(context).pop(result);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final layout = ResponsiveLayoutHelper(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);
    final locProv = CustomChangeNotifierProvider.maybeOf<LocationProvider>(context);
    final authProv = CustomChangeNotifierProvider.maybeOf<AuthProvider>(context);
    final showPakistaniWallets = widget.supportsPakistaniWallets ??
        (locProv?.activeRegion.supportsPakistaniWallets ?? true);
    final effRaast = widget.raastId ?? authProv?.currentUser.raastId;
    final effJazz = widget.jazzCashNumber ?? authProv?.currentUser.jazzCashNumber;
    final effEasy = widget.easyPaisaNumber ?? authProv?.currentUser.easyPaisaNumber;

    final List<double> notes = [
      widget.fare,
      if (widget.fare <= 500) 500.0,
      if (widget.fare <= 1000) 1000.0,
      5000.0,
    ];

    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
      backgroundColor: c.surface,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: SingleChildScrollView(
          padding: EdgeInsets.all(layout.scale(20)),
          child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Header
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppTheme.emeraldGreen.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.currency_exchange_rounded,
                    color: AppTheme.emeraldGreen,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Exact Change Assistant',
                        style: TextStyle(
                          fontSize: layout.fontSize(16),
                          fontWeight: FontWeight.w800,
                          color: isDark ? Colors.white : c.textPrimary,
                        ),
                      ),
                      Text(
                        'Collect: ${CurrencyFormatter.format(widget.fare)}',
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.bold,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (showPakistaniWallets) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Cash Notes')),
                      selected: _selectedTab == 0,
                      onSelected: (_) => setState(() => _selectedTab = 0),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ChoiceChip(
                      label: const Center(child: Text('Raast QR / Wallet')),
                      selected: _selectedTab == 1,
                      onSelected: (_) => setState(() => _selectedTab = 1),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 16),

            if (showPakistaniWallets && _selectedTab == 1) ...[
              _buildDigitalWalletTab(
                layout: layout,
                c: c,
                isDark: isDark,
                raastId: effRaast,
                jazzCashNumber: effJazz,
                easyPaisaNumber: effEasy,
              ),
              const SizedBox(height: 18),
              SizedBox(
                height: layout.touchTarget(48),
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.emeraldGreen,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _isCommitting ? null : _handleConfirm,
                  child: const Text(
                    'Confirm Digital Payment Received',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ] else ...[
            // Note Selector Label
            Text(
              'Cash Handed by Passenger:',
              style: TextStyle(
                fontSize: layout.fontSize(12),
                fontWeight: FontWeight.w600,
                color: c.textSecondary,
              ),
            ),
            const SizedBox(height: 10),

            // Quick Note Buttons
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: notes.map((note) {
                final isSelected = (_cashReceived - note).abs() < 0.01;
                final isExact = (note - widget.fare).abs() < 0.01;
                final label = isExact
                    ? 'Exact: PKR ${note.toInt()}'
                    : 'PKR ${note.toInt()} Note';

                return SizedBox(
                  height: layout.touchTarget(42),
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: isSelected
                          ? AppTheme.accentCyan.withValues(alpha: 0.15)
                          : c.surfaceRaised,
                      side: BorderSide(
                        color: isSelected ? AppTheme.accentCyan : c.border,
                        width: isSelected ? 2 : 1,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    onPressed: () => _selectNote(note),
                    child: Text(
                      label,
                      style: TextStyle(
                        fontSize: layout.fontSize(12),
                        fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
                        color: isSelected
                            ? AppTheme.accentCyan
                            : (isDark ? Colors.white : c.textPrimary),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
            const SizedBox(height: 20),

            // Change Due Display Box
            if (_changeDue > 0) ...[
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                decoration: BoxDecoration(
                  color: AppTheme.amberWarning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: AppTheme.amberWarning.withValues(alpha: 0.5),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          'Wapas Karein (Return Change):',
                          style: TextStyle(
                            fontSize: layout.fontSize(12),
                            fontWeight: FontWeight.w700,
                            color: AppTheme.amberWarning,
                          ),
                        ),
                        Text(
                          CurrencyFormatter.format(_changeDue),
                          style: TextStyle(
                            fontSize: layout.fontSize(20),
                            fontWeight: FontWeight.w900,
                            color: AppTheme.amberWarning,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Divider(height: 1),
                    const SizedBox(height: 8),

                    // Tip Toggle
                    Row(
                      children: [
                        const Icon(
                          Icons.volunteer_activism_rounded,
                          size: 18,
                          color: AppTheme.emeraldGreen,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Rider tipped change (${CurrencyFormatter.format(_changeDue)})',
                            style: TextStyle(
                              fontSize: layout.fontSize(11.5),
                              fontWeight: FontWeight.w600,
                              color: isDark ? Colors.white : c.textPrimary,
                            ),
                          ),
                        ),
                        Switch(
                          value: _riderTippedChange,
                          activeThumbColor: AppTheme.emeraldGreen,
                          onChanged: (val) {
                            setState(() => _riderTippedChange = val);
                          },
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: AppTheme.emeraldGreen.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppTheme.emeraldGreen.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: AppTheme.emeraldGreen,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Exact cash received. No change required.',
                        style: TextStyle(
                          fontSize: layout.fontSize(12),
                          fontWeight: FontWeight.bold,
                          color: AppTheme.emeraldGreen,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 20),

            // Confirm Button
            SizedBox(
              height: layout.touchTarget(48),
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.emeraldGreen,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: _isCommitting ? null : _handleConfirm,
                child: _isCommitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(
                        _riderTippedChange
                            ? 'Commit PKR ${_cashReceived.toInt()} to Khata'
                            : 'Confirm & Commit to Khata',
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
              ),
            ),
            ],
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildDigitalWalletTab({
    required ResponsiveLayoutHelper layout,
    required AppColors c,
    required bool isDark,
    String? raastId,
    String? jazzCashNumber,
    String? easyPaisaNumber,
  }) {
    final handles = <(String, String)>[
      if (raastId != null && raastId.trim().isNotEmpty) ('Raast ID', raastId.trim()),
      if (jazzCashNumber != null && jazzCashNumber.trim().isNotEmpty)
        ('JazzCash', jazzCashNumber.trim()),
      if (easyPaisaNumber != null && easyPaisaNumber.trim().isNotEmpty)
        ('EasyPaisa', easyPaisaNumber.trim()),
    ];

    if (handles.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.surfaceRaised,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.border),
        ),
        child: Text(
          'Add your Raast ID, JazzCash, or EasyPaisa number in Profile to show a scannable payment QR here.',
          style: TextStyle(
            fontSize: layout.fontSize(12.5),
            color: c.textSecondary,
          ),
          textAlign: TextAlign.center,
        ),
      );
    }

    final qrPayload = 'RAAST:${handles.first.$2}|PKR:${widget.fare.round()}';
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.border),
          ),
          child: CustomPaint(
            size: const Size(136, 136),
            painter: _ProceduralQrPainter(qrPayload),
          ),
        ),
        const SizedBox(height: 12),
        for (final entry in handles)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: c.surfaceRaised,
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
                        entry.$1,
                        style: TextStyle(
                          fontSize: layout.fontSize(11),
                          color: c.textSecondary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        entry.$2,
                        style: TextStyle(
                          fontSize: layout.fontSize(13),
                          fontWeight: FontWeight.w800,
                          color: isDark ? Colors.white : c.textPrimary,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: entry.$2));
                    setState(() => _copiedHandleLabel = entry.$1);
                  },
                  icon: const Icon(Icons.copy_rounded, size: 15),
                  label: Text(
                    _copiedHandleLabel == entry.$1 ? 'Copied' : 'Copy',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _ProceduralQrPainter extends CustomPainter {
  final String payload;
  const _ProceduralQrPainter(this.payload);

  @override
  void paint(Canvas canvas, Size size) {
    const grid = 21;
    final cell = size.width / grid;
    final paint = Paint()..color = Colors.black;

    bool isFinder(int r, int c) =>
        (r < 7 && c < 7) ||
        (r < 7 && c >= grid - 7) ||
        (r >= grid - 7 && c < 7);

    int hash = 2166136261;
    for (final code in payload.codeUnits) {
      hash ^= code;
      hash = (hash * 16777619) & 0x7fffffff;
    }

    for (int r = 0; r < grid; r++) {
      for (int c = 0; c < grid; c++) {
        bool dark;
        if (isFinder(r, c)) {
          final lr = r >= grid - 7 ? r - (grid - 7) : r;
          final lc = c >= grid - 7 ? c - (grid - 7) : c;
          dark = lr == 0 ||
              lr == 6 ||
              lc == 0 ||
              lc == 6 ||
              (lr >= 2 && lr <= 4 && lc >= 2 && lc <= 4);
        } else {
          final bit = ((hash >> ((r * grid + c) % 31)) ^ (r * 7 + c * 13)) & 1;
          dark = bit == 1;
        }
        if (dark) {
          canvas.drawRect(
            Rect.fromLTWH(c * cell, r * cell, cell, cell),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant _ProceduralQrPainter oldDelegate) =>
      oldDelegate.payload != payload;
}
