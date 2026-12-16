import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

import 'item_layer.dart';

/// A photo on the page. [frame] is where the visible part sits (page units); [crop] is which
/// part of the picture shows, as fractions of its width and height (0..1). The picture itself is
/// saved beside the page as `<page>.photo-<id>.jpg`, so it moves and is deleted with the page.
@immutable
class PagePhoto {
  const PagePhoto({required this.id, required this.frame, this.crop = full, this.ext = 'jpg', this.locked = false});

  final String id;
  final Rect frame;
  final Rect crop;
  final String ext;

  /// A locked photo (a worksheet, say) stays put: the lasso loop never takes it, and a tap
  /// on it offers only Unlock.
  final bool locked;

  static const Rect full = Rect.fromLTRB(0, 0, 1, 1);

  /// The page-file suffix of the picture, after `<page>.`.
  String get fileSuffix => 'photo-$id.$ext';

  /// Where the whole picture would sit if it were not cropped (page units).
  Rect get uncropped {
    final w = frame.width / crop.width, h = frame.height / crop.height;
    return Rect.fromLTWH(frame.left - crop.left * w, frame.top - crop.top * h, w, h);
  }

  PagePhoto copyWith({Rect? frame, Rect? crop, bool? locked}) =>
      PagePhoto(id: id, frame: frame ?? this.frame, crop: crop ?? this.crop, ext: ext, locked: locked ?? this.locked);

  Map<String, dynamic> toJson() => {
        'id': id,
        'ext': ext,
        'frame': [frame.left, frame.top, frame.right, frame.bottom],
        'crop': [crop.left, crop.top, crop.right, crop.bottom],
        if (locked) 'locked': true,
      };

  factory PagePhoto.fromJson(Map<String, dynamic> j) {
    Rect r(Object? v, Rect or) {
      final l = (v as List?)?.map((e) => (e as num).toDouble()).toList();
      return l == null || l.length != 4 ? or : Rect.fromLTRB(l[0], l[1], l[2], l[3]);
    }

    return PagePhoto(
        id: j['id'] as String,
        ext: j['ext'] as String? ?? 'jpg',
        frame: r(j['frame'], Rect.zero),
        crop: r(j['crop'], full),
        locked: j['locked'] == true);
  }

  @override
  bool operator ==(Object other) =>
      other is PagePhoto &&
      other.id == id &&
      other.frame == frame &&
      other.crop == crop &&
      other.ext == ext &&
      other.locked == locked;

  @override
  int get hashCode => Object.hash(id, frame, crop, ext, locked);
}

/// Which handle of a selected photo is under a touch.
enum PhotoHandle { none, inside, topLeft, topRight, bottomRight, bottomLeft, left, top, right, bottom }

/// Placing, moving, resizing and cropping photos: all in page units, all kept on the page.
abstract final class PhotoGeometry {
  /// No side of a photo gets smaller than this (page units).
  static const double minSide = 40;

  /// A new photo: as large as fits in [area] (what the student is looking at), at most
  /// [maxWidth] wide, centred in it.
  static Rect place(double imageW, double imageH, Rect area, {double maxWidth = 480}) {
    final room = area.deflate(24);
    final s = math.min(math.min(room.width / imageW, room.height / imageH), maxWidth / imageW);
    final w = imageW * s, h = imageH * s;
    return Rect.fromCenter(center: room.center, width: w, height: h);
  }

  /// [frame] moved by [delta], kept on the [page].
  static Rect move(Rect frame, Offset delta, Rect page) {
    final dx = delta.dx.clamp(page.left - frame.left, page.right - frame.right).toDouble();
    final dy = delta.dy.clamp(page.top - frame.top, page.bottom - frame.bottom).toDouble();
    return frame.shift(Offset(dx, dy));
  }

  /// [frame] resized by dragging the [corner] to [p]; the opposite corner stays put and the
  /// shape keeps its proportions. It never gets smaller than [minSide] or leaves the [page].
  static Rect resize(Rect frame, PhotoHandle corner, Offset p, Rect page) {
    final anchor = switch (corner) {
      PhotoHandle.topLeft => frame.bottomRight,
      PhotoHandle.topRight => frame.bottomLeft,
      PhotoHandle.bottomLeft => frame.topRight,
      _ => frame.topLeft,
    };
    final sx = corner == PhotoHandle.topLeft || corner == PhotoHandle.bottomLeft ? -1.0 : 1.0;
    final sy = corner == PhotoHandle.topLeft || corner == PhotoHandle.topRight ? -1.0 : 1.0;
    final aspect = frame.width / frame.height;
    // The width the drag asks for, taking whichever of across or down moved further.
    var w = math.max((p.dx - anchor.dx) * sx, (p.dy - anchor.dy) * sy * aspect);
    final maxW = math.min(
      (sx > 0 ? page.right - anchor.dx : anchor.dx - page.left),
      (sy > 0 ? page.bottom - anchor.dy : anchor.dy - page.top) * aspect,
    );
    final minW = math.max(minSide, minSide * aspect);
    w = w.clamp(math.min(minW, maxW), maxW).toDouble();
    final h = w / aspect;
    return Rect.fromPoints(anchor, anchor + Offset(sx * w, sy * h));
  }

