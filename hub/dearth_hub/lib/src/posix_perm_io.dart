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
typedef _CreatNative = Int32 Function(Pointer<Uint8>, Int32);
typedef _CreatDart = int Function(Pointer<Uint8>, int);
typedef _ChmodNative = Int32 Function(Pointer<Uint8>, Int32);
typedef _ChmodDart = int Function(Pointer<Uint8>, int);
typedef _CloseNative = Int32 Function(Int32);
typedef _CloseDart = int Function(int);

final _MallocDart _malloc = _libc.lookupFunction<_MallocNative, _MallocDart>('malloc');
final _FreeDart _free = _libc.lookupFunction<_FreeNative, _FreeDart>('free');
final _CreatDart _creat = _libc.lookupFunction<_CreatNative, _CreatDart>('creat');
final _ChmodDart _chmod = _libc.lookupFunction<_ChmodNative, _ChmodDart>('chmod');
final _CloseDart _close = _libc.lookupFunction<_CloseNative, _CloseDart>('close');

Pointer<Uint8> _cString(String value) {
  final bytes = utf8.encode(value);
  final pointer = _malloc(bytes.length + 1);
  final view = pointer.asTypedList(bytes.length + 1);
  view.setAll(0, bytes);
  view[bytes.length] = 0;
  return pointer;
}

/// Creates [path] empty with mode 0600 atomically (`creat`), so no permissive
/// window exists even momentarily.
bool createPrivateFile(String path) {
  if (Platform.isWindows) return false;
  final c = _cString(path);
  try {
    final fd = _creat(c, 0x180);
    if (fd < 0) return false;
    _close(fd);
    return true;
  } finally {
    _free(c);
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
