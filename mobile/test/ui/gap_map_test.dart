import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_models.dart';
import 'package:miles_by_kc/ui/gap_map.dart';

class _FailedTile extends Fake implements TileImage {}

GpsPoint fix(double latitude, double longitude) => GpsPoint(
  id: 'fix-$latitude-$longitude',
  tripId: 'trip',
  latitude: latitude,
  longitude: longitude,
  capturedAt: DateTime.utc(2026, 12, 1),
  accuracyMeters: 6,
);

Future<void> showMap(
  WidgetTester tester,
  GpsPoint? before,
  GpsPoint? after,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: SizedBox(
            width: 320,
            child: GapMap(before: before, after: after),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final beforePin = find.byKey(const Key('gap-map-before'));
  final afterPin = find.byKey(const Key('gap-map-after'));

  testWidgets('puts both recorded pins in view, even across the date line', (
    tester,
  ) async {
    await showMap(tester, fix(52, 179.98), fix(52.01, -179.99));
    final map = find.byType(FlutterMap);
    final bounds = tester.getRect(map);
    expect(bounds.contains(tester.getCenter(beforePin)), isTrue);
    expect(bounds.contains(tester.getCenter(afterPin)), isTrue);
    final camera = tester.widget<FlutterMap>(map).mapController!.camera;
    expect(camera.zoom, greaterThan(10));
    expect(camera.center.longitude.abs(), greaterThan(179));
    expect(find.byType(TileLayer), findsNothing);
    expect(find.byType(PolylineLayer), findsNothing);
    await tester.tap(find.byTooltip('Zoom in'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FlutterMap>(map).mapController!.camera.zoom,
      greaterThan(camera.zoom),
    );
    await tester.tap(find.byTooltip('Fit saved locations'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FlutterMap>(map).mapController!.camera.zoom,
      closeTo(camera.zoom, 0.001),
    );
  });

  testWidgets(
    'coincident pins remain distinguishable and missing pins stay absent',
    (tester) async {
      final same = fix(36, -119);
      await showMap(tester, same, same);
      expect(
        tester.getRect(beforePin).overlaps(tester.getRect(afterPin)),
        isFalse,
      );
      await showMap(tester, null, same);
      expect(beforePin, findsNothing);
      expect(afterPin, findsOneWidget);
      await showMap(tester, same, null);
      expect(beforePin, findsOneWidget);
      expect(afterPin, findsNothing);
      await showMap(tester, null, null);
      expect(find.byType(FlutterMap), findsNothing);
      expect(find.byKey(const Key('load-gap-streets')), findsNothing);
    },
  );

  testWidgets(
    'loads street tiles only when selected and keeps both pins on the map',
    (tester) async {
      await showMap(tester, fix(36, -119), fix(36.01, -119.01));
      await tester.tap(find.byKey(const Key('load-gap-streets')));
      await tester.pump();
      final tiles = tester.widget<TileLayer>(find.byType(TileLayer));
      expect(
        tiles.urlTemplate,
        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
      );
      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
      tiles.errorTileCallback!(_FailedTile(), StateError('Offline'), null);
      await tester.pump();
      expect(find.text('Retry street map'), findsOneWidget);
      expect(beforePin, findsOneWidget);
      expect(afterPin, findsOneWidget);
      await tester.tap(find.text('Retry street map'));
      await tester.pump();
      final retried = tester.widget<TileLayer>(find.byType(TileLayer));
      expect(retried.key, isNot(tiles.key));
      expect(find.text('Retry street map'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
