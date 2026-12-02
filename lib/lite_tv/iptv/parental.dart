import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ParentalPolicy {
  ParentalPolicy(this._prefs);
  final SharedPreferences _prefs;
  bool _unlocked = false;
  int _failures = 0;
  DateTime? _cooldown;
  static const _key = 'iptv_parental';

  late List<String> _data = _prefs.getStringList(_key) ?? const [];
  late Set<String> _blocked = _data.skip(2).toSet();
  bool get enabled => _data.length >= 3;
  bool get canManage => !enabled || _unlocked;
  Set<String> get groups => Set.of(_blocked);
  bool blocks(String group) => enabled && !_unlocked && _blocked.contains(group);

  String _digest(String salt, String pin) => sha256.convert(utf8.encode(salt + pin)).toString();

  bool unlock(String pin) {
    if (!enabled || _unlocked) return true;
    final now = DateTime.now();
    if (_cooldown?.isAfter(now) ?? false) return false;
    final data = _data;
    if (_digest(data[0], pin) != data[1]) {
      if (++_failures >= 5) {
        _failures = 0;
        _cooldown = now.add(const Duration(minutes: 1));
      }
      return false;
    }
    _failures = 0;
    _cooldown = null;
    _unlocked = true;
    return true;
  }

  void lock() => _unlocked = false;

  Future<bool> save(String pin, Set<String> groups) async {
    if (!canManage || groups.isEmpty) return false;
    List<String> credentials;
    if (enabled && pin.isEmpty) {
      credentials = _data.take(2).toList();
    } else {
      if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) return false;
      final random = Random.secure();
      final salt = base64UrlEncode(List.generate(16, (_) => random.nextInt(256)));
      credentials = [salt, _digest(salt, pin)];
    }
    final data = [...credentials, ...groups];
    if (!await _prefs.setStringList(_key, data)) return false;
    _data = data;
    _blocked = Set.of(groups);
    lock();
    return true;
  }

  Future<void> disable() async {
    if (!canManage) return;
    if (!await _prefs.remove(_key)) return;
    _data = const [];
    _blocked = {};
    lock();
  }
}
