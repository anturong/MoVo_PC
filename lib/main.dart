import 'package:flutter/material.dart';

import 'bt/bt_keyboard_screen.dart';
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
        // 软件 B 的路由契约。现有界面不变；用户按钮仍可用 openBtKeyboard(context)。
        // 这条路由同时供 adb 现场直达：
        //   adb shell am start -n com.movo.input/.MainActivity --es route /bt
        '/bt': (_) => const BtKeyboardScreen(),
      },
    );
  }
}
