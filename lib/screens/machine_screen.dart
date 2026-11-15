import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../models/machine.dart';
import '../services/orientation.dart';
import '../services/storage.dart';
import '../version.dart';

class MachineScreen extends StatefulWidget {
  final List<Machine> machines;
  final String? selectedId;

  const MachineScreen({super.key, required this.machines, this.selectedId});

  @override
  State<MachineScreen> createState() => _MachineScreenState();
}

class _MachineScreenState extends State<MachineScreen> {
  late List<Machine> _machines;
  String? _selectedId;
  final _storage = MachineStorage();
  // 返回时把最新列表回传主页；默认拦截系统返回，避免丢结果
  bool _canPop = false;
  bool _resultSent = false;

  @override
  void initState() {
    super.initState();
    // 机器管理是竖屏表单页，锁竖屏。
    lockPortraitOnly();
    _machines = widget.machines.map((m) => m.copy()).toList();
    _selectedId = widget.selectedId;
  }

  @override
  void dispose() {
    lockPortraitOnly();
    super.dispose();
  }

  /// 统一返回出口：先把拦截放开，再在下一帧带结果 pop，
  /// 否则 canPop=false 会把这次 pop 也拦下来，形成死循环。
  void _popWithResult([String? selectedId]) {
    if (_resultSent || !mounted) return;
    _resultSent = true;
    setState(() => _canPop = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Navigator.of(context).pop(<String, dynamic>{
        'machines': _machines,
        'selectedId': selectedId ?? _selectedId,
      });
    });
  }

  Future<void> _save() async {
    await _storage.save(_machines);
  }

  void _add() {
    final nameCtrl = TextEditingController();
    final ipCtrl = TextEditingController();
    final portCtrl = TextEditingController(text: '8888');

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('添加机器', style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('名称'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: ipCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('IP 地址'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: portCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('端口'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (nameCtrl.text.trim().isEmpty ||
                  ipCtrl.text.trim().isEmpty ||
                  portCtrl.text.trim().isEmpty) {
                return;
              }
              setState(() {
                _machines.add(Machine(
                  id: const Uuid().v4(),
                  name: nameCtrl.text.trim(),
                  ip: ipCtrl.text.trim(),
                  port: int.parse(portCtrl.text.trim()),
                ));
              });
              _save();
              Navigator.pop(ctx);
            },
            child: const Text('添加'),
          ),
        ],
      ),
    );
  }

  void _rename(Machine machine) {
    final nameCtrl = TextEditingController(text: machine.name);
    final ipCtrl = TextEditingController(text: machine.ip);
    final portCtrl = TextEditingController(text: machine.port.toString());
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('修改机器', style: TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('名称'),
              autofocus: true,
            ),
            const SizedBox(height: 8),
            TextField(
              controller: ipCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('IP 地址'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: portCtrl,
              style: const TextStyle(color: Colors.white),
              decoration: _inputDec('端口'),
              keyboardType: TextInputType.number,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (nameCtrl.text.trim().isEmpty ||
                  ipCtrl.text.trim().isEmpty ||
                  portCtrl.text.trim().isEmpty) {
                return;
              }
              setState(() {
                machine.name = nameCtrl.text.trim();
                machine.ip = ipCtrl.text.trim();
                machine.port = int.parse(portCtrl.text.trim());
              });
              _save();
              Navigator.pop(ctx);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
  }

  void _delete(Machine machine) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('删除机器', style: TextStyle(color: Colors.white)),
        content: Text(
          '确定删除 "${machine.name}"？',
          style: const TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red[700]),
            onPressed: () {
              setState(() => _machines.removeWhere((m) => m.id == machine.id));
              _save();
              Navigator.pop(ctx);
            },
            child: const Text('删除'),
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDec(String label) {
    return InputDecoration(
      labelText: label,
      labelStyle: const TextStyle(color: Color(0xFF757575)),
      isDense: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFF333333)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: const BorderSide(color: Color(0xFF333333)),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      filled: true,
      fillColor: const Color(0xFF252525),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: _canPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _popWithResult();
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          title: const Text('机器管理'),
          backgroundColor: const Color(0xFF1A1A2E),
          foregroundColor: Colors.white,
        ),
        floatingActionButton: FloatingActionButton(
          backgroundColor: const Color(0xFF4ECCA3),
          onPressed: _add,
          child: const Icon(Icons.add, color: Colors.black),
        ),
        body: Stack(
          children: [
            _machines.isEmpty
                ? const Center(
                    child: Text(
                      '暂无机器\n点击右下角 + 添加',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Color(0xFF757575), fontSize: 16),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
                    itemCount: _machines.length,
                    itemBuilder: (_, i) {
                      final m = _machines[i];
                      final isSelected = m.id == _selectedId;
                      return Card(
                        color: isSelected
                            ? const Color(0xFF2A3A2A)
                            : const Color(0xFF1E1E1E),
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          onTap: () => _popWithResult(m.id),
                          title: Text(m.name,
                              style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            '${m.ip}:${m.port}',
                            style: TextStyle(
                              color: isSelected
                                  ? const Color(0xFF4ECCA3)
                                  : const Color(0xFF9E9E9E),
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit,
                                    color: Color(0xFF4ECCA3), size: 20),
                                onPressed: () => _rename(m),
                              ),
                              IconButton(
                                icon: Icon(Icons.delete,
                                    color: Colors.red[300], size: 20),
                                onPressed: () => _delete(m),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 4,
              child: Center(
                child: Text(
                  'v${AppVersion.version}',
                  style: const TextStyle(
                    fontSize: 10,
                    color: Color(0xFF555555),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
