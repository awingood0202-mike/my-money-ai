import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'db.dart';

/// PoC 測試結果。status 只用：通過 / 失敗 / 未測。
class PocResult {
  PocResult(this.name, this.status, this.detail);
  final String name;
  final String status;
  final String detail;
  @override
  String toString() => '[$status] $name\n  $detail';
}

const _marker = 'POC_PLAINTEXT_MARKER_9f3k7x_MyMoneyAI';
const _backupPassword = 'poc-backup-password-only-for-test';

String _randomHex(int bytes) {
  final rnd = Random.secure();
  return List<int>.generate(bytes, (_) => rnd.nextInt(256))
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
}

/// 單一加密初始化入口（與 db.dart 相同順序，所有連線一致）：
/// cipher 檢查 → chacha20 → encrypt_temp_db=1 → temp_store → key → 驗證開啟。
/// 失敗 throw，絕不降級明文。
Database openRawEncrypted(
  String path,
  String keyHex, {
  String tempStore = 'MEMORY',
}) {
  final db = sqlite3.open(path);
  try {
    final cipherRows = db.select('PRAGMA cipher;');
    if (cipherRows.isEmpty) {
      throw StateError('cipher pragma 不存在，加密引擎未載入（不降級明文）');
    }
    db.execute("PRAGMA cipher = 'chacha20';");
    db.execute('PRAGMA encrypt_temp_db = 1;');
    db.execute('PRAGMA temp_store = $tempStore;');
    db.execute('PRAGMA key = "x\'$keyHex\'";');
    db.select('SELECT count(*) FROM sqlite_master;');
    return db;
  } catch (_) {
    db.close();
    rethrow;
  }
}

String _scalar(Database db, String sql) {
  final rows = db.select(sql);
  if (rows.isEmpty) return '';
  return '${rows.first.values.first}';
}

bool _containsMarker(List<int> bytes) =>
    latin1.decode(bytes, allowInvalid: true).contains(_marker);

/// 背景 isolate 內獨立開啟加密 DB（自行走同一初始化函式）。
String _isolateRawTest(List<String> args) {
  final db = openRawEncrypted(args[0], args[1]);
  try {
    db.execute(
      'CREATE TABLE IF NOT EXISTS iso_t (id INTEGER PRIMARY KEY, note TEXT, amount_cents INTEGER);',
    );
    db.execute(
      'INSERT INTO iso_t (note, amount_cents) VALUES (?, ?);',
      ['isolate-$_marker', 77700],
    );
    final rows = db.select('SELECT note, amount_cents FROM iso_t;');
    return '${rows.length}|${rows.last.values[0]}|${rows.last.values[1]}';
  } finally {
    db.close();
  }
}

/// Isolate 入口（top-level，只收 sendable 參數：SendPort + 兩個 String）。
/// 不用 Isolate.run closure，避免捕捉 PocDatabase/State 等 unsendable 物件。
void _isolateEntry(List<Object?> args) {
  final port = args[0] as SendPort;
  try {
    port.send(_isolateRawTest([args[1] as String, args[2] as String]));
  } catch (e) {
    port.send('ERROR:$e');
  }
}

