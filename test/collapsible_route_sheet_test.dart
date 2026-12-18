import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:swiftride/presentation/common/collapsible_route_sheet.dart';

void main() {
  group('CollapsibleRouteSheet', () {
    testWidgets(
      'starts collapsed by default, expands on upward drag, collapses on downward drag, and reports height',
      (tester) async {
        final reportedHeights = <double>[];

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: CollapsibleRouteSheet(
                      resetKey: 'ride_1',
                      compactTitle: 'Fare: PKR 85 • 2.5 km',
                      compactSubtitle: 'Incoming Request • Centaurus Mall',
                      compactAction: ElevatedButton(
                        onPressed: () {},
                        child: const Text('Accept'),
                      ),
                      onHeightChanged: reportedHeights.add,
                      expandedChild: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List.generate(
                          12,
                          (i) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text('Route Detail Item $i'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Collapsed by default with exposed title, subtitle, chevron, and CTA
        expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
        expect(find.text('Fare: PKR 85 • 2.5 km'), findsOneWidget);
        expect(find.text('Incoming Request • Centaurus Mall'), findsOneWidget);
        expect(find.text('Accept'), findsOneWidget);
        expect(find.text('Route Detail Item 0'), findsNothing);
        expect(reportedHeights, isNotEmpty);
        final collapsedHeight = reportedHeights.last;
        expect(collapsedHeight, lessThan(100));

        // Drag upward to expand
        await tester.drag(
          find.text('Fare: PKR 85 • 2.5 km'),
          const Offset(0, -160),
        );
        await tester.pumpAndSettle();

        expect(find.text('Drag down to collapse'), findsOneWidget);
        expect(find.text('Route Detail Item 0'), findsOneWidget);
        final expandedHeight = reportedHeights.last;
        expect(expandedHeight, greaterThan(collapsedHeight));

        // Drag downward to collapse
        await tester.drag(
          find.text('Drag down to collapse'),
          const Offset(0, 160),
        );
        await tester.pumpAndSettle();

        expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
        expect(find.text('Route Detail Item 0'), findsNothing);
      },
    );

    testWidgets('resets to collapsed state when resetKey changes', (tester) async {
      String currentKey = 'ride_1';

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              return Scaffold(
                body: Stack(
                  children: [
                    Center(
                      child: ElevatedButton(
                        onPressed: () => setState(() => currentKey = 'ride_2'),
                        child: const Text('Next Ride'),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: CollapsibleRouteSheet(
                        resetKey: currentKey,
                        compactTitle: 'Fare: PKR 120',
                        expandedChild: const Text('Expanded Route Details'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tap handle to expand
      await tester.tap(find.text('Fare: PKR 120'));
      await tester.pumpAndSettle();
      expect(find.text('Expanded Route Details'), findsOneWidget);

      // Change resetKey -> should collapse automatically
      await tester.tap(find.text('Next Ride'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
      expect(find.text('Expanded Route Details'), findsNothing);
    });

    testWidgets('supports intermediate finger-tracking drag and initialExpanded',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: CollapsibleRouteSheet(
                    initialExpanded: true,
                    compactTitle: 'Car • PKR 200',
                    expandedChild: Text('Vehicle Cards Visible'),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Starts expanded when initialExpanded == true
      expect(find.text('Vehicle Cards Visible'), findsOneWidget);
      expect(find.text('Drag down to collapse'), findsOneWidget);

      // Drag down halfway and hold -> intermediate state before release
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Drag down to collapse')),
      );
      await gesture.moveBy(const Offset(0, 60));
      await tester.pump();
      expect(find.text('Vehicle Cards Visible'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('stays collapsed when background expandNonce increments',
        (tester) async {
      int expandNonce = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) {
              return Scaffold(
                body: Stack(
                  children: [
                    Center(
                      child: ElevatedButton(
                        onPressed: () => setState(() => expandNonce++),
                        child: const Text('New Offer Arrived'),
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: CollapsibleRouteSheet(
                        resetKey: 'rider_active_ride_1_requested',
                        expandNonce: expandNonce,
                        compactTitle: 'Finding Drivers • PIN 5228',
                        compactSubtitle: 'Drag up for details',
                        expandedChild: const Text('Incoming Driver Offer Card'),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Collapsed by default
      expect(find.text('Finding Drivers • PIN 5228'), findsOneWidget);
      expect(find.text('Incoming Driver Offer Card'), findsNothing);

      // Background offer arrives -> stays collapsed without obstructing the map
      await tester.tap(find.text('New Offer Arrived'));
      await tester.pumpAndSettle();
      expect(find.text('Incoming Driver Offer Card'), findsNothing);
      expect(find.byIcon(Icons.keyboard_arrow_up_rounded), findsOneWidget);
    });

    testWidgets(
      'supports full-card opaque drag from empty margin/chevron, flicks, scroll-body downward handoff, and compactAction tap',
      (tester) async {
        var accepted = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Stack(
                children: [
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: CollapsibleRouteSheet(
                      resetKey: 'drag_physics_1',
                      compactTitle: 'Bike • PKR 110',
                      compactSubtitle: '4.2 km • Aspire College',
                      compactAction: ElevatedButton(
                        onPressed: () => accepted = true,
                        child: const Text('Accept'),
                      ),
                      expandedChild: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: List.generate(
                          12,
                          (i) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text('Expanded Item $i'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Tapping compactAction fires immediately without opening the sheet
        await tester.tap(find.text('Accept'));
        await tester.pumpAndSettle();
        expect(accepted, isTrue);
        expect(find.text('Expanded Item 0'), findsNothing);

        // 2. Dragging upward from empty margin beside the drag pill opens the sheet
        final sheetBox = tester.getRect(find.byType(CollapsibleRouteSheet));
        await tester.dragFrom(
          Offset(sheetBox.left + 20, sheetBox.top + 12),
          const Offset(0, -140),
        );
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsOneWidget);

        // 3. Dragging downward from inside expanded scroll body (offset == 0) collapses it
        await tester.drag(find.text('Expanded Item 0'), const Offset(0, 180));
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsNothing);

        // 4. Short upward flick on chevron snaps open
        await tester.fling(
          find.byIcon(Icons.keyboard_arrow_up_rounded),
          const Offset(0, -80),
          600,
        );
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsOneWidget);

        // 5. Short downward flick snaps closed
        await tester.fling(
          find.text('Drag down to collapse'),
          const Offset(0, 80),
          600,
        );
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsNothing);

        // 6. Re-open, then verify horizontal swipe / sub-slop wobble does NOT collapse
        await tester.fling(
          find.byIcon(Icons.keyboard_arrow_up_rounded),
          const Offset(0, -80),
          600,
        );
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsOneWidget);

        await tester.drag(find.text('Expanded Item 0'), const Offset(48, 5));
        await tester.pumpAndSettle();
        expect(find.text('Expanded Item 0'), findsOneWidget);
      },
    );
  });
}
