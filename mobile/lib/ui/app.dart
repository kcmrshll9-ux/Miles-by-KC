import 'package:flutter/material.dart';

import '../data/mileage_models.dart';
import 'controller.dart';
import 'gap_map.dart';
import 'reports_page.dart';
import 'settings_page.dart';
import 'trip_editor.dart';
import 'widgets.dart';

class MilesApp extends StatelessWidget {
  const MilesApp({required this.controller, super.key});
  final MileageController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Miles by KC',
    debugShowCheckedModeBanner: false,
    theme: milesTheme(),
    home: MilesHome(controller: controller),
  );
}

enum TripFilter { all, review, business, personal, deleted }

class MilesHome extends StatefulWidget {
  const MilesHome({required this.controller, super.key});
  final MileageController controller;
  @override
  State<MilesHome> createState() => _MilesHomeState();
}

class _MilesHomeState extends State<MilesHome> {
  int _tab = 0;
  TripFilter _tripFilter = TripFilter.all;
  bool _disclosureShown = false;
  bool _shiftWorking = false;
  String? _shiftError;

  MileageController get controller => widget.controller;

  void _review() => setState(() {
    _tab = 1;
    _tripFilter = TripFilter.review;
  });

  Future<bool> _disclosure() async {
    if (_disclosureShown) return true;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Track mileage during your shift?'),
        content: const SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Miles by KC collects precise location to record mileage while a shift is running, including when the screen is locked or another app is open.',
              ),
              SizedBox(height: 14),
              Text(
                'Location, time, accuracy, and speed are saved on this device. Stop the shift to end recording. There is no automatic upload.',
              ),
              SizedBox(height: 14),
              Text(
                'Use these controls while parked. GPS recording continues automatically when a temporary loss of signal ends.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Not now'),
          ),
          FilledButton(
            key: const Key('allow-tracking'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Allow tracking'),
          ),
        ],
      ),
    );
    if (allowed == true) _disclosureShown = true;
    return allowed == true;
  }

  Future<void> _start({bool resume = false}) async {
    if (_shiftWorking) return;
    if (!await _disclosure() || !mounted) return;
    setState(() {
      _shiftWorking = true;
      _shiftError = null;
    });
    try {
      final status = controller.tracker;
      if (status.permission != 'granted' ||
          !status.precise ||
          !status.locationEnabled ||
          !status.notificationsEnabled) {
        if (!await controller.requestTrackingPermission()) {
          if (mounted) {
            setState(
              () => _shiftError =
                  'Tracking has not started. Enable precise location, device location services, and tracking notifications, then try again.',
            );
          }
          return;
        }
      }
      if (resume) {
        await controller.resumeTracking();
      } else {
        await controller.startShift();
      }
      if (mounted) {
        showMessage(
          context,
          'Shift recording requested. Check GPS status for the first accurate fix.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _shiftError = friendlyError(error));
    } finally {
      if (mounted) setState(() => _shiftWorking = false);
    }
  }

  Future<void> _end() async {
    if (_shiftWorking) return;
    setState(() {
      _shiftWorking = true;
      _shiftError = null;
    });
    try {
      await controller.endShift();
      if (mounted) {
        setState(() {
          _tab = 1;
          _tripFilter = TripFilter.review;
        });
        showMessage(
          context,
          'Shift ended. Review its purpose, places, and mileage.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _shiftError = friendlyError(error));
    } finally {
      if (mounted) setState(() => _shiftWorking = false);
    }
  }

  Future<void> _edit(Trip? trip, {BuildContext? feedbackContext}) async {
    final visibleContext = feedbackContext ?? context;
    final result = await Navigator.of(visibleContext).push<String>(
      MaterialPageRoute(
        builder: (context) => TripEditor(controller: controller, trip: trip),
      ),
    );
    if (!mounted || !visibleContext.mounted) return;
    if (result == 'saved') {
      showMessage(
        visibleContext,
        trip == null ? 'Trip saved for review.' : 'Trip review saved.',
      );
    }
    if (result == 'deleted' && trip != null) {
      showMessage(
        visibleContext,
        'Trip deleted from totals.',
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await controller.restoreTrip(trip.id);
              if (mounted && visibleContext.mounted) {
                showMessage(visibleContext, 'Trip restored.');
              }
            } catch (error) {
              if (mounted && visibleContext.mounted) {
                showMessage(visibleContext, friendlyError(error));
              }
            }
          },
        ),
      );
    }
  }

  Future<void> _showGpsGaps({String? tripId}) =>
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (context) => _GpsGapReviewPage(
            controller: controller,
            initialTripId: tripId,
            onReviewGap: (gap, visibleContext) =>
                _reviewGap(gap, visibleContext: visibleContext),
            onReviewTrip: (trip, visibleContext) =>
                _edit(trip, feedbackContext: visibleContext),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, _) => Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Container(
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: appBorder)),
              ),
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 15),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Row(
                    children: [
                      Container(
                        width: usesLargeText(context) ? 28 : 40,
                        height: usesLargeText(context) ? 28 : 40,
                        decoration: BoxDecoration(
                          color: const Color(0xFF294638),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(Icons.route_rounded, color: appMint),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Miles by KC',
                              style: TextStyle(
                                fontSize: usesLargeText(context) ? 16 : 21,
                                fontWeight: FontWeight.w700,
                                height: 1.15,
                              ),
                            ),
                            if (!usesLargeText(context)) ...[
                              const SizedBox(height: 5),
                              const Text(
                                'Business mileage & trip records',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: appMuted,
                                  height: 1.35,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: !controller.captureStatusKnown
                            ? 'Tracking status is unavailable'
                            : controller.tracker.running
                            ? 'The phone reports tracking is active'
                            : 'Your log is stored on this device',
                        child: Icon(
                          !controller.captureStatusKnown
                              ? Icons.location_disabled_outlined
                              : controller.tracker.running
                              ? Icons.my_location
                              : Icons.phone_android_outlined,
                          color: !controller.captureStatusKnown
                              ? appAmber
                              : controller.tracker.running
                              ? appMint
                              : appMuted,
                          size: 22,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: controller.loading
                      ? const Center(child: CircularProgressIndicator())
                      : IndexedStack(
                          index: _tab,
                          children: [
                            _trackPage(),
                            _tripsPage(),
                            ReportsPage(
                              controller: controller,
                              onReview: _review,
                            ),
                            SettingsPage(controller: controller),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (value) => setState(() => _tab = value),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.navigation_outlined),
            selectedIcon: Icon(Icons.navigation),
            label: 'Track',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Trips',
          ),
          NavigationDestination(
            icon: Icon(Icons.bar_chart_outlined),
            selectedIcon: Icon(Icons.bar_chart),
            label: 'Reports',
          ),
          NavigationDestination(
            icon: Icon(Icons.tune_outlined),
            selectedIcon: Icon(Icons.tune),
            label: 'Settings',
          ),
        ],
      ),
    ),
  );

  Widget _trackPage() {
    final trip = controller.activeTrip;
    final status = controller.tracker;
    final statusKnown = controller.captureStatusKnown;
    final largeText = usesLargeText(context);
    final hasOpenCapture =
        status.running || (!statusKnown && status.sessionId != null);
    final now = DateTime.now();
    final fixAge = status.lastFixTimestampMs == null
        ? null
        : now
              .difference(
                DateTime.fromMillisecondsSinceEpoch(status.lastFixTimestampMs!),
              )
              .inSeconds;
    final stale = status.running && (fixAge == null || fixAge > 30);
    final gapsForReview = controller.gapsForReview;
    final accuracyPoor =
        status.lastAccuracyMeters != null &&
        status.lastAccuracyMeters! > maximumGpsAccuracyMeters;
    final today = shortDate(now);
    final month = today.substring(0, 7);
    final business = controller.visibleTrips.where(
      (record) => record.eligibleForTax,
    );
    final todayMiles = business
        .where((record) => record.date == today)
        .fold(0.0, (sum, record) => sum + record.miles);
    final monthMiles = business
        .where((record) => record.date.startsWith(month))
        .fold(0.0, (sum, record) => sum + record.miles);
    final gpsText = !statusKnown
        ? 'Status unavailable'
        : !status.running
        ? 'Not recording'
        : fixAge == null
        ? 'Waiting for first fix'
        : stale
        ? 'No recent fix'
        : accuracyPoor
        ? 'Accuracy needs attention'
        : 'Receiving GPS fixes';
    final shiftControl = FilledButton.icon(
      key: const Key('shift-button'),
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 64),
        backgroundColor: trip != null || hasOpenCapture
            ? const Color(0xFFFFD3CD)
            : appMint,
        foregroundColor: trip != null || hasOpenCapture
            ? const Color(0xFF542019)
            : const Color(0xFF123825),
      ),
      onPressed: _shiftWorking
          ? null
          : trip != null || hasOpenCapture
          ? _end
          : () => _start(),
      icon: _shiftWorking
          ? const SizedBox(
              width: 19,
              height: 19,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              trip != null || hasOpenCapture
                  ? Icons.stop_rounded
                  : Icons.play_arrow_rounded,
            ),
      label: Text(
        _shiftWorking
            ? 'Saving…'
            : trip != null || hasOpenCapture
            ? 'End shift'
            : 'Start shift',
        textAlign: TextAlign.center,
      ),
    );
    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: ListView(
        key: const PageStorageKey('track-page'),
        padding: const EdgeInsets.all(20),
        children: [
          if (!largeText && trip == null && !hasOpenCapture)
            const PageHeading(
              'YOUR DAY ON THE ROAD',
              'Ready when you are.',
              'A clear record of every business mile.',
            ),
          Container(
            padding: EdgeInsets.all(largeText ? 16 : 23),
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFF20392F), Color(0xFF1B2D31)],
              ),
              border: Border.all(color: const Color(0xFF476D59)),
              borderRadius: BorderRadius.circular(25),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  trip == null ? 'NO ACTIVE SHIFT' : 'SHIFT OPEN',
                  style: const TextStyle(
                    color: appMint,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.3,
                  ),
                ),
                if (trip != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    '${now.toUtc().difference(trip.startedAt).inMinutes.clamp(0, 100000)} min elapsed',
                    style: const TextStyle(color: appMuted, fontSize: 12),
                  ),
                ],
                if (largeText) ...[const SizedBox(height: 14), shiftControl],
                const SizedBox(height: 22),
                Semantics(
                  label:
                      '${(trip?.miles ?? 0).toStringAsFixed(2)} miles this shift',
                  excludeSemantics: true,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      (trip?.miles ?? 0).toStringAsFixed(2),
                      style: TextStyle(
                        fontSize: largeText ? 36 : 68,
                        fontWeight: FontWeight.w600,
                        letterSpacing: -3,
                        height: 1.05,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                const Text(
                  'miles this shift',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFC3D8CD), fontSize: 13),
                ),
                if (!largeText) ...[const SizedBox(height: 24), shiftControl],
                const SizedBox(height: 12),
                const Text(
                  'Use controls while parked.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFFC3D8CD), fontSize: 12),
                ),
                if (trip != null && !status.running && statusKnown) ...[
                  const SizedBox(height: 15),
                  OutlinedButton.icon(
                    key: const Key('resume-tracking'),
                    onPressed: _shiftWorking
                        ? null
                        : () => _start(resume: true),
                    icon: const Icon(Icons.gps_fixed),
                    label: const Text('Resume tracking'),
                  ),
                ],
              ],
            ),
          ),
          FormError(_shiftError),
          if (controller.problem != null)
            NoticeCard(
              title: 'Something needs attention',
              message: controller.problem!,
              warning: true,
              action: TextButton.icon(
                onPressed: () async {
                  try {
                    await controller.refresh();
                    controller.clearProblem();
                  } catch (error) {
                    if (mounted) showMessage(context, friendlyError(error));
                  }
                },
                icon: const Icon(Icons.refresh),
                label: const Text('Retry sync'),
              ),
            ),
          if (!statusKnown)
            const NoticeCard(
              title: 'Tracking status is unavailable',
              warning: true,
              message:
                  'The phone could not confirm whether location capture is running. Check the phone’s tracking indicator and retry sync. Your saved trip log remains available, and you can still request End shift.',
            ),
          if (trip != null && !status.running && statusKnown)
            NoticeCard(
              title: 'The shift is open, but GPS is stopped',
              warning: true,
              message:
                  status.interruptionReason ??
                  'Resume recording explicitly or end the shift. The unrecorded interval must be reviewed.',
            ),
          if (status.permission == 'denied' ||
              status.permission == 'deniedForever' ||
              status.permission == 'restricted' ||
              (!status.locationEnabled && _disclosureShown) ||
              (!status.notificationsEnabled && _disclosureShown))
            NoticeCard(
              title: 'Tracking permission is not ready',
              warning: true,
              message:
                  'Enable precise location and device location services. Android also needs tracking notifications so you can see and stop an active shift.',
              action: OutlinedButton(
                onPressed: () async {
                  try {
                    await controller.openDeviceSettings();
                  } catch (error) {
                    if (mounted) showMessage(context, friendlyError(error));
                  }
                },
                child: const Text('Open device settings'),
              ),
            ),
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Tracking status',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                KeyValueRow(
                  'GPS',
                  gpsText,
                  warning: !statusKnown || stale || accuracyPoor,
                ),
                KeyValueRow(
                  'Accuracy',
                  status.lastAccuracyMeters == null
                      ? 'Waiting for GPS'
                      : '± ${status.lastAccuracyMeters!.round()} m',
                  warning: accuracyPoor,
                ),
                KeyValueRow(
                  'Last capture',
                  fixAge == null
                      ? 'No fix yet'
                      : '${fixAge.clamp(0, 100000)} seconds ago',
                  warning: stale,
                ),
                KeyValueRow(
                  'Waiting to save',
                  statusKnown
                      ? '${status.pendingCount} captures'
                      : 'Unknown until status recovers',
                  warning: status.pendingCount > 0,
                ),
                const SizedBox(height: 9),
                Text(
                  !statusKnown
                      ? 'The last capture and accuracy are historical until the phone confirms current tracking.'
                      : status.running && status.supportsBackground
                      ? 'The phone reports tracking is active. It can continue behind other apps, but permissions, force-stop, power settings, or the OS may interrupt it.'
                      : 'Start or resume a shift to record location. Check this status after permissions or power settings change.',
                  style: const TextStyle(
                    color: appMuted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final largeText = MediaQuery.textScalerOf(context).scale(14) > 22;
              final first = _stat('Today · business', todayMiles);
              final second = _stat('This month · business', monthMiles);
              return largeText
                  ? Column(children: [first, second])
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: first),
                        const SizedBox(width: 12),
                        Expanded(child: second),
                      ],
                    );
            },
          ),
          const Padding(
            padding: EdgeInsets.only(bottom: 20),
            child: Text(
              'Only completed, reviewed business trips count here.',
              textAlign: TextAlign.center,
              style: TextStyle(color: appMuted, fontSize: 12),
            ),
          ),
          if (controller.reviewCount > 0 || gapsForReview.isNotEmpty)
            NoticeCard(
              title: '${controller.reviewCount} trip(s) need review',
              warning: true,
              message: gapsForReview.isEmpty
                  ? 'Check the trip details before reporting.'
                  : '${gapsForReview.length} GPS gap(s) remain unresolved. Check details and verified distance before reporting.',
              action: FilledButton.icon(
                key: const Key('review-records'),
                onPressed: _review,
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Review records'),
              ),
            ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _stat(String title, double value) => SurfaceCard(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: const TextStyle(color: appMuted, fontSize: 12)),
        const SizedBox(height: 8),
        Text(
          '${value.toStringAsFixed(2)} mi',
          style: const TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            letterSpacing: -.5,
          ),
        ),
      ],
    ),
  );

  Widget _tripsPage() {
    final openGaps = controller.gapsForReview;
    final affectedTripIds = openGaps.map((gap) => gap.tripId).toSet();
    final tripsWithSignalHistory =
        controller.gaps.map((gap) => gap.tripId).toSet();
    final affectedTrips = affectedTripIds.length;
    final records =
        controller.trips
            .where(
              (trip) => switch (_tripFilter) {
                TripFilter.deleted => trip.isDeleted,
                TripFilter.review =>
                  !trip.isDeleted && !trip.isActive && trip.reviewRequired,
                TripFilter.business => !trip.isDeleted && trip.isBusiness,
                TripFilter.personal =>
                  !trip.isDeleted &&
                      !trip.isBusiness &&
                      trip.category != TripCategory.unclassified,
                TripFilter.all => !trip.isDeleted,
              },
            )
            .toList()
          ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
    return RefreshIndicator(
      onRefresh: controller.refresh,
      child: ListView(
        key: const PageStorageKey('trips-page'),
        padding: const EdgeInsets.all(20),
        children: [
          const PageHeading(
            'YOUR JOURNAL',
            'Trip log',
            'Review the details while they are fresh.',
          ),
          FilledButton.icon(
            key: const Key('add-manual-trip'),
            onPressed: () => _edit(null),
            icon: const Icon(Icons.add_rounded),
            label: const Text('Add an odometer trip'),
          ),
          const SizedBox(height: 20),
          DropdownButtonFormField<TripFilter>(
            key: ValueKey(_tripFilter),
            initialValue: _tripFilter,
            decoration: const InputDecoration(labelText: 'Show'),
            isExpanded: true,
            items: const [
              DropdownMenuItem(value: TripFilter.all, child: Text('All trips')),
              DropdownMenuItem(
                value: TripFilter.review,
                child: Text('Needs review'),
              ),
              DropdownMenuItem(
                value: TripFilter.business,
                child: Text('Business'),
              ),
              DropdownMenuItem(
                value: TripFilter.personal,
                child: Text('Personal & commute'),
              ),
              DropdownMenuItem(
                value: TripFilter.deleted,
                child: Text('Deleted trips'),
              ),
            ],
            onChanged: (value) => setState(() => _tripFilter = value!),
          ),
          const SizedBox(height: 20),
          if (openGaps.isNotEmpty && _tripFilter != TripFilter.deleted)
            NoticeCard(
              key: const Key('gps-gap-summary'),
              title:
                  '$affectedTrips ${affectedTrips == 1 ? "trip needs" : "trips need"} GPS review',
              warning: true,
              message:
                  '${openGaps.length} missing ${openGaps.length == 1 ? "interval" : "intervals"}. Check the affected trips before reporting.',
              action: OutlinedButton.icon(
                key: const Key('view-gps-gaps'),
                onPressed: () => _showGpsGaps(),
                icon: const Icon(Icons.gps_off_outlined),
                label: const Text('View GPS gaps'),
              ),
            ),
          if (records.isEmpty)
            NoticeCard(
              title: _tripFilter == TripFilter.review
                  ? 'No trips awaiting review'
                  : 'No trips in this view',
              message: _tripFilter == TripFilter.deleted
                  ? 'Deleted trips can be restored here.'
                  : 'Start a shift or add a trip from your vehicle odometer.',
            ),
          for (final trip in records)
            _tripCard(
              trip,
              hasGaps: affectedTripIds.contains(trip.id),
              hasSignalHistory: tripsWithSignalHistory.contains(trip.id),
            ),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _tripCard(
    Trip trip, {
    required bool hasGaps,
    required bool hasSignalHistory,
  }) => SurfaceCard(
    key: Key('trip-card-${trip.id}'),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          spacing: 20,
          runSpacing: 7,
          children: [
            Text(
              trip.date,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
            ),
            Text(
              '${trip.miles.toStringAsFixed(2)} mi',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 23),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 7,
          runSpacing: 7,
          children: [
            RecordTag(categoryLabel(trip.category)),
            RecordTag(distanceSourceLabel(trip.source)),
            if (trip.isDeleted)
              const RecordTag('Deleted', warning: true)
            else if (trip.isActive)
              const RecordTag('In progress', warning: true)
            else if (trip.reviewRequired)
              const RecordTag('Review required', warning: true)
            else
              const RecordTag('Reviewed'),
            if (trip.correctedMiles != null) const RecordTag('Corrected'),
          ],
        ),
        const SizedBox(height: 14),
        Text(
          '${trip.startPlace.isEmpty ? "Starting place needed" : trip.startPlace} to ${trip.endPlace.isEmpty ? "Destination needed" : trip.endPlace}',
          style: const TextStyle(fontSize: 14, height: 1.4),
        ),
        const SizedBox(height: 8),
        Text(
          trip.purpose.isEmpty
              ? 'Add the purpose of this drive.'
              : trip.purpose,
          style: const TextStyle(color: appMuted, fontSize: 13, height: 1.45),
        ),
        if (hasSignalHistory && !trip.isDeleted) ...[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: Key('trip-signal-map-${trip.id}'),
            icon: const Icon(Icons.map_outlined),
            label: const Text('GPS signal map'),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (context) =>
                    _TripSignalMapPage(controller: controller, trip: trip),
              ),
            ),
          ),
          const Text(
            'Opening the map shares the viewed area with OpenStreetMap.',
            style: TextStyle(color: appMuted, fontSize: 12),
          ),
        ],
        if (!trip.isActive && trip.unresolvedGapCount > 0) ...[
          const SizedBox(height: 9),
          Text(
            '${trip.unresolvedGapCount} unresolved GPS ${trip.unresolvedGapCount == 1 ? "gap" : "gaps"}',
            style: const TextStyle(color: appAmber, fontSize: 13),
          ),
          if (hasGaps)
            TextButton.icon(
              key: Key('trip-gaps-${trip.id}'),
              onPressed: () => _showGpsGaps(tripId: trip.id),
              icon: const Icon(Icons.list_alt_outlined),
              label: const Text('See missing intervals'),
            ),
        ],
        const SizedBox(height: 14),
        if (trip.isDeleted)
          OutlinedButton.icon(
            key: Key('restore-${trip.id}'),
            onPressed: controller.working
                ? null
                : () async {
                    try {
                      await controller.restoreTrip(trip.id);
                      if (mounted) showMessage(context, 'Trip restored.');
                    } catch (error) {
                      if (mounted) showMessage(context, friendlyError(error));
                    }
                  },
            icon: const Icon(Icons.restore),
            label: const Text('Restore trip'),
          )
        else if (trip.isActive)
          TextButton(
            onPressed: () => setState(() => _tab = 0),
            child: const Text('View active shift'),
          )
        else
          OutlinedButton.icon(
            key: Key('edit-${trip.id}'),
            onPressed: () => _edit(trip),
            icon: const Icon(Icons.edit_outlined),
            label: const Text('Review or edit'),
          ),
      ],
    ),
  );

  Future<void> _reviewGap(
    MileageGap gap, {
    required BuildContext visibleContext,
  }) async {
    final matching = controller.trips.where((trip) => trip.id == gap.tripId);
    final trip = matching.isEmpty ? null : matching.first;
    final action = await showDialog<String>(
      context: visibleContext,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('GPS gap'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              trip == null ? 'Trip details unavailable' : _gapTripTitle(trip),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            Text(_gapIntervalLabel(gap)),
            const SizedBox(height: 6),
            const Text(
              'Times use this phone’s local time.',
              style: TextStyle(color: appMuted, fontSize: 12),
            ),
            const SizedBox(height: 12),
            Text(gap.reason),
            const SizedBox(height: 12),
            SizedBox(
              width: double.maxFinite,
              child: _GapLocationsView(gap: gap, controller: controller),
            ),
            const Divider(height: 24),
            if (trip != null && trip.source == TripSource.gps)
              Text('GPS recorded for the whole trip: ${trip.measuredMiles.toStringAsFixed(2)} mi.'),
            const Text(
              'Check these locations and times against your driving history. To verify mileage, use vehicle odometer readings from the start and end of the whole trip, or a dated record covering the same drive. The two pins alone cannot tell you how far you drove.',
            ),
            const SizedBox(height: 8),
            const Text(
              'Choose “Edit affected trip” and turn on “Correct the total miles” to enter your evidence. Keep the gap for review if the distance is still uncertain.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Keep for review'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, 'dismiss'),
            child: const Text('Checked · dismiss gap'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'edit'),
            child: const Text('Edit affected trip'),
          ),
        ],
      ),
    );
    if (!mounted || !visibleContext.mounted) return;
    if (action == 'dismiss') {
      try {
        await controller.dismissGap(gap.id);
        if (mounted && visibleContext.mounted) {
          showMessage(
            visibleContext,
            'Gap marked checked. Review the trip before reporting.',
          );
        }
      } catch (error) {
        if (mounted && visibleContext.mounted) {
          showMessage(visibleContext, friendlyError(error));
        }
      }
    }
    if (action == 'edit' && mounted && visibleContext.mounted) {
      final matching = controller.trips
          .where((trip) => trip.id == gap.tripId && !trip.isDeleted)
          .toList();
      if (matching.isEmpty) {
        showMessage(
          visibleContext,
          'The affected trip is not in this view. Check Deleted trips or restore its backup.',
        );
      } else if (matching.first.isActive) {
        showMessage(
          visibleContext,
          'End the active shift before correcting its mileage.',
        );
      } else {
        await _edit(matching.first, feedbackContext: visibleContext);
      }
    }
  }
}

