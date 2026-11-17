import 'package:flutter/material.dart';
import 'constants/app_colors.dart';
import 'view/onboarding/splash_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WakilApp());
}

enum AppRouteState { splash, login }

class WakilApp extends StatefulWidget {
  final AppRouteState initialRoute;
  const WakilApp({super.key, this.initialRoute = AppRouteState.splash});

  @override
  State<WakilApp> createState() => _WakilAppState();
}

class _WakilAppState extends State<WakilApp> {
  late AppRouteState _currentRoute;

  @override
  void initState() {
    super.initState();
    _currentRoute = widget.initialRoute;
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Wakil - Legal Intelligence',
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: AppColors.surfacePure,
      ),
      home: _currentRoute == AppRouteState.splash
          ? SplashScreen(
              onContinueToAuth: () => setState(() => _currentRoute = AppRouteState.login),
              onSkipAuth: () => setState(() => _currentRoute = AppRouteState.login),
            )
          : const Scaffold(body: Center(child: Text('Sign In'))),
    );
  }
}
