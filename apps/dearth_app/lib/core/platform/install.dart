/// Installing the web app as an app of its own (SPEC FR-CMP-01).
library;

export 'install_stub.dart' if (dart.library.js_interop) 'install_web.dart';
export 'install_way.dart';
