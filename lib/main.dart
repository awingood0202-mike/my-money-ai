// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'db.dart';
import 'poc_tests.dart';

void main() => runApp(const PocApp());

class PocApp extends StatelessWidget {
  const PocApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'My Money AI PoC',
        theme: ThemeData(colorSchemeSeed: Colors.green, useMaterial3: true),
        home: const PocHome(),
      );
}

class PocHome extends StatefulWidget {
  const PocHome({super.key});
  @override
  State<PocHome> createState() => _PocHomeState();
}

class _PocHomeState extends State<PocHome> {
  PocDatabase? _db;
  String _log = '尚未開啟資料庫';
  bool _running = false;

  Future<bool> _open() async {
    try {
      _db ??= await openEncryptedDatabase();
      final d = await diagnostics(_db!);
      setState(() => _log =
          '開啟成功\nsqlite3mc_version: ${d['sqlite3mc_version']}\ncipher: ${d['cipher']}');
      return true;
    } catch (e) {
      setState(() => _log = '開啟失敗（不降級明文）：$e');
      return false;
    }
  }

  Future<void> _runAll() async {
    if (_running) return;
    setState(() {
      _running = true;
      _log = '執行全部 PoC 測試中…';
    });
    if (!await _open() || _db == null) {
      setState(() => _running = false);
      return;
    }
    final lines = <String>[];
    try {
      final results = await runAllPocTests(
        driftDb: _db!,
        onResult: (r) {
          lines.add(r.toString());
          if (mounted) setState(() => _log = lines.join('\n'));
        },
      );
      final pass = results.where((r) => r.status == '通過').length;
      final fail = results.where((r) => r.status == '失敗').length;
      final untested = results.where((r) => r.status == '未測').length;
      lines.add('\n合計：通過 $pass、失敗 $fail、未測 $untested（共 ${results.length} 項）');
      lines.add('備份密碼為 PoC 固定測試密碼，正式版改 Argon2id + 使用者自設密碼。');
    } catch (e) {
      lines.add('測試執行中斷：$e');
    }
    if (mounted) {
      setState(() {
        _log = lines.join('\n');
        _running = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('好好理財 PoC v2 — sqlite3mc 2.8.0')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ElevatedButton(
                onPressed: _running ? null : _open,
                child: const Text('開啟加密資料庫（顯示版本/cipher）'),
              ),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: _running ? null : _runAll,
                child: Text(_running ? '測試執行中…' : '執行全部 PoC 測試'),
              ),
              const SizedBox(height: 16),
              Expanded(
                child: SingleChildScrollView(
                  child: SelectableText(_log),
                ),
              ),
            ],
          ),
        ),
      );
}
