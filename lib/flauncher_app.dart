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

import 'package:flauncher/lite_tv/iptv/library.dart';
import 'package:flauncher/lite_tv/platform.dart';
import 'package:flauncher/lite_tv/setup/dependencies.dart';
import 'package:flauncher/lite_tv/setup/wizard.dart';
import 'package:flauncher/lite_tv/shell.dart';
import 'package:flauncher/lite_tv/tv_focus.dart';
import 'package:flauncher/providers/apps_service.dart';
import 'package:flauncher/providers/settings_service.dart';
import 'package:flauncher/providers/ticker_model.dart';
import 'package:flauncher/providers/wallpaper_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'database.dart';
import 'flauncher_channel.dart';

class FLauncherApp extends StatelessWidget {
  const FLauncherApp(
    this._sharedPreferences,
    this._imagePicker,
    this._fLauncherChannel,
    this._fLauncherDatabase, {
    super.key,
  });

  final SharedPreferences _sharedPreferences;
  final ImagePicker _imagePicker;
  final FLauncherChannel _fLauncherChannel;
  final FLauncherDatabase _fLauncherDatabase;

  @override
  Widget build(BuildContext context) => MultiProvider(
    providers: [
      ChangeNotifierProvider(create: (_) => SettingsService(_sharedPreferences), lazy: false),
      ChangeNotifierProvider(
        create: (context) {
          final settings = context.read<SettingsService>();
          return AppsService(
            _fLauncherChannel,
            _fLauncherDatabase,
            scanDelay: const Duration(seconds: 3),
            onLaunched: settings.recordLaunch,
          );
        },
      ),
      ChangeNotifierProvider(create: (_) => IptvLibrary(_sharedPreferences)),
      Provider(create: (_) => DependencyManager(_sharedPreferences)),
      ChangeNotifierProxyProvider<SettingsService, WallpaperService>(
        create: (_) => WallpaperService(_imagePicker, _fLauncherChannel),
        update: (_, settings, wallpaper) => wallpaper!..settingsService = settings,
      ),
      Provider<TickerModel>(create: (_) => TickerModel(null)),
    ],
    child: Consumer<SettingsService>(
      builder: (context, settings, _) {
        final animations = settings.appHighlightAnimationEnabled;
        return MaterialApp(
          title: 'LiteTV Launcher',
          themeMode: settings.darkTheme ? ThemeMode.dark : ThemeMode.light,
          themeAnimationDuration: Duration.zero,
          theme: _theme(Brightness.light, animations),
          darkTheme: _theme(Brightness.dark, animations),
          shortcuts: {
            ...WidgetsApp.defaultShortcuts,
            const SingleActivator(LogicalKeyboardKey.select): const ActivateIntent(),
          },
          builder: (context, child) {
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                disableAnimations: media.disableAnimations || !animations,
                textScaler: TextScaler.linear(media.textScaler.scale(16) / 16 * settings.textPercent / 100),
              ),
              child: child!,
            );
          },
          home: Builder(
            builder: (context) {
              final manager = context.read<DependencyManager>();
              final iptv = context.read<IptvLibrary>();
              final apps = context.read<AppsService>();
              Widget setup(BuildContext context) => SetupWizard(
                manager: manager,
                iptv: iptv,
                settings: context.read<SettingsService>(),
                english: context.read<SettingsService>().interfaceLanguage == 'en',
                onInstalled: apps.refreshApplications,
                launch: const LiteTvPlatform().launchPackage,
              );
              return SetupEntry(
                manager: manager,
                builder: setup,
                english: context.read<SettingsService>().interfaceLanguage == 'en',
                child: LiteTvShell(iptv: iptv, setupBuilder: setup),
              );
            },
          ),
        );
      },
    ),
  );
}

ThemeData _theme(Brightness brightness, bool animations) {
  final dark = brightness == Brightness.dark;
  final colors = ColorScheme.fromSeed(seedColor: const Color(0xff698bff), brightness: brightness).copyWith(
    surface: dark ? const Color(0xff12161e) : const Color(0xfff2f5fa),
    surfaceContainerHighest: dark ? const Color(0xff242b36) : Colors.white,
    primary: dark ? const Color(0xff83a1ff) : const Color(0xff315aba),
    primaryContainer: dark ? const Color(0xffe0e8fb) : const Color(0xffd9e4fa),
    onPrimaryContainer: const Color(0xff141c2a),
    onSurface: dark ? const Color(0xfff6f8fc) : const Color(0xff192232),
    onSurfaceVariant: dark ? const Color(0xffaeb7c6) : const Color(0xff48566a),
    outlineVariant: dark ? const Color(0xff353e4d) : const Color(0xffc5d0e0),
  );
  final buttonStyle = tvFocusStyle(colors, animate: animations);
  return ThemeData(
    filledButtonTheme: FilledButtonThemeData(style: buttonStyle),
    outlinedButtonTheme: OutlinedButtonThemeData(style: buttonStyle),
    textButtonTheme: TextButtonThemeData(style: buttonStyle),
    elevatedButtonTheme: ElevatedButtonThemeData(style: buttonStyle),
    iconButtonTheme: IconButtonThemeData(style: buttonStyle),
    focusColor: colors.primary.withValues(alpha: 0.25),
    inputDecorationTheme: InputDecorationTheme(
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: colors.primary, width: 3),
      ),
    ),
    chipTheme: ChipThemeData(
      side: WidgetStateBorderSide.resolveWith(
        (states) => hasTvFocus(states)
            ? BorderSide(color: colors.onSurface, width: 3)
            : BorderSide(color: colors.outlineVariant),
      ),
    ),
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    splashFactory: animations ? InkRipple.splashFactory : NoSplash.splashFactory,
    textTheme: const TextTheme(titleLarge: TextStyle(fontSize: 19)),
    pageTransitionsTheme: animations
        ? const PageTransitionsTheme()
        : PageTransitionsTheme(
            builders: {for (final platform in TargetPlatform.values) platform: const _NoDecorativeTransition()},
          ),
  );
}

class _NoDecorativeTransition extends PageTransitionsBuilder {
  const _NoDecorativeTransition();

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Duration get reverseTransitionDuration => Duration.zero;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
