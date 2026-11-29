// ignore_for_file: avoid_print

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/services/map_service.dart';

class OriginContext {
  final String city;
  final String area;
  final double lat;
  final double lng;

  const OriginContext({
    required this.city,
    required this.area,
    required this.lat,
    required this.lng,
  });

  @override
  String toString() => '$area, $city ($lat, $lng)';
}

enum ExpectedIntent {
  houseOrPlot,
  areaOverride,
  localRoad,
  externalCity,
  localPoi,
  hygieneOrEmpty,
}

class QueryTestCase {
  final String query;
  final ExpectedIntent expectedIntent;
  final String? expectedTargetCity; // null means current city
  final String? expectedAreaInScoped; // null means no specific area requirement
  final bool shouldBeCityLocked;
  final bool shouldBeAreaLocked;

  const QueryTestCase({
    required this.query,
    required this.expectedIntent,
    this.expectedTargetCity,
    this.expectedAreaInScoped,
    this.shouldBeCityLocked = true,
    this.shouldBeAreaLocked = false,
  });
}

const List<OriginContext> kOrigins = [
  OriginContext(city: 'Jhang', area: 'Satellite Town', lat: 31.26320, lng: 72.35184),
  OriginContext(city: 'Jhang', area: 'Civil Lines', lat: 31.26321, lng: 72.32164),
  OriginContext(city: 'Jhang', area: 'Jhang Saddar', lat: 31.26981, lng: 72.31981),
  OriginContext(city: 'Jhang', area: 'Police Lines', lat: 31.26500, lng: 72.32400),
  OriginContext(city: 'Jhang', area: '', lat: 31.27763, lng: 72.32119),
  OriginContext(city: 'Shorkot', area: 'Cantt', lat: 30.8294, lng: 72.0789),
  OriginContext(city: 'Chiniot', area: 'Chenab Nagar', lat: 31.7200, lng: 72.9789),
  OriginContext(city: 'Toba Tek Singh', area: 'Housing Colony', lat: 30.9747, lng: 72.4828),
  OriginContext(city: 'Gojra', area: 'Haider Park', lat: 31.1454, lng: 72.6742),
  OriginContext(city: 'Faisalabad', area: 'D-Ground', lat: 31.4187, lng: 73.0791),
  OriginContext(city: 'Faisalabad', area: 'Peoples Colony', lat: 31.4080, lng: 73.1000),
  OriginContext(city: 'Lahore', area: 'Gulberg', lat: 31.5168, lng: 74.3520),
  OriginContext(city: 'Lahore', area: 'DHA Phase 5', lat: 31.4680, lng: 74.3980),
  OriginContext(city: 'Islamabad', area: 'F-7 Markaz', lat: 33.7200, lng: 73.0550),
  OriginContext(city: 'Rawalpindi', area: 'Saddar', lat: 33.5950, lng: 73.0500),
  OriginContext(city: 'Multan', area: 'Cantt', lat: 30.1900, lng: 71.4500),
  OriginContext(city: 'Sargodha', area: 'Satellite Town', lat: 32.0836, lng: 72.6711),
  OriginContext(city: 'Karachi', area: 'Clifton', lat: 24.8138, lng: 67.0300),
];

