import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'state/app_state.dart';
import 'util/app_log.dart';
import 'ui/login_screen.dart';
import 'ui/shell.dart';

Future<void> main() async {
  await runZonedGuarded<Future<void>>(() async {
    WidgetsFlutterBinding.ensureInitialized();
    await AppLog.init();
    FlutterError.onError = (details) {
      AppLog.error('flutter', details.exception, details.stack);
      FlutterError.presentError(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      AppLog.error('platform', error, stack);
      return true;
    };
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final state = AppState();
    await state.init();
    runApp(ChangeNotifierProvider.value(value: state, child: const OhApp()));
  }, (error, stack) => AppLog.error('zone', error, stack));
}

ThemeData _theme(Color seed, Brightness b) => ThemeData(
      colorSchemeSeed: seed,
      brightness: b,
      useMaterial3: true,
      visualDensity: VisualDensity.standard,
    );

class OhApp extends StatelessWidget {
  const OhApp({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final seed = accentColors[s.accent];
    return MaterialApp(
      title: 'OpenHospital DZ',
      debugShowCheckedModeBanner: false,
      locale: Locale(s.lang),
      supportedLocales: const [Locale('ar'), Locale('fr'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: _theme(seed, Brightness.light),
      darkTheme: _theme(seed, Brightness.dark),
      themeMode: s.themeMode,
      builder: (context, child) {
        final mq = MediaQuery.of(context);
        // Pointer activity feeds the auto sign-out timer; text scale is a user setting.
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => s.touch(),
          onPointerMove: (_) => s.touch(),
          onPointerSignal: (_) => s.touch(),
          child: MediaQuery(
            data: mq.copyWith(textScaler: TextScaler.linear(s.fontScale)),
            child: child ?? const SizedBox.shrink(),
          ),
        );
      },
      // Keyed by language so every screen rebuilds with the new strings.
      home: KeyedSubtree(
        key: ValueKey(s.lang),
        child: s.user == null ? const LoginScreen() : const Shell(),
      ),
    );
  }
}
