import 'dart:io';

import 'package:flutter/material.dart';
import '../../../services/native/native_media_service.dart';

import '../../../core/utils/vehicle_validator.dart';
import '../../../domain/models/driver_vehicle_model.dart';
import '../../../domain/models/vehicle_type.dart';
import '../../../services/firestore/firestore_driver_service.dart';
import '../../../services/ml/cloud_document_scanner_service.dart';

/// Multi-Vehicle ("My Garage") bottom sheet allowing drivers to view, add, edit,
/// switch, and delete up to 5 vehicles, with AI Registration Card auto-fill.
class VehicleGarageSheet extends StatefulWidget {
  const VehicleGarageSheet({
    super.key,
    required this.driverId,
    required this.hasActiveRide,
    required this.isOnline,
    this.driverService,
    this.scannerService,
  });

  final String driverId;
  final bool hasActiveRide;
  final bool isOnline;
  final FirestoreDriverService? driverService;
  final CloudDocumentScannerService? scannerService;

  static Future<void> show(
    BuildContext context, {
    required String driverId,
    required bool hasActiveRide,
    required bool isOnline,
    FirestoreDriverService? driverService,
    CloudDocumentScannerService? scannerService,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF0F172A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => VehicleGarageSheet(
        driverId: driverId,
        hasActiveRide: hasActiveRide,
        isOnline: isOnline,
        driverService: driverService,
        scannerService: scannerService,
      ),
    );
  }

  /// Opens the shared Add / Edit Vehicle form sheet directly.
  static Future<void> showVehicleForm(
    BuildContext context, {
    required String driverId,
    DriverVehicle? existing,
    FirestoreDriverService? driverService,
    CloudDocumentScannerService? scannerService,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _VehicleEditorSheet(
        driverId: driverId,
        existing: existing,
        driverService: driverService ?? FirestoreDriverService(),
        scannerService: scannerService ?? CloudDocumentScannerService(),
      ),
    );
  }

  @override
  State<VehicleGarageSheet> createState() => _VehicleGarageSheetState();
}