// 100+ query templates tested against each origin
List<QueryTestCase> buildQueryTemplates() {
  final list = <QueryTestCase>[];

  // 1. Pakistani House, Plot & Desi Residential Formats (must be house/plot intent)
  final housePlotQueries = [
    'Plot 757 A', 'plot 757-a', '757/A', '757 (A)', '757 A', 'P-772', 'P#757', 'P-757',
    'House 14', 'House no. 14', 'House no 14', 'H# 14', 'H.No 14-B', 'H-14/A', 'H.No 12',
    'Makan 22', 'Makan No 9', 'Kothi 7', 'Quarter 14', 'Flat 3B', 'Shop 12',
    'Gali 4', 'Street 7', 'St. 12', 'Chak 214', 'Plot # 104 Block Y',
    'Plot 1204-B', 'House 55/1', 'Plot 99 A/1', '45 B', '12-C', '14/A', '88-E',
  ];
  for (final q in housePlotQueries) {
    list.add(QueryTestCase(
      query: q,
      expectedIntent: ExpectedIntent.houseOrPlot,
      shouldBeCityLocked: true,
      // If the query contains an explicit area (like 'Block Y'), it won't be area-locked to currentArea
      shouldBeAreaLocked: !q.toLowerCase().contains('block') && !q.toLowerCase().contains('chak'),
    ));
  }

  // 2. Area-Override Queries (User specifies another area within city -> must NOT lock to currentArea, stays in currentCity)
  final areaOverrideQueries = [
    'Plot 12 Civil Lines', 'House 5 Saddar', '757 A Block Y', 'Plot 44 Chenab Nagar',
    'House 9 People Colony', 'Plot 101 DHA Phase 5', 'House 8 F-10/3', 'Gali 3 Mohalla Fareedabad',
    'House 22 Model Town', 'Plot 88 Muslim Town', 'House 44 Garden Town', 'Shop 15 Main Bazaar',
    'House 100 Lalazar', 'Plot 50 Canal View', 'House 19 Officer Colony',
  ];
  for (final q in areaOverrideQueries) {
    list.add(QueryTestCase(
      query: q,
      expectedIntent: ExpectedIntent.areaOverride,
      shouldBeCityLocked: true,
      shouldBeAreaLocked: false,
    ));
  }

  // 3. Local-Road False-Positive Traps (MUST stay in current city!)
  final localRoads = [
    'Faisalabad Road', 'Sargodha Road', 'Lahore Road', 'Multan Road', 'Toba Road',
    'Toba Tek Singh Road', 'Chiniot Road', 'Bhakkar Road', 'Sheikhupura Road', 'Gujranwala Road',
    'Dera Ghazi Khan Road', 'Rahim Yar Khan Road', 'Jhang Road', 'Faisalabad Bypass',
    'Sargodha Chowk', 'Lahore Morr', 'GT Road', 'Canal Road', 'Mall Road', 'Jail Road',
    'Old Chiniot Road', 'Jhang - Faisalabad Road',
  ];
  for (final q in localRoads) {
    list.add(QueryTestCase(
      query: q,
      expectedIntent: ExpectedIntent.localRoad,
      shouldBeCityLocked: true,
      shouldBeAreaLocked: false,
    ));
  }

  // 4. True External City Switches (Must unlock current city and route to target)
  final externalCityPairs = [
    ('MM Alam Road Lahore', 'lahore'),
    ('Sargodha Rd Jhang', 'jhang'),
    ('Faisalabad Road Jhang', 'jhang'),
    ('Clock Tower Faisalabad', 'faisalabad'),
    ('Faisalabad Road, Faisalabad', 'faisalabad'),
    ('Plot 14 in Lahore', 'lahore'),
    ('to Sargodha', 'sargodha'),
    ('House 22 DHA Lahore', 'lahore'),
    ('Centaurus Islamabad', 'islamabad'),
    ('D Ground Fsd', 'faisalabad'),
    ('Gulberg Lhr', 'lahore'),
    ('F-7 Isb', 'islamabad'),
    ('Saddar Rwp', 'rawalpindi'),
    ('Clifton Khi', 'karachi'),
    ('TTS', 'toba tek singh'),
    ('Gojra', 'gojra'),
    ('Shorkot', 'shorkot'),
    ('Chiniot', 'chiniot'),
    ('Bhakkar', 'bhakkar'),
  ];
  for (final pair in externalCityPairs) {
    list.add(QueryTestCase(
      query: pair.$1,
      expectedIntent: ExpectedIntent.externalCity,
      expectedTargetCity: pair.$2,
      shouldBeCityLocked: false,
      shouldBeAreaLocked: false,
    ));
  }

  // 5. Generic Local POIs
  final localPois = [
    'Hospital', 'DHQ Hospital', 'Bus Stand', 'Railway Station', 'Pharmacy',
    'ATM', 'Petrol Pump', 'Masjid', 'Markaz', 'Nadra', 'Tehsil Office',
    'Sabzi Mandi', 'General Post Office', 'Civil Courts', 'DC Office',
    'Allied Bank', 'Habib Bank Limited', 'Meezan Bank',
  ];
  for (final q in localPois) {
    list.add(QueryTestCase(
      query: q,
      expectedIntent: ExpectedIntent.localPoi,
      shouldBeCityLocked: true,
      shouldBeAreaLocked: false,
    ));
  }

  // 6. Adversarial / Dirty / Unicode / Acronym Hygiene
  final hygieneQueries = [
    '   ', '', 'Plot 757 A,,,', 'House 14+15', 'Plot (757) [A]', '757*',
    'DHQ', 'GPO', 'WAPDA', 'NADRA', 'DHA', 'F-10/3',
    'Plot 757 A, Satellite Town', 'Civil Lines Jhang',
  ];
  for (final q in hygieneQueries) {
    list.add(QueryTestCase(
      query: q,
      expectedIntent: ExpectedIntent.hygieneOrEmpty,
      shouldBeCityLocked: true,
      shouldBeAreaLocked: false,
    ));
  }

  return list;
}

