import 'package:flauncher/lite_tv/setup/dependencies.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('setup-test');
  late DependencyManager manager;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    manager = DependencyManager(await SharedPreferences.getInstance(), channel: channel);
  });

  test('skipping the initial wizard preserves the current step', () async {
    expect(manager.showOnLaunch, isTrue);
    await manager.saveStep(2);
    await manager.dismissOnLaunch();
    expect(manager.step, 2);
    expect(manager.showOnLaunch, isFalse);
  });

  test('the journal includes only newly added packages from this installer', () async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'packages': {
          Dependency.aurora.package: {
            'version': '4.8.4',
            'firstInstalled': 110,
            'updated': 110,
            'installedByLiteTv': true,
          },
        },
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const before = DependencyReport('Test', 30, ['x86_64'], 0, {});
    await manager.record(Dependency.aurora, before, 120);
    expect(manager.journal, isEmpty);
    await manager.record(Dependency.aurora, before, 100);
    expect(manager.journal.keys, [Dependency.aurora]);
  });
}
