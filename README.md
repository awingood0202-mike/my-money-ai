# 好好理財 My Money AI — sqlite3mc PoC

狀態：**程式骨架已寫，未編譯、未安裝、未實機測試。** 本機無 Flutter/Java/Android SDK，編譯走 GitHub Actions（帳號/repo 待確認，GitHub LATER 解除範圍僅 PoC 編譯）。

## 內容
- `pubspec.yaml`：drift + sqlite3，hooks user_defines sqlite3 source: sqlite3mc
- `lib/db.dart`：Drift NativeDatabase（背景 isolate），初始化順序 cipher 檢查 → chacha20 → encrypt_temp_db=1 → temp_store=MEMORY → key → 驗證開啟，失敗不降級明文；金鑰 256-bit 隨機、flutter_secure_storage（Keystore）保存
- `lib/main.dart`：最小 UI，顯示 sqlite3mc_version/cipher、CRUD 測試
- `android/.../AndroidManifest.xml`：不申請 INTERNET（OFFLINE）
- `.github/workflows/build-apk.yml`：setup Java17+Flutter → pub get → build_runner codegen → build debug APK → upload artifact
- `lib/db.g.dart` 由 build_runner 產生，不手寫、不進 repo

## PoC 14 項測試對照（全部未執行）
1 編譯 APK 2 安裝啟動無 INTERNET 3 CRUD 4 重啟保留 5 DB/WAL 明文掃描 6 migration v1→v2 7 AES-GCM 備份還原 8 換機還原新金鑰 9 ABI arm64 10 體積效能 11 cipher 載入+錯誤金鑰拒絕 12 頁面竄改偵測（副本改資料頁） 13 背景 isolate 初始化一致 14 SQLCipher v4 相容格式（B，獨立標示）
暫存測試分 A 正式 MEMORY / B 獨立 FILE 磁碟暫存 / C 判定不宣稱 Poly1305 逐頁認證（見 PoC 最終執行計畫 §6.5）。

## 未驗證事項
- 套件版本相容（drift/sqlite3/flutter_secure_storage 實際解析版本）
- sqlite3mc 原生函式庫版本是否 ≥2.8.0、Android ABI 載入
- PRAGMA key raw hex 格式、cipher pragma 回傳格式
- Gradle/AGP/Kotlin 版本與當期 Flutter 相容性（手寫骨架，非 flutter create 產生）
- 全部 14 項測試結果
