import 'dart:io';
import 'dart:math';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'db.g.dart'; // 由 build_runner 產生；repo 內不手寫，CI 執行 codegen

class PocEntries extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get note => text()();
  IntColumn get amountCents => integer()(); // 金額整數分，禁用 double
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
}

@DriftDatabase(tables: [PocEntries])
class PocDatabase extends _$PocDatabase {
  PocDatabase(super.e);
  @override
  int get schemaVersion => 1;
}

const _storage = FlutterSecureStorage();
const _keyName = 'poc_db_key_hex';

/// 取得或建立 256-bit 隨機 DB 金鑰，以 Android Keystore 保護儲存。
Future<String> _getOrCreateKeyHex() async {
  var key = await _storage.read(key: _keyName);
  if (key == null) {
    final rnd = Random.secure();
    final bytes = List<int>.generate(32, (_) => rnd.nextInt(256));
    key = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    await _storage.write(key: _keyName, value: key);
  }
  return key;
}

/// 單一加密連線入口。初始化順序（所有連線/背景 isolate 一致，禁止繞過）：
/// 1. 確認 cipher pragma 存在（加密引擎已載入）
/// 2. PRAGMA cipher='chacha20'（ChaCha20-Poly1305 逐頁認證）
/// 3. PRAGMA encrypt_temp_db=1（暫存檔建立前）
/// 4. PRAGMA temp_store=MEMORY
/// 5. PRAGMA key
/// 6. 驗證開啟（讀 schema）；失敗 throw，絕不降級明文 SQLite
Future<PocDatabase> openEncryptedDatabase() async {
  final dir = await getApplicationDocumentsDirectory();
  final file = File(p.join(dir.path, 'poc_encrypted.db'));
  final keyHex = await _getOrCreateKeyHex();
  final executor = NativeDatabase.createInBackground(
    file,
    setup: (db) {
      // 1. 引擎檢查：上游 SQLite 無 cipher pragma
      final cipherRows = db.select('PRAGMA cipher;');
      if (cipherRows.isEmpty) {
        throw StateError('sqlite3mc cipher pragma 不存在，加密引擎未載入，停止（不降級明文）');
      }
      // 2-4. cipher 與參數
      db.execute("PRAGMA cipher = 'chacha20';");
      db.execute('PRAGMA encrypt_temp_db = 1;');
      db.execute('PRAGMA temp_store = MEMORY;');
      // 5. 金鑰（raw hex key 格式）
      db.execute('PRAGMA key = "x\'$keyHex\'";');
      // 6. 驗證開啟：錯誤金鑰在此失敗
      db.select('SELECT count(*) FROM sqlite_master;');
    },
  );
  return PocDatabase(executor);
}

/// 診斷資訊：sqlite3mc 版本與 cipher（供 UI 顯示與 PoC 記錄）
Future<Map<String, String>> diagnostics(PocDatabase db) async {
  final v = await db.customSelect('SELECT sqlite3mc_version() AS v;').getSingle();
  final c = await db.customSelect('PRAGMA cipher;').getSingleOrNull();
  return {
    'sqlite3mc_version': '${v.data['v']}',
    'cipher': '${c?.data.values.first ?? 'unknown'}',
  };
}