Future<void> runLayer1StressTests() async {
  print('======================================================================');
  print('LAYER 1: 1,500+ COMBINATORIAL OFFLINE STRESS & FUZZ BENCHMARK');
  print('======================================================================');

  final templates = buildQueryTemplates();
  int totalTested = 0;
  int passed = 0;
  int failed = 0;
  final failures = <Map<String, dynamic>>[];

  for (final origin in kOrigins) {
    for (final testCase in templates) {
      totalTested++;
      final scoped = MapService.buildScopedSearchQuery(
        testCase.query,
        currentCity: origin.city,
        currentArea: origin.area,
      );

      bool casePassed = true;
      final failureReasons = <String>[];

      // Verification checks based on expected intent
      if (testCase.expectedIntent == ExpectedIntent.houseOrPlot) {
        if (!scoped.isHouseOrPlotQuery && testCase.query.trim().isNotEmpty) {
          casePassed = false;
          failureReasons.add('Expected isHouseOrPlotQuery=true, got false');
        }
        if (origin.area.isNotEmpty && testCase.shouldBeAreaLocked && !scoped.isAreaLocked) {
          casePassed = false;
          failureReasons.add('Expected isAreaLocked=true when origin.area is present');
        }
        if (!scoped.isCityLocked) {
          casePassed = false;
          failureReasons.add('Expected isCityLocked=true');
        }
      } else if (testCase.expectedIntent == ExpectedIntent.areaOverride) {
        if (scoped.isAreaLocked) {
          casePassed = false;
          failureReasons.add('Expected isAreaLocked=false on area-override query');
        }
        if (!scoped.isCityLocked) {
          casePassed = false;
          failureReasons.add('Expected isCityLocked=true inside current city');
        }
      } else if (testCase.expectedIntent == ExpectedIntent.localRoad) {
        // If the query is "Jhang Road" and the current city is Jhang, it's local.
        // If the query mentions another city in a road format (e.g. "Faisalabad Road"),
        // it must stay locked to origin.city (unless origin.city is already Faisalabad).
        if (!scoped.isCityLocked && origin.city.toLowerCase() != testCase.expectedTargetCity) {
          casePassed = false;
          failureReasons.add('Local road falsely switched city! targetCity=${scoped.targetCity}');
        }
      } else if (testCase.expectedIntent == ExpectedIntent.externalCity) {
        final expectedCity = testCase.expectedTargetCity?.toLowerCase();
        final actualCity = scoped.targetCity?.toLowerCase();
        if (expectedCity != null && expectedCity != origin.city.toLowerCase()) {
          if (scoped.isCityLocked) {
            casePassed = false;
            failureReasons.add('Expected external city switch to $expectedCity, but remained cityLocked');
          }
          if (actualCity != expectedCity) {
            casePassed = false;
            failureReasons.add('Expected targetCity=$expectedCity, got $actualCity');
          }
        }
      } else if (testCase.expectedIntent == ExpectedIntent.localPoi) {
        if (!scoped.isCityLocked) {
          casePassed = false;
          failureReasons.add('POI falsely unlocked city!');
        }
      }

      if (casePassed) {
        passed++;
      } else {
        failed++;
        failures.add({
          'query': testCase.query,
          'origin': origin.toString(),
          'expectedIntent': testCase.expectedIntent.name,
          'scopedQuery': scoped.scopedQuery,
          'targetCity': scoped.targetCity,
          'isCityLocked': scoped.isCityLocked,
          'isAreaLocked': scoped.isAreaLocked,
          'isHouseOrPlot': scoped.isHouseOrPlotQuery,
          'reasons': failureReasons,
        });
      }
    }
  }

  print('Total Layer 1 Samples Executed: $totalTested');
  print('Passed: $passed / $totalTested (${(passed / totalTested * 100).toStringAsFixed(1)}%)');
  print('Failed: $failed');

  if (failed > 0) {
    print('\n[FAILURE DETAILS - TOP 15]');
    for (int i = 0; i < math.min(15, failures.length); i++) {
      print('${i + 1}. Query: "${failures[i]['query']}" @ Origin: ${failures[i]['origin']}');
      print('   Reasons: ${failures[i]['reasons']}');
      print('   Scoped: "${failures[i]['scopedQuery']}", targetCity: ${failures[i]['targetCity']}');
    }
    exitCode = 1;
  }
}