class _GapLocationsView extends StatefulWidget {
  const _GapLocationsView({
    required this.gap,
    required this.controller,
    this.loadStreetMap = false,
    super.key,
  });
  final MileageGap gap;
  final MileageController controller;
  final bool loadStreetMap;

  @override
  State<_GapLocationsView> createState() => _GapLocationsViewState();
}

class _GapLocationsViewState extends State<_GapLocationsView> {
  late Future<GapLocations> _locations = widget.controller.gapLocations(widget.gap);
  String? _mapError;

  Widget _endpoint(String title, GpsPoint? point, String unavailable) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
        if (point == null)
          Text(unavailable)
        else ...[
          Text('${_gapTimestamp(point.capturedAt)} · accuracy ±${point.accuracyMeters.ceil()} m'),
          SelectableText('${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}'),
          TextButton(
            onPressed: () async {
              try {
                await widget.controller.openGapLocation(point);
              } catch (_) {
                if (mounted) setState(() => _mapError = 'The map could not open. Copy the coordinates above to look up the location.');
              }
            },
            child: const Text('Open in Google Maps'),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<GapLocations>(
    future: _locations,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Saved locations could not be read.'),
            TextButton(
              onPressed: () => setState(() => _locations = widget.controller.gapLocations(widget.gap)),
              child: const Text('Try again'),
            ),
          ],
        );
      }
      final locations = snapshot.data;
      if (locations == null) return const Text('Checking saved locations…');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (locations.before != null || locations.after != null) ...[
            GapMap(
              before: locations.before,
              after: locations.after,
              loadStreetMap: widget.loadStreetMap,
            ),
            const SizedBox(height: 16),
          ],
          _endpoint('Last reliable location before the gap', locations.before,
              'No reliable location was saved on or before the start of this gap.'),
          const SizedBox(height: 12),
          _endpoint('First reliable location after the gap', locations.after,
              widget.gap.endedAt == null
                  ? 'Tracking has no recorded resume time for this gap.'
                  : 'No reliable location was saved on or after the end of this gap.'),
          if (_mapError != null) Text(_mapError!),
        ],
      );
    },
  );
}

