import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/mileage_models.dart';
import 'widgets.dart';

class GapMap extends StatelessWidget {
  const GapMap({
    required this.before,
    required this.after,
    this.loadStreetMap = false,
    super.key,
  });

  final GpsPoint? before;
  final GpsPoint? after;

  /// The caller already offered a street map and disclosed its tile provider.
  final bool loadStreetMap;

  @override
  Widget build(BuildContext context) {
    LatLng? position(GpsPoint? fix) =>
        fix == null ? null : LatLng(fix.latitude, fix.longitude);
    final lost = position(before);
    final resumed = position(after);
    if (lost == null && resumed == null) {
      return const Text('No saved GPS location is available to map.');
    }
    return _EndpointMap(
      key: ValueKey((lost, resumed, loadStreetMap)),
      lost: lost,
      resumed: resumed,
      loadStreets: loadStreetMap,
    );
  }
}

class _EndpointMap extends StatefulWidget {
  const _EndpointMap({
    required this.lost,
    required this.resumed,
    required this.loadStreets,
    super.key,
  });

  final LatLng? lost;
  final LatLng? resumed;
  final bool loadStreets;

  @override
  State<_EndpointMap> createState() => _EndpointMapState();
}

class _EndpointMapState extends State<_EndpointMap> {
  final _controller = MapController();
  late bool _streets = widget.loadStreets;
  NetworkTileProvider? _provider;
  bool _tileError = false;
  int _attempt = 0;

  // Use adjacent copies of the world when a trip crosses the date line.
  // Keep the midpoint in the primary world so the camera can center on it.
  List<LatLng> get _points {
    final lost = widget.lost;
    final resumed = widget.resumed;
    if (lost == null) return [resumed!];
    if (resumed == null) return [lost];
    final delta = resumed.longitude - lost.longitude;
    if (delta.abs() <= 180) return [lost, resumed];
    final otherLongitude = resumed.longitude - 360 * delta.sign;
    final center = (lost.longitude + otherLongitude) / 2;
    final shift = center.abs() > 180 ? 360 * center.sign : 0.0;
    return [
      LatLng(lost.latitude, lost.longitude - shift),
      LatLng(resumed.latitude, otherLongitude - shift),
    ];
  }

  CameraFit get _fit => CameraFit.coordinates(
    coordinates: _points,
    padding: const EdgeInsets.fromLTRB(48, 36, 48, 50),
    maxZoom: 16,
  );

  void _zoom(double step) {
    final camera = _controller.camera;
    _controller.move(camera.center, (camera.zoom + step).clamp(0.0, 19.0));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Marker _marker(LatLng point, {required bool lost, required bool left}) {
    final color = lost ? const Color(0xff943e17) : const Color(0xff075b8d);
    return Marker(
      point: point,
      width: 37,
      height: 28,
      alignment: left ? Alignment.centerLeft : Alignment.centerRight,
      child: Semantics(
        key: Key(lost ? 'gap-map-before' : 'gap-map-after'),
        label: lost
            ? 'A, last fix before signal loss'
            : 'B, first fix after recovery',
        excludeSemantics: true,
        child: Row(
          // The tip of the short stem marks the recorded coordinate.
          textDirection: left ? TextDirection.ltr : TextDirection.rtl,
          children: [
            Container(
              width: 28,
              height: 28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child: Text(
                lost ? 'A' : 'B',
                textScaler: TextScaler.noScaling,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            Container(width: 9, height: 4, color: color),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final points = _points;
    final lostOnLeft = points.first.longitude <= points.last.longitude;
    final attempt = _attempt;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: double.maxFinite,
            height: 256,
            child: FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: points.first,
                initialCameraFit: _fit,
                minZoom: 0,
                maxZoom: 19,
                backgroundColor: const Color(0xffd7dedc),
                interactionOptions: const InteractionOptions(
                  flags: InteractiveFlag.all & ~InteractiveFlag.rotate,
                ),
              ),
              children: [
                if (_streets)
                  TileLayer(
                    key: ValueKey(attempt),
                    tileProvider: _provider ??= NetworkTileProvider(),
                    urlTemplate:
                        'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.kcmrshll9.milesbykc',
                    panBuffer: 0,
                    evictErrorTileStrategy: EvictErrorTileStrategy.dispose,
                    errorTileCallback: (tile, error, stack) {
                      if (mounted && attempt == _attempt && !_tileError) {
                        setState(() => _tileError = true);
                      }
                    },
                  ),
                MarkerLayer(
                  markers: [
                    if (widget.lost case final lost?)
                      _marker(lost, lost: true, left: lostOnLeft),
                    if (widget.resumed case final resumed?)
                      _marker(resumed, lost: false, left: !lostOnLeft),
                  ],
                ),
                if (_streets)
                  Align(
                    alignment: Alignment.bottomRight,
                    child: Material(
                      color: Colors.white,
                      child: InkWell(
                        onTap: () async {
                          await launchUrl(
                            Uri.https('www.openstreetmap.org', '/copyright'),
                          );
                        },
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 3,
                          ),
                          child: Text(
                            '© OpenStreetMap contributors',
                            style: TextStyle(color: Colors.black, fontSize: 12),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (widget.lost != null) const Text('A · Signal lost'),
            if (widget.resumed != null) const Text('B · Signal resumed'),
            Wrap(
              children: [
                IconButton(
                  tooltip: 'Zoom out',
                  icon: const Icon(Icons.remove),
                  onPressed: () => _zoom(-1),
                ),
                IconButton(
                  tooltip: 'Zoom in',
                  icon: const Icon(Icons.add),
                  onPressed: () => _zoom(1),
                ),
                IconButton(
                  tooltip: 'Fit saved locations',
                  icon: const Icon(Icons.center_focus_strong),
                  onPressed: () => _controller.fitCamera(_fit),
                ),
              ],
            ),
          ],
        ),
        if (!_streets) ...[
          const Text(
            'OpenStreetMap receives the area you view when you load streets.',
            style: TextStyle(color: appMuted),
          ),
          TextButton.icon(
            key: const Key('load-gap-streets'),
            icon: const Icon(Icons.map_outlined),
            label: const Text('Load street map'),
            onPressed: () => setState(() => _streets = true),
          ),
        ],
        if (_tileError) ...[
          const Text(
            'Some street tiles could not load. Your saved pins are still shown.',
          ),
          TextButton(
            onPressed: () => setState(() {
              _tileError = false;
              _attempt++;
              // Removing the old TileLayer disposes its client.
              _provider = null;
            }),
            child: const Text('Retry street map'),
          ),
        ],
      ],
    );
  }
}