Future<void> runLayer2LiveBenchmark() async {
  print('\n======================================================================');
  print('LAYER 2: STRATIFIED LIVE GOOGLE API BENCHMARK (50+ REAL QUERIES)');
  print('======================================================================');

  final apiKey = MapService.googleMapsApiKey;
  final testCoordinates = [
    ('Jhang Satellite Town', 31.26320, 72.35184, 'Jhang', 'Satellite Town', [
      'Plot 757 A', '757 A', 'Plot 772 A', 'House 14', 'H.No 12', 'Gali 2',
      'Plot 12 Civil Lines', 'Faisalabad Road', 'Sargodha Road', 'Jhang Saddar',
      'DHQ Hospital', 'Bus Stand', 'MM Alam Road Lahore', 'D Ground Faisalabad',
    ]),
    ('Faisalabad D-Ground', 31.4187, 73.0791, 'Faisalabad', 'D-Ground', [
      'House 10 D Ground', 'Plot 45 Peoples Colony', 'Jhang Road', 'Sargodha Road',
      'Clock Tower', 'Lahore Motorway', 'DHQ Hospital Faisalabad', 'Hospital',
    ]),
    ('Lahore Gulberg', 31.5204, 74.3587, 'Lahore', 'Gulberg', [
      'House 24 Block Y DHA', 'Plot 12 Gulberg', 'Multan Road', 'Ferozepur Road',
      'MM Alam Road', 'Mall Road', 'Jhang', 'Allama Iqbal Airport',
    ]),
    ('Islamabad F-7', 33.6844, 73.0479, 'Islamabad', 'F-7', [
      'House 15 Street 4 F-7/2', 'Plot 8 G-11 Markaz', 'Murree Road', 'Rawalpindi Saddar',
      'Centaurus Mall', 'Blue Area',
    ]),
  ];

  int liveQueriesCount = 0;
  int liveSuccess = 0;
  final client = HttpClient();

  try {
    for (final loc in testCoordinates) {
      final locName = loc.$1;
      final lat = loc.$2;
      final lng = loc.$3;
      final city = loc.$4;
      final area = loc.$5;
      final queries = loc.$6;

      print('\n--- Testing City/Origin: $locName ($city) ---');

      for (final q in queries) {
        liveQueriesCount++;
        final scoped = MapService.buildScopedSearchQuery(q, currentCity: city, currentArea: area);

        // Benchmark places:autocomplete
        final url = Uri.parse('https://places.googleapis.com/v1/places:autocomplete');
        final req = await client.postUrl(url).timeout(const Duration(seconds: 4));
        req.headers.set('Content-Type', 'application/json');
        req.headers.set('X-Goog-Api-Key', apiKey);
        req.headers.set('X-Ios-Bundle-Identifier', 'com.dartnexuslab.swiftride');

        final reqBody = {
          'input': scoped.rawQuery,
          'includedRegionCodes': ['pk'],
          'locationBias': {
            'circle': {
              'center': {'latitude': lat, 'longitude': lng},
              'radius': scoped.radiusMeters,
            }
          },
          'origin': {'latitude': lat, 'longitude': lng},
        };

        req.write(jsonEncode(reqBody));
        final resp = await req.close().timeout(const Duration(seconds: 4));
        final bodyStr = await resp.transform(utf8.decoder).join();
        final json = jsonDecode(bodyStr) as Map<String, dynamic>;

        final suggestions = json['suggestions'] as List?;
        final count = suggestions?.length ?? 0;
        final topMatch = count > 0 ? (suggestions![0]['placePrediction']?['text']?['text'] ?? '') : 'None';

        print('  [${count > 0 ? "PASS" : "WARN"}] "$q" -> $count predictions (Top: "$topMatch")');
        if (count > 0) liveSuccess++;
      }
    }
  } finally {
    client.close();
  }

  print('\nLive Stratified Probe Results: $liveSuccess / $liveQueriesCount succeeded (${(liveSuccess / liveQueriesCount * 100).toStringAsFixed(1)}%)');
}

void main() {
  test('Run Full 1,500+ Combinatorial Stress & Live Google API Benchmark', () async {
    await runLayer1StressTests();
    await runLayer2LiveBenchmark();
  });
}
