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

        // Collapsed by default
        expect(find.text('Drag up to see route details'), findsOneWidget);
        expect(find.text('Fare: PKR 85 • 2.5 km'), findsOneWidget);
        expect(find.text('Incoming Request • Centaurus Mall'), findsOneWidget);
        expect(find.text('Accept'), findsOneWidget);
        expect(find.text('Route Detail Item 0'), findsNothing);
        expect(reportedHeights, isNotEmpty);
        final collapsedHeight = reportedHeights.last;
        expect(collapsedHeight, lessThan(130));

        // Drag upward to expand
        await tester.drag(
          find.text('Drag up to see route details'),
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

        expect(find.text('Drag up to see route details'), findsOneWidget);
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
      await tester.tap(find.text('Drag up to see route details'));
      await tester.pumpAndSettle();
      expect(find.text('Expanded Route Details'), findsOneWidget);

      // Change resetKey -> should collapse automatically
      await tester.tap(find.text('Next Ride'));
      await tester.pumpAndSettle();
      expect(find.text('Drag up to see route details'), findsOneWidget);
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

    testWidgets('expandNonce smoothly re-expands sheet after user drags it down',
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
                        initialExpanded: true,
                        expandNonce: expandNonce,
                        dragUpCue: 'Drag up for ride details',
                        compactTitle: 'Searching • PKR 250',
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

      // Exposed by default
      expect(find.text('Incoming Driver Offer Card'), findsOneWidget);

      // User drags down to minimize
      await tester.drag(
        find.text('Drag down to collapse'),
        const Offset(0, 160),
      );
      await tester.pumpAndSettle();
      expect(find.text('Incoming Driver Offer Card'), findsNothing);
      expect(find.text('Drag up for ride details'), findsOneWidget);

      // New offer arrives -> expandNonce increments -> sheet re-expands automatically
      await tester.tap(find.text('New Offer Arrived'));
      await tester.pumpAndSettle();
      expect(find.text('Incoming Driver Offer Card'), findsOneWidget);
      expect(find.text('Drag down to collapse'), findsOneWidget);
    });
  });
}
