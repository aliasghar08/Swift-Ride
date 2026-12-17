import 'package:flutter/material.dart';

import '../../core/provider/custom_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/theme/design_tokens.dart';
import '../../core/utils/geohash_util.dart';
import '../../domain/models/demand_hotspot_model.dart';
import '../../domain/models/vehicle_type.dart';
import '../../providers/driver_provider.dart';
import '../../providers/location_provider.dart';
import '../../services/fuel_price_service.dart';
import '../common/collapsible_route_sheet.dart';
import '../common/google_map_view.dart';
import '../view_models/driver_view_model.dart';

/// Dedicated city-wide Position Radar screen for drivers (accessible both
/// Offline and Online) displaying live demand hotspots, driver competition,
/// deadhead fuel cost, and 1-tap navigation to high-opportunity zones.
class DriverDemandRadarScreen extends StatefulWidget {
  const DriverDemandRadarScreen({
    super.key,
    required this.onNavigateToHotspot,
    this.hotspotsOverride,
    this.useNativeMap = true,
  });

  final ValueChanged<DemandHotspot> onNavigateToHotspot;
  final List<DemandHotspot>? hotspotsOverride;
  final bool useNativeMap;

  @override
  State<DriverDemandRadarScreen> createState() => _DriverDemandRadarScreenState();
}

class _DriverDemandRadarScreenState extends State<DriverDemandRadarScreen> {
  bool _filterMyVehicleOnly = false;
  DemandHotspot? _selectedHotspot;
  double _petrolPricePerL = 275.0;

  @override
  void initState() {
    super.initState();
    FuelPriceService().fetchLivePrices().then((live) {
      if (mounted) {
        setState(() => _petrolPricePerL = live.petrolPricePerL);
      }
    }).catchError((_) {});
  }

  Color _colorForCompetition(String level) {
    switch (level.toUpperCase()) {
      case 'LOW':
        return AppTheme.emeraldGreen;
      case 'HIGH':
        return AppTheme.sunsetCoral;
      default:
        return Colors.amber;
    }
  }

  String _labelForCompetition(String level) {
    switch (level.toUpperCase()) {
      case 'LOW':
        return 'Low Competition';
      case 'HIGH':
        return 'Crowded';
      default:
        return 'Moderate';
    }
  }

  double _vehicleMileageKmPerL(String rawType) {
    final vType = VehicleTypeX.fromString(rawType);
    switch (vType) {
      case VehicleType.bike:
        return 44.0;
      case VehicleType.rikshaw:
        return 23.0;
      case VehicleType.sevenSeater:
        return 11.5;
      case VehicleType.car:
        return 16.0;
    }
  }

