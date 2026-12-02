import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../system/platform_system.dart';

enum Dependency {
  aurora('com.aurora.store', 'Aurora Store', 9360088);

  const Dependency(this.package, this.title, this.bytes);
  final String package, title;
  final int bytes;
}

class PackageState {
  const PackageState(this.version, this.firstInstalled, this.updated, this.installedByLiteTv);
  final String version;
  final int firstInstalled, updated;
  final bool installedByLiteTv;

  factory PackageState.fromMap(Map data) => PackageState(
    data['version'] as String? ?? '',
    data['firstInstalled'] as int? ?? 0,
    data['updated'] as int? ?? 0,
    data['installedByLiteTv'] == true,
  );

  Map<String, Object> toMap() => {
    'version': version,
    'firstInstalled': firstInstalled,
    'updated': updated,
    'installedByLiteTv': installedByLiteTv,
  };
}

class DependencyReport {
  const DependencyReport(this.model, this.api, this.abis, this.freeBytes, this.packages);

  final String model;
  final int api, freeBytes;
  final List<String> abis;
  final Map<String, PackageState> packages;

  factory DependencyReport.fromMap(Map data) {
    final packages = data['packages'] as Map? ?? {};
    return DependencyReport(
      data['model'] as String? ?? '',
      data['api'] as int? ?? 0,
      (data['abis'] as List? ?? const []).whereType<String>().toList(),
      data['freeBytes'] as int? ?? 0,
      {
        for (final entry in packages.entries)
          if (entry.key is String && entry.value is Map) entry.key as String: PackageState.fromMap(entry.value as Map),
      },
    );
  }
}

class DependencyManager {
  DependencyManager(this._prefs, {this.channel = const MethodChannel('com.litetv.launcher/system')});
  final SharedPreferences _prefs;
  final MethodChannel channel;

  bool get showOnLaunch => !(_prefs.getBool('setup_hidden') ?? false);
  bool get showHomeIntro => !(_prefs.getBool('home_intro_v8_seen') ?? false);
  Future<void> dismissHomeIntro() async {
    await _prefs.setBool('home_intro_v8_seen', true);
  }

  int get step => (_prefs.getInt('setup_step_v8') ?? 0).clamp(0, 5);
  Future<void> saveStep(int step) async {
    await _prefs.setInt('setup_step_v8', step.clamp(0, 5));
  }

  Future<void> dismissOnLaunch() async {
    await _prefs.setBool('setup_hidden', true);
  }

  Future<DependencyReport> report() async =>
      DependencyReport.fromMap(await channel.invokeMapMethod<Object?, Object?>('dependencies') ?? {});

  Future<ApkPreview?> download(Dependency dependency) async {
    final method = switch (dependency) {
      Dependency.aurora => 'downloadAurora',
    };
    final data = await channel.invokeMapMethod<Object?, Object?>(method);
    return data == null ? null : ApkPreview.fromMap(data);
  }

  Future<bool> systemUpdates() async => await channel.invokeMethod<bool>('systemUpdates') ?? false;

  Map<Dependency, PackageState> get journal {
    final saved = <Dependency, PackageState>{};
    for (final dependency in Dependency.values) {
      final payload = _prefs.getString('setup_added_' + dependency.name);
      if (payload == null) continue;
      try {
        saved[dependency] = PackageState.fromMap(jsonDecode(payload) as Map);
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return saved;
  }

  Future<void> record(Dependency dependency, DependencyReport before, int started) async {
    if (before.packages.containsKey(dependency.package)) return;
    final state = (await report()).packages[dependency.package];
    if (state == null ||
        !state.installedByLiteTv ||
        state.firstInstalled < started ||
        state.updated != state.firstInstalled) {
      return;
    }
    await _prefs.setString('setup_added_' + dependency.name, jsonEncode(state.toMap()));
  }

  Future<bool> remove(Dependency dependency, PackageState record) async {
    final state = (await report()).packages[dependency.package];
    if (state == null) {
      await _prefs.remove('setup_added_' + dependency.name);
      return false;
    }
    return await channel.invokeMethod<bool>('removeDependency', {
          'package': dependency.package,
          'firstInstalled': record.firstInstalled,
          'updated': record.updated,
        }) ??
        false;
  }
}