/// 執行全部 PoC 測試。每項獨立 try/catch，一項失敗不中斷其他項。
/// 測試 DB 全部放在獨立目錄，不碰正式 poc_encrypted.db 資料。
Future<List<PocResult>> runAllPocTests({
  required PocDatabase driftDb,
  void Function(PocResult)? onResult,
}) async {
  final results = <PocResult>[];
  void add(PocResult r) {
    results.add(r);
    onResult?.call(r);
  }

  final docs = await getApplicationDocumentsDirectory();
  final testDir = Directory(p.join(docs.path, 'poc_test'));
  if (await testDir.exists()) await testDir.delete(recursive: true);
  await testDir.create(recursive: true);
  String tp(String name) => p.join(testDir.path, name);

  // a. 引擎版本 >= 2.8.0
  try {
    final d = await diagnostics(driftDb);
    final raw = d['sqlite3mc_version'] ?? '';
    final m = RegExp(r'(\d+)\.(\d+)\.(\d+)').firstMatch(raw);
    if (m == null) {
      add(PocResult('a 引擎版本 sqlite3mc_version()', '失敗', '無法解析版本原文：$raw'));
    } else {
      final v = [int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)];
      final ok = v[0] > 2 || (v[0] == 2 && v[1] >= 8);
      add(PocResult(
        'a 引擎版本 sqlite3mc_version() >= 2.8.0',
        ok ? '通過' : '失敗',
        '原文：$raw',
      ));
    }
  } catch (e) {
    add(PocResult('a 引擎版本 sqlite3mc_version()', '失敗', '$e'));
  }

  // b. cipher = chacha20
  try {
    final d = await diagnostics(driftDb);
    final cipher = d['cipher'] ?? '';
    add(PocResult(
      'b cipher = chacha20',
      cipher.contains('chacha20') ? '通過' : '失敗',
      'PRAGMA cipher 回傳：$cipher',
    ));
  } catch (e) {
    add(PocResult('b cipher = chacha20', '失敗', '$e'));
  }

  // c. CRUD（Drift，金額整數分）
  try {
    final id = await driftDb.into(driftDb.pocEntries).insert(
          PocEntriesCompanion.insert(note: 'PoC-CRUD-$_marker', amountCents: 12000),
        );
    var row = await (driftDb.select(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .getSingle();
    if (row.amountCents != 12000) throw StateError('讀取金額不符：${row.amountCents}');
    final updated = await (driftDb.update(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .write(const PocEntriesCompanion(
          note: Value('PoC-CRUD-updated'),
          amountCents: Value(13500),
        ));
    row = await (driftDb.select(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .getSingle();
    if (updated != 1 || row.amountCents != 13500 || row.note != 'PoC-CRUD-updated') {
      throw StateError('更新不符：updated=$updated note=${row.note} cents=${row.amountCents}');
    }
    final deleted = await (driftDb.delete(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .go();
    final after = await (driftDb.select(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .get();
    if (deleted != 1 || after.isNotEmpty) {
      throw StateError('刪除不符：deleted=$deleted 剩餘=${after.length}');
    }
    add(PocResult('c CRUD（寫入/讀取/更新/刪除，整數分）', '通過',
        'id=$id 12000→13500 分，更新與刪除均正確'));
  } catch (e) {
    add(PocResult('c CRUD（寫入/讀取/更新/刪除，整數分）', '失敗', '$e'));
  }

  // d. 離線權限：實機經 MethodChannel 讀 requestedPermissions
  try {
    const channel = MethodChannel('poc/permissions');
    final perms = await channel
        .invokeListMethod<String>('requestedPermissions')
        .timeout(const Duration(seconds: 10));
    if (perms == null) {
      add(PocResult('d 離線權限（無 INTERNET）', '未測',
          'MethodChannel 回傳 null；CI 仍檢查 merged manifest 無 INTERNET，不宣稱實機通過。'));
    } else if (perms.contains('android.permission.INTERNET')) {
      add(PocResult('d 離線權限（無 INTERNET）', '失敗',
          '實機 requestedPermissions 含 INTERNET：$perms'));
    } else {
      add(PocResult('d 離線權限（無 INTERNET）', '通過',
          '實機 requestedPermissions 無 INTERNET，全部權限：${perms.isEmpty ? "(無)" : perms.join(", ")}；CI merged manifest 檢查亦通過'));
    }
  } catch (e) {
    add(PocResult('d 離線權限（無 INTERNET）', '未測',
        '實機讀取權限失敗（$e）；CI 檢查 merged manifest 無 INTERNET，不宣稱實機通過。'));
  }

  // e. 錯誤金鑰
  try {
    final path = tp('wrong_key.db');
    final key = _randomHex(32);
    var db = openRawEncrypted(path, key);
    db.execute('CREATE TABLE t (note TEXT);');
    db.execute('INSERT INTO t VALUES (?);', ['secret-$_marker']);
    db.close();

    var wrongFailed = false;
    try {
      final bad = openRawEncrypted(path, _randomHex(32));
      try {
        bad.select('SELECT note FROM t;');
      } finally {
        bad.close();
      }
    } catch (_) {
      wrongFailed = true;
    }
    if (!wrongFailed) throw StateError('錯誤金鑰竟然可以開啟並讀取');

    db = openRawEncrypted(path, key);
    final note = _scalar(db, 'SELECT note FROM t;');
    db.close();
    if (note != 'secret-$_marker') throw StateError('正確金鑰讀取不符：$note');
    add(PocResult('e 錯誤金鑰拒絕、正確金鑰可重開', '通過', '錯誤金鑰開啟/讀取失敗，正確金鑰資料完整'));
  } catch (e) {
    add(PocResult('e 錯誤金鑰拒絕、正確金鑰可重開', '失敗', '$e'));
  }

  // f. 頁面竄改
  try {
    final path = tp('tamper.db');
    final copyPath = tp('tamper_copy.db');
    final key = _randomHex(32);
    var db = openRawEncrypted(path, key);
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('CREATE TABLE t (id INTEGER PRIMARY KEY, note TEXT);');
    db.execute('BEGIN;');
    for (var i = 0; i < 300; i++) {
      db.execute('INSERT INTO t (note) VALUES (?);',
          ['row-$i-$_marker-${'x' * 200}']);
    }
    db.execute('COMMIT;');
    db.select('PRAGMA wal_checkpoint(TRUNCATE);');
    db.close();

    await File(path).copy(copyPath);
    final bytes = await File(copyPath).readAsBytes();
    if (bytes.length < 8192) throw StateError('DB 檔太小：${bytes.length} bytes');
    // 翻轉資料頁區域（避開檔頭前 100 bytes salt/header，從 offset 4096 起）
    var flipped = 0;
    for (var off = 4096; off < bytes.length && flipped < 64; off += 997) {
      bytes[off] = bytes[off] ^ 0xFF;
      flipped++;
    }
    await File(copyPath).writeAsBytes(bytes, flush: true);

    var detected = false;
    var how = '';
    try {
      final bad = openRawEncrypted(copyPath, key);
      try {
        final rows = bad.select('SELECT note FROM t;');
        final integrity = _scalar(bad, 'PRAGMA integrity_check;');
        if (integrity != 'ok') {
          detected = true;
          how = 'integrity_check 回傳：$integrity';
        } else if (rows.length != 300) {
          detected = true;
          how = '讀到筆數不符：${rows.length}';
        }
      } finally {
        bad.close();
      }
    } catch (e) {
      detected = true;
      how = '正確金鑰開啟/讀取竄改副本失敗（Poly1305/完整性錯誤）：$e';
    }
    if (!detected) throw StateError('竄改 $flipped 處後仍可正常讀取且 integrity ok');

    db = openRawEncrypted(path, key);
    final count = _scalar(db, 'SELECT count(*) FROM t;');
    db.close();
    if (count != '300') throw StateError('原始 DB 受影響，筆數=$count');
    add(PocResult('f 頁面竄改偵測', '通過',
        '翻轉 offset>=4096 共 $flipped 處；$how；原始 DB 300 筆完整'));
  } catch (e) {
    add(PocResult('f 頁面竄改偵測', '失敗', '$e'));
  }

  // g. 暫存資料 A / B / C
  try {
    final path = tp('temp_a.db');
    final db = openRawEncrypted(path, _randomHex(32), tempStore: 'MEMORY');
    db.execute('CREATE TEMP TABLE tt (note TEXT);');
    db.execute('INSERT INTO tt VALUES (?);', ['temp-a-$_marker']);
    final v = _scalar(db, 'SELECT note FROM tt;');
    db.close();
    if (v != 'temp-a-$_marker') throw StateError('TEMP 表讀取不符：$v');
    add(PocResult('g-A 暫存（正式連線 temp_store=MEMORY + encrypt_temp_db=1）',
        '通過', 'TEMP 表寫入讀取正常'));
  } catch (e) {
    add(PocResult('g-A 暫存（正式連線 temp_store=MEMORY + encrypt_temp_db=1）',
        '失敗', '$e'));
  }

  try {
    final tempFilesDir = Directory(tp('temp_b_files'));
    await tempFilesDir.create(recursive: true);
    // 指定 SQLite 暫存目錄到 app 可寫目錄，便於掃描
    try {
      sqlite3.tempDirectory = tempFilesDir.path;
    } catch (_) {}
    final path = tp('temp_b.db');
    final db = openRawEncrypted(path, _randomHex(32), tempStore: 'FILE');
    var tempDirPragma = '';
    try {
      db.execute("PRAGMA temp_store_directory = '${tempFilesDir.path}';");
      tempDirPragma = _scalar(db, 'PRAGMA temp_store_directory;');
    } catch (e) {
      tempDirPragma = '不支援($e)';
    }
    db.execute('PRAGMA cache_size = 10;');
    db.execute('CREATE TEMP TABLE big (note TEXT);');
    db.execute('BEGIN;');
    final filler = 'y' * 1000;
    for (var i = 0; i < 20000; i++) {
      db.execute('INSERT INTO big VALUES (?);', ['temp-b-$_marker-$i-$filler']);
    }
    db.execute('COMMIT;');
    db.execute('CREATE INDEX big_idx ON big(note);');
    // ORDER BY 迫使 sorter 使用磁碟暫存
    final sorted = db.select('SELECT count(*) FROM (SELECT note FROM big ORDER BY note);');
    final count = _scalar(db, 'SELECT count(*) FROM big;');
    if (sorted.isEmpty) throw StateError('ORDER BY 查詢無結果');

    // 連線開啟期間掃描：指定目錄檔案 + /proc/self/fd（SQLite 常 unlink 暫存檔，
    // 目錄掃不到時 fd 連結仍指向已刪除的 etilqs 檔，可經 fd 讀內容）
    final found = <String, List<int>>{};
    Future<void> scanDir(Directory dir) async {
      if (!await dir.exists()) return;
      try {
        await for (final ent in dir.list(recursive: true, followLinks: false)) {
          if (ent is File) {
            try {
              final bytes = await ent.readAsBytes();
              if (bytes.isNotEmpty) found[ent.path] = bytes;
            } catch (_) {}
          }
        }
      } catch (_) {}
    }

    await scanDir(tempFilesDir);
    try {
      await for (final ent in Directory('/proc/self/fd').list(followLinks: false)) {
        try {
          final target = await Link(ent.path).target();
          if (target.contains('etilqs') || target.contains('temp_b_files')) {
            final bytes = await File(ent.path).readAsBytes();
            if (bytes.isNotEmpty) found['fd:${ent.path}->$target'] = bytes;
          }
        } catch (_) {}
      }
    } catch (_) {}
    // 排除測試 DB 本身（在 poc_test 根目錄，不在 temp_b_files 內，原則上不會出現）
    found.removeWhere((k, v) => k.endsWith('temp_b.db'));
    var markerFoundIn = '';
    found.forEach((k, bytes) {
      if (_containsMarker(bytes)) markerFoundIn = k;
    });
    final foundDesc = found.entries
        .map((e) => '${e.key}(${e.value.length}B)')
        .take(5)
        .join('; ');
    db.close();
    // 關閉後確認清理
    var remaining = 0;
    try {
      await for (final ent in tempFilesDir.list(recursive: true)) {
        if (ent is File) remaining++;
      }
    } catch (_) {}
    if (count != '20000') throw StateError('TEMP 大量寫入筆數不符：$count');
    if (markerFoundIn.isNotEmpty) {
      add(PocResult('g-B 暫存（獨立連線 encrypt_temp_db=1 + temp_store=FILE）',
          '失敗', '磁碟暫存發現明文標記：$markerFoundIn'));
    } else if (found.isEmpty) {
      add(PocResult(
          'g-B 暫存（獨立連線 encrypt_temp_db=1 + temp_store=FILE）',
          '未測',
          '已試 tempDirectory 指定目錄、temp_store_directory pragma（回傳：$tempDirPragma）、'
              'cache_size=10、20000 筆 TEMP + index + ORDER BY，並掃描指定目錄與 /proc/self/fd，'
              '仍找不到 etilqs 磁碟暫存檔，無法可靠判定磁碟暫存加密，不判定通過。'));
    } else {
      add(PocResult('g-B 暫存（獨立連線 encrypt_temp_db=1 + temp_store=FILE）',
          '通過',
          '找到 ${found.length} 個暫存檔/ fd 均無明文標記：$foundDesc；關閉後指定目錄剩餘檔 $remaining 個'));
    }
  } catch (e) {
    add(PocResult('g-B 暫存（獨立連線 encrypt_temp_db=1 + temp_store=FILE）',
        '失敗', '$e'));
  }
  add(PocResult('g-C 暫存判定說明', '未測',
      '暫存僅驗加密/無明文外洩，不宣稱與主 DB 相同的 Poly1305 逐頁認證。'));

  // h. 背景 isolate
  try {
    // Drift 本身就是 NativeDatabase.createInBackground
    final id = await driftDb.into(driftDb.pocEntries).insert(
          PocEntriesCompanion.insert(note: 'drift-bg-$_marker', amountCents: 500),
        );
    final row = await (driftDb.select(driftDb.pocEntries)
          ..where((t) => t.id.equals(id)))
        .getSingle();
    await (driftDb.delete(driftDb.pocEntries)..where((t) => t.id.equals(id))).go();
    if (row.note != 'drift-bg-$_marker') throw StateError('Drift 背景讀取不符');

    final isoPath = tp('isolate.db');
    final isoKey = _randomHex(32);
    final receivePort = ReceivePort();
    await Isolate.spawn(_isolateEntry, [receivePort.sendPort, isoPath, isoKey]);
    final isoResult =
        await receivePort.first.timeout(const Duration(seconds: 30)) as String;
    if (isoResult.startsWith('ERROR:')) {
      throw StateError('isolate 內失敗：$isoResult');
    }
    if (isoResult != '1|isolate-$_marker|77700') {
      throw StateError('isolate 結果不符：$isoResult');
    }
    // 主 isolate 用同一金鑰讀 isolate 寫的資料，一致才通過
    final db = openRawEncrypted(isoPath, isoKey);
    final note = _scalar(db, 'SELECT note FROM iso_t;');
    db.close();
    if (note != 'isolate-$_marker') throw StateError('主 isolate 讀取不符：$note');
    add(PocResult('h 背景 isolate', '通過',
        'Drift createInBackground 寫讀正常；top-level Isolate.spawn（只傳 path/key 字串）加密寫入，主 isolate 讀取一致'));
  } catch (e) {
    add(PocResult('h 背景 isolate', '失敗', '$e'));
  }

  // i. WAL
  try {
    final path = tp('wal.db');
    final key = _randomHex(32);
    var db = openRawEncrypted(path, key);
    final mode = _scalar(db, 'PRAGMA journal_mode = WAL;');
    if (mode.toLowerCase() != 'wal') throw StateError('journal_mode 回傳：$mode');
    db.execute('CREATE TABLE t (note TEXT);');
    db.execute('INSERT INTO t VALUES (?);', ['wal-$_marker']);
    final cp = db.select('PRAGMA wal_checkpoint(TRUNCATE);');
    final busy = cp.isEmpty ? '?' : '${cp.first.values.first}';
    db.close();
    db = openRawEncrypted(path, key);
    final note = _scalar(db, 'SELECT note FROM t;');
    db.close();
    if (note != 'wal-$_marker') throw StateError('重開讀取不符：$note');
    add(PocResult('i WAL', '通過',
        'journal_mode=wal，wal_checkpoint(TRUNCATE) busy=$busy，重開資料完整'));
  } catch (e) {
    add(PocResult('i WAL', '失敗', '$e'));
  }

  // j. Migration v1 -> v2
  try {
    final path = tp('migration.db');
    final key = _randomHex(32);
    var db = openRawEncrypted(path, key);
    db.execute('CREATE TABLE entries (id INTEGER PRIMARY KEY, note TEXT, amount_cents INTEGER);');
    db.execute('INSERT INTO entries (note, amount_cents) VALUES (?, ?);',
        ['v1-$_marker', 4200]);
    db.execute('PRAGMA user_version = 1;');
    db.close();

    db = openRawEncrypted(path, key);
    final before = _scalar(db, 'PRAGMA user_version;');
    if (before != '1') throw StateError('migration 前 user_version=$before');
    db.execute('ALTER TABLE entries ADD COLUMN category TEXT;');
    db.execute('CREATE TABLE budgets (id INTEGER PRIMARY KEY, name TEXT);');
    db.execute('PRAGMA user_version = 2;');
    db.execute('UPDATE entries SET category = ? WHERE note = ?;',
        ['餐飲', 'v1-$_marker']);
    final row = db.select('SELECT note, amount_cents, category FROM entries;').first;
    final after = _scalar(db, 'PRAGMA user_version;');
    db.close();
    if (after != '2' ||
        row.values[0] != 'v1-$_marker' ||
        row.values[1] != 4200 ||
        row.values[2] != '餐飲') {
      throw StateError('migration 結果不符：version=$after row=${row.values}');
    }
    add(PocResult('j Migration v1→v2', '通過',
        '舊資料保留，新欄位 category 可寫，user_version 1→2'));
  } catch (e) {
    add(PocResult('j Migration v1→v2', '失敗', '$e'));
  }

  // k. 備份還原 + 換機模擬
  try {
    final srcPath = tp('backup_src.db');
    final backupPath = tp('backup.db');
    final metaPath = tp('backup_meta.json');
    final originalKey = _randomHex(32);
    var db = openRawEncrypted(srcPath, originalKey);
    db.execute('CREATE TABLE t (note TEXT, amount_cents INTEGER);');
    db.execute('INSERT INTO t VALUES (?, ?);', ['backup-$_marker', 99900]);
    db.select('PRAGMA wal_checkpoint(TRUNCATE);');
    db.close();

    // 備份：副本 rekey 成備份密碼衍生金鑰（PoC 用 SHA-256，正式版改 Argon2id）
    final salt = _randomHex(16);
    String derive(String password, String saltHex) =>
        sha256.convert(utf8.encode('$saltHex:$password')).toString();
    await File(srcPath).copy(backupPath);
    db = openRawEncrypted(backupPath, originalKey);
    db.execute('PRAGMA rekey = "x\'${derive(_backupPassword, salt)}\'";');
    db.close();
    await File(metaPath).writeAsString(jsonEncode({
      'kdf': 'sha256-poc-only-formal-argon2id',
      'salt': salt,
      'cipher': 'chacha20',
    }));

    // 錯誤備份密碼必須失敗
    var wrongFailed = false;
    try {
      final bad = openRawEncrypted(backupPath, derive('wrong-password', salt));
      try {
        bad.select('SELECT note FROM t;');
      } finally {
        bad.close();
      }
    } catch (_) {
      wrongFailed = true;
    }
    if (!wrongFailed) throw StateError('錯誤備份密碼竟然可以開啟備份');

    // 換機模擬：不用原金鑰，僅備份密碼+salt 開啟，再 rekey 成全新本機金鑰
    final meta = jsonDecode(await File(metaPath).readAsString()) as Map;
    final newLocalKey = _randomHex(32);
    db = openRawEncrypted(
        backupPath, derive(_backupPassword, meta['salt'] as String));
    db.execute('PRAGMA rekey = "x\'$newLocalKey\'";');
    db.close();

    db = openRawEncrypted(backupPath, newLocalKey);
    final row = db.select('SELECT note, amount_cents FROM t;').first;
    db.close();
    if (row.values[0] != 'backup-$_marker' || row.values[1] != 99900) {
      throw StateError('還原資料不符：${row.values}');
    }
    add(PocResult('k 備份還原+換機模擬', '通過',
        '備份密碼（PoC 固定密碼，SHA-256 衍生，正式版 Argon2id）rekey 備份；'
        '錯誤密碼失敗；僅用密碼+salt 還原並 rekey 全新本機金鑰，資料一致'));
  } catch (e) {
    add(PocResult('k 備份還原+換機模擬', '失敗', '$e'));
  }

  // l. 明文外洩檢查
  try {
    final path = tp('plaintext.db');
    final key = _randomHex(32);
    final db = openRawEncrypted(path, key);
    db.execute('PRAGMA journal_mode = WAL;');
    db.execute('CREATE TABLE t (note TEXT);');
    for (var i = 0; i < 50; i++) {
      db.execute('INSERT INTO t VALUES (?);', ['plain-$i-$_marker']);
    }
    final walFile = File('$path-wal');
    final walHasMarker =
        await walFile.exists() && _containsMarker(await walFile.readAsBytes());
    db.select('PRAGMA wal_checkpoint(TRUNCATE);');
    db.close();
    final dbHasMarker = _containsMarker(await File(path).readAsBytes());
    if (dbHasMarker || walHasMarker) {
      throw StateError('發現明文標記：db=$dbHasMarker wal=$walHasMarker');
    }
    add(PocResult('l 明文外洩檢查', '通過', '加密 DB 與 WAL 檔案 bytes 均不含明文標記字串'));
  } catch (e) {
    add(PocResult('l 明文外洩檢查', '失敗', '$e'));
  }

  // 清理測試檔
  try {
    if (await testDir.exists()) await testDir.delete(recursive: true);
  } catch (_) {}
  return results;
}
