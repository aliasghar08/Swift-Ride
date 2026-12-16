class GeoBoundingBox {
  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;

  const GeoBoundingBox({
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
  });

  bool contains(double lat, double lng) =>
      lat >= minLat && lat <= maxLat && lng >= minLng && lng <= maxLng;
}

class RegionConfig {
  final String isoCode;
  final String name;
  final String flagEmoji;
  final String dialCode;
  final String phoneExample;
  final bool stripTrunkZero;
  final List<GeoBoundingBox> boundingBoxes;
  final List<String> timezones;
  final String currencyCode;
  final String currencySymbol;
  final double pkrConversionRate;
  final double fareRoundStep;
  final List<int> banknoteDenominations;
  final bool supportsAutoRickshaw;
  final bool supportsPakistaniWallets;
  final String defaultVoiceLocale;

  const RegionConfig({
    required this.isoCode,
    required this.name,
    required this.flagEmoji,
    required this.dialCode,
    required this.phoneExample,
    required this.stripTrunkZero,
    required this.boundingBoxes,
    required this.timezones,
    required this.currencyCode,
    required this.currencySymbol,
    required this.pkrConversionRate,
    required this.fareRoundStep,
    required this.banknoteDenominations,
    required this.supportsAutoRickshaw,
    required this.supportsPakistaniWallets,
    this.defaultVoiceLocale = 'en-US',
  });

  bool get isPakistan => isoCode == 'PK';

  double convertFromPkr(double pkrAmount) {
    final raw = pkrAmount * pkrConversionRate;
    if (fareRoundStep <= 0) return raw;
    return (raw / fareRoundStep).round() * fareRoundStep;
  }
}

class GlobalRegionRegistry {
  GlobalRegionRegistry._();

  static const double fallbackLat = 31.2785;
  static const double fallbackLng = 72.3317;
  static const String fallbackCity = 'Jhang';

  static const RegionConfig fallbackRegion = RegionConfig(
    isoCode: 'PK',
    name: 'Pakistan',
    flagEmoji: '🇵🇰',
    dialCode: '+92',
    phoneExample: '3XX XXXXXXX',
    stripTrunkZero: true,
    boundingBoxes: [
      GeoBoundingBox(minLat: 23.6, maxLat: 37.1, minLng: 60.8, maxLng: 75.4),
      GeoBoundingBox(minLat: 34.5, maxLat: 37.1, minLng: 74.0, maxLng: 77.6),
    ],
    timezones: ['Asia/Karachi'],
    currencyCode: 'PKR',
    currencySymbol: 'PKR',
    pkrConversionRate: 1.0,
    fareRoundStep: 10.0,
    banknoteDenominations: [100, 500, 1000, 5000],
    supportsAutoRickshaw: true,
    supportsPakistaniWallets: true,
    defaultVoiceLocale: 'ur-PK',
  );

