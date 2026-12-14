import 'package:dearth_app/core/platform/install_way.dart';
import 'package:flutter_test/flutter_test.dart';

const _chromeLinux = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36';
const _chromeAndroid = 'Mozilla/5.0 (Linux; Android 14; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Mobile Safari/537.36';
const _edge = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36 Edg/143.0.0.0';
const _safariMac = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.1 Safari/605.1.15';
const _iphone = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1';
const _firefox = 'Mozilla/5.0 (X11; Linux x86_64; rv:146.0) Gecko/20100101 Firefox/146.0';
const _firefoxAndroid = 'Mozilla/5.0 (Android 14; Mobile; rv:146.0) Gecko/146.0 Firefox/146.0';

InstallWay _way(String ua, {bool secure = true, bool standalone = false, bool canPrompt = false, bool installed = false, int touch = 0}) =>
    installWayFor(userAgent: ua, secure: secure, standalone: standalone, canPrompt: canPrompt, installed: installed, maxTouchPoints: touch);

void main() {
  test('FR-CMP-01: the installed app offers nothing; a kept prompt installs in one tap', () {
    expect(_way(_chromeLinux, standalone: true, canPrompt: true), InstallWay.none);
    expect(_way(_iphone, standalone: true), InstallWay.none);
    expect(_way(_chromeLinux, canPrompt: true), InstallWay.prompt);
    expect(_way(_edge, canPrompt: true), InstallWay.prompt);
    expect(_way(_chromeLinux, installed: true), InstallWay.installed);
  });

  test('FR-CMP-01: each browser without a prompt gets its own steps', () {
    expect(_way(_chromeLinux), InstallWay.chrome);
    expect(_way(_chromeAndroid), InstallWay.chromeAndroid);
    expect(_way(_edge), InstallWay.edge);
    expect(_way(_safariMac), InstallWay.safariMac);
    expect(_way(_iphone), InstallWay.ios);
    // iPadOS asks for desktop pages as a Mac, with a touch screen.
    expect(_way(_safariMac, touch: 5), InstallWay.ios);
    expect(_way(_firefox), InstallWay.firefox);
    expect(_way(_firefoxAndroid), InstallWay.firefoxAndroid);
    expect(_way('SomethingElse/1.0'), InstallWay.other);
  });

  test('FR-CMP-01: Chromium on a plain http:// address says installs need HTTPS', () {
    expect(_way(_chromeLinux, secure: false), InstallWay.insecure);
    expect(_way(_edge, secure: false), InstallWay.insecure);
    // Safari adds to the Dock and the Home Screen from any address.
    expect(_way(_safariMac, secure: false), InstallWay.safariMac);
    expect(_way(_iphone, secure: false), InstallWay.ios);
  });
}
