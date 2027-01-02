package app.dearth

import android.app.Activity
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.util.Log

/**
 * Provisioning extras sent over ADB by tool/deploy_frame.sh and
 * tool/perf_gate.sh. The component must be exported for `adb shell am start`
 * to reach it on a release APK, so it validates the caller before touching
 * credentials: only the shell (UID 2000) and root (UID 0) may use it. Other
 * installed apps cannot overwrite the kiosk key or request a Hub enrollment
 * (SEC-13/OPS-15).
 *
 * It writes the same private SharedPreferences keys the app reads, logs an
 * explicit secret-free "Provisioned ok <nonce> ..." line after committing
 * them (the host scripts pass a fresh `dearth_provision_nonce` extra and wait
 * for that exact nonce so a stale log line can never confirm a new request),
 * and brings MainActivity to the front so Dart's frame tool can take them.
 * Refusals log `Refusing provisioning nonce=<nonce>: <reason>`.
 */
class ProvisionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Activity.getLaunchedFromUid()/getLaunchedFromPackage() are public API
        // 34; the kitchen frame runs Android 10 (API 29). Use a guarded path
        // and fail closed (with a log line) rather than throwing
        // NoSuchMethodError on a caller we cannot identify.
        val nonce = intent.getStringExtra("dearth_provision_nonce")
        val caller = callerIdentity()
        if (caller == null) {
            Log.w(TAG, ProvisionCaller.refusalLine(nonce, "caller cannot be identified on API ${Build.VERSION.SDK_INT}"))
            finish()
            return
        }
        val (uid, from) = caller
        if (!ProvisionCaller.isTrusted(uid, from)) {
            Log.w(TAG, ProvisionCaller.refusalLine(nonce, "untrusted caller uid=$uid package=${from ?: "unknown"} on API ${Build.VERSION.SDK_INT}"))
            finish()
            return
        }

        val prefs = getSharedPreferences("dearth_tool", MODE_PRIVATE)
        val kiosk = getSharedPreferences("dearth_kiosk", MODE_PRIVATE)
        val editor = prefs.edit()
        val command = intent.getStringExtra("dearth_tool")
        val hub = intent.getStringExtra("dearth_hub")
        val code = intent.getStringExtra("dearth_enroll")
        val toolNonce = intent.getStringExtra("dearth_tool_nonce")
        if (command != null) editor.putString("dearth_tool", command)
        if (hub != null && code != null) {
            editor.putString("dearth_hub", hub).putString("dearth_enroll", code)
        }
        // Dart echoes this nonce in DEARTH_TOOL answers so the host scripts
        // reject stale logcat lines from an earlier request.
        if (toolNonce != null) editor.putString("dearth_tool_nonce", toolNonce)
        val prefsOk = editor.commit()

        // Accept both the boolean extra (`--ez`) and a string "true" (`--es`)
        // so older deploy scripts cannot silently fail to clear stale keys.
        val clearKiosk = intent.getBooleanExtra("dearth_clear_kiosk", false) ||
            intent.getStringExtra("dearth_clear_kiosk")?.equals("true", ignoreCase = true) == true
        val key = intent.getStringExtra("freekiosk_api_key")
        var kioskOk = true
        if (clearKiosk || key != null) {
            val kioskEditor = kiosk.edit()
            if (clearKiosk) kioskEditor.clear()
            if (key != null) {
                val port = intent.getIntExtra("freekiosk_port", 8080).let { if (it in 1..65535) it else 8080 }
                kioskEditor.putString("freekiosk_api_key", key).putInt("freekiosk_port", port)
            }
            kioskOk = kioskEditor.commit()
        }
        // Fail closed: don't claim success or wake the app when a preference
        // write failed.
        if (!prefsOk || !kioskOk) {
            Log.w(TAG, ProvisionCaller.refusalLine(nonce, "could not write preferences"))
            finish()
            return
        }

        try {
            startActivity(Intent(this, MainActivity::class.java).addFlags(
                Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            ))
        } catch (e: RuntimeException) {
            Log.w(TAG, ProvisionCaller.refusalLine(nonce, "could not open Dearth (${e.javaClass.simpleName})"))
            finish()
            return
        }
        // Positive, explicit confirmation for the host scripts. Never log
        // values of the Hub URL, enrollment code, tool command or kiosk key.
        Log.i(TAG, ProvisionCaller.successLine(
            nonce = nonce,
            uid = uid,
            from = from,
            clearKiosk = clearKiosk,
            command = command != null,
            hub = hub != null && code != null,
            kioskKey = key != null,
        ))
        finish()
    }

    /** Returns the launching UID and package, or null if it cannot be read safely. */
    private fun callerIdentity(): Pair<Int, String?>? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            val publicIdentity = launchedFromUid to launchedFromPackage
            return ProvisionCaller.resolve(
                sdkInt = Build.VERSION.SDK_INT,
                publicIdentity = { publicIdentity },
            )
        }
        // Pre-34 has no public caller-identity API. Some releases expose the
        // hidden Activity methods; every release from Android 10 on has the
        // values on the hidden activity-manager binder. Read either
        // reflectively; if a ROM hides or removes both, fail closed.
        return ProvisionCaller.resolve(
            sdkInt = Build.VERSION.SDK_INT,
            publicIdentity = { null },
            activityIdentity = { activityIdentity() },
            binderIdentity = { binderIdentity() },
        )
    }

    private fun activityIdentity(): Pair<Int, String?>? {
        return try {
            val cls = Activity::class.java
            val uid = cls.getMethod("getLaunchedFromUid").invoke(this) as? Int ?: return null
            val pkg = try {
                cls.getMethod("getLaunchedFromPackage").invoke(this) as? String
            } catch (_: Throwable) {
                null
            }
            uid to pkg
        } catch (_: Throwable) {
            null
        }
    }

    private fun binderIdentity(): Pair<Int, String?>? {
        return try {
            val token = Activity::class.java.getMethod("getActivityToken").invoke(this) as? IBinder ?: return null
            // ActivityManager (and, on newer releases, ActivityTaskManager)
            // return the hidden binder interface; its getLaunchedFromUid is a
            // light-grey-list entry, while getLaunchedFromPackage is optional
            // because the UID already proves shell/root.
            for ((managerClass, interfaceClass) in listOf(
                "android.app.ActivityManager" to "android.app.IActivityManager",
                "android.app.ActivityTaskManager" to "android.app.IActivityTaskManager",
            )) {
                try {
                    val service = Class.forName(managerClass).getMethod("getService").invoke(null) ?: continue
                    val iface = Class.forName(interfaceClass)
                    val uid = iface.getMethod("getLaunchedFromUid", IBinder::class.java).invoke(service, token) as? Int ?: continue
                    val pkg = try {
                        iface.getMethod("getLaunchedFromPackage", IBinder::class.java).invoke(service, token) as? String
                    } catch (_: Throwable) {
                        null
                    }
                    return uid to pkg
                } catch (_: Throwable) {
                    // try the next manager interface
                }
            }
            null
        } catch (_: Throwable) {
            // Missing token or hidden API access blocked: fail closed in caller.
            null
        }
    }

    private companion object {
        const val TAG = "DearthProvision"
    }
}
