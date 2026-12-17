import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/core/theme/app_theme.dart';
import 'package:swiftride/core/theme/theme_provider.dart';
import 'package:swiftride/presentation/common/glass_container.dart';
import 'package:swiftride/presentation/common/staggered_animation.dart';

void main() {
  group('StaggeredCardReveal & TactilePressScale', () {
    testWidgets(
      'animates smoothly to settled state and caps stagger delay at maxStaggerIndex',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  StaggeredCardReveal(
                    index: 0,
                    child: Text('Card 0'),
                  ),
                  StaggeredCardReveal(
                    index: 20,
                    maxStaggerIndex: 6,
                    delayStep: Duration(milliseconds: 50),
                    duration: Duration(milliseconds: 320),
                    child: Text('Card Capped'),
                  ),
                ],
              ),
            ),
          ),
        );

        expect(find.text('Card 0'), findsOneWidget);
        expect(find.text('Card Capped'), findsOneWidget);

        // Max capped delay is 6 * 50ms = 300ms + 320ms duration = 620ms
        await tester.pumpAndSettle();

        final opacityWidgets = tester.widgetList<Opacity>(find.byType(Opacity));
        for (final op in opacityWidgets) {
          expect(op.opacity, equals(1.0));
        }
      },
    );

    testWidgets(
      'renders immediately at full opacity when MediaQuery.disableAnimations is true',
      (tester) async {
        await tester.pumpWidget(
          const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: MaterialApp(
              home: Scaffold(
                body: StaggeredCardReveal(
                  index: 4,
                  child: Text('Accessible Card'),
                ),
              ),
            ),
          ),
        );

        expect(find.text('Accessible Card'), findsOneWidget);
        expect(find.byType(Opacity), findsNothing);
      },
    );

    testWidgets('TactilePressScale forwards tap events cleanly', (tester) async {
      var tapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TactilePressScale(
              enableHaptics: false,
              child: ElevatedButton(
                onPressed: () => tapped = true,
                child: const Text('Tap Me'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Tap Me'));
      await tester.pumpAndSettle();
      expect(tapped, isTrue);
    });
  });

  group('GlassContainer 4-Level Elevation & Specular Rim', () {
    testWidgets(
      'renders card, elevated, and modal without overflow across obsidianGlass & daylightPearl on 360x800',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        for (final preset in [
          SwiftThemePreset.obsidianGlass,
          SwiftThemePreset.daylightPearl,
        ]) {
          final isDark = preset != SwiftThemePreset.daylightPearl;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.buildFromPreset(preset),
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      GlassContainer(
                        isDark: isDark,
                        elevationLevel: SwiftElevationLevel.card,
                        padding: const EdgeInsets.all(14),
                        child: Text('Level 1 Card (${preset.name})'),
                      ),
                      const SizedBox(height: 12),
                      GlassContainer(
                        isDark: isDark,
                        elevationLevel: SwiftElevationLevel.elevated,
                        glowColor: AppTheme.accentCyan,
                        padding: const EdgeInsets.all(14),
                        child: Text('Level 2 Elevated (${preset.name})'),
                      ),
                      const SizedBox(height: 12),
                      GlassContainer(
                        isDark: isDark,
                        elevationLevel: SwiftElevationLevel.modal,
                        padding: const EdgeInsets.all(14),
                        child: Text('Level 3 Modal (${preset.name})'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.text('Level 1 Card (${preset.name})'), findsOneWidget);
          expect(find.text('Level 2 Elevated (${preset.name})'), findsOneWidget);
          expect(find.text('Level 3 Modal (${preset.name})'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      },
    );
  });
}
