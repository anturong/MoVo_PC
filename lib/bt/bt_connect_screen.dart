import 'dart:async';

import 'package:flutter/material.dart';

import '../services/orientation.dart';
import 'bt_keyboard_screen.dart';
import 'hid_channel.dart';
import 'host_type.dart';
import 'input_mode.dart';
import '../services/pad_bridge.dart';

/// 进键盘之前的主机选择页。
///
/// 之前把「选主机」塞在键盘顶栏的小 chip → 底部弹窗里，弹窗被 ListView 压成一行，
/// 根本看不到列表；而且必须先注册 HID、进键盘、再去挑设备，顺序反了。
/// 现在改成：先列已配对主机 → 选中并连上 → 再进键盘。
class BtConnectScreen extends StatefulWidget {
  /// 入口类别卡片选定的模式（1.30.0-①）：连上主机后直接落到该模式，
  /// 不再默认 TV 键盘。null = 沿用键盘页默认。
  final InputMode? initialMode;

  const BtConnectScreen({super.key, this.initialMode});

  @override
  State<BtConnectScreen> createState() => _BtConnectScreenState();
}

class _BtConnectScreenState extends State<BtConnectScreen> {
  final BtHidChannel _hid = BtHidChannel.instance;
  final TextEditingController _addrCtrl = TextEditingController();

  List<Map<String, String>> _devices = <Map<String, String>>[];
  List<String> _history = <String>[];

  /// 每台宿主的类型（1.30.0-②）：手动记忆优先，否则名字启发式。
  /// 键 = 大写地址。徽标与路由都读这张表。
  final Map<String, HostType> _types = <String, HostType>{};  String _lastHost = '';
  String _busy = '';
  String _message = '';
  bool _loading = true;
  StreamSubscription<Map<String, dynamic>>? _sub;

  /// 当前已连接的宿主地址（connected 态才非空）——列表里高亮「现在挂在哪台」。
  String _connectedAddr = '';

  /// 失败计数 / 4s 看门狗 / 「电视没响应？」可见性全部由 [BtHidChannel]
  /// 单例持有（Q5）：点设备后本页会被 pushReplacement 掉并 dispose，
  /// 放在 State 里会被 cancel 成死代码。页面只读同一份 ValueNotifier。

  /// 本页是否正被键盘页替换（`Navigator.pushReplacement`）。
  ///
  /// 被替换页的 `dispose()` 会和键盘页的 `initState()` 落在同一帧里，先后顺序
  /// 不由我们控制。只要 dispose 里的竖屏锁排在后面，就会把键盘页刚设的横屏
  /// 覆盖成竖屏——真机（PHW110）实测过：`dumpsys activity activities` 里
  /// `requestedOrientation=SCREEN_ORIENTATION_PORTRAIT`，而 screencap 是
  /// 1080×2412 竖屏视口里塞着横屏布局（顶栏 chip 被截断、键盘板缩成一小块）。
  /// 所以这一路替换必须跳过竖屏锁，把方向全权交给键盘页接管。
  bool _replacingWithKeyboard = false;

  static const Color _bg = Color(0xFF10151A);
  static const Color _panel = Color(0xFF1B2229);
  static const Color _ink = Color(0xFFE7EBEF);
  static const Color _dim = Color(0xFF8A949D);
  static const Color _accent = Color(0xFFE0A463);
  static const Color _ok = Color(0xFF3FD07C);

  @override
  void initState() {
    super.initState();
    // 选主机页是竖屏列表（横过来只剩两三条可见），锁竖屏。
    lockPortraitOnly();
    _sub = _hid.states.listen((Map<String, dynamic> s) {
      if (!mounted) return;
      final String st = s['state']?.toString() ?? '';
      if (st == 'connected') {
        final String dev = s['device']?.toString() ?? '';
        if (dev.isNotEmpty) _lastHost = dev;
        // 连上了：看门狗 / 失败计数 / 排查入口由 [BtHidChannel] 单例统一复位
        // （Q5：计数不随本页 pushReplacement 的 dispose 清零），页面只跟随
        // trouble ValueNotifier 重建入口可见性。
        setState(() {});
      }
      setState(() {
        _connectedAddr = st == 'connected' ? (s['address']?.toString() ?? '') : '';
      });
    });
    _boot();
  }

