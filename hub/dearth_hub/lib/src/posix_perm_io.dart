import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

/// Direct libc helpers for POSIX permissions: spawning `chmod`/`sh` per blob
/// put was a measured service-time regression (450 writes spent 23 s in fork).
/// Conditional import keeps this out of web builds.
final DynamicLibrary _libc = DynamicLibrary.process();

typedef _MallocNative = Pointer<Uint8> Function(IntPtr);
typedef _MallocDart = Pointer<Uint8> Function(int);
typedef _FreeNative = Void Function(Pointer<Uint8>);
typedef _FreeDart = void Function(Pointer<Uint8>);
typedef _OpenNative = Int32 Function(Pointer<Uint8>, Int32, Int32);
typedef _OpenDart = int Function(Pointer<Uint8>, int, int);
typedef _ChmodNative = Int32 Function(Pointer<Uint8>, Int32);
typedef _ChmodDart = int Function(Pointer<Uint8>, int);
typedef _CloseNative = Int32 Function(Int32);
typedef _CloseDart = int Function(int);

final _MallocDart _malloc = _libc.lookupFunction<_MallocNative, _MallocDart>('malloc');
final _FreeDart _free = _libc.lookupFunction<_FreeNative, _FreeDart>('free');
final _OpenDart _open = _libc.lookupFunction<_OpenNative, _OpenDart>('open');
final _ChmodDart _chmod = _libc.lookupFunction<_ChmodNative, _ChmodDart>('chmod');
final _CloseDart _close = _libc.lookupFunction<_CloseNative, _CloseDart>('close');

/// Linux/Android asm-generic O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW |
/// O_CLOEXEC: create a brand-new regular file, never following or reusing a
/// symlink or existing path.
const int _privateCreateFlags = 0x1 | 0x40 | 0x80 | 0x20000 | 0x80000;

Pointer<Uint8> _cString(String value) {
  final bytes = utf8.encode(value);
  final pointer = _malloc(bytes.length + 1);
  final view = pointer.asTypedList(bytes.length + 1);
  view.setAll(0, bytes);
  view[bytes.length] = 0;
  return pointer;
}

/// Creates [path] as a new empty file with mode 0600 atomically (`open` with
/// O_CREAT|O_EXCL|O_NOFOLLOW), so there is no permissive window and an
/// attacker-planted symlink (including a dangling one) is never followed.
bool createPrivateFile(String path) {
  if (Platform.isWindows) return false;
  // Darwin's ARM64 ABI passes variadic arguments on the stack, so the fixed
  // three-argument `open` binding below is only used on Linux/Android (where
  // it passes the mode register and has the asm-generic flag values). There,
  // O_EXCL|O_NOFOLLOW refuses existing paths and dangling symlinks.
  if (Platform.isLinux || Platform.isAndroid) {
    final c = _cString(path);
    try {
      final fd = _open(c, _privateCreateFlags, 0x180);
      if (fd < 0) return false;
      _close(fd);
      return true;
    } on Object {
      // Symbol lookup unavailable on an exotic POSIX port: let callers use
      // their noclobber/umask fallback instead.
      return false;
    } finally {
      _free(c);
    }
  }
  // Other POSIX (macOS): Dart's exclusive create is O_CREAT|O_EXCL (refuses
  // symlinks and existing paths); tighten the mode immediately after.
  try {
    File(path).createSync(exclusive: true);
    setPosixMode(path, 0x180);
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Sets an octal mode such as `0x180` (0600) on [path].
bool setPosixMode(String path, int mode) {
  if (Platform.isWindows) return false;
  final c = _cString(path);
  try {
    return _chmod(c, mode) == 0;
  } finally {
    _free(c);
  }
}
