import 'package:flutter/material.dart';

import 'controllers/controllers.dart';
import 'domain/models.dart';
import 'localization/app_strings.dart';
import 'theme/theme.dart';
import 'ui/shell.dart';

class DriveTunerApp extends StatelessWidget {
  const DriveTunerApp({super.key, required this.services});

  final AppServices services;

  @override
  Widget build(BuildContext context) {
    return AppScope(
      services: services,
      child: ListenableBuilder(
        listenable: services.settings,
        builder: (context, _) {
          final mode = switch (services.settings.settings.themeMode) {
            ThemeModeSetting.system => ThemeMode.system,
            ThemeModeSetting.light => ThemeMode.light,
            ThemeModeSetting.dark => ThemeMode.dark,
          };
          return MaterialApp(
            onGenerateTitle: (context) =>
                appNameFor(Localizations.localeOf(context)),
            debugShowCheckedModeBanner: false,
            supportedLocales: const [Locale('en'), Locale('he')],
            theme: buildTheme(Brightness.light),
            darkTheme: buildTheme(Brightness.dark),
            themeMode: mode,
            home: const HomeShell(),
          );
        },
      ),
    );
  }
}
