import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../bt/hid_channel.dart';
import '../bt/keyboard_theme.dart';
import '../services/device_profile.dart';
import '../services/orientation.dart';
import '../services/settings.dart';
import '../version.dart';
import '../widgets/lcd_panel.dart';
import '../widgets/theme_picker.dart';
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
  final _profileStore = DeviceProfileStore();

  /// 键盘屏顶栏与这里共用同一个主题控制器：任一侧改主题，另一侧即时刷新。
  final KeyboardThemeController _themeCtl = KeyboardThemeController.instance;
  int _profileCount = 0;

  /// 键盘常驻开关（原生默认开）：开=覆盖安装/开机后自动恢复蓝牙键盘。
  bool _keepAlive = true;

  static const lim = LcdSettings.limits;

  @override
  void initState() {
    super.initState();
    // 设置页是竖屏页面（列表 + 滑块），锁竖屏与首页一致。
    lockPortraitOnly();
    _s = widget.initial;
    _loadProfileCount();
    _loadKeepAlive();
    // 读回磁盘上的选中主题（键盘屏可能还没被创建过）。
    _themeCtl.load();
  }

  /// 从原生读常驻开关；非 Android（widget 测试宿主机）或通道不可用时保持默认开。
  Future<void> _loadKeepAlive() async {
    if (!Platform.isAndroid) return;
    try {
      final bool v = await BtHidChannel.instance.getKeepAlive();
      if (mounted) setState(() => _keepAlive = v);
    } catch (_) {
      // 通道不可用不影响设置页其余功能。
    }
  }

  @override
  void dispose() {
    // 退出时仍锁竖屏：下面那层是首页，不能因为这里放开方向而跟着横过来。
    lockPortraitOnly();
    super.dispose();
  }

  Future<void> _loadProfileCount() async {
    try {
      final List<DeviceProfile> all = await _profileStore.loadAll();
      if (mounted) setState(() => _profileCount = all.length);
    } catch (_) {}
  }

  /// 导入机型适配档案（profiles/*.md：YAML front-matter + 证据正文）。
  /// 同品牌+型号覆盖旧档；文件选择走 file_picker（系统文件选择器）。
  Future<void> _importProfile() async {
    try {
      final FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: <String>['md', 'markdown'],
      );
      final String? path = result?.files.single.path;
      if (path == null) return;
      final String content = await File(path).readAsString();
      final DeviceProfile profile = await _profileStore.importFromText(content);
      await _loadProfileCount();
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('已导入机型档案：${profile.displayName}'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('导入失败：$e'),
            backgroundColor: const Color(0xFF8B3A2F),
            duration: const Duration(seconds: 3),
          ),
        );
      }
    }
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

          // ── 键盘外观（蓝牙键盘页皮肤；与键盘屏顶栏 chip 共用选择器）──
          _sectionTitle('键盘外观'),
          ValueListenableBuilder<KeyboardTheme>(
            valueListenable: _themeCtl,
            builder: (BuildContext ctx, KeyboardTheme t, Widget? _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: SizedBox(
                      // 设置页用紧凑预览条（5 段 / 16dp）；横幅式 44dp 留给选择面板卡片。
                      height: 16,
                      child: ThemeSwatchPreview(theme: t, compact: true),
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.palette_outlined,
                      color: Colors.white54),
                  title: const Text('键盘主题',
                      style: TextStyle(color: Colors.white70, fontSize: 14)),
                  subtitle: Text('当前：${t.name} · 内置预设与自定义配色',
                      style: const TextStyle(
                          fontSize: 12, color: Color(0xFF757575))),
                  onTap: () => showThemePicker(context),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.color_lens_outlined,
                      color: Colors.white54),
                  title: const Text('自定义配色',
                      style: TextStyle(color: Colors.white70, fontSize: 14)),
                  subtitle: const Text('基于当前主题改各层颜色，用预设色板选择并保存',
                      style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
                  onTap: () => showThemeEditor(context, base: _themeCtl.value),
                ),
              ],
            ),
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

          _sectionTitle('手柄桥接'),
          SwitchListTile(
            value: _s.padBridge,
            onChanged: (v) => _update(_s.copyWith(padBridge: v)),
            activeColor: const Color(0xFF4ECCA3),
            contentPadding: EdgeInsets.zero,
            title: const Text('手柄走 PC 桥接（Xbox 360）',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: const Text(
                '开启后手柄页报文经电脑的 ViGEm 虚拟 Xbox 360 手柄注入，'
                'XInput-only 游戏可识别（需电脑已装 ViGEmBus 驱动且 PC 端在线）',
                style: TextStyle(fontSize: 12, color: Color(0xFF757575))),
          ),

          // ── 蓝牙机型适配（开源社区共建档案）──
          _sectionTitle('蓝牙机型适配'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading:
                const Icon(Icons.fact_check, color: Colors.white54),
            title: const Text('导入机型适配',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: Text(
              '选择 .md 适配档案（头部 YAML 字段 + 证据正文）；'
              '连接宿主时按蓝牙名别名自动套用 quirks。'
              '已加载 $_profileCount 份机型档案（内置 + 自定义导入）',
              style: const TextStyle(fontSize: 12, color: Color(0xFF757575)),
            ),
            onTap: _importProfile,
          ),

          // ── 键盘常驻（覆盖安装 / 开机后自动恢复，原生默认开）──
          _sectionTitle('键盘常驻'),
          SwitchListTile(
            value: _keepAlive,
            onChanged: (bool v) async {
              setState(() => _keepAlive = v);
              try {
                final bool now = await BtHidChannel.instance.setKeepAlive(v);
                if (mounted && now != v) setState(() => _keepAlive = now);
              } catch (_) {
                // 写失败保持原值即可（下次进入设置页会重新读）。
              }
            },
            activeColor: const Color(0xFF4ECCA3),
            contentPadding: EdgeInsets.zero,
            title: const Text('开机/更新后自动保持键盘可用',
                style: TextStyle(color: Colors.white70, fontSize: 14)),
            subtitle: const Text(
                '开=装完新版本、重启手机或从最近任务划掉 App 后都自动恢复蓝牙键盘'
                '（状态栏会有一条常驻通知，点按可回到 App）；'
                '关=只在本 App 打开时注册（更新后需要手动打开一次）',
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
