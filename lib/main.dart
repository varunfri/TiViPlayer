import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';
import 'package:toastification/toastification.dart';
import 'package:window_manager/window_manager.dart';
import 'providers/tv_state_provider.dart';
import 'services/app_platform.dart';
import 'services/http_overrides.dart';
import 'ui/screens/tv_home_screen.dart';
import 'ui/theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await AppPlatform.initialize();
  setupHttpOverrides();
  if (!AppPlatform.isWeb) {
    try {
      MediaKit.ensureInitialized();
    } catch (_) {}
  }
  if (AppPlatform.isDesktop) {
    await windowManager.ensureInitialized();
    await windowManager.setMinimumSize(const Size(800, 500));
  }
  runApp(
    MultiProvider(
      providers: [ChangeNotifierProvider(create: (_) => TvStateProvider())],
      child: const TiviPlayerApp(),
    ),
  );
}

class TiviPlayerApp extends StatelessWidget {
  const TiviPlayerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ToastificationWrapper(
      child: MaterialApp(
        title: 'TiviPlayer TV',
        debugShowCheckedModeBanner: false,
        theme: TvTheme.themeData,
        shortcuts: <ShortcutActivator, Intent>{
          ...WidgetsApp.defaultShortcuts,
          const SingleActivator(LogicalKeyboardKey.select):
              const ActivateIntent(),
          const SingleActivator(LogicalKeyboardKey.gameButtonA):
              const ActivateIntent(),
        },
        home: const TvHomeScreen(),
      ),
    );
  }
}
