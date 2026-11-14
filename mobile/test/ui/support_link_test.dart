import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:miles_by_kc/data/mileage_store.dart';
import 'package:miles_by_kc/platform/native_tracker.dart';
import 'package:miles_by_kc/ui/device_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// The expected behavior is supplied independently from the production flags.
// CI runs the default store build and an explicit direct-download configuration.
const _expectSupport = bool.fromEnvironment('EXPECT_SUPPORT_ENABLED');
const _launcher = MethodChannel('plugins.flutter.io/url_launcher');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  late Directory directory;
  late MileageStore store;
  late DeviceMileageController controller;
  final launches = <MethodCall>[];
  var browserAvailable = true;

  setUp(() async {
    launches.clear();
    browserAvailable = true;
    directory = await Directory.systemTemp.createTemp('miles-support-');
    store = await MileageStore.open(
      path: '${directory.path}/ledger.db',
      databaseFactory: databaseFactoryFfi,
    );
    controller = DeviceMileageController(store, const NativeTracker());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_launcher, (call) async {
          launches.add(call);
          return browserAvailable;
        });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_launcher, null);
    controller.dispose();
    await store.close();
    await directory.delete(recursive: true);
  });

  test(
    'build exposes support only when the expected distribution allows it',
    () {
      expect(controller.supportEnabled, _expectSupport);
    },
  );

  test(
    'support opens KC’s exact profile externally without trip data',
    () async {
      await controller.openSupport();
      if (!_expectSupport) {
        expect(launches, isEmpty);
        return;
      }
      expect(launches, hasLength(1));
      expect(launches.single.method, 'launch');
      final arguments = launches.single.arguments as Map;
      expect(arguments['url'], 'https://buymeacoffee.com/run4ourfun');
      expect(arguments['useSafariVC'], isFalse);
      expect(arguments['useWebView'], isFalse);
      expect(arguments['headers'], isEmpty);
    },
  );

  test(
    'unavailable browser reports failure instead of claiming success',
    () async {
      browserAvailable = false;
      if (!_expectSupport) {
        await controller.openSupport();
        expect(launches, isEmpty);
        return;
      }
      await expectLater(
        controller.openSupport(),
        throwsA(
          isA<StateError>().having(
            (error) => error.message,
            'message',
            'Could not open Buy Me a Coffee. Please check your browser.',
          ),
        ),
      );
      expect(launches, hasLength(1));
    },
  );
}
