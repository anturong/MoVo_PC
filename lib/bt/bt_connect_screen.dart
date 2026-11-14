import 'dart:async';

import 'package:flutter/material.dart';

import 'bt_keyboard_screen.dart';
import 'hid_channel.dart';

/// 进键盘之前的主机选择页。
///
/// 之前把「选主机」塞在键盘顶栏的小 chip → 底部弹窗里，弹窗被 ListView 压成一行，
/// 根本看不到列表；而且必须先注册 HID、进键盘、再去挑设备，顺序反了。
/// 现在改成：先列已配对主机 → 选中并连上 → 再进键盘。
class BtConnectScreen extends StatefulWidget {
  const BtConnectScreen({super.key});

  @override
  State<BtConnectScreen> createState() => _BtConnectScreenState();
}

class _BtConnectScreenState extends State<BtConnectScreen> {
  final BtHidChannel _hid = BtHidChannel.instance;
  final TextEditingController _addrCtrl = TextEditingController();

  List<Map<String, String>> _devices = <Map<String, String>>[];
  String _lastHost = '';
  String _busy = '';
  String _message = '';
  bool _loading = true;
  StreamSubscription<Map<String, dynamic>>? _sub;

  static const Color _bg = Color(0xFF10151A);
  static const Color _panel = Color(0xFF1B2229);
  static const Color _ink = Color(0xFFE7EBEF);
  static const Color _dim = Color(0xFF8A949D);
  static const Color _accent = Color(0xFFE0A463);
  static const Color _ok = Color(0xFF3FD07C);

  @override
  void initState() {
    super.initState();
    _sub = _hid.states.listen((Map<String, dynamic> s) {
      if (!mounted) return;
      final String st = s['state']?.toString() ?? '';
      if (st == 'connected') {
        final String dev = s['device']?.toString() ?? '';
        if (dev.isNotEmpty) _lastHost = dev;
        setState(() {});
      }
    });
    _boot();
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
    String saved = '';
    try {
      d = await _hid.pairedDevices();
      saved = await _hid.lastHost();
    } catch (e) {
      if (mounted) setState(() => _message = '读不到配对列表: $e');
    }
    if (!mounted) return;
    setState(() {
      _devices = d;
      _lastHost = saved;
      if (_addrCtrl.text.isEmpty && saved.isNotEmpty) _addrCtrl.text = saved;
    });
  }

  Future<void> _enter(String address) async {
    if (address.isEmpty || _busy.isNotEmpty) return;
    setState(() {
      _busy = address;
      _message = '';
    });
    bool ok = false;
    try {
      ok = await _hid.connect(address);
    } catch (e) {
      ok = false;
      if (mounted) setState(() => _message = '连接异常: $e');
    }
    if (!mounted) return;
    setState(() => _busy = '');
    if (!ok) {
      setState(() => _message = '连不上 $address。先在系统蓝牙里配对，或让电视处于可连接状态。');
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => const BtKeyboardScreen(alreadyStarted: true),
      ),
    );
  }

  @override
  void dispose() {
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
    return Row(
      children: <Widget>[
        const Text('连接主机',
            style: TextStyle(
                color: _ink, fontSize: 18, fontWeight: FontWeight.w600)),
        const SizedBox(width: 10),
        Text('选中已配对的主机，连上后进键盘',
            style: TextStyle(color: _dim, fontSize: 12)),
        const Spacer(),
        if (_loading)
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        const SizedBox(width: 10),
        TextButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh, size: 16, color: _dim),
          label: const Text('刷新', style: TextStyle(color: _dim, fontSize: 12)),
        ),
        TextButton.icon(
          onPressed: () => _hid.openBluetoothSettings(),
          icon: const Icon(Icons.bluetooth, size: 16, color: _dim),
          label: const Text('系统蓝牙',
              style: TextStyle(color: _dim, fontSize: 12)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('取消', style: TextStyle(color: _dim, fontSize: 12)),
        ),
      ],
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
        final bool isLast = addr == _lastHost;
        final bool busy = _busy == addr;
        return Material(
          color: _panel,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _enter(addr),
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
                  if (isLast)
                    const Padding(
                      padding: EdgeInsets.only(right: 8),
                      child: Text('上次使用',
                          style: TextStyle(color: _ok, fontSize: 11)),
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

  Widget _manualRow() {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 230,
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
        const SizedBox(width: 10),
        if (_message.isNotEmpty)
          Expanded(
            child: Text(_message,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFFFA726), fontSize: 12)),
          ),
      ],
    );
  }
}
