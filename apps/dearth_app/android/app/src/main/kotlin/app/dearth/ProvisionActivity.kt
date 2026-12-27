package app.dearth

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * Non-exported receiver for provisioning extras sent over ADB by
 * tool/deploy_frame.sh and tool/perf_gate.sh. A launcher activity must stay
 * exported, and an exported activity lets any installed app overwrite the
 * kiosk key or request a rejoin code; this component is reachable only by
 * adb shell (SEC-13/OPS-15).
 *
 * It writes the same private SharedPreferences keys the app reads and brings
 * MainActivity to the front so Dart's frame tool can take them.
 */
class ProvisionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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

        if (intent.getBooleanExtra("dearth_clear_kiosk", false)) {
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
