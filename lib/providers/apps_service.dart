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

import 'dart:async';
import 'dart:collection';

import 'package:drift/drift.dart';
import 'package:flauncher/database.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flauncher/lite_tv/startup_probe.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AppsService extends ChangeNotifier {
  final FLauncherChannel _fLauncherChannel;
  final FLauncherDatabase _database;
  bool _initialized = false;

  List<App> _applications = [];
  List<CategoryWithApps> _categoriesWithApps = [];

  bool get initialized => _initialized;

  List<App> get applications => UnmodifiableListView(_applications);

  List<CategoryWithApps> get categoriesWithApps => _categoriesWithApps
      .map((item) => CategoryWithApps(item.category, UnmodifiableListView(item.applications)))
      .toList(growable: false);

  AppsService(
    this._fLauncherChannel,
    this._database, {
    this.scanDelay = Duration.zero,
    this.onLaunched,
  }) {
    _init();
  }

  final Duration scanDelay;

  /// Вызывается после успешного запуска, чтобы экран «Недавние» ставил
  /// приложение на первое место независимо от того, откуда его открыли.
  final Future<void> Function(String packageName)? onLaunched;

  Future<bool> launchApp(App app) async {
    final opened = await _fLauncherChannel.launchApp(app.packageName);
    if (opened) await onLaunched?.call(app.packageName);
    return opened;
  }
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> _init() async {
    final stopwatch = StartupProbe.enabled ? (Stopwatch()..start()) : null;
    final cached = await _database.listApplications();
    if (stopwatch != null) StartupProbe.appCache(stopwatch.elapsedMilliseconds);
    if (!_database.wasCreated && cached.isNotEmpty) {
      _applications = cached;
      _initialized = true;
      if (!_disposed) notifyListeners();
      await Future<void>.delayed(scanDelay);
    }
    if (_disposed) return;
    if (!StartupProbe.skipInventory || cached.isEmpty || _database.wasCreated) {
      try {
        await _refreshState(shouldNotifyListeners: false, cached: cached);
      } on PlatformException catch (error) {
        debugPrint('App inventory: ${error.code}');
      }
    }
    if (_disposed) return;
    if (_database.wasCreated) {
      await _initDefaultCategories();
    }
    _fLauncherChannel.addAppsChangedListener((event) async {
      switch (event["action"]) {
        case "PACKAGE_ADDED":
        case "PACKAGE_CHANGED":
          await _database.persistApps([_buildAppCompanion(event["activitiyInfo"])]);
          break;
        case "PACKAGES_AVAILABLE":
          await _database.persistApps((event["activitiesInfo"] as List<dynamic>).map(_buildAppCompanion).toList());
          break;
        case "PACKAGE_REMOVED":
          await _database.deleteApps([event["packageName"]]);
          break;
      }
      _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
      _applications = await _database.listApplications();
      notifyListeners();
    });
    _initialized = true;
    notifyListeners();
  }

  AppsCompanion _buildAppCompanion(dynamic data) => AppsCompanion(
    packageName: Value(data["packageName"]),
    name: Value(data["name"]),
    version: Value(data["version"] ?? "(unknown)"),
    banner: data.containsKey("banner") ? Value(data["banner"]) : const Value.absent(),
    icon: data.containsKey("icon") ? Value(data["icon"]) : const Value.absent(),
    hidden: Value.absent(),
    sideloaded: Value(data["sideloaded"]),
  );

  Future<void> _initDefaultCategories() => _database.transaction(() async {
    final tvApplications = _applications.where((element) => element.sideloaded == false);
    final nonTvApplications = _applications.where((element) => element.sideloaded == true);
    if (tvApplications.isNotEmpty) {
      await addCategory("TV Applications", shouldNotifyListeners: false);
      final tvAppsCategory = _categoriesWithApps
          .map((e) => e.category)
          .firstWhere((element) => element.name == "TV Applications");
      await setCategoryType(tvAppsCategory, CategoryType.grid, shouldNotifyListeners: false);
      for (final app in tvApplications) {
        await addToCategory(app, tvAppsCategory, shouldNotifyListeners: false);
      }
    }
    if (nonTvApplications.isNotEmpty) {
      await addCategory("Non-TV Applications", shouldNotifyListeners: false);
      final nonTvAppsCategory = _categoriesWithApps
          .map((e) => e.category)
          .firstWhere((element) => element.name == "Non-TV Applications");
      for (final app in nonTvApplications) {
        await addToCategory(app, nonTvAppsCategory, shouldNotifyListeners: false);
      }
    }
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
  });

  Future<void> _refreshState({bool shouldNotifyListeners = true, List<App>? cached}) async {
    final existing = cached ?? await _database.listApplications();
    final known = {for (final app in existing) app.packageName: app};
    final appsFromSystem = (await _fLauncherChannel.getApplications(
      knownVersions: {for (final app in existing) app.packageName: app.version},
    )).map(_buildAppCompanion).toList();
    final packages = {for (final app in appsFromSystem) app.packageName.value};
    await _database.transaction(() async {
      final appsRemovedFromSystem = existing
          .where((app) => !packages.contains(app.packageName))
          .map((app) => app.packageName)
          .toList();

      final List<String> uninstalledApplications = [];
      await Future.forEach(appsRemovedFromSystem, (String packageName) async {
        if (!(await _fLauncherChannel.applicationExists(packageName))) {
          uninstalledApplications.add(packageName);
        }
      });

      final changed = appsFromSystem.where((app) {
        final previous = known[app.packageName.value];
        return previous == null ||
            previous.name != app.name.value ||
            previous.version != app.version.value ||
            previous.sideloaded != app.sideloaded.value ||
            app.banner.present ||
            app.icon.present;
      }).toList();
      if (changed.isNotEmpty) await _database.persistApps(changed);
      if (uninstalledApplications.isNotEmpty) await _database.deleteApps(uninstalledApplications);

      _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
      _applications = changed.isNotEmpty || uninstalledApplications.isNotEmpty
          ? await _database.listApplications()
          : existing;
    });
    if (shouldNotifyListeners && !_disposed) notifyListeners();
  }

  Future<void>? _refreshing;

  Future<void> refreshApplications() {
    if (!_initialized) return Future<void>.value();
    return _refreshing ??= _refreshState().whenComplete(() => _refreshing = null);
  }

  Future<void> openAppInfo(App app) => _fLauncherChannel.openAppInfo(app.packageName);

  Future<void> uninstallApp(App app) => _fLauncherChannel.uninstallApp(app.packageName);

  Future<void> openSettings() => _fLauncherChannel.openSettings();

  Future<bool> isDefaultLauncher() => _fLauncherChannel.isDefaultLauncher();

  Future<void> startAmbientMode() => _fLauncherChannel.startAmbientMode();

  Future<void> addToCategory(App app, Category category, {bool shouldNotifyListeners = true}) async {
    int index = await _database.nextAppCategoryOrder(category.id) ?? 0;
    await _database.insertAppsCategories([
      AppsCategoriesCompanion.insert(categoryId: category.id, appPackageName: app.packageName, order: index),
    ]);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    if (shouldNotifyListeners) {
      notifyListeners();
    }
  }

  Future<void> removeFromCategory(App app, Category category) async {
    await _database.deleteAppCategory(category.id, app.packageName);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> saveOrderInCategory(Category category) async {
    final applications = _categoriesWithApps.firstWhere((element) => element.category.id == category.id).applications;
    final orderedAppCategories = <AppsCategoriesCompanion>[];
    for (int i = 0; i < applications.length; ++i) {
      orderedAppCategories.add(
        AppsCategoriesCompanion(
          categoryId: Value(category.id),
          appPackageName: Value(applications[i].packageName),
          order: Value(i),
        ),
      );
    }
    await _database.replaceAppsCategories(orderedAppCategories);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  void reorderApplication(Category category, int oldIndex, int newIndex) {
    final applications = _categoriesWithApps.firstWhere((element) => element.category.id == category.id).applications;
    final application = applications.removeAt(oldIndex);
    applications.insert(newIndex, application);
    notifyListeners();
  }

  Future<void> addCategory(String categoryName, {bool shouldNotifyListeners = true}) async {
    final orderedCategories = <CategoriesCompanion>[];
    for (int i = 0; i < _categoriesWithApps.length; ++i) {
      final category = _categoriesWithApps[i].category;
      orderedCategories.add(CategoriesCompanion(id: Value(category.id), order: Value(i + 1)));
    }
    await _database.insertCategory(CategoriesCompanion.insert(name: categoryName, order: 0));
    await _database.updateCategories(orderedCategories);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    if (shouldNotifyListeners) {
      notifyListeners();
    }
  }

  Future<void> renameCategory(Category category, String categoryName) async {
    await _database.updateCategory(category.id, CategoriesCompanion(name: Value(categoryName)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> deleteCategory(Category category) async {
    await _database.deleteCategory(category.id);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> moveCategory(int oldIndex, int newIndex) async {
    final categoryWithApps = _categoriesWithApps.removeAt(oldIndex);
    _categoriesWithApps.insert(newIndex, categoryWithApps);
    final orderedCategories = <CategoriesCompanion>[];
    for (int i = 0; i < _categoriesWithApps.length; ++i) {
      final category = _categoriesWithApps[i].category;
      orderedCategories.add(CategoriesCompanion(id: Value(category.id), order: Value(i)));
    }
    await _database.updateCategories(orderedCategories);
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> hideApplication(App application) async {
    await _database.updateApp(application.packageName, AppsCompanion(hidden: Value(true)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    _applications = await _database.listApplications();
    notifyListeners();
  }

  Future<void> unHideApplication(App application) async {
    await _database.updateApp(application.packageName, AppsCompanion(hidden: Value(false)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    _applications = await _database.listApplications();
    notifyListeners();
  }

  Future<void> setCategoryType(Category category, CategoryType type, {bool shouldNotifyListeners = true}) async {
    await _database.updateCategory(category.id, CategoriesCompanion(type: Value(type)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    if (shouldNotifyListeners) {
      notifyListeners();
    }
  }

  Future<void> setCategorySort(Category category, CategorySort sort) async {
    await _database.updateCategory(category.id, CategoriesCompanion(sort: Value(sort)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> setCategoryColumnsCount(Category category, int columnsCount) async {
    await _database.updateCategory(category.id, CategoriesCompanion(columnsCount: Value(columnsCount)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }

  Future<void> setCategoryRowHeight(Category category, int rowHeight) async {
    await _database.updateCategory(category.id, CategoriesCompanion(rowHeight: Value(rowHeight)));
    _categoriesWithApps = await _database.listCategoriesWithVisibleApps();
    notifyListeners();
  }
}
