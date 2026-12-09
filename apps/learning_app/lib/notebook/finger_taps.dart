import 'dart:ui';

/// What a quick multi-finger tap on the page asks for.
enum FingerTap { undo, redo }

/// Recognises a two-finger tap (undo) and a three-finger tap (redo) from the same finger
/// touches that scroll and zoom the page. A tap is: every finger lands close together in time,
/// none of them travels, and all lift quickly. Anything else stays a scroll or a pinch.
///
/// Pure and clock-free (times come from the pointer events), so it is tested without widgets.
class FingerTapDetector {
  /// All fingers must land within this of the first one.
  static const Duration landWindow = Duration(milliseconds: 150);

  /// From the first finger down to the last finger up.
  static const Duration maxDuration = Duration(milliseconds: 350);

  /// A finger that moves further than this (points) is scrolling or pinching.
  static const double slop = 12;

  final Map<int, Offset> _start = {};
  final Set<int> _down = {};
  Duration? _first;
  int _fingers = 0;
  bool _spoiled = false;

  /// Whether a tap is still possible: used to hold back momentum after the lift.
  bool get candidate => _first != null && !_spoiled && _fingers >= 2;

  void down(int pointer, Offset position, Duration time) {
    if (_first == null) {
      _first = time;
      _fingers = 0;
      _spoiled = false;
      _start.clear();
    }
    if (time - _first! > landWindow) _spoiled = true;
    _start[pointer] = position;
    _down.add(pointer);
    _fingers++;
    if (_fingers > 3) _spoiled = true;
  }

  void move(int pointer, Offset position) {
    final s = _start[pointer];
    if (s != null && (position - s).distance > slop) _spoiled = true;
  }

  /// A finger lifted. Returns the tap once the last finger is up, if it was one.
  FingerTap? up(int pointer, Duration time) {
    if (!_down.remove(pointer)) return null;
    if (_first != null && time - _first! > maxDuration) _spoiled = true;
    if (_down.isNotEmpty) return null;
    final result = _spoiled ? null : switch (_fingers) { 2 => FingerTap.undo, 3 => FingerTap.redo, _ => null };
    _first = null;
    return result;
  }

  /// The touch was cancelled, or the Pencil came down: no tap from this touch.
  void cancel(int pointer) {
    _spoiled = true;
    _down.remove(pointer);
    if (_down.isEmpty) _first = null;
  }

  /// Forget every finger (the Pencil came down while fingers were on the glass).
  void reset() {
    _down.clear();
    _start.clear();
    _first = null;
  }
}
