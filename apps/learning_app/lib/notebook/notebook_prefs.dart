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

/// A saved pen or highlighter set-up: its colour and tip width, one tap to draw with.
@immutable
class PenFavourite {
  const PenFavourite({required this.highlight, required this.hex, required this.width});

  final bool highlight;
  final String hex; // #RRGGBB, upper case
  final double width; // page units

  static final _hex = RegExp(r'^#[0-9A-F]{6}$');

  Map<String, Object> toJson() => {'tool': highlight ? 'highlighter' : 'pen', 'hex': hex, 'width': width};

  /// Null for an entry that is damaged or from a newer app.
  static PenFavourite? fromJson(Object? json) {
    if (json is! Map) return null;
    final tool = json['tool'], hex = '${json['hex']}'.toUpperCase(), width = json['width'];
    if ((tool != 'pen' && tool != 'highlighter') || !_hex.hasMatch(hex) || width is! num || width <= 0) return null;
    return PenFavourite(highlight: tool == 'highlighter', hex: hex, width: width.toDouble());
  }

  /// The same set-up, with widths compared to a tenth of a point (as the slider shows them).
  bool matches(PenFavourite o) =>
      o.highlight == highlight && o.hex == hex && (o.width * 10).round() == (width * 10).round();

  @override
  bool operator ==(Object other) => other is PenFavourite && matches(other);

  @override
  int get hashCode => Object.hash(highlight, hex, (width * 10).round());
}

/// Notebook settings shared by every page and notebook, kept in `notebooks/settings.json`.
class NotebookPrefs extends ChangeNotifier {
  NotebookPrefs._(this._file, this._toolPlace,
      {bool pinchZoom = true, bool pressure = true, List<PenFavourite> favourites = const []})
      : _pinchZoom = pinchZoom,
        _pressure = pressure,
        _favourites = [...favourites];

  /// Kept in memory only (tests, and a page opened outside a library).
  NotebookPrefs.memory() : this._(null, ToolPlace.topLeft);

  final File? _file;
  ToolPlace _toolPlace;
  bool _pinchZoom;
  bool _pressure;
  final List<PenFavourite> _favourites;

  /// How many set-ups the favourites row holds.
  static const maxFavourites = 6;

  /// Saved pen and highlighter set-ups, in the order they were added.
  List<PenFavourite> get favourites => List.unmodifiable(_favourites);

  /// Saves [f] at the end. Returns false when it is already saved or the row is full (the
  /// student removes one first: nothing is dropped behind their back).
  Future<bool> addFavourite(PenFavourite f) async {
    if (_favourites.contains(f) || _favourites.length >= maxFavourites) return false;
    _favourites.add(f);
    notifyListeners();
    await _save();
    return true;
  }

  Future<void> removeFavourite(PenFavourite f) async {
    if (!_favourites.remove(f)) return;
    notifyListeners();
    await _save();
  }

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

  /// Whether pressing harder with the Pencil makes the pen line thicker; off, every line
  /// keeps one even width.
  bool get pressure => _pressure;

  Future<void> setPressure(bool on) async {
    if (on == _pressure) return;
    _pressure = on;
    notifyListeners();
    await _save();
  }

  /// Reads the saved settings; a missing or damaged file means the defaults.
  static Future<NotebookPrefs> open(File file) async {
    var place = ToolPlace.topLeft;
    var pinch = true, pressure = true;
    final favourites = <PenFavourite>[];
    try {
      if (await file.exists()) {
        final json = (jsonDecode(await file.readAsString()) as Map).cast<String, dynamic>();
        place = ToolPlace.values.firstWhere((p) => p.name == json['toolPlace'], orElse: () => ToolPlace.topLeft);
        pinch = json['pinchZoom'] != false;
        pressure = json['pressure'] != false;
        for (final f in (json['favourites'] as List?) ?? const []) {
          final fav = PenFavourite.fromJson(f);
          if (fav != null && !favourites.contains(fav) && favourites.length < maxFavourites) favourites.add(fav);
        }
      }
    } on Object {
      // Defaults rather than fail to open the notebook.
    }
    return NotebookPrefs._(file, place, pinchZoom: pinch, pressure: pressure, favourites: favourites);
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
    await tmp.writeAsString(
        jsonEncode({
          'version': 1,
          'toolPlace': _toolPlace.name,
          'pinchZoom': _pinchZoom,
          'pressure': _pressure,
          'favourites': [for (final f in _favourites) f.toJson()],
        }),
        flush: true);
    await tmp.rename(f.path);
  }
}
