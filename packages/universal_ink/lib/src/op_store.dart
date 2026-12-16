import 'dart:convert';
import 'dart:io';

import 'notebook_op.dart';
import 'page_log.dart';

/// Append only, one JSON operation per line, one file per page.
///
/// Each append writes the whole line and flushes it to disk (RandomAccessFile.flush) before returning,
/// so a force close loses at most the operation that was being written. On open,
/// a torn last line (no trailing newline) is cut off and reported; every complete
/// line is replayed through [PageLog.apply], so the stored log is checked by the
/// same rules as live input.
///
/// A complete line that is not valid JSON, is not a valid operation, or breaks a
/// rule does not lock the page (D21): the operations before it are kept, and that
/// line and everything after it move to `<page>.quarantine.jsonl` beside the log
/// (appended, so earlier quarantines are kept). The app shows a recoverable
/// notice when [quarantinedOps] is above 0.
///
/// This replaces the SQLite plan for week one: it needs no plugin, it is easy
/// to inspect, and the log is already the future sync outbox. Add periodic
/// snapshots if replay of long pages becomes slow on the device (measure first).
class OpStore {
  OpStore._(this.file, this.page, this._raf, this.recoveredTornBytes, this.quarantinedOps, this.quarantineCode);

  final File file;
  final PageLog page;
  final RandomAccessFile _raf;

  /// Bytes dropped from the end of the file on open (0 when it was clean).
  final int recoveredTornBytes;

  /// Complete operation lines moved to the quarantine file on open (0 when clean).
  final int quarantinedOps;

  /// Why the first quarantined line was refused: an [OpError] code, or
  /// `bad_json` / `bad_op`. Null when nothing was quarantined.
  final String? quarantineCode;

  /// The log path without its `.jsonl` extension; sibling files share it.
  static String basePath(File log) {
    final p = log.path;
    return p.endsWith('.jsonl') ? p.substring(0, p.length - 6) : p;
  }

  static File quarantineFileFor(File log) => File('${basePath(log)}.quarantine.jsonl');

  static Future<OpStore> open(File file,
      {required String pageId, required double width, required double height}) async {
    final page = PageLog(pageId: pageId, width: width, height: height);
    var torn = 0;
    var quarantined = 0;
    String? code;
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      var lastGood = 0;
      var start = 0;
      int? badStart;
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] != 0x0A) continue;
        final lineStart = start;
        start = i + 1;
        final String line;
        try {
          line = utf8.decode(bytes.sublist(lineStart, i));
        } on FormatException {
          code = 'bad_json';
          badStart = lineStart;
          break;
        }
        if (line.trim().isEmpty) {
          lastGood = start;
          continue;
        }
        code = _replay(page, line);
        if (code != null) {
          badStart = lineStart;
          break;
        }
        lastGood = start;
      }
      if (badStart != null) {
        final rest = bytes.sublist(badStart);
        quarantined = utf8.decode(rest, allowMalformed: true).split('\n').where((l) => l.trim().isNotEmpty).length;
        final q = quarantineFileFor(file);
        final qraf = await q.open(mode: FileMode.append);
        await qraf.writeFrom(rest);
        if (rest.last != 0x0A) await qraf.writeByte(0x0A);
        await qraf.flush();
        await qraf.close();
      } else {
        torn = bytes.length - lastGood;
      }
      if (bytes.length > lastGood) {
        final raf = await file.open(mode: FileMode.append);
        await raf.truncate(lastGood);
        await raf.close();
      }
    } else {
      await file.create(recursive: true);
    }
    final raf = await file.open(mode: FileMode.append);
    return OpStore._(file, page, raf, torn, quarantined, code);
  }

  /// Applies one stored line. Returns null when accepted, else why it was refused;
  /// a refused line leaves the page unchanged.
  static String? _replay(PageLog page, String line) {
    final Object? json;
    try {
      json = jsonDecode(line);
    } on FormatException {
      return 'bad_json';
    }
    if (json is! Map<String, dynamic>) return 'bad_op';
    final NotebookOp op;
    try {
      op = NotebookOp.fromJson(json);
    } on FormatException {
      return 'bad_op';
    } on TypeError {
      return 'bad_op'; // a field of the wrong type, for example after a schema change
    } on ArgumentError {
      return 'bad_op';
    }
    try {
      page.apply(op);
    } on OpError catch (e) {
      return e.code;
    }
    return null;
  }

  /// Checks the operation against the page first; only an accepted operation is written.
  ///
  /// The page changes at once (synchronously); the write joins a queue, so quick edits in a row
  /// (fast Undo taps) are each written in order instead of colliding on the open file, which
  /// allows only one pending operation and used to drop the second edit from the log.
  Future<void> append(NotebookOp op) {
    try {
      page.apply(op);
    } on OpError catch (e) {
      return Future<void>.error(e); // refused: nothing changes and nothing is written
    }
    final line = '${jsonEncode(op.toJson())}\n';
    final write = _tail.then((_) async {
      await _raf.writeString(line);
      await _raf.flush(); // RandomAccessFile.flush asks the OS to write the bytes to disk
    });
    _tail = write.catchError((Object _) {}); // a failed write is reported to its caller only
    return write;
  }

  Future<void> _tail = Future<void>.value();

  /// Waits for queued writes, then closes the file.
  Future<void> close() => _tail.then((_) => _raf.close());
}
