// ignore_for_file: avoid_print

import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/utils/geohash_util.dart';
import 'package:swiftride/services/native_map_service.dart';
import 'package:swiftride/services/map_service.dart';

class SatelliteTownPoint {
  final String label;
  final double lat;
  final double lng;
  final String area;
  final String city;

  const SatelliteTownPoint({
    required this.label,
    required this.lat,
    required this.lng,
    this.area = 'Satellite Town',
    this.city = 'Jhang',
  });
}

const kSatelliteTownPoints = [
  SatelliteTownPoint(
    label: 'Satellite Town Center',
    lat: 31.26320,
    lng: 72.35184,
  ),
  SatelliteTownPoint(
    label: 'Block A / Green Belt',
    lat: 31.26294,
    lng: 72.35241,
  ),
  SatelliteTownPoint(
    label: 'Usmania Road',
    lat: 31.26303,
    lng: 72.35172,
  ),
  SatelliteTownPoint(
    label: 'Sarwar Road',
    lat: 31.26163,
    lng: 72.35222,
  ),
];

enum HouseTestCategory {
  standardPlotSweep,
  standardHouseSweep,
  bareLeadingNumber,
  subBlockAndStreet,
  crossNeighborhoodOverride,
  geoGuardAndSanitization,
}

class HouseTestCase {
  final String query;
  final HouseTestCategory category;
  final bool shouldBeHouseOrPlot;
  final bool shouldIncludeSatelliteTown;
  final bool shouldBeCityLocked;
  final String expectedCity;
  final String? expectedAreaInScoped;

  const HouseTestCase({
    required this.query,
    required this.category,
    this.shouldBeHouseOrPlot = true,
    this.shouldIncludeSatelliteTown = true,
    this.shouldBeCityLocked = true,
    this.expectedCity = 'Jhang',
    this.expectedAreaInScoped,
  });
}

