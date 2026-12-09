import 'package:flutter/material.dart';

import '../data/mileage_models.dart';
import 'controller.dart';
import 'widgets.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.controller, super.key});
  final MileageController controller;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _driver;
  late final TextEditingController _vehicle;
  late final TextEditingController _rate;
  bool _autoRate = true;
  bool _dirty = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final settings = widget.controller.settings;
    _driver = TextEditingController(text: settings.driverName);
    _vehicle = TextEditingController(text: settings.vehicle);
    _rate = TextEditingController(
      text: settings.manualRate?.toStringAsFixed(3) ?? '',
    );
    _autoRate = settings.autoRate;
    for (final input in [_driver, _vehicle, _rate]) {
      input.addListener(() {
        _dirty = true;
      });
    }
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Polling status cannot overwrite a partially edited settings form.
    if (!_dirty && !_saving) {
      final settings = widget.controller.settings;
      _driver.text = settings.driverName;
      _vehicle.text = settings.vehicle;
      _rate.text = settings.manualRate?.toStringAsFixed(3) ?? '';
      _autoRate = settings.autoRate;
      _dirty = false;
    }
  }

  @override
  void dispose() {
    _driver.dispose();
    _vehicle.dispose();
    _rate.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    setState(() => _error = null);
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      await widget.controller.saveSettings(
        DriverSettings(
          driverName: _driver.text.trim(),
          vehicle: _vehicle.text.trim(),
          autoRate: _autoRate,
          manualRate: _autoRate ? null : double.parse(_rate.text),
          geocodeEnabled: false,
        ),
      );
      _dirty = false;
      if (mounted) {
        showMessage(
          context,
          'Settings saved. Existing trip details stay attached to their records.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _error = friendlyError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _privacy() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: DraggableScrollableSheet(
          expand: false,
          initialChildSize: .8,
          minChildSize: .4,
          maxChildSize: .95,
          builder: (context, scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 30),
            children: [
              Text(
                'Your data stays under your control',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 20),
              const Text(
                'While a shift runs, Miles by KC records precise location, capture time, accuracy, and speed, including when the screen is locked or another app is open. Native capture runs only after an explicit start or resume.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 16),
              const Text(
                'Trips, original captures, corrections, and audit history are stored in this app’s local database. This app has no advertising SDK, analytics, account, automatic upload, or cloud synchronization. Place names are entered manually.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 16),
              const Text(
                'Opening the street map requests tiles from OpenStreetMap for the area you view. Your GPS pins are drawn on your phone. Tapping “Open in Google Maps” sends the coordinates of that point to Google Maps.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 16),
              const Text(
                'The app does not apply its own database or backup encryption. Use your phone’s screen lock and keep exported files private. Sharing sends only the file you explicitly choose to the destination you select.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 16),
              const Text(
                'Deleting a trip removes it from totals but keeps a recoverable record and audit history. Restore it from the Deleted filter. Uninstalling can erase local records; save a backup before changing phones.',
                style: TextStyle(height: 1.5),
              ),
              const SizedBox(height: 16),
              const Text(
                'OS backups, exported files, and copies in other apps have their own retention. Deleting this app does not recall those copies. For complete erasure, remove app data and separately remove your exported and OS backup copies.',
                style: TextStyle(height: 1.5),
              ),
              if (widget.controller.supportEnabled) ...[
                const SizedBox(height: 16),
                const Text(
                  'The optional support link opens Buy Me a Coffee. No trip information is included. The external site manages its own cookies and payments.',
                  style: TextStyle(height: 1.5),
                ),
              ],
              const SizedBox(height: 24),
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Done'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rate = standardMileageRate(DateTime.now());
    return ListView(
      key: const PageStorageKey('settings-page'),
      padding: const EdgeInsets.all(20),
      children: [
        const PageHeading(
          'MAKE IT YOURS',
          'Settings',
          'Your vehicle. Your records. Your choice.',
        ),
        if (widget.controller.supportEnabled)
          SurfaceCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Support Miles by KC',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Optional support for KC’s work. Tipping doesn’t unlock app features.',
                  style: TextStyle(color: appMuted, height: 1.5),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const Key('support-button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: appAmber,
                    foregroundColor: const Color(0xFF382807),
                  ),
                  onPressed: () async {
                    try {
                      await widget.controller.openSupport();
                    } catch (error) {
                      if (context.mounted) {
                        showMessage(context, friendlyError(error));
                      }
                    }
                  },
                  icon: const Icon(Icons.coffee_outlined),
                  label: const Text(
                    'Buy Me a Coffee',
                    textAlign: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
        SurfaceCard(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Driver & vehicle',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 20),
                TextFormField(
                  key: const Key('driver-name'),
                  controller: _driver,
                  decoration: const InputDecoration(
                    labelText: 'Driver name',
                    hintText: 'Name on your reports',
                  ),
                  maxLength: 160,
                  enabled: !_saving,
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 8),
                TextFormField(
                  key: const Key('default-vehicle'),
                  controller: _vehicle,
                  decoration: const InputDecoration(
                    labelText: 'Default vehicle',
                    hintText: 'e.g. 2019 Toyota Camry · plate 123ABC',
                  ),
                  maxLength: 160,
                  enabled: !_saving,
                ),
                const Divider(height: 30),
                Text(
                  'Deduction estimate',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 10),
                SwitchListTile.adaptive(
                  key: const Key('automatic-rate'),
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Use official rates by trip date'),
                  subtitle: const Text(
                    'An unknown year is left unestimated until verified.',
                  ),
                  value: _autoRate,
                  onChanged: _saving
                      ? null
                      : (value) => setState(() {
                          _autoRate = value;
                          _dirty = true;
                        }),
                ),
                const SizedBox(height: 12),
                if (_autoRate)
                  Text(
                    rate == null
                        ? 'No verified current-year rate is bundled.'
                        : 'Today’s rate: \$${rate.toStringAsFixed(3)} per business mile.',
                    style: const TextStyle(color: appMuted, fontSize: 13),
                  ),
                if (!_autoRate)
                  TextFormField(
                    key: const Key('custom-rate'),
                    controller: _rate,
                    decoration: const InputDecoration(
                      labelText: 'Custom rate (\$ per mile)',
                      helperText:
                          'Overrides the date-based rate for every trip in the report.',
                    ),
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    enabled: !_saving,
                    validator: (value) {
                      final rate = double.tryParse(value ?? '');
                      return rate == null ||
                              !rate.isFinite ||
                              rate < 0 ||
                              rate > 10
                          ? 'Enter a rate between \$0 and \$10 per mile.'
                          : null;
                    },
                  ),
                FormError(_error),
                const SizedBox(height: 20),
                FilledButton(
                  key: const Key('save-settings'),
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save settings'),
                ),
              ],
            ),
          ),
        ),
        SurfaceCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Location & privacy',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 10),
              const Text(
                'Tracking runs only for a shift you start. Stop recording from the app or Android’s tracking notification. If the phone interrupts capture, review the gap before reporting.',
                style: TextStyle(color: appMuted, height: 1.5),
              ),
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () async {
                  try {
                    await widget.controller.openDeviceSettings();
                  } catch (error) {
                    if (context.mounted) {
                      showMessage(context, friendlyError(error));
                    }
                  }
                },
                icon: const Icon(Icons.settings_outlined),
                label: const Text('Open device permissions'),
              ),
              const SizedBox(height: 10),
              TextButton.icon(
                onPressed: _privacy,
                icon: const Icon(Icons.privacy_tip_outlined),
                label: const Text('Privacy & data handling'),
              ),
              TextButton.icon(
                onPressed: () => showLicensePage(
                  context: context,
                  applicationName: 'Miles by KC',
                  applicationVersion: '0.1.6',
                ),
                icon: const Icon(Icons.description_outlined),
                label: const Text('Open-source licenses'),
              ),
            ],
          ),
        ),
        const NoticeCard(
          title: 'Miles by KC',
          message:
              'Business mileage & trip records. Independent software, not affiliated with Uber or the IRS. Trip classifications must reflect the actual purpose of your drive.',
        ),
        const SizedBox(height: 30),
      ],
    );
  }
}