  @override
  Widget build(BuildContext context) {
    final locProv = CustomChangeNotifierProvider.of<LocationProvider>(context);
    final driverProv = CustomChangeNotifierProvider.of<DriverProvider>(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final c = AppColors.of(context);

    final lat = locProv.latitude == 0 ? 31.2681 : locProv.latitude;
    final lng = locProv.longitude == 0 ? 72.3181 : locProv.longitude;
    final footprint = CityFootprint.resolve(lat, lng);
    final driverVehicleType = driverProv.driverProfile.vehicle.type;

    final rawHotspots = widget.hotspotsOverride ??
        DriverViewModel().demandHotspots;
    // Greedy net-yield hotspot ranking (highest hourly net return first)
    final hotspots = List<DemandHotspot>.from(rawHotspots)
      ..sort((a, b) {
        double netYield(DemandHotspot h) {
          final distKm = h.distanceToKm(lat, lng);
          final deadheadFuelPkr = distKm * 12.0;
          final deadheadMin = distKm * 2.5;
          final netFare = (h.avgFarePkr * 0.98) - deadheadFuelPkr;
          return netFare / (deadheadMin + 5.0 > 1.0 ? deadheadMin + 5.0 : 1.0);
        }
        return netYield(b).compareTo(netYield(a));
      });

    final selected = _selectedHotspot ?? (hotspots.isNotEmpty ? hotspots.first : null);

    final circles = hotspots.map((h) {
      final col = _colorForCompetition(h.competitionLevel);
      return Circle(
        circleId: CircleId('radar_${h.cellId}'),
        center: LatLng(h.lat, h.lng),
        radius: h.radiusM,
        fillColor: col.withValues(alpha: 0.24),
        strokeColor: col,
        strokeWidth: selected?.cellId == h.cellId ? 3 : 1,
      );
    }).toSet();

    final markers = hotspots.map((h) {
      return Marker(
        markerId: MarkerId('radar_pin_${h.cellId}'),
        position: LatLng(h.lat, h.lng),
        infoWindow: InfoWindow(
          title: h.zoneName,
          snippet: '${h.activeRequests} reqs • ${_labelForCompetition(h.competitionLevel)}',
        ),
        onTap: () => setState(() => _selectedHotspot = h),
      );
    }).toSet();

    return Scaffold(
      backgroundColor: c.canvas,
      body: Stack(
        children: [
          if (widget.useNativeMap)
            GoogleMapView(
              key: const Key('radar_google_map_view'),
              initialCenter: LatLng(footprint.centerLat, footprint.centerLng),
              initialZoom: footprint.cameraZoom,
              mode: MapMode.navigation,
              darkMode: isDark,
              circles: circles,
              markers: markers,
            )
          else
            Container(
              key: const Key('radar_map_placeholder'),
              color: isDark ? const Color(0xFF0B1120) : const Color(0xFFE2E8F0),
            ),

          // Top City Coverage Badge + Vehicle Filter Toggle
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: SafeArea(
              bottom: false,
              child: Row(
                children: [
                  Expanded(
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: isDark ? const Color(0xF7111827) : const Color(0xFAFFFFFF),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: isDark
                              ? Colors.white.withValues(alpha: 0.14)
                              : Colors.black.withValues(alpha: 0.08),
                        ),
                      ),
                      child: Row(
                        children: [
                          const Icon(Icons.radar_rounded, color: AppTheme.accentCyan, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${footprint.name} • ${footprint.radarRadiusKm.toInt()} km Coverage',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isDark ? const Color(0xFFF8FAFC) : c.textPrimary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  ChoiceChip(
                    label: Text(
                      _filterMyVehicleOnly ? 'My Vehicle' : 'All',
                      style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700),
                    ),
                    selected: _filterMyVehicleOnly,
                    onSelected: (v) => setState(() => _filterMyVehicleOnly = v),
                  ),
                ],
              ),
            ),
          ),

          // Bottom Hotspot Inspector Card (collapsed by default)
          if (selected != null)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _buildHotspotInspectorCard(
                context: context,
                hotspot: selected,
                driverLat: lat,
                driverLng: lng,
                driverVehicleType: driverVehicleType,
                isDark: isDark,
                c: c,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildHotspotInspectorCard({
    required BuildContext context,
    required DemandHotspot hotspot,
    required double driverLat,
    required double driverLng,
    required String driverVehicleType,
    required bool isDark,
    required AppColors c,
  }) {
    final compColor = _colorForCompetition(hotspot.competitionLevel);
    final compLabel = _labelForCompetition(hotspot.competitionLevel);
    final competingCount = _filterMyVehicleOnly
        ? hotspot.competingDriversFor(driverVehicleType)
        : hotspot.competingDriversTotal;
    final vehicleLabel = _filterMyVehicleOnly
        ? VehicleTypeX.fromString(driverVehicleType).title
        : 'All';

    final distKm = hotspot.distanceToKm(driverLat, driverLng);
    final mileage = _vehicleMileageKmPerL(driverVehicleType);
    final deadheadFuelPkr = ((distKm / mileage) * _petrolPricePerL).round();
    final netFarePkr = ((hotspot.avgFarePkr * 0.98) - deadheadFuelPkr).round();

    return CollapsibleRouteSheet(
      resetKey: 'hotspot_${hotspot.cellId}',
      initialExpanded: false,
      horizontalPadding: 16,
      compactTitle: 'Hotspot Zone • ${hotspot.zoneName}',
      compactSubtitle: '$compLabel • ${distKm.toStringAsFixed(1)} km • Est. Net PKR $netFarePkr • Drag up',
      compactAction: ElevatedButton.icon(
        onPressed: () => widget.onNavigateToHotspot(hotspot),
        icon: const Icon(Icons.navigation_rounded, size: 16),
        label: const Text(
          'Navigate to Position',
          style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w800),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: AppTheme.emeraldGreen,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          minimumSize: const Size(0, 36),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      expandedChild: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  hotspot.zoneName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: isDark ? const Color(0xFFF8FAFC) : c.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: compColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: compColor.withValues(alpha: 0.5)),
                ),
                child: Text(
                  compLabel,
                  style: TextStyle(
                    color: compColor,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${hotspot.activeRequests} Requests • $competingCount Online $vehicleLabel Captains ($compLabel)',
            style: TextStyle(
              color: isDark ? const Color(0xFFCBD5E1) : c.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '${distKm.toStringAsFixed(1)} km away • -Rs $deadheadFuelPkr fuel • Est. Net PKR $netFarePkr',
            style: const TextStyle(
              color: AppTheme.emeraldGreen,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
          ElevatedButton.icon(
            onPressed: () => widget.onNavigateToHotspot(hotspot),
            icon: const Icon(Icons.navigation_rounded, size: 18),
            label: const Text(
              'Navigate to Position',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.emeraldGreen,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      ),
    );
  }
}