  static const List<RegionConfig> regions = [
    fallbackRegion,
    RegionConfig(
      isoCode: 'AE',
      name: 'United Arab Emirates',
      flagEmoji: '🇦🇪',
      dialCode: '+971',
      phoneExample: '50 XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 22.6, maxLat: 26.1, minLng: 51.5, maxLng: 56.4),
      ],
      timezones: ['Asia/Dubai'],
      currencyCode: 'AED',
      currencySymbol: 'AED',
      pkrConversionRate: 0.0132,
      fareRoundStep: 1.0,
      banknoteDenominations: [10, 20, 50, 100],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'SA',
      name: 'Saudi Arabia',
      flagEmoji: '🇸🇦',
      dialCode: '+966',
      phoneExample: '5X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 16.3, maxLat: 32.2, minLng: 34.5, maxLng: 55.7),
      ],
      timezones: ['Asia/Riyadh'],
      currencyCode: 'SAR',
      currencySymbol: 'SAR',
      pkrConversionRate: 0.0135,
      fareRoundStep: 1.0,
      banknoteDenominations: [10, 20, 50, 100],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'QA',
      name: 'Qatar',
      flagEmoji: '🇶🇦',
      dialCode: '+974',
      phoneExample: '3XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 24.4, maxLat: 26.2, minLng: 50.7, maxLng: 51.7),
      ],
      timezones: ['Asia/Qatar'],
      currencyCode: 'QAR',
      currencySymbol: 'QAR',
      pkrConversionRate: 0.0131,
      fareRoundStep: 1.0,
      banknoteDenominations: [10, 50, 100, 200],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'KW',
      name: 'Kuwait',
      flagEmoji: '🇰🇼',
      dialCode: '+965',
      phoneExample: '5XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 28.5, maxLat: 30.1, minLng: 46.5, maxLng: 48.5),
      ],
      timezones: ['Asia/Kuwait'],
      currencyCode: 'KWD',
      currencySymbol: 'KWD',
      pkrConversionRate: 0.0011,
      fareRoundStep: 0.5,
      banknoteDenominations: [1, 5, 10, 20],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'OM',
      name: 'Oman',
      flagEmoji: '🇴🇲',
      dialCode: '+968',
      phoneExample: '9XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 16.6, maxLat: 26.4, minLng: 51.9, maxLng: 59.9),
      ],
      timezones: ['Asia/Muscat'],
      currencyCode: 'OMR',
      currencySymbol: 'OMR',
      pkrConversionRate: 0.00138,
      fareRoundStep: 0.5,
      banknoteDenominations: [1, 5, 10, 20],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'BH',
      name: 'Bahrain',
      flagEmoji: '🇧🇭',
      dialCode: '+973',
      phoneExample: '3XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 25.8, maxLat: 26.3, minLng: 50.4, maxLng: 50.8),
      ],
      timezones: ['Asia/Bahrain'],
      currencyCode: 'BHD',
      currencySymbol: 'BHD',
      pkrConversionRate: 0.00135,
      fareRoundStep: 0.5,
      banknoteDenominations: [1, 5, 10, 20],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'GB',
      name: 'United Kingdom',
      flagEmoji: '🇬🇧',
      dialCode: '+44',
      phoneExample: '7XXX XXXXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 49.9, maxLat: 60.9, minLng: -8.6, maxLng: 1.8),
      ],
      timezones: ['Europe/London'],
      currencyCode: 'GBP',
      currencySymbol: '£',
      pkrConversionRate: 0.00285,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'US',
      name: 'United States',
      flagEmoji: '🇺🇸',
      dialCode: '+1',
      phoneExample: 'XXX XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 24.5, maxLat: 49.4, minLng: -125.0, maxLng: -66.9),
      ],
      timezones: [
        'America/New_York',
        'America/Chicago',
        'America/Denver',
        'America/Los_Angeles',
        'America/Phoenix',
        'America/Anchorage',
        'Pacific/Honolulu',
      ],
      currencyCode: 'USD',
      currencySymbol: r'$',
      pkrConversionRate: 0.0036,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'CA',
      name: 'Canada',
      flagEmoji: '🇨🇦',
      dialCode: '+1',
      phoneExample: 'XXX XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 49.4, maxLat: 83.1, minLng: -141.0, maxLng: -52.6),
      ],
      timezones: ['America/Toronto', 'America/Vancouver', 'America/Edmonton', 'America/Winnipeg'],
      currencyCode: 'CAD',
      currencySymbol: r'C$',
      pkrConversionRate: 0.0049,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'IN',
      name: 'India',
      flagEmoji: '🇮🇳',
      dialCode: '+91',
      phoneExample: '9XXXX XXXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 6.7, maxLat: 35.5, minLng: 68.1, maxLng: 97.4),
      ],
      timezones: ['Asia/Kolkata', 'Asia/Calcutta'],
      currencyCode: 'INR',
      currencySymbol: '₹',
      pkrConversionRate: 0.30,
      fareRoundStep: 5.0,
      banknoteDenominations: [50, 100, 200, 500],
      supportsAutoRickshaw: true,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'BD',
      name: 'Bangladesh',
      flagEmoji: '🇧🇩',
      dialCode: '+880',
      phoneExample: '1XXX XXXXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 20.7, maxLat: 26.6, minLng: 88.0, maxLng: 92.7),
      ],
      timezones: ['Asia/Dhaka'],
      currencyCode: 'BDT',
      currencySymbol: '৳',
      pkrConversionRate: 0.43,
      fareRoundStep: 10.0,
      banknoteDenominations: [50, 100, 500, 1000],
      supportsAutoRickshaw: true,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'LK',
      name: 'Sri Lanka',
      flagEmoji: '🇱🇰',
      dialCode: '+94',
      phoneExample: '7X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 5.9, maxLat: 9.9, minLng: 79.5, maxLng: 81.9),
      ],
      timezones: ['Asia/Colombo'],
      currencyCode: 'LKR',
      currencySymbol: 'LKR',
      pkrConversionRate: 1.06,
      fareRoundStep: 10.0,
      banknoteDenominations: [100, 500, 1000, 5000],
      supportsAutoRickshaw: true,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'TR',
      name: 'Turkey',
      flagEmoji: '🇹🇷',
      dialCode: '+90',
      phoneExample: '5XX XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 35.8, maxLat: 42.1, minLng: 25.7, maxLng: 44.8),
      ],
      timezones: ['Europe/Istanbul'],
      currencyCode: 'TRY',
      currencySymbol: '₺',
      pkrConversionRate: 0.125,
      fareRoundStep: 5.0,
      banknoteDenominations: [20, 50, 100, 200],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'MY',
      name: 'Malaysia',
      flagEmoji: '🇲🇾',
      dialCode: '+60',
      phoneExample: '1X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 0.8, maxLat: 7.4, minLng: 99.6, maxLng: 119.3),
      ],
      timezones: ['Asia/Kuala_Lumpur'],
      currencyCode: 'MYR',
      currencySymbol: 'RM',
      pkrConversionRate: 0.016,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'SG',
      name: 'Singapore',
      flagEmoji: '🇸🇬',
      dialCode: '+65',
      phoneExample: '8XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 1.15, maxLat: 1.48, minLng: 103.6, maxLng: 104.1),
      ],
      timezones: ['Asia/Singapore'],
      currencyCode: 'SGD',
      currencySymbol: r'S$',
      pkrConversionRate: 0.0048,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'AU',
      name: 'Australia',
      flagEmoji: '🇦🇺',
      dialCode: '+61',
      phoneExample: '4XX XXX XXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: -43.7, maxLat: -10.5, minLng: 113.0, maxLng: 153.7),
      ],
      timezones: ['Australia/Sydney', 'Australia/Melbourne', 'Australia/Brisbane', 'Australia/Perth'],
      currencyCode: 'AUD',
      currencySymbol: r'A$',
      pkrConversionRate: 0.0055,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'DE',
      name: 'Germany',
      flagEmoji: '🇩🇪',
      dialCode: '+49',
      phoneExample: '15X XXXXXXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 47.2, maxLat: 55.1, minLng: 5.8, maxLng: 15.1),
      ],
      timezones: ['Europe/Berlin'],
      currencyCode: 'EUR',
      currencySymbol: '€',
      pkrConversionRate: 0.0033,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'FR',
      name: 'France',
      flagEmoji: '🇫🇷',
      dialCode: '+33',
      phoneExample: '6 XX XX XX XX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 41.3, maxLat: 51.1, minLng: -5.2, maxLng: 9.6),
      ],
      timezones: ['Europe/Paris'],
      currencyCode: 'EUR',
      currencySymbol: '€',
      pkrConversionRate: 0.0033,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'NL',
      name: 'Netherlands',
      flagEmoji: '🇳🇱',
      dialCode: '+31',
      phoneExample: '6 XXXXXXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 50.7, maxLat: 53.6, minLng: 3.3, maxLng: 7.3),
      ],
      timezones: ['Europe/Amsterdam'],
      currencyCode: 'EUR',
      currencySymbol: '€',
      pkrConversionRate: 0.0033,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'ES',
      name: 'Spain',
      flagEmoji: '🇪🇸',
      dialCode: '+34',
      phoneExample: '6XX XXX XXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 36.0, maxLat: 43.8, minLng: -9.3, maxLng: 3.4),
      ],
      timezones: ['Europe/Madrid'],
      currencyCode: 'EUR',
      currencySymbol: '€',
      pkrConversionRate: 0.0033,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'IT',
      name: 'Italy',
      flagEmoji: '🇮🇹',
      dialCode: '+39',
      phoneExample: '3XX XXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 36.6, maxLat: 47.1, minLng: 6.6, maxLng: 18.6),
      ],
      timezones: ['Europe/Rome'],
      currencyCode: 'EUR',
      currencySymbol: '€',
      pkrConversionRate: 0.0033,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'JP',
      name: 'Japan',
      flagEmoji: '🇯🇵',
      dialCode: '+81',
      phoneExample: '90 XXXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 24.0, maxLat: 45.6, minLng: 122.9, maxLng: 153.9),
      ],
      timezones: ['Asia/Tokyo'],
      currencyCode: 'JPY',
      currencySymbol: '¥',
      pkrConversionRate: 0.54,
      fareRoundStep: 50.0,
      banknoteDenominations: [1000, 2000, 5000, 10000],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'KR',
      name: 'South Korea',
      flagEmoji: '🇰🇷',
      dialCode: '+82',
      phoneExample: '10 XXXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 33.1, maxLat: 38.6, minLng: 124.6, maxLng: 131.9),
      ],
      timezones: ['Asia/Seoul'],
      currencyCode: 'KRW',
      currencySymbol: '₩',
      pkrConversionRate: 4.9,
      fareRoundStep: 100.0,
      banknoteDenominations: [1000, 5000, 10000, 50000],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'ZA',
      name: 'South Africa',
      flagEmoji: '🇿🇦',
      dialCode: '+27',
      phoneExample: '7X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: -34.9, maxLat: -22.1, minLng: 16.4, maxLng: 32.9),
      ],
      timezones: ['Africa/Johannesburg'],
      currencyCode: 'ZAR',
      currencySymbol: 'R',
      pkrConversionRate: 0.064,
      fareRoundStep: 5.0,
      banknoteDenominations: [20, 50, 100, 200],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'NG',
      name: 'Nigeria',
      flagEmoji: '🇳🇬',
      dialCode: '+234',
      phoneExample: '80X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 4.2, maxLat: 13.9, minLng: 2.6, maxLng: 14.7),
      ],
      timezones: ['Africa/Lagos'],
      currencyCode: 'NGN',
      currencySymbol: '₦',
      pkrConversionRate: 5.6,
      fareRoundStep: 100.0,
      banknoteDenominations: [200, 500, 1000, 2000],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'EG',
      name: 'Egypt',
      flagEmoji: '🇪🇬',
      dialCode: '+20',
      phoneExample: '10X XXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: 22.0, maxLat: 31.7, minLng: 24.7, maxLng: 36.9),
      ],
      timezones: ['Africa/Cairo'],
      currencyCode: 'EGP',
      currencySymbol: 'E£',
      pkrConversionRate: 0.175,
      fareRoundStep: 5.0,
      banknoteDenominations: [20, 50, 100, 200],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'KE',
      name: 'Kenya',
      flagEmoji: '🇰🇪',
      dialCode: '+254',
      phoneExample: '7XX XXX XXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: -4.7, maxLat: 5.1, minLng: 33.9, maxLng: 41.9),
      ],
      timezones: ['Africa/Nairobi'],
      currencyCode: 'KES',
      currencySymbol: 'KSh',
      pkrConversionRate: 0.46,
      fareRoundStep: 10.0,
      banknoteDenominations: [50, 100, 200, 500],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'BR',
      name: 'Brazil',
      flagEmoji: '🇧🇷',
      dialCode: '+55',
      phoneExample: '11 9XXXX XXXX',
      stripTrunkZero: true,
      boundingBoxes: [
        GeoBoundingBox(minLat: -33.8, maxLat: 5.3, minLng: -74.0, maxLng: -34.7),
      ],
      timezones: ['America/Sao_Paulo'],
      currencyCode: 'BRL',
      currencySymbol: r'R$',
      pkrConversionRate: 0.020,
      fareRoundStep: 1.0,
      banknoteDenominations: [5, 10, 20, 50],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
    RegionConfig(
      isoCode: 'MX',
      name: 'Mexico',
      flagEmoji: '🇲🇽',
      dialCode: '+52',
      phoneExample: '55 XXXX XXXX',
      stripTrunkZero: false,
      boundingBoxes: [
        GeoBoundingBox(minLat: 14.5, maxLat: 32.7, minLng: -117.2, maxLng: -86.7),
      ],
      timezones: ['America/Mexico_City'],
      currencyCode: 'MXN',
      currencySymbol: r'MX$',
      pkrConversionRate: 0.072,
      fareRoundStep: 5.0,
      banknoteDenominations: [20, 50, 100, 200],
      supportsAutoRickshaw: false,
      supportsPakistaniWallets: false,
    ),
  ];

  static RegionConfig? resolveFromIso(String? iso) {
    final clean = iso?.trim().toUpperCase();
    if (clean == null || clean.isEmpty) return null;
    for (final r in regions) {
      if (r.isoCode == clean) return r;
    }
    return null;
  }

  static RegionConfig? resolveFromTimezone(String? timeZoneId) {
    final clean = timeZoneId?.trim();
    if (clean == null || clean.isEmpty) return null;
    for (final r in regions) {
      if (r.timezones.contains(clean)) return r;
    }
    return null;
  }

  static RegionConfig? resolveFromCoordinates(double lat, double lng) {
    if (!lat.isFinite || !lng.isFinite || (lat == 0 && lng == 0)) return null;
    for (final r in regions) {
      for (final box in r.boundingBoxes) {
        if (box.contains(lat, lng)) return r;
      }
    }
    return null;
  }

  static RegionConfig resolveFromCoordinatesOrFallback(double lat, double lng) =>
      resolveFromCoordinates(lat, lng) ?? fallbackRegion;

  static RegionConfig? resolveFromDialCode(String? dialCode) {
    final clean = dialCode?.trim();
    if (clean == null || clean.isEmpty) return null;
    for (final r in regions) {
      if (r.dialCode == clean) return r;
    }
    return null;
  }

  static String formatCurrency(double amount, RegionConfig region) {
    final rounded = region.fareRoundStep >= 1.0
        ? amount.round().toString()
        : amount.toStringAsFixed(2);
    return '${region.currencySymbol} $rounded';
  }
}
