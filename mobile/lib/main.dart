import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data/mileage_store.dart';
import 'platform/native_tracker.dart';
import 'ui/app.dart';
import 'ui/device_controller.dart';
import 'ui/widgets.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    final text = await rootBundle.loadString(
      'assets/fonts/bitstream-vera-license.txt',
    );
    yield LicenseEntryWithLineBreaks(['Bitstream Vera fonts'], text);
  });
  runApp(const _Bootstrap());
}

class _Bootstrap extends StatefulWidget {
  const _Bootstrap();
  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> {
  late Future<DeviceMileageController> _opening;
  DeviceMileageController? _controller;

  @override
  void initState() {
    super.initState();
    _opening = _open();
  }

  Future<DeviceMileageController> _open() async {
    MileageStore? store;
    DeviceMileageController? controller;
    try {
      store = await MileageStore.open();
      controller = DeviceMileageController(store, const NativeTracker());
      await controller.initialize();
      _controller = controller;
      return controller;
    } catch (_) {
      controller?.dispose();
      await store?.close();
      rethrow;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<DeviceMileageController>(
    future: _opening,
    builder: (context, snapshot) {
      if (snapshot.hasData) return MilesApp(controller: snapshot.data!);
      return MaterialApp(
        title: 'Miles by KC',
        theme: milesTheme(),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.route_rounded, size: 52, color: appMint),
                      const SizedBox(height: 22),
                      const Text(
                        'Miles by KC',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        snapshot.hasError
                            ? 'Could not open your local mileage log.'
                            : 'Opening your local mileage log…',
                        textAlign: TextAlign.center,
                      ),
                      const SizedBox(height: 22),
                      if (snapshot.hasError) ...[
                        Text(
                          friendlyError(snapshot.error!),
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: appMuted, height: 1.5),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Existing records have not been replaced. Check available phone storage, then retry.',
                          textAlign: TextAlign.center,
                          style: TextStyle(color: appMuted),
                        ),
                        const SizedBox(height: 22),
                        FilledButton.icon(
                          onPressed: () => setState(() => _opening = _open()),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Try again'),
                        ),
                      ] else
                        const CircularProgressIndicator(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
