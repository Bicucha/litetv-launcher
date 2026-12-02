/*
 * FLauncher
 * Copyright (C) 2021  Étienne Fesser
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _use24HourTimeFormatKey = "use_24_hour_time_format";
const _appHighlightAnimationEnabledKey = "app_highlight_animation_enabled";
const _gradientUuidKey = "gradient_uuid";

class SettingsService extends ChangeNotifier {
  final SharedPreferences _sharedPreferences;

  bool get use24HourTimeFormat => _sharedPreferences.getBool(_use24HourTimeFormatKey) ?? true;

  bool get appHighlightAnimationEnabled => _sharedPreferences.getBool(_appHighlightAnimationEnabledKey) ?? true;

  String? get gradientUuid => _sharedPreferences.getString(_gradientUuidKey);

  bool get workspaceContent => _sharedPreferences.getBool('workspace_content') ?? false;

  Future<void> saveWorkspaceContent(bool value) async {
    if (workspaceContent != value) await _sharedPreferences.setBool('workspace_content', value);
  }

  String get workspaceTab => _sharedPreferences.getString('workspace_tab') ?? 'home';
  String? workspaceFocus(String tab) => _sharedPreferences.getString('workspace_focus_' + tab);
  double workspaceOffset(String tab) => _sharedPreferences.getDouble('workspace_offset_' + tab) ?? 0;

  Future<void> saveWorkspaceTab(String tab) async {
    await _sharedPreferences.setString('workspace_tab', tab);
  }

  Future<void> saveWorkspaceFocus(String tab, String focus) async {
    if (workspaceFocus(tab) != focus) await _sharedPreferences.setString('workspace_focus_' + tab, focus);
  }

  Future<void> saveWorkspaceOffset(String tab, double offset) async {
    if (workspaceOffset(tab) != offset) await _sharedPreferences.setDouble('workspace_offset_' + tab, offset);
  }

  bool get darkTheme => _sharedPreferences.getBool('dark_theme') ?? true;
  String get interfaceLanguage => _sharedPreferences.getString('interface_language') ?? 'ru';
  int get columns => (_sharedPreferences.getInt('grid_columns') ?? 5).clamp(3, 8);
  bool get largeTiles => _sharedPreferences.getBool('large_tiles') ?? false;
  bool get alphabeticalOrder => _sharedPreferences.getBool('alphabetical_order') ?? false;
  bool get useCustomWallpaper => _sharedPreferences.getBool('use_custom_wallpaper') ?? false;
  List<String> get favoritePackages => _sharedPreferences.getStringList('favorite_packages') ?? [];
  List<String> get recentPackages => _sharedPreferences.getStringList('recent_packages') ?? [];

  Future<void> setDarkTheme(bool value) => _save(_sharedPreferences.setBool('dark_theme', value));
  Future<void> setInterfaceLanguage(String value) => _save(_sharedPreferences.setString('interface_language', value));
  Future<void> setColumns(int value) => _save(_sharedPreferences.setInt('grid_columns', value.clamp(3, 8)));
  Future<void> setLargeTiles(bool value) => _save(_sharedPreferences.setBool('large_tiles', value));
  Future<void> setAlphabeticalOrder(bool value) => _save(_sharedPreferences.setBool('alphabetical_order', value));
  Future<void> setUseCustomWallpaper(bool value) => _save(_sharedPreferences.setBool('use_custom_wallpaper', value));

  Set<String> favoritesFor(Set<String> installed) {
    final hiddenDefaults = _sharedPreferences.getStringList('unstarred_defaults') ?? const [];
    final youtube = const [
      'com.google.android.youtube.tv',
      'com.teamsmart.videomanager.tv',
      'com.teamsmart.videomanager.tv.beta',
      'com.google.android.youtube',
    ].where(installed.contains).firstOrNull;
    const play = 'com.android.vending';
    const aurora = 'com.aurora.store';
    final store = (storePreference == 'aurora' ? [aurora, play] : [play, aurora]).where(installed.contains).firstOrNull;
    final starters = [youtube, store];
    return {
      ...favoritePackages,
      for (final id in starters.whereType<String>())
        if (installed.contains(id) && !hiddenDefaults.contains(id)) id,
    };
  }

  Future<void> toggleFavorite(String packageName, {bool implicit = false}) async {
    final favorites = favoritePackages.toSet();
    final hiddenDefaults = (_sharedPreferences.getStringList('unstarred_defaults') ?? const []).toSet();
    if (implicit || favorites.remove(packageName)) {
      hiddenDefaults.add(packageName);
    } else {
      hiddenDefaults.remove(packageName);
      favorites.add(packageName);
    }
    await _sharedPreferences.setStringList('unstarred_defaults', hiddenDefaults.toList());
    await _save(_sharedPreferences.setStringList('favorite_packages', favorites.toList()));
  }

  Future<void> recordLaunch(String packageName) => _save(
    _sharedPreferences.setStringList('recent_packages', [
      packageName,
      ...recentPackages.where((value) => value != packageName).take(11),
    ]),
  );

  Future<void> _save(Future<bool> result) async {
    await result;
    notifyListeners();
  }

  int get textPercent => (_sharedPreferences.getInt('text_percent') ?? 110).clamp(90, 140);
  int get overscan => (_sharedPreferences.getInt('overscan') ?? 0).clamp(0, 36);
  String get tileStyle => _sharedPreferences.getString('tile_style') ?? 'color';
  String get storePreference => _sharedPreferences.getString('store_preference') ?? 'auto';
  Future<void> setStorePreference(String value) async {
    if (!const {'auto', 'play', 'aurora'}.contains(value)) return;
    await _sharedPreferences.setString('store_preference', value);
    notifyListeners();
  }

  static const historySections = ['recent', 'recentTv'];
  static const homeSections = [...historySections, 'featured', 'quick', 'channels'];
  List<String> get homeOrder => {
    ...historySections,
    ...(_sharedPreferences.getStringList('home_sections') ?? []).where(homeSections.contains),
    ...homeSections,
  }.toList();
  Set<String> get hiddenSections => (_sharedPreferences.getStringList('hidden_sections') ?? []).toSet();

  Future<void> setTextPercent(int value) => _save(_sharedPreferences.setInt('text_percent', value.clamp(90, 140)));
  Future<void> setOverscan(int value) => _save(_sharedPreferences.setInt('overscan', value.clamp(0, 36)));
  Future<void> setTileStyle(String value) => _save(_sharedPreferences.setString('tile_style', value));
  Future<void> moveHomeSection(String section, int delta) async {
    final order = homeOrder;
    final index = order.indexOf(section);
    if (index < historySections.length || index + delta < historySections.length || index + delta >= order.length) {
      return;
    }
    order.removeAt(index);
    order.insert(index + delta, section);
    await _save(_sharedPreferences.setStringList('home_sections', order));
  }

  Future<void> toggleHomeSection(String section) {
    final hidden = hiddenSections;
    if (!hidden.add(section)) hidden.remove(section);
    return _save(_sharedPreferences.setStringList('hidden_sections', hidden.toList()));
  }

  SettingsService(this._sharedPreferences);

  Future<void> setUse24HourTimeFormat(bool value) async {
    await _sharedPreferences.setBool(_use24HourTimeFormatKey, value);
    notifyListeners();
  }

  Future<void> setAppHighlightAnimationEnabled(bool value) async {
    await _sharedPreferences.setBool(_appHighlightAnimationEnabledKey, value);
    notifyListeners();
  }

  Future<void> setGradientUuid(String value) async {
    await _sharedPreferences.setString(_gradientUuidKey, value);
    notifyListeners();
  }
}
