import 'package:flutter/services.dart';

class DeviceReport {
  const DeviceReport({
    required this.model,
    required this.sdk,
    required this.abis,
    required this.isHome,
    this.currentHome,
    this.homeComponent,
    this.previousHomeComponent,
    this.previousHome,
    this.adbSetting,
  });

  factory DeviceReport.fromMap(Map<Object?, Object?> map) => DeviceReport(
    model: map['model'] as String? ?? '',
    sdk: map['sdk'] as int? ?? 0,
    abis: (map['abis'] as List? ?? const []).whereType<String>().toList(),
    isHome: map['isHome'] == true,
    currentHome: map['currentHome'] as String?,
    homeComponent: map['homeComponent'] as String?,
    previousHomeComponent: map['previousHomeComponent'] as String?,
    previousHome: map['previousHome'] as String?,
    adbSetting: map['adbSetting'] as bool?,
  );

  final String model;
  final int sdk;
  final List<String> abis;
  final String? currentHome;
  final String? homeComponent, previousHomeComponent;
  final String? previousHome;
  final bool isHome;

  /// This flag describes the system setting when readable, never a connection.
  final bool? adbSetting;
}

class SignalInput {
  const SignalInput(this.id, this.label, this.kind);

  factory SignalInput.fromMap(Map<Object?, Object?> map) =>
      SignalInput(map['id'] as String, map['label'] as String, map['kind'] as String);

  final String id;
  final String label;
  final String kind;

  bool get isDigitalTuner =>
      kind == 'tuner' && RegExp(r'dtv|dvb|digital|цифров', caseSensitive: false).hasMatch('$label $id');

  bool matchesHdmi(int port) =>
      kind == 'hdmi' && RegExp('^HDMI[ _-]*$port(?:[^0-9]|\$)', caseSensitive: false).hasMatch(label.trim());
}

class ApkPreview {
  const ApkPreview(this.token, this.name, this.package, this.version, this.bytes);

  factory ApkPreview.fromMap(Map<Object?, Object?> map) => ApkPreview(
    map['token'] as String,
    map['name'] as String,
    map['package'] as String,
    map['version'] as String,
    map['bytes'] as int,
  );

  final String token;
  final String name;
  final String package;
  final String version;
  final int bytes;
}

class PlatformSystem {
  const PlatformSystem();

  static const channel = MethodChannel('com.litetv.launcher/system');

  Future<DeviceReport> report() async =>
      DeviceReport.fromMap(await channel.invokeMapMethod<Object?, Object?>('deviceReport') ?? const {});
  Future<String> requestHome() async => await channel.invokeMethod<String>('requestHome') ?? 'unsupported';
  Future<bool> homeSettings() async => await channel.invokeMethod<bool>('homeSettings') ?? false;
  Future<bool> previousHome() async => await channel.invokeMethod<bool>('previousHome') ?? false;
  Future<bool> developerSettings() async => await channel.invokeMethod<bool>('developerSettings') ?? false;
  Future<List<SignalInput>> inputs() async => (await channel.invokeListMethod<Object?>('inputs') ?? const [])
      .whereType<Map<Object?, Object?>>()
      .map(SignalInput.fromMap)
      .toList();
  Future<String> openInput(String id) async => await channel.invokeMethod<String>('openInput', id) ?? 'unsupported';
  Future<String> sourceMenu() async => await channel.invokeMethod<String>('sourceMenu') ?? 'unsupported';
  Future<bool> hasYaosTv() async => await channel.invokeMethod<bool>('hasYaosTv') ?? false;

  Future<bool> openYaosTv() async => await channel.invokeMethod<bool>('openYaosTv') ?? false;

  Future<bool> vpnSettings() async => await channel.invokeMethod<bool>('vpnSettings') ?? false;
  Future<ApkPreview?> pickApk({bool english = false}) async {
    final data = await channel.invokeMapMethod<Object?, Object?>('pickApk', english);
    return data == null ? null : ApkPreview.fromMap(data);
  }

  Future<bool> canInstallApk() async => await channel.invokeMethod<bool>('canInstallApk') ?? false;
  Future<bool> installPermission() async => await channel.invokeMethod<bool>('installPermission') ?? false;
  Future<void> installApk(String token) async {
    await channel.invokeMethod<int>('installApk', token);
  }

  Future<String?> installStatus() => channel.invokeMethod<String>('installStatus');
  Future<void> discardApk(String token) => channel.invokeMethod<void>('discardApk', token);
}
