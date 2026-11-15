import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/data/mileage_reports.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';
import 'package:miles_by_kc/ui/app.dart';
import 'package:miles_by_kc/ui/report_document.dart';

import 'fake_controller.dart';
import 'gps_gap_user_flows_test.dart' show gapFixture, gapTrip;
import 'user_flows_test.dart' show reveal, tab;

// These images are actual Flutter widget renders with synthetic records.
// They do not claim Android/iOS permission, GPS, battery, or road validation.
// Optional reproducible output: MILEAGE_TEST_OUTPUT=test-output flutter test
// test/ui/visual_capture_test.dart --reporter expanded
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final output = Platform.environment['MILEAGE_TEST_OUTPUT'];

  setUpAll(() async {
    // Headless Flutter otherwise uses Ahem, a square test font. This local
    // substitute makes the screenshots inspectable without a network font.
    await (FontLoader('Roboto')
          ..addFont(rootBundle.load('assets/fonts/Vera.ttf'))
          ..addFont(rootBundle.load('assets/fonts/VeraBd.ttf')))
        .load();
    // Custom button TextStyles inherit the test binding's Ahem family.
    await (FontLoader('Ahem')
          ..addFont(rootBundle.load('assets/fonts/Vera.ttf'))
          ..addFont(rootBundle.load('assets/fonts/VeraBd.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  testWidgets('render all phone pages and the interrupted capture state', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundaryKey = GlobalKey();
    final controller = FakeMileageController()
      ..directSupport = true
      ..records = [
        sampleTrip(id: 'sample-reviewed', miles: 84.2),
        sampleTrip(
          id: 'sample-review',
          miles: 28.6,
          source: TripSource.gps,
          reviewed: false,
          gaps: 1,
        ),
      ]
      ..gapRecords = [
        MileageGap(
          id: 'sample-gap',
          tripId: 'sample-review',
          startedAt: DateTime.now().toUtc().subtract(const Duration(hours: 1)),
          reason: 'GPS updates stopped for 3 minutes.',
          status: GapStatus.open,
          createdAt: DateTime.now().toUtc(),
        ),
      ];
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MilesApp(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> capture(String name) async {
      expect(tester.takeException(), isNull);
      if (output == null) return;
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(output).create(recursive: true);
        await File(
          '$output/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await capture('01-track-390px-synthetic');
    for (final page in ['Trips', 'Reports', 'Settings']) {
      await tester.tap(
        find.descendant(
          of: find.byType(NavigationBar),
          matching: find.text(page),
        ),
      );
      await tester.pumpAndSettle();
      await capture('${page.toLowerCase()}-390px-synthetic');
    }
    controller.records.insert(
      0,
      sampleTrip(id: 'sample-active', active: true, miles: 12.6),
    );
    controller.capture = const TrackerStatus(
      permission: 'granted',
      precise: true,
      locationEnabled: true,
      supportsBackground: true,
      requiresExplicitResume: true,
      platform: 'android',
      interruptionReason:
          'Location services were interrupted. Review the missing interval.',
    );
    controller.notifyListeners();
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Track'),
      ),
    );
    await tester.pumpAndSettle();
    await capture('05-interrupted-390px-synthetic');
    expect(find.byKey(const Key('resume-tracking')), findsOneWidget);

    tester.view.physicalSize = const Size(320, 740);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('shift-button')).hitTestable(),
      findsOneWidget,
      reason: 'End shift stays immediately reachable at 320px and 200% text',
    );
    final endControl = tester.getRect(find.byKey(const Key('shift-button')));
    expect(
      endControl.bottom,
      lessThan(660),
      reason: 'The complete End control must fit above the bottom navigation',
    );
    await capture('06-track-320px-text200-synthetic');
    await tester.tap(
      find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text('Settings'),
      ),
    );
    await tester.pumpAndSettle();
    await Scrollable.ensureVisible(
      tester.element(find.byKey(const Key('support-button'))),
      alignment: .8,
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('support-button')).hitTestable(),
      findsOneWidget,
    );
    await capture('07-support-320px-text200-synthetic');
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets('render a 200-gap phone log and paginated large-text review', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final boundaryKey = GlobalKey();
    final controller = FakeMileageController()
      ..records = [gapTrip('synthetic-gap-trip')]
      ..gapRecords = gapFixture('synthetic-gap-trip');
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MilesApp(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> capture(String name) async {
      expect(tester.takeException(), isNull);
      if (output == null) return;
      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(output).create(recursive: true);
        await File(
          '$output/$name.png',
        ).writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
    }

    await tab(tester, 'Trips');
    await capture('08-gap-flood-trips-390px-synthetic');
    await reveal(tester, find.byKey(const Key('view-gps-gaps')));
    await tester.tap(find.byKey(const Key('view-gps-gaps')));
    await tester.pumpAndSettle();
    await capture('09-gap-review-grouped-390px-synthetic');
    await tester.tap(find.byKey(const Key('gap-expand-synthetic-gap-trip')));
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.byKey(const Key('gap-review-synthetic-gap-trip-gap-0')),
    );
    await capture('10-gap-review-intervals-390px-synthetic');

    tester.view.physicalSize = const Size(320, 740);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await tester.pumpAndSettle();
    await reveal(
      tester,
      find.byKey(const Key('gap-review-synthetic-gap-trip-gap-0')),
    );
    await capture('11-gap-review-320px-text200-synthetic');
    await tester.tap(
      find.byKey(const Key('gap-review-synthetic-gap-trip-gap-0')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Keep for review').hitTestable(), findsOneWidget);
    expect(find.text('Checked · dismiss gap').hitTestable(), findsOneWidget);
    expect(find.text('Edit affected trip').hitTestable(), findsOneWidget);
    await capture('12-gap-review-dialog-320px-text200-synthetic');
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  test(
    'real PDF includes long records, exclusions, corrections, and dated rates',
    () async {
      Trip trip(
        String id,
        DateTime date, {
        double miles = 32.5,
        bool reviewed = true,
        TripSource source = TripSource.manual,
        TripCategory category = TripCategory.business,
        String? longPurpose,
        String? endDate,
        double? correctedMiles,
        int gaps = 0,
      }) => Trip(
        id: id,
        startedAt: date.toUtc(),
        endedAt: endDate == null
            ? date.toUtc().add(const Duration(hours: 1))
            : DateTime.parse(endDate).toUtc(),
        date: dateKey(date),
        endDate: endDate ?? dateKey(date),
        category: category,
        source: source,
        purpose:
            longPurpose ??
            'Synthetic client visit; café pickup & route <A> "B".',
        startPlace:
            'Synthetic starting place — Downtown Visalia / 120 North Test Avenue, Suite 200',
        endPlace:
            'Synthetic destination — Airport, return via Tulare; a deliberately long place name to check wrapping on a printed journal',
        vehicle: 'Synthetic 2019 vehicle · TEST-123',
        odometerStart: source == TripSource.manual ? 42000 : null,
        odometerEnd: source == TripSource.manual ? 42000 + miles : null,
        gpsMeters: source == TripSource.gps ? miles * metersPerMile : 0,
        legacyStartMiles: source == TripSource.legacy ? 120 : null,
        legacyEndMiles: source == TripSource.legacy ? 120 + miles : null,
        correctedMiles: correctedMiles,
        correctionReason: correctedMiles == null
            ? ''
            : 'Synthetic verification from dashboard photos; original evidence retained.',
        reviewed: reviewed,
        createdAt: date.toUtc(),
        updatedAt: date.toUtc(),
        unresolvedGapCount: gaps,
      );
      final records = [
        trip('june-rate', DateTime(2026, 6, 30), miles: 10),
        trip('july-rate', DateTime(2026, 7, 1), miles: 10),
        trip(
          'gap-review',
          DateTime(2026, 7, 2),
          reviewed: false,
          source: TripSource.gps,
          gaps: 1,
        ),
        trip('personal', DateTime(2026, 7, 3), category: TripCategory.personal),
        trip(
          'unknown-counter',
          DateTime(2026, 7, 4),
          reviewed: false,
          source: TripSource.legacy,
        ),
        trip(
          'corrected-gps',
          DateTime(2026, 7, 5),
          source: TripSource.gps,
          correctedMiles: 31.2,
        ),
        trip(
          'rate-boundary',
          DateTime(2026, 6, 30, 23, 50),
          source: TripSource.gps,
          reviewed: false,
          endDate: '2026-07-01',
        ),
        trip('unknown-future-rate', DateTime(2027, 1, 2)),
        for (var index = 0; index < 8; index++)
          trip(
            'long-$index',
            DateTime(2026, 8, index + 1),
            longPurpose: List.filled(
              8,
              'Synthetic passenger pickups & return trips: café, airport, client office. Text <is data>, with "quotes", apostrophes, and commas.',
            ).join(' '),
          ),
      ];
      const settings = DriverSettings(
        driverName: 'KC — SYNTHETIC TEST DATA',
        vehicle: 'Test vehicle; no real mileage',
      );
      final summary = buildMileageSummary(
        records,
        from: DateTime(2026),
        to: DateTime(2027, 12, 31),
        settings: settings,
      );
      expect(
        summary.rows.firstWhere((row) => row.trip.id == 'june-rate').rate,
        .725,
      );
      expect(
        summary.rows.firstWhere((row) => row.trip.id == 'july-rate').rate,
        .76,
      );
      expect(summary.reviewCount, 3);
      expect(summary.unknownRateCount, 1);
      expect(summary.estimatedDeduction, isNull);
      final bytes = await mileagePdf(summary, settings);
      expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      expect(bytes.length, greaterThan(10000));
      if (output != null) {
        await Directory(output).create(recursive: true);
        await File('$output/mileage-report-synthetic.pdf').writeAsBytes(bytes);
        await File(
          '$output/mileage-report-synthetic.csv',
        ).writeAsBytes(mileageCsv(summary));
        await File('$output/README.txt').writeAsString(
          'Synthetic validation artifacts only. PNGs are actual Flutter widget renders at 390 logical pixels (and 320px at 200% text), using the bundled Vera font in place of the headless Ahem font. Native Android/iOS permission sheets, physical GPS, locked-screen capture, battery life, and OEM power restrictions are not validated by these images. The PDF and CSV use the production report functions with invented records, long fields, legacy counters, exclusions, corrections, multiple dated rates, and an unknown future rate.\n',
        );
      }
    },
  );

  test('valid 100-line purpose spans PDF pages', () async {
    final purpose = List.generate(
      100,
      (index) => 'Checkpoint ${index + 1}',
    ).join('\n');
    expect(purpose.length, lessThan(2000));
    final at = DateTime.utc(2026, 11, 1);
    final trip = Trip.fromJson(
      Trip(
        id: 'multiline-note',
        startedAt: at,
        endedAt: at.add(const Duration(hours: 1)),
        date: '2026-11-01',
        endDate: '2026-11-01',
        category: TripCategory.business,
        source: TripSource.manual,
        purpose: purpose,
        startPlace: 'Office',
        endPlace: 'Client site',
        odometerStart: 100,
        odometerEnd: 110,
        reviewed: true,
        createdAt: at,
        updatedAt: at,
      ).toJson(),
    );
    final summary = buildMileageSummary(
      [trip],
      from: DateTime(2026),
      to: DateTime(2026, 12, 31),
    );
    final bytes = await mileagePdf(
      summary,
      const DriverSettings(driverName: 'SYNTHETIC MULTILINE TEST'),
    );
    final pdf = String.fromCharCodes(bytes);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(1));
    if (output != null) {
      await Directory(output).create(recursive: true);
      await File(
        '$output/mileage-report-multiline-synthetic.pdf',
      ).writeAsBytes(bytes);
    }
  });

  test('annual report with 150 trips exports more than 20 PDF pages', () async {
    final records = List.generate(150, (index) {
      final at = DateTime.utc(2026, 1, 1).add(Duration(days: index));
      return Trip.fromJson(
        Trip(
          id: 'annual-${index + 1}',
          startedAt: at,
          endedAt: at.add(const Duration(hours: 1)),
          date: dateKey(at),
          endDate: dateKey(at),
          category: TripCategory.business,
          source: TripSource.manual,
          purpose:
              'Annual checkpoint ${index + 1}. Synthetic client visits and passenger trips; supporting records retained.',
          startPlace: 'Synthetic office in Visalia',
          endPlace: 'Synthetic client site, airport, and return',
          vehicle: 'Synthetic test vehicle',
          odometerStart: 10000 + index * 10.0,
          odometerEnd: 10010 + index * 10.0,
          reviewed: true,
          createdAt: at,
          updatedAt: at,
        ).toJson(),
      );
    });
    final summary = buildMileageSummary(
      records,
      from: DateTime(2026),
      to: DateTime(2026, 12, 31),
    );
    expect(summary.rows.length, 150);
    expect(summary.reviewedBusinessMiles, 1500);
    final bytes = await mileagePdf(
      summary,
      const DriverSettings(driverName: 'SYNTHETIC ANNUAL TEST'),
    );
    final pdf = String.fromCharCodes(bytes);
    expect(RegExp(r'/Type\s*/Page\b').allMatches(pdf).length, greaterThan(20));
    if (output != null) {
      await Directory(output).create(recursive: true);
      await File(
        '$output/mileage-report-annual-synthetic.pdf',
      ).writeAsBytes(bytes);
    }
  });
}
