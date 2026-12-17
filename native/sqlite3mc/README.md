# native/sqlite3mc

此目錄在 CI 建置時由 workflow 下載官方 SQLite3MultipleCiphers 2.8.0
amalgamation zip、驗證 SHA-256 後解壓填入
（`sqlite3mc_amalgamation.c` / `.h` 等），不提交 amalgamation 原始碼進 repo。

pubspec.yaml 的 sqlite3 hook 設定 `source: source` +
`path: native/sqlite3mc/sqlite3mc_amalgamation.c`，
由 hook 以 NDK 從原始碼編譯加密引擎。
若此目錄缺少 amalgamation，建置會明確失敗，
不會 fallback 到舊版預編譯或明文 SQLite。
