#!/usr/bin/env python3
"""Patch flutter-create MainActivity.kt to expose requestedPermissions via MethodChannel (PoC d test)."""
import pathlib, re, sys
root = pathlib.Path(__file__).resolve().parent.parent
candidates = list((root/"android/app/src/main/kotlin").rglob("MainActivity.kt"))
if not candidates:
    print("MainActivity.kt not found"); sys.exit(1)
f = candidates[0]
text = f.read_text()
m = re.search(r"^package\s+([\w.]+)", text, re.M)
pkg = m.group(1) if m else "com.example.my_money_ai_poc"
f.write_text(f'''package {pkg}

import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {{
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "poc/permissions")
            .setMethodCallHandler {{ call, result ->
                if (call.method == "requestedPermissions") {{
                    try {{
                        val info = if (Build.VERSION.SDK_INT >= 33) {{
                            packageManager.getPackageInfo(
                                packageName,
                                PackageManager.PackageInfoFlags.of(
                                    PackageManager.GET_PERMISSIONS.toLong()
                                )
                            )
                        }} else {{
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(
                                packageName, PackageManager.GET_PERMISSIONS
                            )
                        }}
                        result.success(info.requestedPermissions?.toList() ?: emptyList<String>())
                    }} catch (e: Exception) {{
                        result.error("ERR", e.message, null)
                    }}
                }} else {{
                    result.notImplemented()
                }}
            }}
    }}
}}
''')
print("patched", f)
