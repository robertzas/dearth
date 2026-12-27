import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

Future<File> _file() async => File(p.join((await getApplicationSupportDirectory()).path, 'last_boot_error.txt'));

Future<void> recordBootError(String text) async {
  try {
    await (await _file()).writeAsString(text.length > 4000 ? text.substring(0, 4000) : text);
  } on Object {
    // Storage itself may be the problem; nothing else to do.
  }
}

Future<void> clearBootError() async {
  try {
    final f = await _file();
    if (f.existsSync()) await f.delete();
  } on Object {
    // ignore
  }
}

Future<String?> lastBootError() async {
  try {
    final f = await _file();
    return f.existsSync() ? await f.readAsString() : null;
  } on Object {
    return null;
  }
}
