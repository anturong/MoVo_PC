import 'package:flutter/material.dart';

import '../services/settings.dart';
import '../version.dart';
import '../widgets/lcd_panel.dart';
import 'debug_screen.dart';

/// 设置页：点阵样式调参 + 自动发送延时。
///
/// 滑块拖动即时生效并自动保存，返回主页后直接应用。
/// 原主界面右上角「小虫子」调试开关已按用户要求收进这里，用 Switch 开启。
class SettingsScreen extends StatefulWidget {
  final LcdSettings initial;

  const SettingsScreen({super.key, required this.initial});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late LcdSettings _s;
  final _storage = SettingsStorage();

  static const lim = LcdSettings.limits;

  @override
  void initState() {
    super.initState();
    _s = widget.initial;
  }

  void _update(LcdSettings s) {
    setState(() => _s = s);
    _storage.save(s);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121220),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('设置',
            style: TextStyle(
                fontWeight: FontWeight.bold, color: Color(0xFF4ECCA3))),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        children: [
          // ── 工作模式（常用，置顶）──
          _sectionTitle('工作模式'),
          SwitchListTile(
            value: _s.micMode,
            onChanged: (v) => _update(_s.copyWith(micMode: v)),
            activeColor: const Color(0xFF4ECCA3),
            contentPadding: EdgeInsets.zero,
            title: const Text('麦克风模式',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: const Text(
                '开=手机当电脑麦克风，说话实时从电脑扬声器播出；'
                '关=文字转发（打字/语音转文字发到电脑）。'
                '需已连接，电脑扬声器勿太靠近手机以免啸叫',
                style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
          ),

          _sectionTitle('PC 剪贴板'),
          SwitchListTile(
            value: _s.clipboardSync,
            onChanged: (v) => _update(_s.copyWith(clipboardSync: v)),
            activeColor: const Color(0xFF4ECCA3),
            contentPadding: EdgeInsets.zero,
            title: const Text('自动同步电脑剪贴板',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: const Text(
                '电脑上复制的内容自动推送到手机并写入剪贴板（需已连接）',
                style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
          ),

          // ── 调试（原主界面右上角小虫子）──
          _sectionTitle('调试'),
          SwitchListTile(
            value: _s.debugMode,
            onChanged: (v) => _update(_s.copyWith(debugMode: v)),
            activeColor: const Color(0xFF4ECCA3),
            contentPadding: EdgeInsets.zero,
            title: const Text('调试模式',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: const Text(
                '开=把运行日志通过 WS 发到电脑；原主界面小虫子图标已收进这里',
                style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.article_outlined, color: Colors.white54),
            title: const Text('查看调试日志',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => const DebugScreen()),
            ),
          ),

          const SizedBox(height: 20),

          // ── 点阵样式（实时预览）──
          _sectionTitle('点阵样式'),
          LcdPanel(
            statusText: '开启键盘',
            history: const ['你好 ⏎', 'test123 ⏎'],
            onTap: () {},
            dotRadius: _s.dotRadius,
            dotSpacing: _s.dotSpacing,
            textScale: _s.textScale,
          ),
          const SizedBox(height: 16),
          _slider(
            label: '圆点大小',
            value: _s.dotRadius,
            min: lim['dotRadiusMin']!,
            max: lim['dotRadiusMax']!,
            display: _s.dotRadius.toStringAsFixed(2),
            onChanged: (v) => _update(_s.copyWith(dotRadius: v)),
          ),
          _slider(
            label: '点阵间距',
            value: _s.dotSpacing,
            min: lim['dotSpacingMin']!,
            max: lim['dotSpacingMax']!,
            display: '${_s.dotSpacing.toStringAsFixed(1)} px',
            onChanged: (v) => _update(_s.copyWith(dotSpacing: v)),
          ),
          _slider(
            label: '整体放缩',
            value: _s.textScale,
            min: lim['textScaleMin']!,
            max: lim['textScaleMax']!,
            display: '${(_s.textScale * 100).round()}%',
            onChanged: (v) => _update(_s.copyWith(textScale: v)),
          ),
          const SizedBox(height: 20),

          _sectionTitle('发送'),
          _slider(
            label: '自动发送延时',
            value: _s.autoSendMs.toDouble(),
            min: lim['autoSendMin']!.toDouble(),
            max: lim['autoSendMax']!.toDouble(),
            divisions: (lim['autoSendMax']! - lim['autoSendMin']!) ~/ 100,
            display: '${_s.autoSendMs} ms',
            onChanged: (v) =>
                _update(_s.copyWith(autoSendMs: (v / 100).round() * 100)),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4),
            child: Text('停止打字后经过该延时自动发送到 PC',
                style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
          ),

          const SizedBox(height: 24),
          Center(
            child: OutlinedButton(
              onPressed: () => _update(const LcdSettings()),
              style: OutlinedButton.styleFrom(
                foregroundColor: const Color(0xFF4ECCA3),
                side: const BorderSide(color: Color(0xFF4ECCA3)),
              ),
              child: const Text('恢复默认'),
            ),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              'MoVo PC v${AppVersion.display}',
              style: const TextStyle(
                  fontSize: 11, color: Color(0xFF555555)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String t) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t,
            style: const TextStyle(
                color: Color(0xFF4ECCA3),
                fontSize: 14,
                fontWeight: FontWeight.bold)),
      );

  Widget _slider({
    required String label,
    required double value,
    required double min,
    required double max,
    required String display,
    int? divisions,
    required ValueChanged<double> onChanged,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(label,
                style:
                    const TextStyle(color: Colors.white70, fontSize: 14)),
            Text(display,
                style: const TextStyle(
                    color: Color(0xFF4ECCA3),
                    fontSize: 13,
                    fontWeight: FontWeight.bold)),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: const Color(0xFF4ECCA3),
            inactiveTrackColor: const Color(0xFF2A2A3E),
            thumbColor: const Color(0xFF4ECCA3),
            overlayColor: const Color(0x334ECCA3),
          ),
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
