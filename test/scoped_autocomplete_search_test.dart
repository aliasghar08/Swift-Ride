import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/services/map_service.dart';
import 'package:swiftride/providers/location_provider.dart';
import 'package:swiftride/services/native_map_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MapService.buildScopedSearchQuery - Proximity & City Lock Scoping', () {
    test('General query without city locks to currentCity with 15km radius', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Civil Hospital',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Civil Hospital');
      expect(scoped.scopedQuery, 'Civil Hospital, Jhang');
      expect(scoped.radiusMeters, 15000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isFalse);
      expect(scoped.targetCity, 'Jhang');
    });

    test('Query already mentioning currentCity does not duplicate city name', () {
      final scoped = MapService.buildScopedSearchQuery(
        'DHQ Hospital Jhang',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'DHQ Hospital Jhang');
      expect(scoped.scopedQuery, 'DHQ Hospital Jhang');
      expect(scoped.radiusMeters, 15000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.targetCity, 'Jhang');
    });

    test('Query mentioning external Pakistani city drops city lock and uses 50km radius', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Allied Hospital Faisalabad',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Allied Hospital Faisalabad');
      expect(scoped.scopedQuery, 'Allied Hospital Faisalabad');
      expect(scoped.radiusMeters, 50000.0);
      expect(scoped.isCityLocked, isFalse);
      expect(scoped.isAreaLocked, isFalse);
      expect(scoped.targetCity, 'faisalabad');
    });

    test('Query for MM Alam Road Lahore switches to Lahore', () {
      final scoped = MapService.buildScopedSearchQuery(
        'MM Alam Road Lahore',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'MM Alam Road Lahore');
      expect(scoped.scopedQuery, 'MM Alam Road Lahore');
      expect(scoped.radiusMeters, 50000.0);
      expect(scoped.isCityLocked, isFalse);
      expect(scoped.targetCity, 'lahore');
    });

    test('Local road named after another city (Faisalabad Road) stays in Jhang', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Faisalabad Road',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Faisalabad Road');
      expect(scoped.scopedQuery, 'Faisalabad Road, Jhang');
      expect(scoped.radiusMeters, 15000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.targetCity, 'Jhang');
    });

    test('Local road (Sargodha Rd Jhang) stays in Jhang', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Sargodha Road Jhang',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Sargodha Road Jhang');
      expect(scoped.scopedQuery, 'Sargodha Road Jhang');
      expect(scoped.radiusMeters, 15000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.targetCity, 'Jhang');
    });

    test('House/plot query ("Plot 757 A") locks to currentArea and currentCity with 3.5km radius', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 757 A',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Plot 757 A');
      expect(scoped.scopedQuery, 'Plot 757 A, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
      expect(scoped.targetCity, 'Jhang');
      expect(scoped.targetArea, 'Satellite Town');
    });

    test('House/plot query with number format ("757 A") detected as house/plot', () {
      final scoped = MapService.buildScopedSearchQuery(
        '757 A',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, '757 A');
      expect(scoped.scopedQuery, '757 A, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('General house query ("House 14") locks to neighborhood', () {
      final scoped = MapService.buildScopedSearchQuery(
        'House 14',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'House 14');
      expect(scoped.scopedQuery, 'House 14, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('House number with prefix (H.No 14) locks to immediate neighborhood', () {
      final scoped = MapService.buildScopedSearchQuery(
        'H.No 14',
        currentCity: 'Jhang',
        currentArea: 'Civil Lines',
      );

      expect(scoped.rawQuery, 'H.No 14');
      expect(scoped.scopedQuery, 'H.No 14, Civil Lines, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('House/plot query with explicit area in query ("Plot 12 Civil Lines") locks only to city with 12km radius', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 12 Civil Lines',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Plot 12 Civil Lines');
      expect(scoped.scopedQuery, 'Plot 12 Civil Lines, Jhang');
      expect(scoped.radiusMeters, 12000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isFalse);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('City abbreviation (fsd) switches to Faisalabad', () {
      final scoped = MapService.buildScopedSearchQuery(
        'D Ground fsd',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.isCityLocked, isFalse);
      expect(scoped.targetCity, 'faisalabad');
      expect(scoped.radiusMeters, 50000.0);
    });

    test('Sub-block inside Satellite Town ("757 Block A") preserves Satellite Town scoping', () {
      final scoped = MapService.buildScopedSearchQuery(
        '757 Block A',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, '757 Block A');
      expect(scoped.scopedQuery, '757 Block A, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('Street inside Satellite Town ("Plot 772 A Usmania Road") preserves Satellite Town scoping', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 772 A Usmania Road',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Plot 772 A Usmania Road');
      expect(scoped.scopedQuery, 'Plot 772 A Usmania Road, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
      expect(scoped.isHouseOrPlotQuery, isTrue);
    });

    test('Cross-neighborhood road override ("Plot 31 Faisalabad Road") stays in Jhang', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 31 Faisalabad Road',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Plot 31 Faisalabad Road');
      expect(scoped.scopedQuery, 'Plot 31 Faisalabad Road, Jhang');
      expect(scoped.radiusMeters, 12000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isFalse);
      expect(scoped.targetCity, 'Jhang');
    });

    test('Multi-word city road ("Toba Tek Singh Road") stays locked to Jhang', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Toba Tek Singh Road',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Toba Tek Singh Road');
      expect(scoped.scopedQuery, 'Toba Tek Singh Road, Jhang');
      expect(scoped.radiusMeters, 15000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.targetCity, 'Jhang');
    });

    test('Hyphenated house format ("H-14/A") locks to neighborhood', () {
      final scoped = MapService.buildScopedSearchQuery(
        'H-14/A',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'H-14/A');
      expect(scoped.scopedQuery, 'H-14/A, Satellite Town, Jhang');
      expect(scoped.radiusMeters, 3500.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.isAreaLocked, isTrue);
    });
  });

  group('LocationProvider - currentCity and currentArea Getters', () {
    test('Default fallback is Jhang when no address is set', () {
      final provider = LocationProvider();
      expect(provider.currentCity, 'Jhang');
      expect(provider.currentArea, '');
    });

    test('Pulls city and verified neighborhood from NativeGeocodedAddress', () {
      final provider = LocationProvider();
      provider.setDetailedAddressForTesting(
        const NativeGeocodedAddress(
          formattedAddress: 'Satellite Town, Jhang, Punjab, Pakistan',
          city: 'Jhang',
          neighborhood: 'Satellite Town',
          street: 'College Road',
        ),
      );

      expect(provider.currentCity, 'Jhang');
      expect(provider.currentArea, 'Satellite Town');
    });

    test('Never leaks street into currentArea when neighborhood is empty', () {
      final provider = LocationProvider();
      provider.setDetailedAddressForTesting(
        const NativeGeocodedAddress(
          formattedAddress: 'Green Belt, Jhang, Punjab, Pakistan',
          city: 'Jhang',
          neighborhood: '',
          street: 'Green Belt',
        ),
      );

      expect(provider.currentCity, 'Jhang');
      expect(provider.currentArea, '');
    });
  });

  group('MapService - GeoGuard Sanitization', () {
    test('Quarantines and replaces distant city on local coordinates', () {
      // Coordinate in Satellite Town, Jhang (lat: 31.2632, lng: 72.3518)
      // Address falsely says "Sargodha" (which is >70km away)
      final sanitized = MapService.sanitizeAddressWithGeoGuard(
        31.2632,
        72.3518,
        'Plot 757 A, Satellite Town, Sargodha',
      );

      expect(sanitized.contains('Sargodha'), isFalse);
      expect(sanitized.contains('Jhang'), isTrue);
    });

    test('Collapses generalized sub-block repetitions and strips leading Plus Code', () {
      const input = '7975+P2G, 5 Z, Satellite Town Block Z Satellite Town, Jhang';
      final sanitized = MapService.sanitizeAddressWithGeoGuard(
        31.2632,
        72.3518,
        input,
      );

      expect(sanitized, '5 Z, Satellite Town Block Z, Jhang');
    });

    test('Collapses Satellite Town Block B Satellite Town and repeated blocks', () {
      const input = 'Satellite Town Block B Satellite Town, Jhang';
      final sanitized = MapService.cleanSublocalityRepetitions(input);
      expect(sanitized, 'Satellite Town Block B, Jhang');

      const repeatedBlock = 'Plot 12, W Block Block W, Jhang';
      final cleanedBlock = MapService.cleanSublocalityRepetitions(repeatedBlock);
      expect(cleanedBlock, 'Plot 12, Block W, Jhang');
    });
  });

  group('MapService - Cross-Neighborhood Target Area Priority & Special City Tests', () {
    test('Target area extraction & widening for "Plot 12 Civil Lines"', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 12 Civil Lines',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      expect(scoped.rawQuery, 'Plot 12 Civil Lines');
      expect(scoped.scopedQuery, 'Plot 12 Civil Lines, Jhang');
      expect(scoped.radiusMeters, 12000.0);
      expect(scoped.isCityLocked, isTrue);
      expect(scoped.targetCity, 'Jhang');
      expect(scoped.targetArea?.toLowerCase(), 'civil lines');
    });

    test('Target area priority on "Plot 12 Civil Lines" ranks Civil Lines above Satellite Town', () {
      final scoped = MapService.buildScopedSearchQuery(
        'Plot 12 Civil Lines',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );

      final candidateSatellite = PlaceSuggestion(
        placeId: 'cand_st',
        mainText: 'Plot 12',
        secondaryText: 'Satellite Town Block W, Jhang',
      );

      final candidateCivilLines = PlaceSuggestion(
        placeId: 'cand_cl',
        mainText: 'Plot 12',
        secondaryText: 'Civil Lines, Jhang',
      );

      final candidates = [candidateSatellite, candidateCivilLines];
      final targetLower = scoped.targetArea!.toLowerCase();

      candidates.sort((a, b) {
        final aFull = '${a.mainText} ${a.secondaryText}'.toLowerCase();
        final bFull = '${b.mainText} ${b.secondaryText}'.toLowerCase();
        final aHasTarget = aFull.contains(targetLower);
        final bHasTarget = bFull.contains(targetLower);
        if (aHasTarget && !bHasTarget) return -1;
        if (!aHasTarget && bHasTarget) return 1;
        return 0;
      });

      expect(candidates.first.placeId, 'cand_cl');
      expect(candidates.first.secondaryText, contains('Civil Lines'));
    });

    // Special testing for Lahore
    test('Lahore Special Verification: Cross-neighborhood from Gulberg to DHA & Johar Town', () {
      // 1. From Gulberg to DHA Phase 3
      final scopedDHA = MapService.buildScopedSearchQuery(
        'House 24 DHA Phase 3',
        currentCity: 'Lahore',
        currentArea: 'Gulberg',
      );
      expect(scopedDHA.isCityLocked, isTrue);
      expect(scopedDHA.targetCity, 'Lahore');
      expect(scopedDHA.radiusMeters, 12000.0);
      expect(scopedDHA.targetArea?.toLowerCase(), 'dha phase 3');

      // 2. From Gulberg to Johar Town
      final scopedJohar = MapService.buildScopedSearchQuery(
        'Plot 10 Johar Town',
        currentCity: 'Lahore',
        currentArea: 'Gulberg',
      );
      expect(scopedJohar.isCityLocked, isTrue);
      expect(scopedJohar.targetCity, 'Lahore');
      expect(scopedJohar.radiusMeters, 12000.0);
      expect(scopedJohar.targetArea?.toLowerCase(), 'johar town');

      // 3. Local famous road in Gulberg
      final scopedMMAlam = MapService.buildScopedSearchQuery(
        'MM Alam Road',
        currentCity: 'Lahore',
        currentArea: 'Gulberg',
      );
      expect(scopedMMAlam.isCityLocked, isTrue);
      expect(scopedMMAlam.targetCity, 'Lahore');

      // 4. Local road in Lahore named after another city (Multan Road)
      final scopedMultanRoad = MapService.buildScopedSearchQuery(
        'Multan Road',
        currentCity: 'Lahore',
        currentArea: 'Gulberg',
      );
      expect(scopedMultanRoad.isCityLocked, isTrue);
      expect(scopedMultanRoad.targetCity, 'Lahore');
    });

    // Special testing for Islamabad
    test('Islamabad Special Verification: Cross-sector from F-7 to G-11 & F-7 subsector', () {
      // 1. From F-7 to G-11
      final scopedG11 = MapService.buildScopedSearchQuery(
        'Plot 8 G-11 Markaz',
        currentCity: 'Islamabad',
        currentArea: 'F-7',
      );
      expect(scopedG11.isCityLocked, isTrue);
      expect(scopedG11.targetCity, 'Islamabad');
      expect(scopedG11.radiusMeters, 12000.0);
      expect(scopedG11.targetArea?.toLowerCase(), 'g-11');

      // 2. Sub-sector within F-7 (F-7/2)
      final scopedF7Sub = MapService.buildScopedSearchQuery(
        'House 15 Street 4 F-7/2',
        currentCity: 'Islamabad',
        currentArea: 'F-7',
      );
      expect(scopedF7Sub.isCityLocked, isTrue);
      expect(scopedF7Sub.targetCity, 'Islamabad');
      expect(scopedF7Sub.isAreaLocked, isTrue);

      // 3. Commercial zone in Islamabad (Blue Area)
      final scopedBlueArea = MapService.buildScopedSearchQuery(
        'Blue Area',
        currentCity: 'Islamabad',
        currentArea: 'F-7',
      );
      expect(scopedBlueArea.isCityLocked, isTrue);
      expect(scopedBlueArea.targetCity, 'Islamabad');
    });

    test('Bounded forward geocode parser resolves unindexed ROOFTOP / RANGE_INTERPOLATED house numbers in currentCity', () {
      final service = MapService();
      final parsed = service.parseForwardGeocodeResults(
        {
          'results': [
            {
              'place_id': 'geo_house_19',
              'formatted_address': 'House 19, Usmania Road, Jhang, Pakistan',
              'geometry': {
                'location_type': 'RANGE_INTERPOLATED',
                'location': {'lat': 31.2740, 'lng': 72.3300},
              },
            },
            {
              'place_id': 'geo_far_away',
              'formatted_address': 'House 19, Usmania Road, Lahore, Pakistan',
              'geometry': {
                'location_type': 'ROOFTOP',
                'location': {'lat': 31.5204, 'lng': 74.3587},
              },
            },
          ],
        },
        near: const LatLng(31.2785, 72.3317),
      );

      expect(parsed.length, 1);
      expect(parsed.first.placeId, 'geo_house_19');
      expect(parsed.first.mainText, 'House 19');
      expect(parsed.first.secondaryText, 'Usmania Road, Jhang');
      expect(parsed.first.coordinates, isNotNull);
    });

    test('Preserves house/plot search detection and macro currentArea scoping alongside display formatter', () {
      for (final query in ['Plot 757 A', '757 A', 'House 14', 'H.No 14']) {
        final scoped = MapService.buildScopedSearchQuery(
          query,
          currentCity: 'Jhang',
          currentArea: 'Satellite Town',
        );
        expect(scoped.isHouseOrPlotQuery, isTrue, reason: 'Failed for $query');
        expect(scoped.rawQuery, query);
      }

      // Searching Block Y while standing in Satellite Town must keep macro area only
      final scopedBlockY = MapService.buildScopedSearchQuery(
        'House 8 Block Y',
        currentCity: 'Jhang',
        currentArea: 'Satellite Town',
      );
      expect(scopedBlockY.isHouseOrPlotQuery, isTrue);
      expect(scopedBlockY.rawQuery, 'House 8 Block Y');
      expect(scopedBlockY.scopedQuery.contains('A Block'), isFalse);

      expect(
        MapService.formatAddressForDisplay('House 14, Street 4, Block Y, Satellite Town, Jhang'),
        'House 14, Street 4, Y Block, Satellite Town, Jhang',
      );
    });
  });
}
