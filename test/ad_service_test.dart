import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:swiftride/presentation/common/ad_banner_widget.dart';
import 'package:swiftride/presentation/common/native_ad_card_widget.dart';
import 'package:swiftride/services/ad_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AdService Unit Tests', () {
    test('AdService singleton returns valid test ad unit IDs', () {
      final service = AdService.instance;
      expect(service.bannerAdUnitId, isNotEmpty);
      expect(service.bannerAdUnitId, contains('ca-app-pub-3940256099942544/'));

      expect(service.interstitialAdUnitId, isNotEmpty);
      expect(service.interstitialAdUnitId, contains('ca-app-pub-3940256099942544/'));

      expect(service.nativeAdUnitId, isNotEmpty);
      expect(service.nativeAdUnitId, contains('ca-app-pub-3940256099942544/'));

      expect(AdService.liveAndroidBannerId, 'ca-app-pub-9402443776639153/2568735153');
      expect(AdService.liveAndroidInterstitialId, 'ca-app-pub-9402443776639153/3739839885');
      expect(AdService.liveAndroidNativeId, 'ca-app-pub-9402443776639153/2980008128');
    });

    test('AdService ensureInitialized completes without throwing', () async {
      final service = AdService.instance;
      await expectLater(service.ensureInitialized(), completes);
    });

    test('showPostRideInterstitial invokes onDismissed safely when no ad is loaded', () {
      var dismissed = false;
      AdService.instance.showPostRideInterstitial(onDismissed: () {
        dismissed = true;
      });
      expect(dismissed, isTrue);
    });

    testWidgets('AdBannerWidget renders safely in test environment without crashing', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: AdBannerWidget(),
            ),
          ),
        ),
      );

      // In test harness, banner degrades gracefully to SizedBox.shrink() or uninitialized state
      expect(find.byType(AdBannerWidget), findsOneWidget);
    });

    testWidgets('NativeAdCardWidget renders safely in test environment without crashing', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: NativeAdCardWidget(templateType: TemplateType.small),
            ),
          ),
        ),
      );

      expect(find.byType(NativeAdCardWidget), findsOneWidget);
    });

    testWidgets('NativeAdCardWidget supports TemplateType.medium safely in test environment', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: NativeAdCardWidget(templateType: TemplateType.medium),
            ),
          ),
        ),
      );

      expect(find.byType(NativeAdCardWidget), findsOneWidget);
    });

    test('Native ad prewarm cache and GPU-friendly options behave safely', () async {
      final service = AdService.instance;
      expect(service.prewarmedNativeAd, isNull);
      expect(service.consumePrewarmedNativeAd(), isNull);
      await expectLater(service.prewarmNativeAd(), completes);

      final opts = AdService.defaultNativeAdOptions;
      expect(opts.videoOptions?.startMuted, isTrue);
      expect(opts.videoOptions?.clickToExpandRequested, isTrue);

      final darkSmall = AdService.buildNativeTemplateStyle(
        templateType: TemplateType.small,
        isDark: true,
      );
      expect(darkSmall.templateType, TemplateType.small);
      expect(darkSmall.mainBackgroundColor, const Color(0xFF141B2D));

      final lightMedium = AdService.buildNativeTemplateStyle(
        templateType: TemplateType.medium,
        isDark: false,
      );
      expect(lightMedium.templateType, TemplateType.medium);
      expect(lightMedium.mainBackgroundColor, Colors.white);
    });
  });
}
