import 'dart:convert';
import 'dart:io';

import 'notebook_op.dart';
import 'page_log.dart';

/// Append only, one JSON operation per line, one file per page.
///
/// Each append writes the whole line and flushes it to disk (RandomAccessFile.flush) before returning,
/// so a force close loses at most the operation that was being written. On open,
/// a torn last line (no trailing newline, or not valid JSON) is cut off and
/// reported; every complete line is replayed through [PageLog.apply], so the
/// stored log is checked by the same rules as live input.
///
/// This replaces the SQLite plan for week one: it needs no plugin, it is easy
/// to inspect, and the log is already the future sync outbox. Add periodic
/// snapshots if replay of long pages becomes slow on the device (measure first).
class OpStore {
  OpStore._(this.file, this.page, this._raf, this.recoveredTornBytes);

  final File file;
  final PageLog page;
  final RandomAccessFile _raf;

  /// Bytes dropped from the end of the file on open (0 when it was clean).
  final int recoveredTornBytes;

  static Future<OpStore> open(File file, {required String pageId, required double width, required double height}) async {
    final page = PageLog(pageId: pageId, width: width, height: height);
    var torn = 0;
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      var lastGood = 0;
      var start = 0;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != 0x0A) continue;
        final line = utf8.decode(bytes.sublist(start, i));
        start = i + 1;
        if (line.trim().isEmpty) {
          lastGood = start;
          continue;
        }
        final Map<String, dynamic> json;
        try {
          json = jsonDecode(line) as Map<String, dynamic>;
        } on FormatException {
          break; // corrupt line: keep everything before it
        }
        page.apply(NotebookOp.fromJson(json)); // a rule violation here is a real bug: let it surface
        lastGood = start;
      }
      torn = bytes.length - lastGood;
      if (torn > 0) {
        final raf = await file.open(mode: FileMode.append);
        await raf.truncate(lastGood);
        await raf.close();
      }
    } else {
      await file.create(recursive: true);
    }
    final raf = await file.open(mode: FileMode.append);
    return OpStore._(file, page, raf, torn);
  }

  /// Checks the operation against the page first; only an accepted operation is written.
  Future<void> append(NotebookOp op) async {
    page.apply(op);
    await _raf.writeString('${jsonEncode(op.toJson())}\n');
    await _raf.flush(); // RandomAccessFile.flush asks the OS to write the bytes to disk
  }

  Future<void> close() => _raf.close();
}
