import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/provider/custom_provider.dart';
import 'package:swiftride/presentation/common/adaptive_ask_ai_button.dart';
import 'package:swiftride/presentation/common/mode_app_bar.dart';
import 'package:swiftride/providers/auth_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AdaptiveAskAiButton.dockedInHeaderNotifier.value = false;
  });

  group('AdaptiveAskAiButton Automatic Positioning & Morphing Tests', () {
    testWidgets('Renders full floating pill on idle map (gap >= 220)',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                AdaptiveAskAiButton(
                  screenHeight: 840,
                  topHeaderHeight: 120,
                  bottomCardHeight: 140,
                  bottomAdInset: 50,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('adaptive_ask_ai_full_pill')), findsOneWidget);
      expect(find.text('Ask AI'), findsOneWidget);
      expect(
        find.byKey(const Key('adaptive_ask_ai_compact_icon')),
        findsNothing,
      );
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isFalse);
    });

    testWidgets(
        'Shrinks to 38dp compact circular icon when fare sheet expands (120 <= gap < 220)',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                AdaptiveAskAiButton(
                  screenHeight: 840,
                  topHeaderHeight: 140,
                  bottomCardHeight: 460,
                  bottomAdInset: 50,
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byKey(const Key('adaptive_ask_ai_compact_icon')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('adaptive_ask_ai_full_pill')), findsNothing);
      expect(find.text('Ask AI'), findsNothing);
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isFalse);
    });

    testWidgets(
        'Docks into ModeAppBar when pinning, navigating, keyboard open, or gap < 120',
        (tester) async {
      final authProv = AuthProvider();

      Widget buildHost({
        bool isPinning = false,
        bool isNavigating = false,
        double keyboardInset = 0,
        double bottomCardHeight = 140,
      }) {
        return CustomChangeNotifierProvider<AuthProvider>(
          notifier: authProv,
          child: MaterialApp(
            home: Scaffold(
              appBar: const ModeAppBar(title: 'SwiftRide'),
              body: Stack(
                children: [
                  AdaptiveAskAiButton(
                    screenHeight: 840,
                    topHeaderHeight: 120,
                    bottomCardHeight: bottomCardHeight,
                    bottomAdInset: 50,
                    keyboardInset: keyboardInset,
                    isPinningOnMap: isPinning,
                    isNavigating: isNavigating,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        );
      }

      // 1. Choose on Map pinning active
      await tester.pumpWidget(buildHost(isPinning: true));
      await tester.pump(const Duration(milliseconds: 300));
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isTrue);
      expect(
        find.byKey(const Key('mode_app_bar_docked_ask_ai')),
        findsOneWidget,
      );

      // 2. Active navigation
      await tester.pumpWidget(buildHost(isNavigating: true));
      await tester.pump(const Duration(milliseconds: 300));
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isTrue);
      expect(
        find.byKey(const Key('mode_app_bar_docked_ask_ai')),
        findsOneWidget,
      );

      // 3. Soft keyboard open
      await tester.pumpWidget(buildHost(keyboardInset: 260));
      await tester.pump(const Duration(milliseconds: 300));
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isTrue);
      expect(
        find.byKey(const Key('mode_app_bar_docked_ask_ai')),
        findsOneWidget,
      );

      // 4. Returns to floating pill once overlay closes
      await tester.pumpWidget(buildHost());
      await tester.pump(const Duration(milliseconds: 300));
      expect(AdaptiveAskAiButton.dockedInHeaderNotifier.value, isFalse);
      expect(
        find.byKey(const Key('mode_app_bar_docked_ask_ai')),
        findsNothing,
      );
      expect(find.byKey(const Key('adaptive_ask_ai_full_pill')), findsOneWidget);

      authProv.dispose();
    });

    testWidgets('MeasureSize reports rendered child height changes',
        (tester) async {
      Size? measured;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MeasureSize(
              onChange: (size) => measured = size,
              child: const SizedBox(width: 200, height: 135),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(measured, const Size(200, 135));
    });
  });
}
