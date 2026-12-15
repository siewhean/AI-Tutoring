import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Where the drawing tools sit: in the top bar on the left (as they always have), or as a
/// floating palette at the top right, down either side, or in a bottom corner.
enum ToolPlace {
  topLeft('Top Left'),
  topRight('Top Right'),
  left('Left Side'),
  right('Right Side'),
  bottomLeft('Bottom Left'),
  bottomRight('Bottom Right');

  const ToolPlace(this.label);
  final String label;

  /// Whether the tools stand in a column (down a side) rather than a row.
  bool get vertical => this == left || this == right;

  /// Whether the palette floats over the page (everywhere but the top bar).
  bool get floating => this != topLeft;
}

/// Notebook settings shared by every page and notebook, kept in `notebooks/settings.json`.
class NotebookPrefs extends ChangeNotifier {
  NotebookPrefs._(this._file, this._toolPlace, {bool pinchZoom = true}) : _pinchZoom = pinchZoom;

  /// Kept in memory only (tests, and a page opened outside a library).
  NotebookPrefs.memory() : this._(null, ToolPlace.topLeft);

  final File? _file;
  ToolPlace _toolPlace;
  bool _pinchZoom;

  ToolPlace get toolPlace => _toolPlace;

  /// Whether two fingers zoom the page; off, they only scroll (for a palm that zooms by
  /// mistake).
  bool get pinchZoom => _pinchZoom;

  Future<void> setPinchZoom(bool on) async {
    if (on == _pinchZoom) return;
    _pinchZoom = on;
    notifyListeners();
    await _save();
  }

  /// Reads the saved settings; a missing or damaged file means the defaults.
  static Future<NotebookPrefs> open(File file) async {
    var place = ToolPlace.topLeft;
    var pinch = true;
    try {
      if (await file.exists()) {
        final json = (jsonDecode(await file.readAsString()) as Map).cast<String, dynamic>();
        place = ToolPlace.values.firstWhere((p) => p.name == json['toolPlace'], orElse: () => ToolPlace.topLeft);
        pinch = json['pinchZoom'] != false;
      }
    } on Object {
      // Defaults rather than fail to open the notebook.
    }
    return NotebookPrefs._(file, place, pinchZoom: pinch);
  }

  Future<void> setToolPlace(ToolPlace place) async {
    if (place == _toolPlace) return;
    _toolPlace = place;
    notifyListeners();
    await _save();
  }

  Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({'version': 1, 'toolPlace': _toolPlace.name, 'pinchZoom': _pinchZoom}),
        flush: true);
    await tmp.rename(f.path);
  }
}
