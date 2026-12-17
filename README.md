# 好好理財 My Money AI — sqlite3mc PoC v2

狀態：PoC 升級版。上一版實機（S24 Ultra）sqlite3mc 2.7.1、cipher=chacha20、CRUD 成功；
本版目標 sqlite3mc >= 2.8.0 並完成完整 PoC 測試畫面。實機結果以使用者截圖為準，
CI 通過不等於實機通過。

## 為什麼用 source 編譯
sqlite3 套件最新穩定版 3.9.3（2026-12-06）預編譯的 sqlite3mc 仍為 2.7.x，
低於 2.8.0（2026-12-10，含安全修正）。因此 pubspec hooks 改
`source: source` + `path: native/sqlite3mc/sqlite3mc_amalgamation.c`，
由 sqlite3 build hook 以 NDK 從官方 amalgamation 原始碼編譯。
amalgamation 不進 repo，CI 下載官方 zip 並驗證 SHA-256 後解壓；
下載或驗證失敗即建置失敗，不 fallback 舊版或明文。

## 內容
- `pubspec.yaml`：drift ^2.36.0、sqlite3 ^3.9.3、crypto ^3.0.8、version 0.2.0+2
- `lib/db.dart`：單一加密入口，cipher 檢查 → chacha20 → encrypt_temp_db=1 → temp_store=MEMORY → key → 驗證，失敗不降級明文
- `lib/poc_tests.dart`：全部 PoC 測試（獨立測試 DB，不碰正式資料）
- `lib/main.dart`：「執行全部 PoC 測試」按鈕 + 可捲動可複製結果清單
- `.github/workflows/build-apk.yml`：下載 amalgamation 2.8.0（SHA-256 釘選）→ flutter create 重生 android（minSdk 24）→ manifest 無 INTERNET 檢查 → pub get 印解析版本 → codegen → analyze（必須通過）→ release split-per-abi → 驗 APK 內 .so 含 2.8.0 字串 → 上傳 arm64 artifact

## PoC 測試項目（App 內逐項標示 通過/失敗/未測）
a 引擎版本 >=2.8.0、b cipher=chacha20、c CRUD 整數分、
d 離線權限（App 內未測，CI manifest 檢查）、e 錯誤金鑰、
f 頁面竄改、g 暫存 A/B/C、h 背景 isolate、i WAL、
j Migration v1→v2、k 備份還原+換機模擬（PoC 固定密碼 SHA-256，正式 Argon2id）、
l 明文外洩掃描。

四項決策維持：FULL / OFFLINE / App 鎖 OPTIONAL / GitHub LATER
（既有 private repo 僅作 PoC 雲端編譯）。
