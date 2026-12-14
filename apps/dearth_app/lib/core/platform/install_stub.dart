import 'install_way.dart';

/// Native builds are apps already.
InstallWay currentInstallWay() => InstallWay.none;

Stream<void> installChanges() => const Stream.empty();

Future<bool> promptInstall() async => false;
