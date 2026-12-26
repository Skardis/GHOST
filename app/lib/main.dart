import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/ghost_l10n.dart';
import 'state/app_controller.dart';
import 'ui/home_shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();
  await controller.init();
  runApp(GhostApp(controller: controller));
}

@pragma('vm:entry-point')
Future<void> ghostWidgetBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = AppController();
  await controller.init();
  const bgChannel = MethodChannel('dev.ghost.ghost_app/widget_bg');
  bgChannel.setMethodCallHandler((call) async {
    if (call.method == 'runPreset') {
      final id = call.arguments as String?;
      if (id == null || id.isEmpty) return 'Invalid preset';
      try {
        return await controller.runPresetById(id);
      } catch (e) {
        return 'Preset error: $e';
      }
    }
    return null;
  });
  await bgChannel.invokeMethod<void>('ready');
}

class GhostColors {
  static const Color bg = Color(0xFF09090B);
  static const Color surface = Color(0xFF131316);
  static const Color surfaceHigh = Color(0xFF1C1C21);
  static const Color border = Color(0xFF27272A);
  static const Color textPrimary = Color(0xFFFAFAFA);
  static const Color textSecondary = Color(0xFFA1A1AA);
  static const Color ready = Color(0xFF22C55E);
  static const Color warning = Color(0xFFF59E0B);
  static const Color danger = Color(0xFFEF4444);
}

class GhostApp extends StatelessWidget {
  const GhostApp({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    const colorScheme = ColorScheme.dark(
      brightness: Brightness.dark,
      primary: GhostColors.textPrimary,
      onPrimary: GhostColors.bg,
      secondary: Color(0xFFD4D4D8),
      onSecondary: GhostColors.bg,
      surface: GhostColors.surface,
      onSurface: GhostColors.textPrimary,
      surfaceContainerHighest: GhostColors.surfaceHigh,
      outline: GhostColors.border,
      error: GhostColors.danger,
      onError: GhostColors.textPrimary,
    );

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final code = controller.settings.appLocaleCode;
        return MaterialApp(
          title: 'GHOST',
          debugShowCheckedModeBanner: false,
          locale: code == 'system' ? null : Locale(code),
          supportedLocales: GhostL10n.supportedLocales,
          localizationsDelegates: const [
            GhostL10n.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: GhostColors.bg,
        appBarTheme: const AppBarTheme(
          backgroundColor: GhostColors.bg,
          foregroundColor: GhostColors.textPrimary,
          elevation: 0,
          scrolledUnderElevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardThemeData(
          color: GhostColors.surface,
          elevation: 0,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: GhostColors.border),
          ),
        ),
        dividerTheme: const DividerThemeData(
          color: GhostColors.border,
          thickness: 1,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: GhostColors.surface,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: GhostColors.border),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: GhostColors.border),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: GhostColors.textPrimary, width: 1.5),
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: GhostColors.textPrimary,
            foregroundColor: GhostColors.bg,
            disabledBackgroundColor: GhostColors.surfaceHigh,
            disabledForegroundColor: GhostColors.textSecondary,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: GhostColors.textPrimary,
            side: const BorderSide(color: GhostColors.border),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          backgroundColor: GhostColors.bg,
          indicatorColor: GhostColors.surfaceHigh,
          iconTheme: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return IconThemeData(
              color: selected ? GhostColors.textPrimary : GhostColors.textSecondary,
            );
          }),
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              color: selected ? GhostColors.textPrimary : GhostColors.textSecondary,
            );
          }),
        ),
      ),
      home: HomeShell(controller: controller),
        );
      },
    );
  }
}
