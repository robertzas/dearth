package app.dearth;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;

import java.io.File;
import javax.xml.parsers.DocumentBuilderFactory;
import org.junit.Test;
import org.w3c.dom.Element;
import org.w3c.dom.NodeList;

/**
 * Regression guard for the kiosk-watch component boundary (SEC: KioskWatch).
 *
 * <p>KioskWatch launches FreeKiosk from the background using Dearth's
 * SYSTEM_ALERT_WINDOW grant and arms retry alarms. Only the system
 * BOOT_COMPLETED broadcast and Dearth's own PendingIntent may reach it, so the
 * receiver must never be exported.
 */
public class AndroidManifestSecurityTest {
    private static final String ANDROID_NS = "http://schemas.android.com/apk/res/android";

    @Test
    public void kioskWatchReceiverIsNotExported() throws Exception {
        File manifest = manifestFile();
        DocumentBuilderFactory factory = DocumentBuilderFactory.newInstance();
        factory.setNamespaceAware(true);
        NodeList receivers = factory.newDocumentBuilder().parse(manifest).getElementsByTagName("receiver");
        Element kioskWatch = null;
        for (int i = 0; i < receivers.getLength(); i++) {
            Element element = (Element) receivers.item(i);
            String name = element.getAttributeNS(ANDROID_NS, "name");
            if (".KioskWatch".equals(name) || "app.dearth.KioskWatch".equals(name)) {
                kioskWatch = element;
                break;
            }
        }
        assertNotNull("AndroidManifest.xml must declare the .KioskWatch receiver", kioskWatch);
        assertEquals(
                "KioskWatch must be android:exported=\"false\" so other apps can't trigger its CHECK action",
                "false",
                kioskWatch.getAttributeNS(ANDROID_NS, "exported"));
    }

    private static File manifestFile() {
        File[] candidates = {
            new File("src/main/AndroidManifest.xml"),
            new File("app/src/main/AndroidManifest.xml"),
            new File("apps/dearth_app/android/app/src/main/AndroidManifest.xml"),
        };
        for (File candidate : candidates) {
            if (candidate.isFile()) return candidate;
        }
        throw new IllegalStateException("AndroidManifest.xml not found from " + new File(".").getAbsolutePath());
    }
}
