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

import 'package:flauncher/database.dart';
import 'package:flauncher/lite_tv/startup_probe.dart';
import 'package:flauncher/flauncher_channel.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'flauncher_app.dart';

// Аргументы приходят только из MainActivity.getDartEntrypointArgs при включённом
// измерении. Значение по умолчанию сохраняет точку входа рабочей и для обычного
// запуска, где Android передаёт пустой список.
Future<void> main([List<String> args = const []]) async {
  final stopwatch = args.contains('--litetv-measure') ? (Stopwatch()..start()) : null;
  WidgetsFlutterBinding.ensureInitialized();
  final bindingMs = stopwatch?.elapsedMilliseconds ?? 0;
  stopwatch?.reset();
  final sharedPreferences = await SharedPreferences.getInstance();
  StartupProbe.initialize(args, bindingMs, stopwatch?.elapsedMilliseconds ?? 0);
  final imagePicker = ImagePicker();
  final fLauncherChannel = FLauncherChannel();
  final fLauncherDatabase = FLauncherDatabase(connect());
  runApp(FLauncherApp(sharedPreferences, imagePicker, fLauncherChannel, fLauncherDatabase));
}
