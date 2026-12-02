import 'package:flauncher/lite_tv/sections/store_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.litetv.launcher/system');

  test('auto uses Play first and a manual preference preserves fallback', () {
    const stores = [StoreProvider.play, StoreProvider.aurora];
    expect(StoreRouter.order(stores, 'auto'), stores);
    expect(StoreRouter.order(stores, 'aurora'), stores.reversed);
    expect(StoreRouter.order([StoreProvider.aurora], 'play'), [StoreProvider.aurora]);
  });

  test('catalog links preserve the package when retrying the other store', () async {
    final calls = <Map>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (request) async {
      final data = request.arguments as Map;
      calls.add(data);
      return data['store'] == StoreProvider.aurora.package;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final opened = await const StoreRouter().open(StoreProvider.values, app: 'org.videolan.vlc');
    expect(opened, StoreProvider.aurora);
    expect(calls.map((call) => call['store']), StoreProvider.values.map((store) => store.package));
    expect(calls.map((call) => call['app']), ['org.videolan.vlc', 'org.videolan.vlc']);
  });
}
