import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';

import 'fake_controller.dart';
import 'user_flows_test.dart' show enter, openApp, reveal, tab;

Trip gapTrip(String id, {int count = 200, int day = 14}) {
  final start = DateTime(2026, 11, day, 8).toUtc();
  return sampleTrip(
    id: id,
    source: TripSource.gps,
    reviewed: false,
    gaps: count,
  ).withValues({
    'startedAt': start.toIso8601String(),
    'endedAt': start.add(const Duration(hours: 12)).toIso8601String(),
    'date': '2026-11-${day.toString().padLeft(2, '0')}',
    'endDate': '2026-11-${day.toString().padLeft(2, '0')}',
  });
}

List<MileageGap> gapFixture(String tripId, {int count = 200, int day = 14}) =>
    List.generate(count, (index) {
      final start = DateTime(2026, 11, day, 8, index).toUtc();
      return MileageGap(
        id: '$tripId-gap-$index',
        tripId: tripId,
        startedAt: start,
        endedAt: start.add(const Duration(seconds: 30)),
        reason: index.isEven
            ? 'GPS accuracy was too low to measure this interval.'
            : 'Location updates stopped while this shift was open.',
        status: GapStatus.open,
        createdAt: start,
      );
    });

Future<void> openGapReview(WidgetTester tester) async {
  await tab(tester, 'Trips');
  final button = find.byKey(const Key('view-gps-gaps'));
  await reveal(tester, button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await reveal(tester, finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Finder intervalButtons() => find.byWidgetPredicate(
  (widget) =>
      widget is OutlinedButton &&
      widget.key is ValueKey<String> &&
      (widget.key! as ValueKey<String>).value.startsWith('gap-review-'),
);

void main() {
  testWidgets('an active signal loss can recover while its map is open', (
    tester,
  ) async {
    final controller = FakeMileageController()
      ..records = [sampleTrip(id: 'active', active: true, gaps: 1)]
      ..gapRecords = gapFixture('active', count: 1);
    await openApp(tester, controller);
    await tab(tester, 'Trips');
    expect(find.byKey(const Key('gps-gap-summary')), findsNothing);
    expect(find.byKey(const Key('trip-gaps-active')), findsNothing);
    await tapVisible(tester, find.text('GPS signal map'));
    expect(find.text('Shift in progress'), findsOneWidget);
    final pending = controller.gaps.single;
    controller.gapRecords = [
      MileageGap.fromJson({
        ...pending.toJson(),
        'status': GapStatus.recovered.name,
      }),
    ];
    controller.notifyListeners();
    await tester.pumpAndSettle();
    expect(find.text('GPS signal recovered'), findsOneWidget);
    expect(find.text('Edit affected trip'), findsNothing);
    expect(controller.locationRequests, [pending.id, pending.id]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('recovered intervals share a trip map without a repair task', (
    tester,
  ) async {
    final trip = sampleTrip(id: 'signal', source: TripSource.gps);
    final controller = FakeMileageController()
      ..records = [trip]
      ..gapRecords = [
        for (final gap in gapFixture(trip.id, count: 2))
          MileageGap.fromJson({
            ...gap.toJson(),
            'status': GapStatus.recovered.name,
          }),
      ];
    final first = controller.gaps.first;
    GpsPoint fix(String id, DateTime time, double latitude) => GpsPoint(
      id: id,
      tripId: trip.id,
      capturedAt: time,
      latitude: latitude,
      longitude: -119.75,
      accuracyMeters: 8,
    );
    controller.locations[first.id] = (
      before: fix('lost', first.startedAt, 36.24),
      after: fix('resumed', first.endedAt!, 36.25),
    );
    await openApp(tester, controller);
    await tab(tester, 'Trips');
    expect(find.byKey(const Key('gps-gap-summary')), findsNothing);
    expect(controller.reviewCount, 0);
    expect(controller.locationRequests, isEmpty);

    await tapVisible(tester, find.text('GPS signal map'));
    expect(find.text('GPS signal recovered'), findsOneWidget);
    expect(find.byKey(const Key('gap-map-before')), findsOneWidget);
    expect(find.byKey(const Key('gap-map-after')), findsOneWidget);
    expect(find.text('Interval 1 of 2'), findsOneWidget);
    expect(find.text('Edit affected trip'), findsNothing);
    expect(find.text('Checked · dismiss gap'), findsNothing);
    expect(controller.openedMapPoint, isNull);

    await tapVisible(tester, find.byKey(const Key('signal-map-interval-next')));
    expect(find.text('Interval 2 of 2'), findsOneWidget);
    expect(find.byKey(const Key('gap-map-before')), findsNothing);
    expect(
      find.textContaining('No reliable location was saved on or before'),
      findsOneWidget,
    );
    expect(controller.locationRequests, [first.id, controller.gaps.last.id]);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(controller.records.single.miles, trip.miles);
    expect(controller.openGaps, isEmpty);
    expect(controller.lastReview, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an interval explains where tracking stopped and resumed and how to verify mileage', (tester) async {
    final controller = FakeMileageController()
      ..records = [gapTrip('route', count: 1)]
      ..gapRecords = gapFixture('route', count: 1);
    final gap = controller.gapRecords.single;
    final resumed = GpsPoint(
      id: 'resumed', tripId: 'route', capturedAt: gap.endedAt!,
      latitude: 36.25, longitude: -119.75, accuracyMeters: 8,
    );
    controller.locations[gap.id] = (before: null, after: resumed);
    await openApp(tester, controller);
    await openGapReview(tester);
    await tapVisible(tester, find.byKey(const Key('gap-expand-route')));
    expect(controller.locationRequests, isEmpty);
    await tapVisible(tester, find.byKey(const Key('gap-review-route-gap-0')));
    expect(find.text('Last reliable location before the gap'), findsOneWidget);
    expect(find.text('First reliable location after the gap'), findsOneWidget);
    expect(find.textContaining('No reliable location was saved on or before'), findsOneWidget);
    expect(find.text('36.25000, -119.75000'), findsOneWidget);
    expect(find.textContaining('08:00:30 · accuracy ±8 m'), findsOneWidget);
    expect(controller.locationRequests, [gap.id]);
    expect(controller.openedMapPoint, isNull);
    await tapVisible(tester, find.text('Open in Google Maps'));
    expect(controller.openedMapPoint, same(resumed));
    expect(find.textContaining('odometer'), findsOneWidget);
  });

  testWidgets('odometer verification compares the whole trip and saves only on confirmation', (tester) async {
    final controller = FakeMileageController()
      ..records = [gapTrip('route', count: 1)]
      ..gapRecords = gapFixture('route', count: 1);
    await openApp(tester, controller);
    await openGapReview(tester);
    await tapVisible(tester, find.byKey(const Key('gap-expand-route')));
    await tapVisible(tester, find.byKey(const Key('gap-review-route-gap-0')));
    await tapVisible(tester, find.text('Edit affected trip'));
    await tapVisible(tester, find.text('Correct the total miles'));
    await tapVisible(tester, find.text('Verify with odometer'));
    await enter(tester, 'verify-odometer-start', '200');
    await enter(tester, 'verify-odometer-end', '199');
    final use = find.widgetWithText(FilledButton, 'Use total and readings');
    expect(tester.widget<FilledButton>(use).onPressed, isNull);
    await enter(tester, 'verify-odometer-end', '240.25');
    expect(find.text('Verified whole-trip total: 40.25 mi'), findsOneWidget);
    expect(find.text('5.75 mi more than GPS across the whole trip.'), findsOneWidget);
    await tapVisible(tester, use);
    expect(controller.lastReview, isNull);
    await tapVisible(tester, find.byKey(const Key('save-trip')));
    expect(controller.lastReview!.correctedMiles, 40.25);
    expect(controller.lastReview!.correctionReason, contains('200 to 240.25 mi'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '500 old gaps cannot bury the trip log or mutate review history',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [gapTrip('flood', count: 1)]
        ..gapRecords = gapFixture('flood', count: 1);
      await openApp(tester, controller);
      await tab(tester, 'Trips');
      await reveal(tester, find.byKey(const Key('edit-flood')));
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      final oneGapExtent = position.maxScrollExtent;

      controller.records = [gapTrip('flood', count: 500)];
      controller.gapRecords = gapFixture('flood', count: 500);
      controller.notifyListeners();
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('edit-flood')));
      expect(position.maxScrollExtent, lessThan(oneGapExtent + 65));
      expect(position.maxScrollExtent, lessThan(1400));
      expect(find.byKey(const Key('edit-flood')).hitTestable(), findsOneWidget);
      expect(find.byKey(const Key('gps-gap-summary')), findsOneWidget);
      expect(find.byKey(const Key('view-gps-gaps')), findsOneWidget);
      expect(intervalButtons(), findsNothing);
      expect(find.textContaining('Review gap ·'), findsNothing);

      await tapVisible(tester, find.byKey(const Key('view-gps-gaps')));
      expect(find.text('500 intervals across 1 trip'), findsOneWidget);
      expect(intervalButtons(), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(controller.openGaps, hasLength(500));
      expect(controller.gapRecords.every((gap) => gap.isOpen), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('240 gaps are grouped into bounded trip pages with full access', (
    tester,
  ) async {
    final controller = FakeMileageController()
      ..records = [
        for (var index = 0; index < 12; index++)
          gapTrip('trip-$index', count: 20, day: 14 - index),
      ]
      ..gapRecords = [
        for (var index = 0; index < 12; index++)
          ...gapFixture('trip-$index', count: 20, day: 14 - index),
      ];
    await openApp(tester, controller);
    await openGapReview(tester);
    expect(find.text('240 intervals across 12 trips'), findsOneWidget);
    expect(find.byKey(const Key('gap-group-trip-0')), findsOneWidget);
    expect(find.byKey(const Key('gap-group-trip-5')), findsNothing);
    expect(intervalButtons(), findsNothing);
    final next = find.byKey(const Key('gap-trip-pages-next'));
    await reveal(tester, next);
    expect(find.text('Trips 1–5 of 12'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('gap-group-trip-5')), findsOneWidget);
    expect(find.byKey(const Key('gap-group-trip-0')), findsNothing);
    await tapVisible(tester, next);
    expect(find.byKey(const Key('gap-group-trip-10')), findsOneWidget);
    await reveal(tester, next);
    expect(find.text('Trips 11–12 of 12'), findsOneWidget);
    expect(tester.widget<OutlinedButton>(next).onPressed, isNull);
    await tapVisible(tester, find.byKey(const Key('gap-trip-pages-previous')));
    expect(find.byKey(const Key('gap-group-trip-5')), findsOneWidget);
    expect(controller.openGaps, hasLength(240));
    expect(tester.takeException(), isNull);
  });

  testWidgets('expanded trip pages retain individual times and causes', (
    tester,
  ) async {
    final controller = FakeMileageController()
      ..records = [gapTrip('flood')]
      ..gapRecords = gapFixture('flood');
    await openApp(tester, controller);
    await openGapReview(tester);
    await tapVisible(tester, find.byKey(const Key('gap-expand-flood')));
    expect(intervalButtons(), findsNWidgets(5));
    expect(find.byKey(const Key('gap-review-flood-gap-0')), findsOneWidget);
    expect(find.byKey(const Key('gap-review-flood-gap-5')), findsNothing);
    expect(find.textContaining('08:00:00 to 08:00:30'), findsOneWidget);
    expect(
      find.text('GPS accuracy was too low to measure this interval.'),
      findsNWidgets(3),
    );
    final next = find.byKey(const Key('gap-interval-pages-flood-next'));
    await reveal(tester, next);
    expect(find.text('Intervals 1–5 of 200'), findsOneWidget);
    await tester.tap(next);
    await tester.pumpAndSettle();
    expect(intervalButtons(), findsNWidgets(5));
    expect(find.byKey(const Key('gap-review-flood-gap-0')), findsNothing);
    expect(find.byKey(const Key('gap-review-flood-gap-5')), findsOneWidget);
    expect(find.textContaining('08:05:00 to 08:05:30'), findsOneWidget);
    await reveal(tester, next);
    expect(find.text('Intervals 6–10 of 200'), findsOneWidget);
    await tapVisible(tester, find.byKey(const Key('gap-expand-flood')));
    expect(intervalButtons(), findsNothing);
    expect(controller.openGaps, hasLength(200));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'checked dismissal removes only that interval on the visible page',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [gapTrip('review', count: 2)]
        ..gapRecords = gapFixture('review', count: 2);
      await openApp(tester, controller);
      await openGapReview(tester);
      await tapVisible(tester, find.byKey(const Key('gap-expand-review')));
      await tapVisible(
        tester,
        find.byKey(const Key('gap-review-review-gap-0')),
      );
      expect(find.text('GPS gap'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.textContaining('08:00:00 to 08:00:30'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('Keep for review'));
      await tester.pumpAndSettle();
      expect(controller.openGaps, hasLength(2));
      await tapVisible(
        tester,
        find.byKey(const Key('gap-review-review-gap-0')),
      );
      await tester.tap(find.text('Checked · dismiss gap'));
      await tester.pumpAndSettle();
      expect(controller.openGaps.single.id, 'review-gap-1');
      expect(find.byKey(const Key('gap-review-review-gap-0')), findsNothing);
      expect(find.byKey(const Key('gap-review-review-gap-1')), findsOneWidget);
      expect(
        find
            .text('Gap marked checked. Review the trip before reporting.')
            .hitTestable(),
        findsOneWidget,
      );
      await tester.drag(find.byType(SnackBar), const Offset(0, 160));
      await tester.pumpAndSettle();
      await tapVisible(
        tester,
        find.byKey(const Key('gap-review-review-gap-1')),
      );
      await tester.tap(find.text('Checked · dismiss gap'));
      await tester.pumpAndSettle();
      expect(controller.openGaps, isEmpty);
      expect(find.text('No unresolved GPS gaps'), findsOneWidget);
      expect(find.text('Return to trip log'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'editing from a gap refreshes its visible trip context and feedback',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [gapTrip('edit', count: 1)]
        ..gapRecords = gapFixture('edit', count: 1);
      await openApp(tester, controller);
      await openGapReview(tester);
      await tapVisible(tester, find.byKey(const Key('gap-expand-edit')));
      await tapVisible(tester, find.byKey(const Key('gap-review-edit-gap-0')));
      await tester.tap(find.text('Edit affected trip'));
      await tester.pumpAndSettle();
      await enter(tester, 'trip-from', 'Verified airport pickup');
      await tapVisible(tester, find.byKey(const Key('save-trip')));
      expect(controller.lastReview!.startPlace, 'Verified airport pickup');
      expect(find.text('GPS gaps'), findsOneWidget);
      expect(find.text('Trip review saved.').hitTestable(), findsOneWidget);
      await reveal(tester, find.textContaining('Verified airport pickup to'));
      expect(find.textContaining('Verified airport pickup to'), findsOneWidget);
      expect(controller.openGaps, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'gap review supports 320px and 200 percent text with large controls',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [gapTrip('large')]
        ..gapRecords = gapFixture('large');
      await openApp(
        tester,
        controller,
        size: const Size(320, 740),
        textScale: 2,
      );
      await tab(tester, 'Trips');
      final edit = find.byKey(const Key('edit-large'));
      await reveal(tester, edit);
      expect(edit.hitTestable(), findsOneWidget);
      expect(tester.getSize(edit).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
      await tapVisible(tester, find.byKey(const Key('trip-gaps-large')));
      final first = find.byKey(const Key('gap-review-large-gap-0'));
      await reveal(tester, first);
      expect(intervalButtons(), findsNWidgets(5));
      expect(first.hitTestable(), findsOneWidget);
      expect(tester.getSize(first).height, greaterThanOrEqualTo(48));
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.text('Keep for review').hitTestable(), findsOneWidget);
      expect(find.text('Checked · dismiss gap').hitTestable(), findsOneWidget);
      expect(find.text('Edit affected trip').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Keep for review'));
      await tester.pumpAndSettle();
      final next = find.byKey(const Key('gap-interval-pages-large-next'));
      await reveal(tester, next);
      expect(next.hitTestable(), findsOneWidget);
      expect(tester.getSize(next).height, greaterThanOrEqualTo(48));
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(intervalButtons(), findsNWidgets(5));
      expect(find.byKey(const Key('gap-review-large-gap-5')), findsOneWidget);
      expect(controller.openGaps, hasLength(200));
      expect(tester.takeException(), isNull);
    },
  );
}