class _VehicleGarageSheetState extends State<VehicleGarageSheet> {
  late final FirestoreDriverService _driverService;
  late final CloudDocumentScannerService _scannerService;
  bool _busy = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _driverService = widget.driverService ?? FirestoreDriverService();
    _scannerService = widget.scannerService ?? CloudDocumentScannerService();
  }

  Future<void> _switchActive(DriverVehicle vehicle) async {
    if (widget.hasActiveRide) {
      setState(() => _errorText = 'Finish your active ride before switching vehicles.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _driverService.setActiveVehicle(widget.driverId, vehicle.id);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Switched active vehicle to ${vehicle.makeModel} (${vehicle.plateNumber})')),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _errorText = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _deleteVehicle(DriverVehicle vehicle) async {
    if (widget.hasActiveRide) {
      setState(() => _errorText = 'Finish your active ride before switching or removing vehicles.');
      return;
    }
    if (vehicle.isActive && widget.isOnline) {
      setState(() => _errorText = 'Go offline or switch vehicles before deleting your active vehicle.');
      return;
    }
    setState(() {
      _busy = true;
      _errorText = null;
    });
    try {
      await _driverService.deleteDriverVehicle(widget.driverId, vehicle.id);
    } catch (e) {
      if (mounted) setState(() => _errorText = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openVehicleForm({DriverVehicle? existing}) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => _VehicleEditorSheet(
        driverId: widget.driverId,
        existing: existing,
        driverService: _driverService,
        scannerService: _scannerService,
      ),
    );
  }

  IconData _iconForType(VehicleType type) {
    switch (type) {
      case VehicleType.bike:
        return Icons.two_wheeler_rounded;
      case VehicleType.rikshaw:
        return Icons.electric_rickshaw_rounded;
      case VehicleType.sevenSeater:
        return Icons.airport_shuttle_rounded;
      case VehicleType.car:
        return Icons.directions_car_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                const Icon(Icons.garage_rounded, color: Color(0xFF10B981), size: 24),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    'My Garage',
                    style: TextStyle(color: Colors.white, fontSize: 19, fontWeight: FontWeight.w800),
                  ),
                ),
                TextButton.icon(
                  onPressed: _busy ? null : () => _openVehicleForm(),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add Vehicle'),
                  style: TextButton.styleFrom(foregroundColor: const Color(0xFF10B981)),
                ),
              ],
            ),
            if (widget.hasActiveRide)
              Container(
                margin: const EdgeInsets.only(top: 8, bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.amber.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Colors.amber.withValues(alpha: 0.45)),
                ),
                child: const Row(
                  children: [
                    Icon(Icons.lock_outline_rounded, color: Colors.amber, size: 18),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Finish your active ride before switching vehicles.',
                        style: TextStyle(color: Colors.amber, fontSize: 12.5, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            if (_errorText != null)
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 6),
                child: Text(
                  _errorText!,
                  style: const TextStyle(color: Colors.redAccent, fontSize: 12.5),
                ),
              ),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 380),
              child: StreamBuilder<List<DriverVehicle>>(
                stream: _driverService.watchDriverVehicles(widget.driverId),
                builder: (context, snapshot) {
                  final vehicles = snapshot.data ?? const <DriverVehicle>[];
                  if (snapshot.connectionState == ConnectionState.waiting && vehicles.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (vehicles.isEmpty) {
                    return Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.04),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Column(
                        children: [
                          const Text(
                            'No vehicles in your garage yet.',
                            style: TextStyle(color: Colors.white70, fontSize: 14),
                          ),
                          const SizedBox(height: 12),
                          ElevatedButton.icon(
                            onPressed: () => _openVehicleForm(),
                            icon: const Icon(Icons.add_rounded),
                            label: const Text('+ Add Another Vehicle'),
                            style: ElevatedButton.styleFrom(
                              backgroundColor: const Color(0xFF10B981),
                              foregroundColor: Colors.black,
                            ),
                          ),
                        ],
                      ),
                    );
                  }

                  return ListView.separated(
                    shrinkWrap: true,
                    itemCount: vehicles.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 10),
                    itemBuilder: (_, index) {
                      final v = vehicles[index];
                      return Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: v.isActive
                              ? const Color(0xFF10B981).withValues(alpha: 0.12)
                              : Colors.white.withValues(alpha: 0.05),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: v.isActive ? const Color(0xFF10B981) : Colors.white12,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(_iconForType(v.vehicleType), color: Colors.white, size: 22),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    '${v.makeModel} (${v.year})',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (v.isActive)
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF10B981),
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: const Text(
                                      'Active',
                                      style: TextStyle(
                                        color: Colors.black,
                                        fontSize: 11,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              children: [
                                _ChipLabel(label: v.plateNumber),
                                _ChipLabel(label: v.vehicleType.title),
                                _ChipLabel(label: '${v.seats} Seats'),
                                _ChipLabel(label: v.hasAc ? 'AC' : 'Non-AC'),
                                _ChipLabel(label: v.color),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                if (!v.isActive)
                                  Expanded(
                                    child: ElevatedButton(
                                      onPressed: (_busy || widget.hasActiveRide)
                                          ? null
                                          : () => _switchActive(v),
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: const Color(0xFF10B981),
                                        foregroundColor: Colors.black,
                                        padding: const EdgeInsets.symmetric(vertical: 8),
                                      ),
                                      child: const Text('Use This Vehicle',
                                          style: TextStyle(fontWeight: FontWeight.w700)),
                                    ),
                                  ),
                                if (!v.isActive) const SizedBox(width: 8),
                                IconButton(
                                  onPressed: _busy ? null : () => _openVehicleForm(existing: v),
                                  icon: const Icon(Icons.edit_outlined, color: Colors.white70, size: 20),
                                  tooltip: 'Edit',
                                ),
                                IconButton(
                                  onPressed: (_busy || widget.hasActiveRide)
                                      ? null
                                      : () => _deleteVehicle(v),
                                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent, size: 20),
                                  tooltip: 'Delete',
                                ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ChipLabel extends StatelessWidget {
  const _ChipLabel({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: const TextStyle(color: Colors.white70, fontSize: 11.5, fontWeight: FontWeight.w500),
      ),
    );
  }
}

class _VehicleEditorSheet extends StatefulWidget {
  const _VehicleEditorSheet({
    required this.driverId,
    required this.driverService,
    required this.scannerService,
    this.existing,
  });

  final String driverId;
  final FirestoreDriverService driverService;
  final CloudDocumentScannerService scannerService;
  final DriverVehicle? existing;

  @override
  State<_VehicleEditorSheet> createState() => _VehicleEditorSheetState();
}

class _VehicleEditorSheetState extends State<_VehicleEditorSheet> {
  final _formKey = GlobalKey<FormState>();
  late VehicleType _vehicleType;
  late TextEditingController _makeModelCtrl;
  late TextEditingController _plateCtrl;
  late TextEditingController _colorCtrl;
  late TextEditingController _yearCtrl;
  late bool _hasAc;
  bool _saving = false;
  bool _scanning = false;
  String? _aiBadge;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _vehicleType = e?.vehicleType ?? VehicleType.car;
    _makeModelCtrl = TextEditingController(text: e?.makeModel ?? '');
    _plateCtrl = TextEditingController(text: e?.plateNumber ?? '');
    _colorCtrl = TextEditingController(text: e?.color ?? 'White');
    _yearCtrl = TextEditingController(text: (e?.year ?? DateTime.now().year).toString());
    _hasAc = e?.hasAc ?? (_vehicleType != VehicleType.bike && _vehicleType != VehicleType.rikshaw);
  }

  @override
  void dispose() {
    _makeModelCtrl.dispose();
    _plateCtrl.dispose();
    _colorCtrl.dispose();
    _yearCtrl.dispose();
    super.dispose();
  }

  Future<void> _scanRegistrationCard() async {
    final path = await NativeMediaService.instance.pickImage(
      source: 'camera',
      maxDimension: 1600,
      jpegQuality: 90,
    );
    if (path == null || !mounted) return;

    setState(() => _scanning = true);
    try {
      final res = await widget.scannerService.scanAndExtract(
        context,
        docType: 'vehicle_registration',
        imageFile: File(path),
      );
      if (res == null || !mounted) return;
      final ef = res.extractedFields;
      setState(() {
        if (ef['makeModel'] is String && (ef['makeModel'] as String).isNotEmpty) {
          _makeModelCtrl.text = ef['makeModel'] as String;
        }
        if (ef['plateNumber'] is String && (ef['plateNumber'] as String).isNotEmpty) {
          _plateCtrl.text = ef['plateNumber'] as String;
        }
        if (ef['color'] is String && (ef['color'] as String).isNotEmpty) {
          _colorCtrl.text = ef['color'] as String;
        }
        if (ef['modelYear'] is int) {
          _yearCtrl.text = ef['modelYear'].toString();
        }
        if (ef['vehicleCategory'] is String) {
          final cat = (ef['vehicleCategory'] as String).toLowerCase();
          if (cat == 'bike') _vehicleType = VehicleType.bike;
          if (cat == 'rikshaw') _vehicleType = VehicleType.rikshaw;
          if (cat == 'sevenseater' || cat == 'seven_seater') _vehicleType = VehicleType.sevenSeater;
          if (cat == 'car') _vehicleType = VehicleType.car;
        }
        _aiBadge = res.qualityWarning ?? 'AI Extracted from Registration Card';
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Scan failed: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    setState(() => _saving = true);
    try {
      final seats = DriverVehicle.defaultSeatsFor(_vehicleType);
      final allowAc = _vehicleType != VehicleType.bike && _vehicleType != VehicleType.rikshaw;
      final vehicle = DriverVehicle(
        id: widget.existing?.id ?? '',
        vehicleType: _vehicleType,
        makeModel: _makeModelCtrl.text.trim(),
        plateNumber: VehicleValidator.normalizeLicensePlate(_plateCtrl.text),
        color: _colorCtrl.text.trim(),
        year: int.parse(_yearCtrl.text.trim()),
        hasAc: allowAc ? _hasAc : false,
        seats: seats,
        isActive: widget.existing?.isActive ?? false,
      );

      if (widget.existing == null) {
        await widget.driverService.addDriverVehicle(widget.driverId, vehicle);
      } else {
        await widget.driverService.updateDriverVehicle(widget.driverId, vehicle);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(context).viewInsets.bottom + 20),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.existing == null ? 'Add Vehicle to Garage' : 'Edit Vehicle',
                      style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w800),
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: _scanning ? null : _scanRegistrationCard,
                    icon: _scanning
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.document_scanner_outlined, size: 16),
                    label: const Text('AI Scan Card'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: const Color(0xFF10B981),
                      side: const BorderSide(color: Color(0xFF10B981)),
                    ),
                  ),
                ],
              ),
              if (_aiBadge != null) ...[
                const SizedBox(height: 8),
                Text(_aiBadge!, style: const TextStyle(color: Color(0xFF10B981), fontSize: 12)),
              ],
              const SizedBox(height: 14),
              DropdownButtonFormField<VehicleType>(
                initialValue: _vehicleType,
                dropdownColor: const Color(0xFF1E293B),
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Vehicle Category',
                  labelStyle: TextStyle(color: Colors.white70),
                  border: OutlineInputBorder(),
                ),
                items: VehicleType.values
                    .map((t) => DropdownMenuItem(value: t, child: Text(t.title)))
                    .toList(),
                onChanged: (val) {
                  if (val == null) return;
                  setState(() {
                    _vehicleType = val;
                    if (val == VehicleType.bike || val == VehicleType.rikshaw) {
                      _hasAc = false;
                    }
                  });
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _makeModelCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'Make & Model (e.g. Toyota Corolla)',
                  labelStyle: TextStyle(color: Colors.white70),
                  border: OutlineInputBorder(),
                ),
                validator: (v) => (v == null || v.trim().length < 2) ? 'Enter make & model' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _plateCtrl,
                style: const TextStyle(color: Colors.white),
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Plate Number (e.g. LEA-2021)',
                  labelStyle: TextStyle(color: Colors.white70),
                  border: OutlineInputBorder(),
                ),
                validator: VehicleValidator.validateLicensePlate,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextFormField(
                      controller: _colorCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        labelText: 'Color',
                        labelStyle: TextStyle(color: Colors.white70),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => (v == null || v.trim().length < 2) ? 'Enter color' : null,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextFormField(
                      controller: _yearCtrl,
                      style: const TextStyle(color: Colors.white),
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Model Year',
                        labelStyle: TextStyle(color: Colors.white70),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) {
                        final y = int.tryParse((v ?? '').trim());
                        if (y == null || y < 1995 || y > DateTime.now().year + 1) {
                          return '1995-${DateTime.now().year + 1}';
                        }
                        return null;
                      },
                    ),
                  ),
                ],
              ),
              if (_vehicleType == VehicleType.car || _vehicleType == VehicleType.sevenSeater)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Air Conditioned (AC)', style: TextStyle(color: Colors.white)),
                  value: _hasAc,
                  onChanged: (v) => setState(() => _hasAc = v),
                ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _saving ? null : _save,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF10B981),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
                child: _saving
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black),
                      )
                    : Text(
                        widget.existing == null ? 'Save Vehicle' : 'Update Vehicle',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