  // 连接失败计数 / 4s 看门狗 / 「电视没响应？」入口可见性全部由
  // [BtHidChannel] 单例持有（noteConnectAttempt / noteConnectFailure / trouble）。
  // 本页不再持有本地副本：点设备后本页会被 pushReplacement 并 dispose，
  // State 里的 Timer 会被 cancel 成死代码、计数每进页清零（QA-Q5）。

  /// 排查步骤（点「电视没响应？」才出现）。语气是建议不是命令：
  /// 第一步永远是最轻的「在电视里点一下设备」，删配对重配只是兜底。
  void _showTroubleDialog() {
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        backgroundColor: _panel,
        title: const Text('电视没响应？',
            style: TextStyle(color: _ink, fontSize: 15)),
        content: const Text(
          '1. 先在电视的蓝牙列表里点一下本设备，通常这样就能连上。\n\n'
          '2. 如果还是没反应，可以到电视的蓝牙设置里把本设备删除后重新配对一次'
          '（电视会缓存配对时的旧服务记录；App 卸载重装或换了签名后，通常需要这一步）。\n\n'
          '日常使用中掉线一般不需要做上面任何一步。',
          style: TextStyle(color: _dim, fontSize: 12, height: 1.5),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了', style: TextStyle(color: _accent)),
          ),
        ],
      ),
    );
  }

  Future<void> _boot() async {
    setState(() => _loading = true);
    try {
      await _hid.start();
    } catch (e) {
      if (mounted) setState(() => _message = '启动失败: $e');
    }
    await _load();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _load() async {
    List<Map<String, String>> d = <Map<String, String>>[];
    List<String> hist = <String>[];
    String saved = '';
    try {
      d = await _hid.pairedDevices();
      hist = await _hid.hostHistory();
      saved = await _hid.lastHost();
    } catch (e) {
      if (mounted) setState(() => _message = '读不到配对列表: $e');
    }
    if (!mounted) return;
    // 宿主类型表：手动记忆 > 名字启发式（1.30.0-②）。长按列表行可改。
    final Map<String, HostType> types = <String, HostType>{};
    for (final Map<String, String> dev in d) {
      final String addr = (dev['address'] ?? '').toUpperCase();
      final HostType? manual = await HostTypeStore.loadManual(addr);
      types[addr] = manual ?? HostTypeStore.guess(dev['name'] ?? '');
    }
    if (!mounted) return;
    setState(() {
      // last_host 也当成历史第一条：老版本只存了单个地址、没有历史列表，
      // 升级后第一次打开也要让刚才用过的那台浮到最上面。
      final List<String> order = <String>[
        if (saved.isNotEmpty) saved,
        ...hist.where((String h) => h.toUpperCase() != saved.toUpperCase()),
      ];
      _devices = _sortByHistory(d, order);
      _history = order;
      _types
        ..clear()
        ..addAll(types);
      _lastHost = order.isEmpty ? '' : order.first;
      if (_addrCtrl.text.isEmpty && _lastHost.isNotEmpty) _addrCtrl.text = _lastHost;
    });
  }

  /// 最近连成功的排最前（用户要求：历史连接排序，最后连上的在最上面）。
  ///
  /// 系统配对列表是按配对时间给的，十几台设备里刚才用过的那台可能排在第十位，
  /// 还得滚下去找。历史里没有的设备保持原顺序接在后面，不重排以免每次跳动。
  static List<Map<String, String>> _sortByHistory(
    List<Map<String, String>> devices,
    List<String> history,
  ) {
    final Map<String, int> rank = <String, int>{};
    for (int i = 0; i < history.length; i++) {
      rank[history[i].toUpperCase()] = i;
    }
    final List<Map<String, String>> hit = <Map<String, String>>[];
    final List<Map<String, String>> rest = <Map<String, String>>[];
    for (final Map<String, String> dev in devices) {
      final String addr = (dev['address'] ?? '').toUpperCase();
      if (rank.containsKey(addr)) {
        hit.add(dev);
      } else {
        rest.add(dev);
      }
    }
    hit.sort((Map<String, String> a, Map<String, String> b) =>
        rank[(a['address'] ?? '').toUpperCase()]!
            .compareTo(rank[(b['address'] ?? '').toUpperCase()]!));
    return <Map<String, String>>[...hit, ...rest];
  }

  Future<void> _enter(String address, {InputMode? mode}) async {
    if (address.isEmpty || _busy.isNotEmpty) return;
    setState(() {
      _busy = address;
      _message = '';
    });
    bool ok = false;
    try {
      // 自愈式连接：未注册时原生会先重注册再 connect（注册掉线后裸 connect
      // 必然失败）。这就是「配完对、点一下就连上」的保证。
      ok = await _hid.reconnect(address);
    } catch (e) {
      ok = false;
      if (mounted) setState(() => _message = '连接异常: $e');
    }
    if (!mounted) return;
    setState(() => _busy = '');
    if (!ok) {
      _hid.noteConnectFailure(address);
      setState(() => _message = '连不上 $address。可以到电视的蓝牙列表里点一下本设备试试。');
      return;
    }
    // ok=true 只是「请求发出去了」：4s 后还没 connected 由单例记一次失败
    // （覆盖宿主 SDP 缓存 / Windows 拒绝设备端重连这类假成功）。
    _hid.noteConnectAttempt(address);
    if (!mounted) return;
    // 进键盘页 = 交棒横屏：先置位，保证随后执行的 dispose 不再锁竖屏。
    _replacingWithKeyboard = true;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => BtKeyboardScreen(
          alreadyStarted: true,
          // PC 宿主默认 PC 键盘模式；类别卡片选过的模式优先（1.30.0-①②）。
          initialMode: mode ?? widget.initialMode,
        ),
      ),
    );
  }

  @override
  void dispose() {
    // 从键盘页返回本页、或本页返回首页时都锁回竖屏，避免残留横屏。
    // 但「被替换进键盘页」这一路必须跳过：dispose 与键盘页 initState 抢方向时，
    // 这条竖屏锁会把键盘页刚设的横屏覆盖掉（真机 dumpsys 实测 PORTRAIT）。
    // 退出键盘页的竖屏由 BtKeyboardScreen.dispose + openBtKeyboard 负责。
    if (!_replacingWithKeyboard) lockPortraitOnly();
    _sub?.cancel();
    _addrCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 10, 18, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _header(),
              // 「电视没响应？」入口：可见性由 BtHidChannel.trouble 持有
              // （同一宿主失败 ≥5 次且历史上连过才亮，connected 自动消失）。
              ValueListenableBuilder<String?>(
                valueListenable: _hid.trouble,
                builder: (BuildContext ctx, String? troubleAddr, _) {
                  if (troubleAddr == null) return const SizedBox.shrink();
                  return Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _showTroubleDialog,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('电视没响应？',
                          style: TextStyle(color: _dim, fontSize: 11)),
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
              Expanded(child: _list()),
              const SizedBox(height: 8),
              _manualRow(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header() {
    // 竖屏（<600dp）放不下「标题 + 副标题 + 刷新 + 系统蓝牙 + 取消」一整行，
    // 之前强制横屏才没炸；现在页面改竖屏，窄屏就把副标题挤成省略号、按钮只留图标。
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints c) {
        final bool narrow = c.maxWidth < 600;
        final Widget title = const Text('连接主机',
            style: TextStyle(
                color: _ink, fontSize: 18, fontWeight: FontWeight.w600));
        final Widget hint = Text(
          '选中已配对的主机，连上后进键盘',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: _dim, fontSize: 12),
        );
        final Widget refresh = narrow
            ? IconButton(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 20, color: _dim),
                tooltip: '刷新',
              )
            : TextButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh, size: 16, color: _dim),
                label: const Text('刷新',
                    style: TextStyle(color: _dim, fontSize: 12)),
              );
        final Widget sysBt = narrow
            ? IconButton(
                onPressed: () => _hid.openBluetoothSettings(),
                icon: const Icon(Icons.bluetooth, size: 20, color: _dim),
                tooltip: '系统蓝牙',
              )
            : TextButton.icon(
                onPressed: () => _hid.openBluetoothSettings(),
                icon: const Icon(Icons.bluetooth, size: 16, color: _dim),
                label: const Text('系统蓝牙',
                    style: TextStyle(color: _dim, fontSize: 12)),
              );
        if (narrow) {
          return Row(
            children: <Widget>[
              title,
              const SizedBox(width: 8),
              Expanded(child: hint),
              if (_loading)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              refresh,
              sysBt,
              TextButton(
                onPressed: () => Navigator.of(context).maybePop(),
                style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8)),
                child:
                    const Text('取消', style: TextStyle(color: _dim, fontSize: 12)),
              ),
            ],
          );
        }
        return Row(
          children: <Widget>[
            title,
            const SizedBox(width: 10),
            hint,
            const Spacer(),
            if (_loading)
              const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            const SizedBox(width: 10),
            refresh,
            sysBt,
            TextButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child:
                  const Text('取消', style: TextStyle(color: _dim, fontSize: 12)),
            ),
          ],
        );
      },
    );
  }

  Widget _list() {
    if (_devices.isEmpty) {
      return Center(
        child: Text(
          _loading ? '正在读取已配对设备…' : '没有已配对设备。先去「系统蓝牙」配对电视，再回来刷新。',
          style: const TextStyle(color: _dim, fontSize: 13),
        ),
      );
    }
    return ListView.separated(
      itemCount: _devices.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (BuildContext ctx, int i) {
        final Map<String, String> d = _devices[i];
        final String addr = d['address'] ?? '';
        final String name = d['name'] ?? '未知设备';
        final int hIdx = _history.indexWhere(
            (String a) => a.toUpperCase() == addr.toUpperCase());
        final bool isLast = addr == _lastHost || hIdx == 0;
        final bool busy = _busy == addr;
        // 当前已连接的宿主：高亮 + 「已连接」标签，用户一眼知道现在挂在哪台。
        final bool connected = _connectedAddr.isNotEmpty &&
            addr.toUpperCase() == _connectedAddr.toUpperCase();
        // 宿主类型与路由徽标（1.30.0-②）：
        //   电视·直连 / PC·桥接（WSS 在线）/ PC·蓝牙（WSS 离线回落）。
        final HostType type = _types[addr.toUpperCase()] ??
            HostTypeStore.guess(name);
        final String route = type == HostType.pc
            ? (PadBridge.I.connected ? '桥接' : '蓝牙')
            : '直连';
        return Material(
          color: _panel,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _routeDevice(d),
            // 长按 = 改宿主类型记忆（tv ⇄ pc ⇄ 自动）。
            onLongPress: () => _toggleHostType(d),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: <Widget>[
                  Icon(
                    isLast ? Icons.bluetooth_connected : Icons.bluetooth,
                    size: 18,
                    color: isLast ? _ok : _dim,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: _ink, fontSize: 15)),
                        const SizedBox(height: 2),
                        Text(addr,
                            style: const TextStyle(
                                color: _dim, fontSize: 11)),
                      ],
                    ),
                  ),
                  // 类型徽标常驻：📺 电视·直连 / 🖥 PC·桥接|蓝牙。
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Text(
                      '${type.badge} ${type.label}·$route',
                      style: TextStyle(
                        color: type == HostType.pc
                            ? (PadBridge.I.connected ? _ok : _dim)
                            : _dim,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  if (connected)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Text('已连接',
                          style: TextStyle(color: _ok, fontSize: 11)),
                    )
                  else if (isLast)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Text('上次使用',
                          style: TextStyle(color: _ok, fontSize: 11)),
                    )
                  else if (hIdx > 0)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Text('最近',
                          style: TextStyle(color: _dim, fontSize: 11)),
                    ),
                  if (busy)
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    const Icon(Icons.chevron_right, color: _dim, size: 18),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  /// 宿主自动路由（1.30.0-②）：点条目后按类型走不同链路。
  ///
  ///   * TV / 模拟器：蓝牙直连（原路径不变）。
  ///   * PC 且 WSS 在线：蓝牙照连（键盘/触控板走 HID），手柄走桥接
  ///     ——桥接开关与 WSS 通道全局由 PadBridge 持有，这里不用动。
  ///   * PC 且 WSS 离线：自动回落蓝牙 + 顶部中性提示「已切换为蓝牙连接」。
  ///
  /// 模式：PC 宿主默认 PC 键盘；类别卡片选过的模式优先。
  void _routeDevice(Map<String, String> d) {
    final String addr = d['address'] ?? '';
    if (addr.isEmpty || _busy.isNotEmpty) return;
    final String name = d['name'] ?? '';
    final HostType type =
        _types[addr.toUpperCase()] ?? HostTypeStore.guess(name);
    if (type == HostType.pc && !PadBridge.I.connected) {
      setState(() => _message = 'MoVo PC 未在线，已切换为蓝牙连接');
    } else {
      setState(() => _message = '');
    }
    final InputMode? mode = widget.initialMode ??
        (type == HostType.pc ? InputMode.pcKeyboard : null);
    _enter(addr, mode: mode);
  }

  /// 长按列表行：宿主类型三态循环 自动 → 电视 → PC → 自动。
  /// 「自动」= 删手动记忆，重新走名字启发式。
  Future<void> _toggleHostType(Map<String, String> d) async {
    final String addr = d['address'] ?? '';
    final String name = d['name'] ?? '未知设备';
    if (addr.isEmpty) return;
    final String key = addr.toUpperCase();
    final HostType? manual = await HostTypeStore.loadManual(addr);
    final List<HostType?> cycle = <HostType?>[null, HostType.tv, HostType.pc];
    final HostType? next =
        cycle[(cycle.indexWhere((HostType? t) => t == manual) + 1) % 3];
    await HostTypeStore.saveManual(addr, next);
    setState(() {
      _types[key] = next ?? HostTypeStore.guess(name);
      final String label = next == null
          ? '自动'
          : next == HostType.tv
              ? '电视（手动）'
              : 'PC（手动）';
      _message = '$name：类型改为 $label';
    });
  }

  Widget _manualRow() {
    return Row(
      children: <Widget>[
        Expanded(
          flex: 3,
          child: TextField(
            controller: _addrCtrl,
            style: const TextStyle(color: _ink, fontSize: 12),
            decoration: const InputDecoration(
              isDense: true,
              hintText: '手动填 MAC',
              hintStyle: TextStyle(color: Color(0xFF6E7A84), fontSize: 12),
            ),
          ),
        ),
        const SizedBox(width: 10),
        TextButton(
          onPressed: () => _enter(_addrCtrl.text.trim().toUpperCase()),
          child: const Text('直连', style: TextStyle(color: _accent)),
        ),
        if (_message.isNotEmpty) ...<Widget>[
          const SizedBox(width: 6),
          Expanded(
            flex: 4,
            child: Text(_message,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFFFA726), fontSize: 12)),
          ),
        ],
      ],
    );
  }
}