String _gapClock(DateTime value) {
  final time = value.toLocal();
  return '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';
}

String _gapTimestamp(DateTime value) =>
    '${shortDate(value.toLocal())} · ${_gapClock(value)}';

String _gapIntervalLabel(MileageGap gap) {
  final end = gap.endedAt;
  if (end == null) return '${_gapTimestamp(gap.startedAt)} · end not recorded';
  final sameDay =
      shortDate(gap.startedAt.toLocal()) == shortDate(end.toLocal());
  return '${_gapTimestamp(gap.startedAt)} to ${sameDay ? _gapClock(end) : _gapTimestamp(end)}';
}

String _gapTripTitle(Trip trip) =>
    '${trip.date} · ${categoryLabel(trip.category)}';

class _TripSignalMapPage extends StatefulWidget {
  const _TripSignalMapPage({required this.controller, required this.trip});

  final MileageController controller;
  final Trip trip;

  @override
  State<_TripSignalMapPage> createState() => _TripSignalMapPageState();
}

class _TripSignalMapPageState extends State<_TripSignalMapPage> {
  String? _selectedId;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('GPS signal map')),
    body: SafeArea(
      top: false,
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          final gaps = widget.controller.gaps
              .where((gap) => gap.tripId == widget.trip.id)
              .toList();
          if (gaps.isEmpty) {
            return const Center(child: Text('No saved signal intervals.'));
          }
          final index = gaps.indexWhere((gap) => gap.id == _selectedId);
          final page = index < 0 ? 0 : index;
          final gap = gaps[page];
          final trip = widget.controller.trips.firstWhere(
            (trip) => trip.id == gap.tripId,
            orElse: () => widget.trip,
          );
          return ListView(
            padding: const EdgeInsets.all(20),
            children: [
              Text(_gapTripTitle(trip)),
              if (gaps.length > 1) ...[
                const SizedBox(height: 12),
                _GapPager(
                  prefix: 'signal-map-interval',
                  count: gaps.length,
                  page: page,
                  pageSize: 1,
                  noun: 'Interval',
                  onChanged: (next) =>
                      setState(() => _selectedId = gaps[next].id),
                ),
              ],
              const SizedBox(height: 16),
              Text(
                switch (gap.status) {
                  GapStatus.recovered => 'GPS signal recovered',
                  GapStatus.open when trip.isActive => 'Shift in progress',
                  GapStatus.open => 'Recording interruption',
                  GapStatus.resolved => 'Trip mileage verified',
                  GapStatus.dismissed => 'Interval checked',
                },
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Text(_gapIntervalLabel(gap)),
              const SizedBox(height: 8),
              Text(
                gap.status == GapStatus.recovered
                    ? 'Recording resumed automatically. The missing section adds no estimated miles.'
                    : gap.reason,
              ),
              const SizedBox(height: 16),
              _GapLocationsView(
                key: ValueKey((gap.id, gap.status, gap.startedAt, gap.endedAt)),
                gap: gap,
                controller: widget.controller,
                loadStreetMap: true,
              ),
            ],
          );
        },
      ),
    ),
  );
}