  /// [photo] cropped by dragging an [edge] to [p]: the edge moves, the picture stays where it is
  /// underneath, so what shows grows or shrinks. It never goes past the picture's own edge.
  static PagePhoto crop(PagePhoto photo, PhotoHandle edge, Offset p, Rect page) {
    final f = photo.frame, u = photo.uncropped;
    final bounds = u.intersect(page);
    var l = f.left, t = f.top, r = f.right, b = f.bottom;
    switch (edge) {
      case PhotoHandle.left:
        l = p.dx.clamp(bounds.left, r - minSide).toDouble();
      case PhotoHandle.right:
        r = p.dx.clamp(l + minSide, bounds.right).toDouble();
      case PhotoHandle.top:
        t = p.dy.clamp(bounds.top, b - minSide).toDouble();
      case PhotoHandle.bottom:
        b = p.dy.clamp(t + minSide, bounds.bottom).toDouble();
      default:
        return photo;
    }
    final frame = Rect.fromLTRB(l, t, r, b);
    final crop =
        Rect.fromLTRB((l - u.left) / u.width, (t - u.top) / u.height, (r - u.left) / u.width, (b - u.top) / u.height);
    return photo.copyWith(frame: frame, crop: crop);
  }

  /// The handle of [frame] within [reach] of [p] (page units). Corners when resizing; edge
  /// middles when [cropping]; then inside the frame.
  static PhotoHandle handleAt(Rect frame, Offset p, double reach, {bool cropping = false}) {
    final spots = cropping
        ? {
            PhotoHandle.left: frame.centerLeft,
            PhotoHandle.top: frame.topCenter,
            PhotoHandle.right: frame.centerRight,
            PhotoHandle.bottom: frame.bottomCenter,
          }
        : {
            PhotoHandle.topLeft: frame.topLeft,
            PhotoHandle.topRight: frame.topRight,
            PhotoHandle.bottomRight: frame.bottomRight,
            PhotoHandle.bottomLeft: frame.bottomLeft,
          };
    PhotoHandle? best;
    var bestD = reach;
    for (final MapEntry(key: h, value: at) in spots.entries) {
      final d = (at - p).distance;
      if (d <= bestD) {
        best = h;
        bestD = d;
      }
    }
    if (best != null) return best;
    if (cropping) {
      // Anywhere along an edge, not only its middle, takes that edge.
      final inner = frame.inflate(reach);
      if (inner.contains(p)) {
        final dl = (p.dx - frame.left).abs(), dr = (p.dx - frame.right).abs();
        final dt = (p.dy - frame.top).abs(), db = (p.dy - frame.bottom).abs();
        final m = [dl, dr, dt, db].reduce(math.min);
        if (m <= reach) {
          if (m == dl) return PhotoHandle.left;
          if (m == dr) return PhotoHandle.right;
          if (m == dt) return PhotoHandle.top;
          return PhotoHandle.bottom;
        }
      }
    }
    return frame.contains(p) ? PhotoHandle.inside : PhotoHandle.none;
  }

  /// The id of the top photo under [p], or null.
  static String? hit(List<PagePhoto> photos, Offset p) {
    for (final ph in photos.reversed) {
      if (ph.frame.contains(p)) return ph.id;
    }
    return null;
  }
}

/// The photos of one page, saved as `<page>.photos.json`, each picture in its own file beside
/// it. Pictures stay on disk when a photo is deleted, so Undo can bring it back.
class PhotoLayer extends ItemLayer<PagePhoto> {
  PhotoLayer._(super.file, super.items, this._base);

  /// `<dir>/<page>`: the picture files are `<page>.photo-<id>.<ext>`.
  final String? _base;
  final Map<String, ui.Image> _images = {};

  static Future<PhotoLayer> open(String? pageBase) async {
    final file = pageBase == null ? null : File('$pageBase.photos.json');
    final layer = PhotoLayer._(file, await ItemLayer.read(file, 'photos', PagePhoto.fromJson), pageBase);
    for (final p in layer.items) {
      await layer._load(p);
    }
    return layer;
  }

  @override
  String get jsonKey => 'photos';
  @override
  String idOf(PagePhoto item) => item.id;
  @override
  Map<String, dynamic> encode(PagePhoto item) => item.toJson();

  List<PagePhoto> get photos => items;

  /// The decoded picture of [id], once it has loaded.
  ui.Image? image(String id) => _images[id];

  /// How many pictures have loaded; it changes when one does, so painters can repaint.
  int get loaded => _images.length;

  File? pictureFile(PagePhoto p) => _base == null ? null : File('$_base.${p.fileSuffix}');

  /// Saves the picture [bytes] for [photo], then adds it to the page. One undo step.
  Future<void> add(PagePhoto photo, Uint8List bytes, int seq, {ui.Image? image}) async {
    final f = pictureFile(photo);
    if (f != null) await f.writeAsBytes(bytes, flush: true);
    _images[photo.id] = image ?? await decode(bytes);
    await putItem(photo, seq);
  }

  /// Starts this (new, empty) page with copies of [from]'s photos.
  Future<void> copyFrom(PhotoLayer from) async {
    for (final p in from.photos) {
      final src = from.pictureFile(p), dst = pictureFile(p);
      if (src != null && dst != null && await src.exists()) await src.copy(dst.path);
      final img = from.image(p.id);
      if (img != null) _images[p.id] = img.clone();
    }
    await seed(from.photos);
  }

  Future<void> _load(PagePhoto p) async {
    final f = pictureFile(p);
    if (f == null || !await f.exists()) return;
    try {
      _images[p.id] = await decode(await f.readAsBytes());
    } on Object {
      // A picture that cannot be read shows as an empty frame.
    }
  }

  static Future<ui.Image> decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  @override
  void dispose() {
    for (final img in _images.values) {
      img.dispose();
    }
    _images.clear();
    super.dispose();
  }
}
