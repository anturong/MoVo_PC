import 'package:flutter/material.dart';

import 'bt/bt_keyboard_screen.dart';
import 'screens/home_screen.dart';
import 'screens/qr_scanner_screen.dart';
import 'services/orientation.dart';
import 'services/runtime_log.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 2142：先装运行日志（落盘 10 天滚动 + 全局异常捕获），越早越好——
  // 启动阶段抛的异常也要能被记录下来。
  RuntimeLog.install();
  // 冷启动先锁竖屏：手持横屏时首页不会先闪一帧横屏再转回来。
  // 键盘页 BtKeyboardScreen 会在自己的 initState 里改锁横屏。
  lockPortraitOnly();
  runApp(const MoVoInputApp());
}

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