class _GpsGapReviewPage extends StatefulWidget {
  const _GpsGapReviewPage({
    required this.controller,
    required this.onReviewGap,
    required this.onReviewTrip,
    this.initialTripId,
  });

  final MileageController controller;
  final Future<void> Function(MileageGap, BuildContext) onReviewGap;
  final Future<void> Function(Trip, BuildContext) onReviewTrip;
  final String? initialTripId;

  @override
  State<_GpsGapReviewPage> createState() => _GpsGapReviewPageState();
}

class _GpsGapReviewPageState extends State<_GpsGapReviewPage> {
  static const _pageSize = 5;
  final _scroll = ScrollController();
  final _intervalStart = GlobalKey();
  final _intervalPages = <String, int>{};
  String? _expandedTripId;
  int _tripPage = 0;

  List<MapEntry<String, List<MileageGap>>> _groups() {
    final grouped = <String, List<MileageGap>>{};
    for (final gap in widget.controller.gapsForReview) {
      (grouped[gap.tripId] ??= []).add(gap);
    }
    for (final gaps in grouped.values) {
      gaps.sort((a, b) {
        final byTime = a.startedAt.compareTo(b.startedAt);
        return byTime == 0 ? a.id.compareTo(b.id) : byTime;
      });
    }
    final tripStarts = {
      for (final trip in widget.controller.trips) trip.id: trip.startedAt,
    };
    return grouped.entries.toList()..sort((a, b) {
      final byTime = (tripStarts[b.key] ?? b.value.first.startedAt).compareTo(
        tripStarts[a.key] ?? a.value.first.startedAt,
      );
      return byTime == 0 ? a.key.compareTo(b.key) : byTime;
    });
  }