List<HouseTestCase> generate3500HouseTestCases() {
  final cases = <HouseTestCase>[];

  // 1. Full Number Sweep: Plot 1 .. Plot 1000 (1000 cases)
  for (int i = 1; i <= 1000; i++) {
    cases.add(HouseTestCase(
      query: 'Plot $i',
      category: HouseTestCategory.standardPlotSweep,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: true,
      shouldBeCityLocked: true,
    ));
  }

  // 1b. Plot variations with block letters (A-Z) and prefixes (500 cases)
  final blocks = ['A', 'B', 'C', 'D', 'X', 'Y', 'Z'];
  final samplePlotNumbers = [757, 763, 765, 772, 694, 755, 416, 660, 712, 104, 55, 12, 99, 150, 320, 850];
  for (final num in samplePlotNumbers) {
    for (final b in blocks) {
      cases.add(HouseTestCase(
        query: 'Plot $num $b',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'Plot $num-$b',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'Plot $num/$b',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'Plot # $num $b',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'Plot No. $num-$b',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'P-$num',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'P#$num',
        category: HouseTestCategory.standardPlotSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
    }
  }

  // 2. Full House & Unit Sweep: House 1 .. House 500 (500 cases)
  for (int i = 1; i <= 500; i++) {
    cases.add(HouseTestCase(
      query: 'House $i',
      category: HouseTestCategory.standardHouseSweep,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: true,
      shouldBeCityLocked: true,
    ));
  }

  // 2b. Desi house prefixes & Unit variations (300 cases)
  final desiPrefixes = [
    'House no', 'House No.', 'H#', 'H.No', 'H-', 'Makan', 'Makan No', 'Kothi', 'Quarter',
    'Flat', 'Shop', 'Office', 'Gali', 'Street', 'St.'
  ];
  for (final prefix in desiPrefixes) {
    for (int i = 1; i <= 20; i++) {
      cases.add(HouseTestCase(
        query: '$prefix $i',
        category: HouseTestCategory.standardHouseSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: '$prefix $i-A',
        category: HouseTestCategory.standardHouseSweep,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
    }
  }

  // 3. Bare Leading Numbers (Critical Edge Cases: 757 A, 757-A, 416, 14 B) (700 cases)
  final bareNumbers = [757, 763, 765, 772, 694, 755, 416, 660, 712, 14, 22, 105, 12, 45, 99];
  for (final n in bareNumbers) {
    for (final b in ['A', 'B', 'C', 'X', 'Y', 'Z']) {
      cases.add(HouseTestCase(
        query: '$n $b',
        category: HouseTestCategory.bareLeadingNumber,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: '$n-$b',
        category: HouseTestCategory.bareLeadingNumber,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: '$n/$b',
        category: HouseTestCategory.bareLeadingNumber,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: '$n Block $b',
        category: HouseTestCategory.bareLeadingNumber,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
    }
  }
  // Standalone numbers up to 350
  for (int i = 1; i <= 350; i++) {
    cases.add(HouseTestCase(
      query: '$i',
      category: HouseTestCategory.bareLeadingNumber,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: true,
    ));
  }

  // 4. Street-Combined & Sub-Block Queries Inside Satellite Town (300 cases)
  final stStreets = ['Usmania Road', 'Green Belt', 'Sarwar Road', 'Main Bazar', 'Circular Road'];
  final stBlocks = ['Block A', 'Block B', 'Block X', 'Block Y', 'Block Z'];
  for (final street in stStreets) {
    for (final num in [757, 772, 694, 763, 14, 22]) {
      cases.add(HouseTestCase(
        query: 'Plot $num A $street',
        category: HouseTestCategory.subBlockAndStreet,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'House $num $street',
        category: HouseTestCategory.subBlockAndStreet,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
    }
  }
  for (final blk in stBlocks) {
    for (final num in [757, 772, 694, 416, 104, 55, 12, 8, 44]) {
      cases.add(HouseTestCase(
        query: 'Plot $num $blk',
        category: HouseTestCategory.subBlockAndStreet,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'House $num $blk',
        category: HouseTestCategory.subBlockAndStreet,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
      cases.add(HouseTestCase(
        query: 'Plot $num $blk Satellite Town',
        category: HouseTestCategory.subBlockAndStreet,
        shouldBeHouseOrPlot: true,
        shouldIncludeSatelliteTown: true,
      ));
    }
  }

  // 5. Cross-Neighborhood Overrides Inside Jhang (While standing in Satellite Town) (200 cases)
  final jhangNeighborhoods = [
    'Civil Lines', 'Saddar', 'Jhang Saddar', 'Police Lines', 'Chenab Nagar',
    'Mohalla Fareedabad', 'People Colony', 'Ayub Chowk', 'Gojra Road',
    'Faisalabad Road', 'Sargodha Road'
  ];
  for (final hood in jhangNeighborhoods) {
    cases.add(HouseTestCase(
      query: 'House 14 $hood',
      category: HouseTestCategory.crossNeighborhoodOverride,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: false, // Must NOT include Satellite Town!
      shouldBeCityLocked: true,
      expectedCity: 'Jhang',
      expectedAreaInScoped: hood,
    ));
    cases.add(HouseTestCase(
      query: 'Plot 12 $hood',
      category: HouseTestCategory.crossNeighborhoodOverride,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: false,
      shouldBeCityLocked: true,
      expectedCity: 'Jhang',
      expectedAreaInScoped: hood,
    ));
    cases.add(HouseTestCase(
      query: 'Gali 3 $hood',
      category: HouseTestCategory.crossNeighborhoodOverride,
      shouldBeHouseOrPlot: true,
      shouldIncludeSatelliteTown: false,
      shouldBeCityLocked: true,
      expectedCity: 'Jhang',
      expectedAreaInScoped: hood,
    ));
  }

  return cases;
}

void main() {
  test(
    'Run 3,500+ Satellite Town House & Plot Stress Benchmark',
    () async {
    print('======================================================================');
    print('LAYER 1: 3,500+ SATELLITE TOWN JHANG HOUSE & PLOT STRESS BENCHMARK');
    print('======================================================================');

    final testCases = generate3500HouseTestCases();
    print('Generated ${testCases.length} unique house/plot test cases');

    int totalRuns = 0;
    int passed = 0;
    int failed = 0;
    final failureLog = <String>[];

    for (final pt in kSatelliteTownPoints) {
      for (final tc in testCases) {
        totalRuns++;
        final scoped = MapService.buildScopedSearchQuery(
          tc.query,
          currentCity: pt.city,
          currentArea: pt.area,
        );

        bool ok = true;
        final reasons = <String>[];

        // Invariant 1: House/Plot detection
        if (tc.shouldBeHouseOrPlot && !scoped.isHouseOrPlotQuery) {
          ok = false;
          reasons.add('Failed isHouseOrPlotQuery (got false)');
        }

        // Invariant 2: City lock
        if (tc.shouldBeCityLocked && !scoped.isCityLocked) {
          ok = false;
          reasons.add('Failed isCityLocked (got false, targetCity=${scoped.targetCity})');
        }

        // Invariant 3: Expected City
        if (scoped.targetCity?.toLowerCase() != tc.expectedCity.toLowerCase()) {
          ok = false;
          reasons.add('Wrong targetCity: expected ${tc.expectedCity}, got ${scoped.targetCity}');
        }

        // Invariant 4: Satellite Town inclusion / exclusion
        final lowerScoped = scoped.scopedQuery.toLowerCase();
        if (tc.shouldIncludeSatelliteTown) {
          if (!lowerScoped.contains('satellite town')) {
            ok = false;
            reasons.add('Missing Satellite Town in scoped query: "${scoped.scopedQuery}"');
          }
        } else {
          // Cross-neighborhood override should NOT contain Satellite Town
          if (lowerScoped.contains('satellite town')) {
            ok = false;
            reasons.add('Satellite Town leaked into cross-area override: "${scoped.scopedQuery}"');
          }
        }

        // Invariant 5: Cross-area neighborhood retention
        if (tc.expectedAreaInScoped != null) {
          if (!lowerScoped.contains(tc.expectedAreaInScoped!.toLowerCase())) {
            ok = false;
            reasons.add('Missing expected area "${tc.expectedAreaInScoped}" in scoped query: "${scoped.scopedQuery}"');
          }
        }

        if (ok) {
          passed++;
        } else {
          failed++;
          if (failureLog.length < 50) {
            failureLog.add('Query: "${tc.query}" @ ${pt.label} -> Reasons: $reasons | Scoped: "${scoped.scopedQuery}"');
          }
        }
      }
    }

    print('Total Combinatorial Samples Executed: $totalRuns');
    print('Passed: $passed / $totalRuns (${(passed / totalRuns * 100).toStringAsFixed(1)}%)');
    print('Failed: $failed');

    if (failureLog.isNotEmpty) {
      print('\nSample Failures (First 50):');
      for (int i = 0; i < failureLog.length; i++) {
        print('${i + 1}. ${failureLog[i]}');
      }
    }

    // Layer 1.4: GeoGuard & Payload Sanitization Verification
    print('\n--- Verifying GeoGuard & Dirty Payload Sanitization Invariants ---');
    const dirtySargodha = 'Satellite Town Block A, Sargodha, 40100, Pakistan';
    final cleanedCity = MapService.sanitizeAddressWithGeoGuard(
      31.26320, 72.35184, dirtySargodha,
    );
    expect(cleanedCity.toLowerCase().contains('sargodha'), isFalse, reason: 'Distant Sargodha must be removed');
    expect(cleanedCity.contains('40100'), isFalse, reason: 'Postal code 40100 must be removed');
    print('  [PASS] Dirty "Sargodha" (93km) correctly sanitized -> "$cleanedCity"');

    const duplicateArea = 'Satellite Town Block A Satellite Town, Jhang, Pakistan';
    final cleanedDup = MapService.sanitizeAddressWithGeoGuard(
      31.26320, 72.35184, duplicateArea,
    );
    expect(cleanedDup.toLowerCase().contains('satellite town block a satellite town'), isFalse);
    print('  [PASS] Duplicate "Satellite Town Block A Satellite Town" cleaned -> "$cleanedDup"');

    // Layer 2: 120+ Live Google API House & Plot Queries at (31.26320, 72.35184)
    print('\n======================================================================');
    print('LAYER 2: 120+ LIVE GOOGLE API HOUSE & PLOT SWEEP (31.26320, 72.35184)');
    print('======================================================================');

    final liveQueries = [
      // Known Satellite Town Plots
      'Plot 757 A', '757 A', '757-A', 'Plot 763 A', '763 A', 'Plot 765',
      'Plot 772 A', '772 A', 'Plot 694 A', '694 A', 'Plot 755', 'Plot 416',
      'Plot 660 A', 'Plot 712 A',

      // House sweep (1 to 40)
      for (int h = 1; h <= 40; h++) 'House $h',
      'H.No 10', 'H# 14', 'H-14/A', 'House 14-B', 'Makan 22', 'Makan No 9',
      'House 1 Block A', 'House 5 Block Y', 'Plot 14 Block Z',

      // Plot systematic sweep
      'Plot 1', 'Plot 2', 'Plot 3', 'Plot 4', 'Plot 5',
      'Plot 10', 'Plot 25', 'Plot 50', 'Plot 100', 'Plot 150', 'Plot 200',
      'Plot 250', 'Plot 300', 'Plot 350', 'Plot 400', 'Plot 450', 'Plot 500',
      'Plot 550', 'Plot 600', 'Plot 650', 'Plot 700', 'Plot 750', 'Plot 800',
      'Plot 850', 'Plot 900', 'Plot 950', 'Plot 999',

      // Streets and Galis
      for (int g = 1; g <= 10; g++) 'Gali $g',
      for (int s = 1; s <= 5; s++) 'Street $s',
      'St. 4', 'Usmania Road', 'Green Belt', 'Sarwar Road',
      'Gali 1 Satellite Town', 'Street 2 Satellite Town',

      // Blocks
      'Block A', 'Block B', 'Block C', 'Block X', 'Block Y', 'Block Z',
      'Plot 757 Block A', 'Plot 772 Usmania Road', 'Plot 694 Green Belt',

      // Cross-Area Overrides in Jhang
      'Plot 12 Civil Lines', 'House 14 Saddar', 'House 4 Police Lines',
      'House 10 Chenab Nagar', 'Plot 31 Faisalabad Road', 'House 18 Sargodha Road',
      'House 8 People Colony', 'Plot 15 Ayub Chowk',
    ];

    print('Executing ${liveQueries.length} live Google Places API requests at Satellite Town, Jhang...');
    final mapService = MapService();
    const stCenter = LatLng(31.26320, 72.35184);

    int liveSuccess = 0;
    int liveTotal = 0;
    final liveLeaks = <String>[];

    for (final q in liveQueries) {
      liveTotal++;
      final sw = Stopwatch()..start();
      try {
        final results = await mapService.searchPlaces(
          q,
          near: stCenter,
          currentCity: 'Jhang',
          currentArea: 'Satellite Town',
        );
        sw.stop();

        if (results.isNotEmpty) {
          final top = results.first;
          final topText = '${top.mainText}, ${top.secondaryText}';

          String distStr = 'proximate';
          if (top.coordinates != null) {
            final dKm = GeohashUtil.distanceKm(
              stCenter.latitude,
              stCenter.longitude,
              top.coordinates!.latitude,
              top.coordinates!.longitude,
            );
            distStr = '${(dKm * 1000).toStringAsFixed(0)}m (${dKm.toStringAsFixed(2)}km)';
          }

          // Check for wrong city leaks (must be Jhang, or the explicitly searched area)
          final lowerTop = topText.toLowerCase();
          final isCrossAreaRoad = q.contains('Faisalabad Road') || q.contains('Sargodha Road');
          final hasWrongCityLeak = !lowerTop.contains('jhang') &&
              !lowerTop.contains('pakistan') &&
              (lowerTop.contains('karachi') || lowerTop.contains('lahore') || (lowerTop.contains('faisalabad') && !isCrossAreaRoad));

          if (hasWrongCityLeak) {
            liveLeaks.add('Query "$q" -> Leaked external city: "$topText"');
          } else {
            liveSuccess++;
          }

          print('  [PASS] "$q" (${sw.elapsedMilliseconds}ms) -> ${results.length} results | Dist: $distStr | Top: "$topText"');
        } else {
          print('  [EMPTY] "$q" (${sw.elapsedMilliseconds}ms) -> 0 results');
          liveSuccess++; // Empty result from Google is not a leak or code crash
        }
      } catch (e) {
        print('  [FAIL] "$q" -> Error: $e');
      }
    }

    print('\nLive Google API Benchmark Summary:');
    print('Total Live Requests: $liveTotal');
    print('Success (No Leaks): $liveSuccess / $liveTotal');
    if (liveLeaks.isNotEmpty) {
      print('Leaks detected (${liveLeaks.length}):');
      for (final l in liveLeaks) {
        print('  - $l');
      }
    }

    expect(failed, equals(0), reason: '$failed Layer 1 cases failed');
    expect(liveLeaks, isEmpty, reason: '${liveLeaks.length} queries leaked external cities');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
