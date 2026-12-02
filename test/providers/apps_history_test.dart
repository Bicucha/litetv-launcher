import 'package:flauncher/database.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/mockito.dart';

import '../mocks.mocks.dart';

void main() {
  App app(String packageName) =>
      App(packageName: packageName, name: packageName, version: '1.0', hidden: false, sideloaded: false);

  Future<AppsService> build(
    MockFLauncherChannel channel,
    MockFLauncherDatabase database, {
    required bool opened,
    required List<String> launched,
  }) async {
    when(channel.getApplications(knownVersions: anyNamed('knownVersions'))).thenAnswer((_) => Future.value([]));
    when(database.listApplications()).thenAnswer((_) => Future.value([]));
    when(database.listCategoriesWithVisibleApps()).thenAnswer((_) => Future.value([]));
    when(database.transaction(any)).thenAnswer((realInvocation) => realInvocation.positionalArguments[0]());
    when(database.wasCreated).thenReturn(false);
    when(channel.launchApp(any)).thenAnswer((_) async => opened);
    return AppsService(channel, database, onLaunched: (packageName) async => launched.add(packageName));
  }

  test("opened application is reported as recently launched", () async {
    final launched = <String>[];
    final service = await build(
      MockFLauncherChannel(),
      MockFLauncherDatabase(),
      opened: true,
      launched: launched,
    );
    addTearDown(service.dispose);

    expect(await service.launchApp(app('org.interhive.sota.connect')), isTrue);
    expect(launched, ['org.interhive.sota.connect']);
  });

  test("rejected launch is not added to the history", () async {
    final launched = <String>[];
    final service = await build(
      MockFLauncherChannel(),
      MockFLauncherDatabase(),
      opened: false,
      launched: launched,
    );
    addTearDown(service.dispose);

    expect(await service.launchApp(app('com.aurora.store')), isFalse);
    expect(launched, isEmpty);
  });
}
