import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../ai/ml/pricing_ml_service.dart';
import '../../../core/theme/app_theme.dart';
import '../../../domain/models/cargo_details_model.dart';

class CargoBookingResult {
  final CargoDetails cargoDetails;
  final double proposedFare;
  final double suggestedFare;
  final String recommendedVehicleType;

  const CargoBookingResult({
    required this.cargoDetails,
    required this.proposedFare,
    required this.suggestedFare,
    required this.recommendedVehicleType,
  });
}

/// Bottom sheet for configuring a Swift Cargo (up to 20 kg) delivery.
class CargoDetailsSheet extends StatefulWidget {
  const CargoDetailsSheet({
    super.key,
    required this.distanceKm,
    required this.durationMin,
    this.initialWeightKg = 2.0,
    this.initialCategory = 'Documents',
    this.initialTitle = '',
    this.initialNotes = '',
    this.fuelPricePerL = 260.0,
  });

  final double distanceKm;
  final double durationMin;
  final double initialWeightKg;
  final String initialCategory;
  final String initialTitle;
  final String initialNotes;
  final double fuelPricePerL;

  static Future<CargoBookingResult?> show(
    BuildContext context, {
    required double distanceKm,
    required double durationMin,
    double initialWeightKg = 2.0,
    String initialCategory = 'Documents',
    String initialTitle = '',
    String initialNotes = '',
    double fuelPricePerL = 260.0,
  }) {
    return showModalBottomSheet<CargoBookingResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CargoDetailsSheet(
        distanceKm: distanceKm,
        durationMin: durationMin,
        initialWeightKg: initialWeightKg,
        initialCategory: initialCategory,
        initialTitle: initialTitle,
        initialNotes: initialNotes,
        fuelPricePerL: fuelPricePerL,
      ),
    );
  }

  @override
  State<CargoDetailsSheet> createState() => _CargoDetailsSheetState();
}

class _CargoDetailsSheetState extends State<CargoDetailsSheet> {
  final _formKey = GlobalKey<FormState>();
  late double _weightKg;
  late String _category;
  ParcelSizePreset _sizePreset = ParcelSizePreset.shoebox;
  DeliverySpeedMode _speedMode = DeliverySpeedMode.directExpress;
  bool _isFragile = false;
  bool _acceptedDeclaration = true;
  CargoPayer _payer = CargoPayer.sender;

  late final TextEditingController _titleController;
  late final TextEditingController _recipientNameController;
  late final TextEditingController _recipientPhoneController;
  late final TextEditingController _notesController;
  late final TextEditingController _fareController;
  bool _fareManuallyEdited = false;

  @override
  void initState() {
    super.initState();
    _weightKg = widget.initialWeightKg.clamp(
      CargoDetails.minWeightKg,
      CargoDetails.maxWeightKg,
    );
    _category = CargoDetails.defaultCategories.contains(widget.initialCategory)
        ? widget.initialCategory
        : 'Documents';
    _isFragile = _category == 'Fragile';
    _titleController = TextEditingController(text: widget.initialTitle);
    _recipientNameController = TextEditingController();
    _recipientPhoneController = TextEditingController();
    _notesController = TextEditingController(text: widget.initialNotes);
    _fareController = TextEditingController(
      text: _suggestedFare.toStringAsFixed(0),
    );
  }

  @override
  void dispose() {
    _titleController.dispose();
    _recipientNameController.dispose();
    _recipientPhoneController.dispose();
    _notesController.dispose();
    _fareController.dispose();
    super.dispose();
  }

  double get _suggestedFare => PricingMLService.calculateCargoSuggestedFare(
        distanceKm: widget.distanceKm,
        durationMin: widget.durationMin,
        weightKg: _weightKg,
        isFragile: _isFragile,
        speedMode: _speedMode,
        fuelPricePerL: widget.fuelPricePerL,
      );

  bool get _isBatchAllowed =>
      _weightKg <= CargoDetails.maxBatchWeightKg &&
      !_isFragile &&
      _sizePreset.isBatchSizeEligible;

  String get _recommendedVehicleType {
    if (_sizePreset.requiresThreeOrFourWheeler) {
      return _weightKg <= 15.0 ? 'rikshaw' : 'car';
    }
    if (_weightKg <= 10.0) return 'bike';
    if (_weightKg <= 15.0) return 'rikshaw';
    return 'car';
  }

