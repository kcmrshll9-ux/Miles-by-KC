import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';
import 'package:miles_by_kc/ui/app.dart';
import 'package:miles_by_kc/ui/controller.dart';

import 'fake_controller.dart';

Future<void> openApp(
  WidgetTester tester,
  FakeMileageController controller, {
  Size size = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(MilesApp(controller: controller));
  await tester.pumpAndSettle();
}

Future<void> tab(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: find.byType(NavigationBar), matching: find.text(label)),
  );
  await tester.pumpAndSettle();
}

Future<void> reveal(WidgetTester tester, Finder target) async {
  if (target.evaluate().isNotEmpty) {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    return;
  }
  tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .jumpTo(0);
  await tester.pump();
  await tester.scrollUntilVisible(
    target,
    250,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 30,
  );
  await tester.pumpAndSettle();
}

Future<void> enter(WidgetTester tester, String key, String value) async {
  final finder = find.byKey(Key(key));
  await reveal(tester, finder);
  await tester.enterText(finder, value);
  await tester.pump();
}

void main() {
  testWidgets(
    'launch is local and does not prompt or start tracking; store support hidden',
    (tester) async {
      final controller = FakeMileageController();
      await openApp(tester, controller);
      expect(find.text('Miles by KC'), findsOneWidget);
      expect(controller.permissionRequests, 0);
      expect(controller.starts, 0);
      await tab(tester, 'Settings');
      expect(find.byKey(const Key('support-button')), findsNothing);
      await tab(tester, 'Reports');
      expect(find.text('Reports & backup'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'direct download shows Buy Me a Coffee immediately in Settings and opens it',
    (tester) async {
      final controller = FakeMileageController()..directSupport = true;
      await openApp(tester, controller);
      expect(controller.supportOpens, 0);
      await tab(tester, 'Settings');
      final button = find.byKey(const Key('support-button'));
      expect(button.hitTestable(), findsOneWidget);
      expect(find.text('Buy Me a Coffee'), findsOneWidget);
      expect(
        tester.getRect(button).bottom,
        lessThan(tester.getRect(find.byType(NavigationBar)).top),
        reason: 'The complete button is visible without scrolling on a phone.',
      );
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(controller.supportOpens, 1);
      expect(controller.starts, 0);
      expect(controller.permissionRequests, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'support remains usable on small phones with large text and reports browser failure',
    (tester) async {
      final controller = FakeMileageController()
        ..directSupport = true
        ..supportFailure =
            'Could not open Buy Me a Coffee. Please check your browser.';
      await openApp(
        tester,
        controller,
        size: const Size(320, 740),
        textScale: 2,
      );
      await tab(tester, 'Settings');
      final button = find.byKey(const Key('support-button'));
      await reveal(tester, button);
      expect(button.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(controller.supportOpens, 1);
      expect(
        find.text('Could not open Buy Me a Coffee. Please check your browser.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'location denial keeps shift stopped and offers permission recovery',
    (tester) async {
      final controller = FakeMileageController()
        ..capture = const TrackerStatus(platform: 'android')
        ..permissionAllowed = false;
      await openApp(tester, controller);
      await tester.tap(find.byKey(const Key('shift-button')));
      await tester.pumpAndSettle();
      expect(find.text('Track mileage during your shift?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('allow-tracking')));
      await tester.pumpAndSettle();
      expect(controller.permissionRequests, 1);
      expect(controller.starts, 0);
      expect(controller.activeTrip, isNull);
      await reveal(tester, find.text('Open device settings'));
      await tester.tap(find.text('Open device settings'));
      await tester.pumpAndSettle();
      expect(controller.settingsOpens, 1);
    },
  );

  testWidgets(
    'start and end use real actions; end remains available if speed says moving',
    (tester) async {
      final controller = FakeMileageController();
      await openApp(tester, controller);
      await tester.tap(find.byKey(const Key('shift-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('allow-tracking')));
      await tester.pumpAndSettle();
      expect(controller.starts, 1);
      expect(controller.activeTrip, isNotNull);
      controller.capture = TrackerStatus(
        permission: 'granted',
        precise: true,
        locationEnabled: true,
        running: true,
        supportsBackground: true,
        platform: 'android',
        lastSpeedMetersPerSecond: 25,
        lastFixTimestampMs: DateTime.now().millisecondsSinceEpoch,
        lastAccuracyMeters: 5,
      );
      controller.notifyListeners();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shift-button')));
      await tester.pumpAndSettle();
      expect(controller.stops, 1);
      expect(controller.activeTrip, isNull);
      expect(find.text('Trip log'), findsOneWidget);
      expect(controller.records.single.reviewRequired, isTrue);
    },
  );

  testWidgets(
    'interrupted active shift requires explicit resume and does not invent running state',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [sampleTrip(active: true, miles: 12.6)]
        ..capture = const TrackerStatus(
          permission: 'granted',
          precise: true,
          locationEnabled: true,
          supportsBackground: true,
          requiresExplicitResume: true,
          platform: 'android',
          interruptionReason: 'Location service was interrupted.',
        );
      await openApp(tester, controller);
      expect(controller.resumes, 0);
      await reveal(tester, find.byKey(const Key('resume-tracking')));
      await tester.tap(find.byKey(const Key('resume-tracking')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('allow-tracking')));
      await tester.pumpAndSettle();
      expect(controller.resumes, 1);
      expect(controller.capture.running, isTrue);
      expect(controller.starts, 0);
    },
  );

  testWidgets(
    'manual trip validates reversed readings, preserves fields after error, then saves',
    (tester) async {
      final controller = FakeMileageController();
      await openApp(tester, controller);
      await tab(tester, 'Trips');
      await tester.tap(find.byKey(const Key('add-manual-trip')));
      await tester.pumpAndSettle();
      await enter(tester, 'odometer-start', '42180.5');
      await enter(tester, 'odometer-end', '42100');
      await enter(tester, 'trip-from', 'Downtown Visalia');
      await enter(tester, 'trip-to', 'Airport');
      await enter(tester, 'trip-purpose', 'Uber passenger trips');
      await reveal(tester, find.byKey(const Key('save-trip')));
      await tester.tap(find.byKey(const Key('save-trip')));
      await tester.pumpAndSettle();
      expect(
        find.text('The ending odometer must be at least the starting reading.'),
        findsOneWidget,
      );
      expect(controller.lastManual, isNull);
      await enter(tester, 'odometer-end', '42215');
      controller.saveFailure = 'Storage temporarily unavailable. Try again.';
      await reveal(tester, find.byKey(const Key('save-trip')));
      await tester.tap(find.byKey(const Key('save-trip')));
      await tester.pumpAndSettle();
      expect(
        find.text('Storage temporarily unavailable. Try again.'),
        findsOneWidget,
      );
      controller.saveFailure = null;
      await tester.tap(find.byKey(const Key('save-trip')));
      await tester.pumpAndSettle();
      expect(controller.lastManual!.purpose, 'Uber passenger trips');
      expect(
        controller.lastManual!.odometerEnd -
            controller.lastManual!.odometerStart,
        34.5,
      );
      expect(find.text('Trip log'), findsOneWidget);
    },
  );

  testWidgets('cross-year verification follows the selected classification', (tester) async {
    final controller = FakeMileageController()..records = [
      sampleTrip(source: TripSource.gps, reviewed: false).withValues({
        'date': '2025-12-31', 'endDate': '2026-01-01',
        'startedAt': '2025-12-31T23:50:00.000Z', 'endedAt': '2026-01-01T00:10:00.000Z',
      }),
    ];
    await openApp(tester, controller);
    await tab(tester, 'Trips');
    final edit = find.byKey(const Key('edit-trip-1'));
    await reveal(tester, edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final check = find.byKey(const Key('mark-reviewed'));
    await reveal(tester, check);
    expect(tester.widget<CheckboxListTile>(check).onChanged, isNull);
    final category = find.byKey(const Key('trip-category'));
    await reveal(tester, category);
    await tester.tap(category);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Personal').last);
    await tester.pumpAndSettle();
    await reveal(tester, check);
    await tester.tap(check);
    await tester.pumpAndSettle();
    final save = find.byKey(const Key('save-trip'));
    await reveal(tester, save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(controller.lastReview!.category, TripCategory.personal);
    expect(controller.records.single.reviewRequired, isFalse);
    expect(controller.records.single.eligibleForTax, isFalse);
  });

  testWidgets('review saves a verified zero-mile correction with its reason', (
    tester,
  ) async {
    final controller = FakeMileageController()
      ..records = [sampleTrip(source: TripSource.gps, reviewed: false)];
    await openApp(tester, controller);
    await tab(tester, 'Trips');
    await reveal(tester, find.byKey(const Key('edit-trip-1')));
    await tester.tap(find.byKey(const Key('edit-trip-1')));
    await tester.pumpAndSettle();
    await reveal(tester, find.text('Correct the total miles'));
    await tester.tap(find.text('Correct the total miles'));
    await tester.pumpAndSettle();
    await enter(tester, 'corrected-miles', '0');
    await enter(
      tester,
      'correction-reason',
      'GPS drift while parked; vehicle did not move',
    );
    await reveal(tester, find.byKey(const Key('mark-reviewed')));
    await tester.tap(find.byKey(const Key('mark-reviewed')));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const Key('save-trip')));
    await tester.tap(find.byKey(const Key('save-trip')));
    await tester.pumpAndSettle();
    expect(controller.lastReview!.correctedMiles, 0);
    expect(controller.lastReview!.reviewed, isTrue);
    expect(controller.records.single.miles, 0);
  });

  testWidgets('deletion has an actual working undo', (tester) async {
    final controller = FakeMileageController()..records = [sampleTrip()];
    await openApp(tester, controller);
    await tab(tester, 'Trips');
    await reveal(tester, find.byKey(const Key('edit-trip-1')));
    await tester.tap(find.byKey(const Key('edit-trip-1')));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const Key('delete-trip')));
    await tester.tap(find.byKey(const Key('delete-trip')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete trip'));
    await tester.pumpAndSettle();
    expect(controller.records.single.isDeleted, isTrue);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(controller.records.single.isDeleted, isFalse);
  });

  testWidgets(
    'unknown tracking status is explicit and End shift remains available',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [sampleTrip(active: true)]
        ..statusKnown = false;
      await openApp(tester, controller);
      await reveal(tester, find.text('Tracking status is unavailable'));
      expect(find.text('Tracking status is unavailable'), findsOneWidget);
      expect(find.byKey(const Key('resume-tracking')), findsNothing);
      await reveal(tester, find.byKey(const Key('shift-button')));
      await tester.tap(find.byKey(const Key('shift-button')));
      await tester.pumpAndSettle();
      expect(controller.stops, 1);
      expect(controller.activeTrip, isNull);
    },
  );

  testWidgets(
    'imported counter requires a verified total before business review',
    (tester) async {
      final controller = FakeMileageController()
        ..records = [sampleTrip(source: TripSource.legacy, reviewed: false)];
      await openApp(tester, controller);
      await tab(tester, 'Trips');
      await reveal(tester, find.byKey(const Key('edit-trip-1')));
      await tester.tap(find.byKey(const Key('edit-trip-1')));
      await tester.pumpAndSettle();
      expect(find.text('Imported counter · verify source'), findsOneWidget);
      await reveal(tester, find.byKey(const Key('mark-reviewed')));
      await tester.tap(find.byKey(const Key('mark-reviewed')));
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('save-trip')));
      await tester.tap(find.byKey(const Key('save-trip')));
      await tester.pumpAndSettle();
      expect(controller.lastReview, isNull);
      expect(
        find.textContaining('Verify the imported distance:'),
        findsOneWidget,
      );
      await reveal(tester, find.text('Correct the total miles'));
      await tester.tap(find.text('Correct the total miles'));
      await tester.pumpAndSettle();
      await enter(tester, 'corrected-miles', '32.5');
      await enter(
        tester,
        'correction-reason',
        'Verified from vehicle dashboard photos',
      );
      await reveal(tester, find.byKey(const Key('save-trip')));
      await tester.tap(find.byKey(const Key('save-trip')));
      await tester.pumpAndSettle();
      expect(controller.lastReview!.correctedMiles, 32.5);
      expect(controller.lastReview!.reviewed, isTrue);
    },
  );

  testWidgets(
    'PDF and CSV share route correctly; canceled or failed sharing is not success',
    (tester) async {
      final controller = FakeMileageController()..records = [sampleTrip()];
      await openApp(tester, controller);
      await tab(tester, 'Reports');
      await reveal(tester, find.byKey(const Key('share-pdf')));
      await tester.tap(find.byKey(const Key('share-pdf')));
      await tester.pumpAndSettle();
      expect(controller.lastReportFormat, ReportFormat.pdf);
      expect(controller.lastReportFrom!.day, 1);
      controller.shareDisposition = ShareDisposition.dismissed;
      await reveal(tester, find.byKey(const Key('share-csv')));
      await tester.tap(find.byKey(const Key('share-csv')));
      await tester.pumpAndSettle();
      expect(controller.lastReportFormat, ReportFormat.csv);
      await reveal(
        tester,
        find.text('Sharing canceled. Your records are unchanged.'),
      );
      expect(
        find.text('Sharing canceled. Your records are unchanged.'),
        findsOneWidget,
      );
      controller.exportFailure = 'Report could not be created. Please retry.';
      await reveal(tester, find.byKey(const Key('share-pdf')));
      await tester.tap(find.byKey(const Key('share-pdf')));
      await tester.pumpAndSettle();
      await reveal(
        tester,
        find.text('Report could not be created. Please retry.'),
      );
      expect(
        find.text('Report could not be created. Please retry.'),
        findsOneWidget,
      );
    },
  );

  testWidgets('backup merge shows added records and preserved conflicts', (
    tester,
  ) async {
    final controller = FakeMileageController()
      ..importResult = const ImportResult(
        addedTrips: 2,
        addedRecords: 45,
        addedGaps: 1,
        addedAuditEntries: 4,
        skippedExisting: 3,
        conflicts: ['Trip trip-1 differs; existing trip kept.'],
      );
    await openApp(tester, controller);
    await tab(tester, 'Reports');
    await reveal(tester, find.byKey(const Key('import-backup')));
    await tester.tap(find.byKey(const Key('import-backup')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Choose backup'));
    await tester.pumpAndSettle();
    expect(controller.imports, 1);
    expect(find.text('Imported with conflicts to review'), findsOneWidget);
    expect(
      find.text('Trip trip-1 differs; existing trip kept.'),
      findsOneWidget,
    );
  });

  testWidgets(
    'settings keep unsaved input across capture refresh and reset manual rate explicitly',
    (tester) async {
      final controller = FakeMileageController()
        ..savedSettings = const DriverSettings(autoRate: false, manualRate: .8);
      await openApp(tester, controller);
      await tab(tester, 'Settings');
      await enter(tester, 'driver-name', 'KC Marshall');
      controller.notifyListeners();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextFormField>(find.byKey(const Key('driver-name')))
            .controller!
            .text,
        'KC Marshall',
      );
      await reveal(tester, find.byKey(const Key('automatic-rate')));
      await tester.tap(find.byKey(const Key('automatic-rate')));
      await tester.pumpAndSettle();
      await reveal(tester, find.byKey(const Key('save-settings')));
      await tester.tap(find.byKey(const Key('save-settings')));
      await tester.pumpAndSettle();
      expect(controller.savedSettings.driverName, 'KC Marshall');
      expect(controller.savedSettings.autoRate, isTrue);
      expect(controller.savedSettings.manualRate, isNull);
    },
  );

  testWidgets(
    'small phone and large text keep all four pages usable without layout exceptions',
    (tester) async {
      final controller = FakeMileageController()..records = [sampleTrip()];
      await openApp(
        tester,
        controller,
        size: const Size(320, 740),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      for (final name in ['Trips', 'Reports', 'Settings', 'Track']) {
        await tab(tester, name);
        expect(
          tester.takeException(),
          isNull,
          reason: '$name should lay out at 320px with 200% text.',
        );
      }
    },
  );
}
