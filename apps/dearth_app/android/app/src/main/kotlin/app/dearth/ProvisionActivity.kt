package app.dearth

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Process

/**
 * Provisioning extras sent over ADB by tool/deploy_frame.sh and
 * tool/perf_gate.sh. The component must be exported for `adb shell am start`
 * to reach it on a release APK, so it validates the caller before touching
 * credentials: only the shell (UID 2000) and root (UID 0) may use it. Other
 * installed apps cannot overwrite the kiosk key or request a Hub enrollment
 * (SEC-13/OPS-15).
 *
 * It writes the same private SharedPreferences keys the app reads and brings
 * MainActivity to the front so Dart's frame tool can take them.
 */
class ProvisionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // getLaunchedFromUid/Package are set by ActivityManager from the
        // caller; missing package info (some ROMs) is fine, an unexpected
        // package or any other UID fails closed.
        val uid = launchedFromUid
        val from = launchedFromPackage
        val trustedCaller = (uid == Process.SHELL_UID || uid == Process.ROOT_UID) &&
            (from == null || from == "com.android.shell" || from == "root")
        if (!trustedCaller) {
            finish()
            return
        }

        val prefs = getSharedPreferences("dearth_tool", MODE_PRIVATE)
        val kiosk = getSharedPreferences("dearth_kiosk", MODE_PRIVATE)
        val editor = prefs.edit()
        val command = intent.getStringExtra("dearth_tool")
        val hub = intent.getStringExtra("dearth_hub")
        val code = intent.getStringExtra("dearth_enroll")
        if (command != null) editor.putString("dearth_tool", command)
        if (hub != null && code != null) {
            editor.putString("dearth_hub", hub).putString("dearth_enroll", code)
        }
        editor.apply()

        // Accept both the boolean extra (`--ez`) and a string "true" (`--es`)
        // so older deploy scripts cannot silently fail to clear stale keys.
        val clearKiosk = intent.getBooleanExtra("dearth_clear_kiosk", false) ||
            intent.getStringExtra("dearth_clear_kiosk")?.equals("true", ignoreCase = true) == true
        if (clearKiosk) {
            kiosk.edit().clear().apply()
        }
        val key = intent.getStringExtra("freekiosk_api_key")
        if (key != null) {
            val port = intent.getIntExtra("freekiosk_port", 8080).let { if (it in 1..65535) it else 8080 }
            kiosk.edit().putString("freekiosk_api_key", key).putInt("freekiosk_port", port).apply()
        }

        startActivity(Intent(this, MainActivity::class.java).addFlags(
            Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        ))
        finish()
    }
}
