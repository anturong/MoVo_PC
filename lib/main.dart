import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'screens/qr_scanner_screen.dart';

void main() => runApp(const MoVoInputApp());

class MoVoInputApp extends StatelessWidget {
  const MoVoInputApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MoVo PC',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF4ECCA3),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
      routes: {
        '/qr': (_) => const QRScannerScreen(),
      },
    );
  }
}