  void _enforceBatchRules() {
    if (!_isBatchAllowed && _speedMode == DeliverySpeedMode.routeSaverBatch) {
      _speedMode = DeliverySpeedMode.directExpress;
    }
  }

  void _updateWeight(double next) {
    setState(() {
      _weightKg = double.parse(
        next.clamp(CargoDetails.minWeightKg, CargoDetails.maxWeightKg).toStringAsFixed(1),
      );
      _enforceBatchRules();
      if (!_fareManuallyEdited) {
        _fareController.text = _suggestedFare.toStringAsFixed(0);
      }
    });
  }

  void _submit() {
    if (!_acceptedDeclaration) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please confirm the restricted-items safety declaration.'),
        ),
      );
      return;
    }
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final parsedFare = double.tryParse(_fareController.text.trim()) ?? _suggestedFare;
    final safeFare = parsedFare < 100.0 ? 100.0 : parsedFare;

    Navigator.of(context).pop(
      CargoBookingResult(
        cargoDetails: CargoDetails(
          title: _titleController.text.trim().isEmpty
              ? '$_category Parcel'
              : _titleController.text.trim(),
          category: _category,
          weightKg: _weightKg,
          sizePreset: _sizePreset,
          speedMode: _isBatchAllowed ? _speedMode : DeliverySpeedMode.directExpress,
          isFragile: _isFragile,
          acceptedContentDeclaration: _acceptedDeclaration,
          notes: _notesController.text.trim().isEmpty
              ? null
              : _notesController.text.trim(),
          recipientName: _recipientNameController.text.trim(),
          recipientPhone: _recipientPhoneController.text.trim(),
          payer: _payer,
        ),
        proposedFare: safeFare,
        suggestedFare: _suggestedFare,
        recommendedVehicleType: _recommendedVehicleType,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tier = CargoWeightTier.fromWeight(_weightKg);
    final bottomInset = MediaQuery.of(context).viewInsets.bottom;

    return Material(
      color: const Color(0xFF0F172A),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(18, 12, 18, 18 + bottomInset),
        child: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white24,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: AppTheme.amberWarning.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: const Icon(
                      Icons.local_shipping_rounded,
                      color: AppTheme.amberWarning,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 10),
                  const Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Swift Cargo (Up to 25 kg)',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          'Dedicated point-to-point parcel delivery • 0% fee',
                          style: TextStyle(color: Colors.white60, fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppTheme.emeraldGreen.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'AI: PKR ${_suggestedFare.toStringAsFixed(0)}',
                      style: const TextStyle(
                        color: AppTheme.emeraldGreen,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Parcel Weight: ${_weightKg.toStringAsFixed(1)} kg',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${tier.label} • ${_recommendedVehicleType.toUpperCase()}',
                    style: const TextStyle(
                      color: AppTheme.amberWarning,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Slider(
                value: _weightKg,
                min: CargoDetails.minWeightKg,
                max: CargoDetails.maxWeightKg,
                divisions: 249,
                activeColor: AppTheme.amberWarning,
                inactiveColor: Colors.white24,
                onChanged: _updateWeight,
              ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [1.0, 5.0, 10.0, 15.0, 25.0].map((w) {
                  final selected = (_weightKg - w).abs() < 0.05;
                  return ChoiceChip(
                    label: Text('${w.toStringAsFixed(0)} kg'),
                    selected: selected,
                    onSelected: (_) => _updateWeight(w),
                    selectedColor: AppTheme.amberWarning,
                    backgroundColor: const Color(0xFF1E293B),
                    labelStyle: TextStyle(
                      color: selected ? Colors.black : Colors.white70,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              const Text(
                'Box Size Preset',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: ParcelSizePreset.values.map((preset) {
                  final selected = _sizePreset == preset;
                  return ChoiceChip(
                    label: Text(preset.label),
                    selected: selected,
                    onSelected: (_) {
                      setState(() {
                        _sizePreset = preset;
                        _enforceBatchRules();
                      });
                    },
                    selectedColor: AppTheme.accentCyan,
                    backgroundColor: const Color(0xFF1E293B),
                    labelStyle: TextStyle(
                      color: selected ? Colors.black : Colors.white70,
                      fontWeight: FontWeight.w600,
                      fontSize: 11.5,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              Row(
                children: DeliverySpeedMode.values.map((mode) {
                  final selected = _speedMode == mode;
                  final enabled = mode == DeliverySpeedMode.directExpress || _isBatchAllowed;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: mode == DeliverySpeedMode.directExpress ? 8 : 0,
                      ),
                      child: ChoiceChip(
                        label: Center(
                          child: Text(
                            mode.label,
                            style: TextStyle(
                              color: !enabled
                                  ? Colors.white30
                                  : (selected ? Colors.black : Colors.white70),
                              fontWeight: FontWeight.w700,
                              fontSize: 11.5,
                            ),
                          ),
                        ),
                        selected: selected,
                        selectedColor: AppTheme.emeraldGreen,
                        backgroundColor: const Color(0xFF1E293B),
                        onSelected: enabled
                            ? (_) {
                                setState(() {
                                  _speedMode = mode;
                                  if (!_fareManuallyEdited) {
                                    _fareController.text =
                                        _suggestedFare.toStringAsFixed(0);
                                  }
                                });
                              }
                            : null,
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 14),
              const Text(
                'Category',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: CargoDetails.defaultCategories.map((cat) {
                  final selected = _category == cat;
                  return ChoiceChip(
                    label: Text(cat),
                    selected: selected,
                    onSelected: (_) {
                      setState(() {
                        _category = cat;
                        if (cat == 'Fragile') _isFragile = true;
                        if (!_fareManuallyEdited) {
                          _fareController.text = _suggestedFare.toStringAsFixed(0);
                        }
                      });
                    },
                    selectedColor: AppTheme.primaryBlue,
                    backgroundColor: const Color(0xFF1E293B),
                    labelStyle: TextStyle(
                      color: selected ? Colors.white : Colors.white70,
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 10),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _isFragile,
                activeThumbColor: AppTheme.amberWarning,
                title: const Text(
                  'Fragile / Handle With Care (+PKR 40)',
                  style: TextStyle(color: Colors.white, fontSize: 13.5),
                ),
                onChanged: (v) {
                  setState(() {
                    _isFragile = v;
                    if (!_fareManuallyEdited) {
                      _fareController.text = _suggestedFare.toStringAsFixed(0);
                    }
                  });
                },
              ),
              TextFormField(
                controller: _titleController,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Parcel Title (e.g., Electronics Box)'),
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _recipientNameController,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Recipient Name *'),
                validator: (v) =>
                    (v == null || v.trim().length < 2) ? 'Enter recipient name' : null,
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _recipientPhoneController,
                keyboardType: TextInputType.phone,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Recipient Phone * (+92 3XX XXXXXXX)'),
                validator: (v) =>
                    (v == null || v.trim().length < 7) ? 'Enter valid phone' : null,
              ),
              const SizedBox(height: 12),
              Row(
                children: CargoPayer.values.map((p) {
                  final selected = _payer == p;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(right: p == CargoPayer.sender ? 8 : 0),
                      child: ChoiceChip(
                        label: Center(
                          child: Text(
                            p == CargoPayer.sender ? 'Sender Pays' : 'Recipient Pays',
                            style: TextStyle(
                              color: selected ? Colors.black : Colors.white70,
                              fontWeight: FontWeight.w700,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        selected: selected,
                        selectedColor: AppTheme.emeraldGreen,
                        backgroundColor: const Color(0xFF1E293B),
                        onSelected: (_) => setState(() => _payer = p),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _fareController,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
                decoration: _inputDeco('Your Proposed Fare (PKR) *'),
                onChanged: (_) => _fareManuallyEdited = true,
                validator: (v) {
                  final amt = double.tryParse((v ?? '').trim()) ?? 0;
                  if (amt < 100) return 'Minimum cargo fare is PKR 100';
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _notesController,
                style: const TextStyle(color: Colors.white),
                decoration: _inputDeco('Delivery Notes (optional)'),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                activeColor: AppTheme.emeraldGreen,
                value: _acceptedDeclaration,
                onChanged: (v) => setState(() => _acceptedDeclaration = v ?? false),
                title: const Text(
                  'No loose liquids, gas cylinders, hazardous items, or undeclared cash/jewelry > PKR 15,000.',
                  style: TextStyle(color: Colors.white70, fontSize: 11.5),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                height: 48,
                child: ElevatedButton.icon(
                  onPressed: _submit,
                  icon: const Icon(Icons.send_rounded, size: 18),
                  label: const Text(
                    'Request Cargo Delivery',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppTheme.amberWarning,
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }

  InputDecoration _inputDeco(String label) => InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(color: Colors.white60, fontSize: 13),
        filled: true,
        fillColor: const Color(0xFF1E293B),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      );
}
