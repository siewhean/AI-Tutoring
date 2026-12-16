import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

import 'photos.dart';
import 'text_layer.dart';

/// What the lasso copied: student ink, or one photo. It lives for as long as the app runs, so
/// it pastes onto any page of any notebook.
sealed class Copied {
  const Copied();

  /// The copied thing's size, in page units.
  Rect get bounds;
}

/// Strokes as they were on their page, with any typed notes and photos the lasso took with
/// them; [bounds] is where all of it lay.
class CopiedInk extends Copied {
  CopiedInk(List<Stroke> strokes, this.bounds, {List<TextBox> texts = const [], List<CopiedPhoto> photos = const []})
      : strokes = List.unmodifiable(strokes),
        texts = List.unmodifiable(texts),
        photos = List.unmodifiable(photos);
  final List<Stroke> strokes;
  final List<TextBox> texts;
  final List<CopiedPhoto> photos;
  @override
  final Rect bounds;
}

/// A photo (its frame and crop) and its picture file's bytes.
class CopiedPhoto extends Copied {
  const CopiedPhoto(this.photo, this.bytes);
  final PagePhoto photo;
  final Uint8List bytes;
  @override
  Rect get bounds => photo.frame;
}

class NotebookClipboard extends ChangeNotifier {
  NotebookClipboard();

  /// The app's one clipboard, shared by every page and notebook.
  static final NotebookClipboard instance = NotebookClipboard();

  Copied? _clip;
  Copied? get clip => _clip;
  bool get isEmpty => _clip == null;

  void put(Copied clip) {
    _clip = clip;
    notifyListeners();
  }

  void clear() {
    if (_clip == null) return;
    _clip = null;
    notifyListeners();
  }

  /// Where something of [size] lands when pasted at [at]: centred there, kept on the page.
  static Rect placeAt(Rect size, Offset at, double pageWidth, double pageHeight) {
    final w = size.width, h = size.height;
    final left = (at.dx - w / 2).clamp(0.0, (pageWidth - w).clamp(0.0, double.infinity)).toDouble();
    final top = (at.dy - h / 2).clamp(0.0, (pageHeight - h).clamp(0.0, double.infinity)).toDouble();
    return Rect.fromLTWH(left, top, w, h);
  }
}
