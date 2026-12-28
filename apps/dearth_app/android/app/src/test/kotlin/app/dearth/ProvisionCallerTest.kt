package app.dearth

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProvisionCallerTest {
    @Test
    fun allowsShellAndRootCallers() {
        assertTrue(ProvisionCaller.isTrusted(ProvisionCaller.SHELL_UID, "com.android.shell"))
        assertTrue(ProvisionCaller.isTrusted(ProvisionCaller.SHELL_UID, null))
        assertTrue(ProvisionCaller.isTrusted(ProvisionCaller.ROOT_UID, "root"))
        assertTrue(ProvisionCaller.isTrusted(ProvisionCaller.ROOT_UID, null))
    }

    @Test
    fun refusesOtherUidsAndUnexpectedPackages() {
        assertFalse(ProvisionCaller.isTrusted(10_123, "com.android.shell"))
        assertFalse(ProvisionCaller.isTrusted(10_123, "app.dearth"))
        assertFalse(ProvisionCaller.isTrusted(ProvisionCaller.SHELL_UID, "com.evil.app"))
        assertFalse(ProvisionCaller.isTrusted(ProvisionCaller.ROOT_UID, "com.evil.app"))
        assertFalse(ProvisionCaller.isTrusted(-1, null))
    }

    @Test
    fun api34UsesOnlyPublicIdentity() {
        val public = 2000 to "com.android.shell"
        val resolved = ProvisionCaller.resolve(
            sdkInt = 34,
            publicIdentity = { public },
            activityIdentity = { error("hidden Activity probe must not run on API 34") },
            binderIdentity = { error("hidden binder probe must not run on API 34") },
        )
        assertEquals(public, resolved)
    }

    @Test
    fun api34PublicFailureFailsClosedEvenIfLegacyProbesExist() {
        assertNull(
            ProvisionCaller.resolve(
                sdkInt = 35,
                publicIdentity = { error("no public identity") },
                activityIdentity = { 2000 to "com.android.shell" },
                binderIdentity = { 0 to "root" },
            ),
        )
    }

    @Test
    fun pre34UsesActivityProbeBeforeBinder() {
        val resolved = ProvisionCaller.resolve(
            sdkInt = 33,
            publicIdentity = { error("public API must not run on API 33") },
            activityIdentity = { 2000 to "com.android.shell" },
            binderIdentity = { error("binder must not run when Activity probe succeeds") },
        )
        assertEquals(2000 to "com.android.shell", resolved)
    }

    @Test
    fun pre34FallsBackToBinderWhenActivityProbeFailsOrIsNull() {
        val viaNull = ProvisionCaller.resolve(
            sdkInt = 29,
            publicIdentity = { error("public API must not run on API 29") },
            activityIdentity = { null },
            binderIdentity = { 0 to "root" },
        )
        assertEquals(0 to "root", viaNull)
        val viaThrow = ProvisionCaller.resolve(
            sdkInt = 29,
            publicIdentity = { error("public API must not run on API 29") },
            activityIdentity = { error("hidden Activity method missing") },
            binderIdentity = { 2000 to "com.android.shell" },
        )
        assertEquals(2000 to "com.android.shell", viaThrow)
    }

    @Test
    fun pre34BeingDeniedFailsClosedWhenBothProbesFail() {
        assertNull(
            ProvisionCaller.resolve(
                sdkInt = 29,
                publicIdentity = { error("public API must not run on API 29") },
                activityIdentity = { error("hidden Activity blocked") },
                binderIdentity = { null },
            ),
        )
        assertNull(
            ProvisionCaller.resolve(
                sdkInt = 33,
                publicIdentity = { null },
                activityIdentity = { null },
                binderIdentity = { error("hidden API blocked") },
            ),
        )
    }

    @Test
    fun untrustedResolvedCallerIsStillRefused() {
        val resolved = ProvisionCaller.resolve(
            sdkInt = 29,
            publicIdentity = { null },
            activityIdentity = { 10_123 to "com.evil.app" },
        )
        assertEquals(10_123 to "com.evil.app", resolved)
        assertFalse(ProvisionCaller.isTrusted(resolved!!.first, resolved.second))
    }
}
