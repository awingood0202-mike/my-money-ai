import 'package:flutter/material.dart';
import 'package:drift/drift.dart' show Value;
import 'db.dart';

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

  Future<void> _open() async {
    try {
      _db ??= await openEncryptedDatabase();
      final d = await diagnostics(_db!);
      setState(() => _log = '開啟成功\nsqlite3mc_version: ${d['sqlite3mc_version']}\ncipher: ${d['cipher']}');
    } catch (e) {
      setState(() => _log = '開啟失敗（不降級明文）：$e');
    }
  }

  Future<void> _crudTest() async {
    if (_db == null) await _open();
    if (_db == null) return;
    try {
      final id = await _db!.into(_db!.pocEntries).insert(
            PocEntriesCompanion.insert(note: 'PoC測試字串-午餐', amountCents: 12000),
          );
      final rows = await _db!.select(_db!.pocEntries).get();
      setState(() => _log = 'CRUD 成功，新增 id=$id，總筆數=${rows.length}\n最後一筆：${rows.last.note} ${rows.last.amountCents} 分');
    } catch (e) {
      setState(() => _log = 'CRUD 失敗：$e');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('好好理財 PoC — sqlite3mc')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ElevatedButton(onPressed: _open, child: const Text('開啟加密資料庫（顯示版本/cipher）')),
            const SizedBox(height: 8),
            ElevatedButton(onPressed: _crudTest, child: const Text('CRUD 測試（寫入+讀取）')),
            const SizedBox(height: 16),
            SelectableText(_log),
          ]),
        ),
      );
}
