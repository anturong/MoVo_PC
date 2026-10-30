import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/machine.dart';

class MachineStorage {
  static const _key = 'machines';

  Future<List<Machine>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final data = prefs.getString(_key);
    if (data == null || data.isEmpty) return [];
    final list = jsonDecode(data) as List;
    return list.map((e) => Machine.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> save(List<Machine> machines) async {
    final prefs = await SharedPreferences.getInstance();
    final data = jsonEncode(machines.map((m) => m.toJson()).toList());
    await prefs.setString(_key, data);
  }
}
