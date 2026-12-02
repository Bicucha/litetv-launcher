import 'package:flutter/services.dart';

enum ConnectivityLevel { unknown, unavailable, available, limited }

class ConnectivityStatus {
  const ConnectivityStatus(this.internet, this.vpn);

  static const unknown = ConnectivityStatus(ConnectivityLevel.unknown, ConnectivityLevel.unknown);

  final ConnectivityLevel internet;
  final ConnectivityLevel vpn;

  factory ConnectivityStatus.fromPlatform(Object? event) {
    if (event is! Map) return unknown;
    final internet = switch (event['network']) {
      'online' => ConnectivityLevel.available,
      'limited' => ConnectivityLevel.limited,
      'offline' => ConnectivityLevel.unavailable,
      _ => ConnectivityLevel.unknown,
    };
    final vpn = switch (event['vpn']) {
      true => ConnectivityLevel.available,
      false => ConnectivityLevel.unavailable,
      _ => ConnectivityLevel.unknown,
    };
    return ConnectivityStatus(internet, vpn);
  }

  @override
  bool operator ==(Object other) => other is ConnectivityStatus && other.internet == internet && other.vpn == vpn;

  @override
  int get hashCode => Object.hash(internet, vpn);
}

class LiteTvPlatform {
  const LiteTvPlatform();

  Stream<void> watchHome() => const EventChannel('com.litetv.launcher/home').receiveBroadcastStream().map<void>((_) {});

  static const _network = EventChannel('com.litetv.launcher/connectivity');
  static const _launcher = MethodChannel('com.litetv.launcher/method');

  Stream<ConnectivityStatus> watchConnectivity() =>
      _network.receiveBroadcastStream().map(ConnectivityStatus.fromPlatform);

  Future<bool> launchPackage(String packageName) async =>
      await _launcher.invokeMethod<bool>('launchApp', packageName) ?? false;
}