  @override
  void initState() {
    super.initState();
    _expandedTripId = widget.initialTripId;
    if (widget.initialTripId != null) {
      final index = _groups().indexWhere(
        (group) => group.key == widget.initialTripId,
      );
      if (index >= 0) _tripPage = index ~/ _pageSize;
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('GPS gaps')),
    body: SafeArea(
      top: false,
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (context, _) {
          final groups = _groups();
          final gapCount = groups.fold<int>(
            0,
            (total, group) => total + group.value.length,
          );
          final lastPage = groups.isEmpty
              ? 0
              : (groups.length - 1) ~/ _pageSize;
          final selectedIndex = groups.indexWhere(
            (group) => group.key == _expandedTripId,
          );
          final page = selectedIndex < 0
              ? _tripPage.clamp(0, lastPage)
              : selectedIndex ~/ _pageSize;
          final visible = groups.skip(page * _pageSize).take(_pageSize);
          final tripsById = {
            for (final trip in widget.controller.trips) trip.id: trip,
          };
          return ListView(
            controller: _scroll,
            key: const Key('gps-gap-review-list'),
            padding: const EdgeInsets.all(20),
            children: [
              if (groups.isEmpty)
                NoticeCard(
                  title: 'No unresolved GPS gaps',
                  message:
                      'Your review history is retained. Review any remaining trip details before reporting.',
                  action: FilledButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Return to trip log'),
                  ),
                )
              else ...[
                Text(
                  '$gapCount ${gapCount == 1 ? "interval" : "intervals"} across ${groups.length} ${groups.length == 1 ? "trip" : "trips"}',
                  key: const Key('gps-gap-review-count'),
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                const Text(
                  'Missing GPS is not estimated mileage. Use verified records to review each affected trip.',
                  style: TextStyle(color: appMuted, height: 1.45),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Interval times use this phone’s local time.',
                  style: TextStyle(color: appMuted, fontSize: 12),
                ),
                const SizedBox(height: 20),
                for (final group in visible)
                  _groupCard(group, tripsById[group.key]),
                if (groups.length > _pageSize)
                  _GapPager(
                    prefix: 'gap-trip-pages',
                    count: groups.length,
                    page: page,
                    pageSize: _pageSize,
                    noun: 'Trips',
                    onChanged: (value) {
                      setState(() {
                        _tripPage = value;
                        _expandedTripId = null;
                      });
                      if (_scroll.hasClients) _scroll.jumpTo(0);
                    },
                  ),
              ],
            ],
          );
        },
      ),
    ),
  );

  Widget _groupCard(MapEntry<String, List<MileageGap>> group, Trip? trip) {
    final gaps = group.value;
    final expanded = _expandedTripId == group.key;
    final page = (_intervalPages[group.key] ?? 0).clamp(
      0,
      (gaps.length - 1) ~/ _pageSize,
    );
    final reasons = gaps.map((gap) => gap.reason).toSet();
    return SurfaceCard(
      key: Key('gap-group-${group.key}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            trip == null ? 'Trip details unavailable' : _gapTripTitle(trip),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16),
          ),
          if (trip != null) ...[
            const SizedBox(height: 8),
            Text(
              '${trip.startPlace.isEmpty ? "Starting place needed" : trip.startPlace} to ${trip.endPlace.isEmpty ? "Destination needed" : trip.endPlace}',
              maxLines: expanded ? null : 2,
              overflow: expanded ? TextOverflow.visible : TextOverflow.ellipsis,
              style: const TextStyle(height: 1.4),
            ),
            const SizedBox(height: 6),
            Text(
              'Started ${_gapTimestamp(trip.startedAt)} · ${trip.miles.toStringAsFixed(2)} recorded mi',
              style: const TextStyle(
                color: appMuted,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            '${gaps.length} unresolved ${gaps.length == 1 ? "interval" : "intervals"}',
            style: const TextStyle(
              color: appAmber,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            reasons.length == 1
                ? reasons.first
                : '${reasons.length} recorded causes · open intervals for details',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: appMuted, fontSize: 13, height: 1.45),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: Key('gap-expand-${group.key}'),
            onPressed: () =>
                setState(() => _expandedTripId = expanded ? null : group.key),
            icon: Icon(expanded ? Icons.expand_less : Icons.expand_more),
            label: Text(expanded ? 'Hide intervals' : 'Show intervals'),
          ),
          if (expanded) ...[
            const SizedBox(height: 10),
            if (trip != null && !trip.isDeleted && !trip.isActive)
              FilledButton.icon(
                key: Key('gap-edit-trip-${trip.id}'),
                onPressed: () => widget.onReviewTrip(trip, context),
                icon: const Icon(Icons.fact_check_outlined),
                label: const Text('Review affected trip'),
              )
            else if (trip?.isActive == true)
              const Text(
                'This shift is still open. End it before correcting the trip total.',
                style: TextStyle(color: appAmber, height: 1.45),
              )
            else if (trip?.isDeleted == true)
              const Text(
                'Restore this trip from Deleted trips before editing its details.',
                style: TextStyle(color: appAmber, height: 1.45),
              ),
            SizedBox(key: _intervalStart, height: 12),
            for (
              var index = page * _pageSize;
              index < gaps.length && index < (page + 1) * _pageSize;
              index++
            ) ...[
              const Divider(height: 24),
              Text(
                'Interval ${index + 1} · ${_gapIntervalLabel(gaps[index])}',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                gaps[index].reason,
                style: const TextStyle(color: appMuted, height: 1.45),
              ),
              const SizedBox(height: 10),
              OutlinedButton(
                key: Key('gap-review-${gaps[index].id}'),
                onPressed: () => widget.onReviewGap(gaps[index], context),
                child: Text('Review interval ${index + 1}'),
              ),
            ],
            if (gaps.length > _pageSize) ...[
              const SizedBox(height: 16),
              _GapPager(
                prefix: 'gap-interval-pages-${group.key}',
                count: gaps.length,
                page: page,
                pageSize: _pageSize,
                noun: 'Intervals',
                onChanged: (value) {
                  setState(() => _intervalPages[group.key] = value);
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    final target = _intervalStart.currentContext;
                    if (mounted && target != null) {
                      Scrollable.ensureVisible(target, alignment: .1);
                    }
                  });
                },
              ),
            ],
          ],
        ],
      ),
    );
  }
}

class _GapPager extends StatelessWidget {
  const _GapPager({
    required this.prefix,
    required this.count,
    required this.page,
    required this.pageSize,
    required this.noun,
    required this.onChanged,
  });
  final String prefix;
  final int count;
  final int page;
  final int pageSize;
  final String noun;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        pageSize == 1
            ? '$noun ${page + 1} of $count'
            : '$noun ${page * pageSize + 1}–${((page + 1) * pageSize).clamp(1, count)} of $count',
        key: Key('$prefix-count'),
        textAlign: TextAlign.center,
        style: const TextStyle(color: appMuted, height: 1.4),
      ),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.center,
        spacing: 8,
        runSpacing: 8,
        children: [
          OutlinedButton.icon(
            key: Key('$prefix-previous'),
            onPressed: page == 0 ? null : () => onChanged(page - 1),
            icon: const Icon(Icons.chevron_left),
            label: const Text('Previous'),
          ),
          OutlinedButton.icon(
            key: Key('$prefix-next'),
            onPressed: (page + 1) * pageSize >= count
                ? null
                : () => onChanged(page + 1),
            icon: const Icon(Icons.chevron_right),
            label: const Text('Next'),
          ),
        ],
      ),
    ],
  );
}
