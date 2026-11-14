import 'package:flutter/material.dart';

import '../data/mileage_models.dart';
import 'controller.dart';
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
                'Use these controls while parked. The phone can still interrupt tracking; review any gaps before reporting.',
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

  Future<void> _edit(Trip? trip) async {
    final result = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (context) => TripEditor(controller: controller, trip: trip),
      ),
    );
    if (!mounted) return;
    if (result == 'saved') {
      showMessage(
        context,
        trip == null ? 'Trip saved for review.' : 'Trip review saved.',
      );
    }
    if (result == 'deleted' && trip != null) {
      showMessage(
        context,
        'Trip deleted from totals.',
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            try {
              await controller.restoreTrip(trip.id);
              if (mounted) showMessage(context, 'Trip restored.');
            } catch (error) {
              if (mounted) showMessage(context, friendlyError(error));
            }
          },
        ),
      );
    }
  }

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
          if (controller.reviewCount > 0 || controller.openGaps.isNotEmpty)
            NoticeCard(
              title: '${controller.reviewCount} trip(s) need review',
              warning: true,
              message:
                  '${controller.openGaps.length} GPS gap(s) remain unresolved. Check details and verified distance before reporting.',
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
          if (controller.openGaps.isNotEmpty &&
              _tripFilter != TripFilter.deleted)
            NoticeCard(
              title: 'Unmeasured GPS intervals',
              warning: true,
              message:
                  'A missing interval is not estimated mileage. Correct the affected trip using a verified total, or dismiss a gap only after checking your records.',
              action: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: controller.openGaps
                    .map(
                      (gap) => Padding(
                        padding: const EdgeInsets.only(top: 9),
                        child: OutlinedButton.icon(
                          onPressed: () => _reviewGap(gap),
                          icon: const Icon(Icons.gps_off_outlined),
                          label: Text(
                            'Review gap · ${shortDate(gap.startedAt.toLocal())}',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    )
                    .toList(),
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
          for (final trip in records) _tripCard(trip),
          const SizedBox(height: 20),
        ],
      ),
    );
  }

  Widget _tripCard(Trip trip) => SurfaceCard(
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
        if (trip.unresolvedGapCount > 0) ...[
          const SizedBox(height: 9),
          Text(
            '${trip.unresolvedGapCount} unresolved GPS gap(s)',
            style: const TextStyle(color: appAmber, fontSize: 13),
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

  Future<void> _reviewGap(MileageGap gap) async {
    final action = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Review this GPS gap'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(gap.reason),
              const SizedBox(height: 12),
              const Text(
                'If mileage is missing, edit the affected trip and enter its verified total plus the supporting reason. Dismiss only if you checked your records and no correction is needed.',
              ),
            ],
          ),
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
    if (!mounted) return;
    if (action == 'dismiss') {
      try {
        await controller.dismissGap(gap.id);
        if (mounted) {
          showMessage(
            context,
            'Gap marked checked. Review the trip before reporting.',
          );
        }
      } catch (error) {
        if (mounted) showMessage(context, friendlyError(error));
      }
    }
    if (action == 'edit' && mounted) {
      final matching = controller.trips
          .where((trip) => trip.id == gap.tripId && !trip.isDeleted)
          .toList();
      if (matching.isEmpty) {
        showMessage(
          context,
          'The affected trip is not in this view. Check Deleted trips or restore its backup.',
        );
      } else if (matching.first.isActive) {
        showMessage(
          context,
          'End the active shift before correcting its mileage.',
        );
      } else {
        await _edit(matching.first);
      }
    }
  }
}
