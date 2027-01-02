package app.dearth

/**
 * Caller-identity decision logic for [ProvisionActivity] (SEC-13/OPS-15).
 *
 * Kept free of Android imports so the JVM unit tests can prove the pre-34
 * denial/allow and API-34 selection paths without an API-29 emulator. The
 * Activity supplies the platform caller identity; this only decides which
 * probe to trust and whether the UID/package is allowed.
 */
object ProvisionCaller {
    /** Linux AID_SHELL: `adb shell` and the platform's shell UID. */
    const val SHELL_UID = 2000

    /** Linux root UID: rooted frames and root ADB. */
    const val ROOT_UID = 0

    /** Android 14 (UPSIDE_DOWN_CAKE), where launchedFrom* became public. */
    const val PUBLIC_IDENTITY_API = 34

    /**
     * Missing package info (some ROMs) is accepted when the UID is already
     * shell/root; an unexpected package or any other UID fails closed.
     */
    fun isTrusted(uid: Int, from: String?): Boolean =
        (uid == SHELL_UID || uid == ROOT_UID) &&
            (from == null || from == "com.android.shell" || from == "root")

    /**
     * API 34+ uses the public caller identity and never falls back to hidden
     * reflection. Pre-34 tries the hidden Activity methods first, then the
     * activity-manager binder; any probe exception/null moves to the next
     * probe, and all failing returns null (the caller refuses provisioning).
     */
    fun resolve(
        sdkInt: Int,
        publicIdentity: () -> Pair<Int, String?>?,
        activityIdentity: () -> Pair<Int, String?>? = { null },
        binderIdentity: () -> Pair<Int, String?>? = { null },
    ): Pair<Int, String?>? =
        if (sdkInt >= PUBLIC_IDENTITY_API) {
            runCatching { publicIdentity() }.getOrNull()
        } else {
            runCatching { activityIdentity() }.getOrNull()
                ?: runCatching { binderIdentity() }.getOrNull()
        }

    /**
     * Host-script confirmation, secret-free: the request nonce makes a stale
     * log line from an earlier call unusable, and the booleans echo which
     * extras were applied without ever logging their values.
     */
    fun successLine(
        nonce: String?,
        uid: Int,
        from: String?,
        clearKiosk: Boolean,
        command: Boolean,
        hub: Boolean,
        kioskKey: Boolean,
    ): String = buildString {
        append("Provisioned ok")
        if (!nonce.isNullOrEmpty()) {
            append(' ').append(nonce)
        }
        append(" uid=").append(uid)
        append(" from=").append(from ?: "unknown")
        append(" clearKiosk=").append(clearKiosk)
        append(" command=").append(command)
        append(" hub=").append(hub)
        append(" kioskKey=").append(kioskKey)
    }

    /** Refusal line carrying the request nonce; status only, never secrets. */
    fun refusalLine(nonce: String?, reason: String): String =
        "Refusing provisioning nonce=${nonce?.takeIf { it.isNotEmpty() } ?: "none"}: $reason"
}
