import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:universal_ink/universal_ink.dart' show Bounds, TextLineObject;

import 'lasso.dart';
import 'page_painters.dart';
import 'text_layer.dart';

/// How typed notes look and where they sit. One line of type per rule: the line height is
/// the rule spacing (32) over the type size (20).
class TextBoxes {
  TextBoxes._();

  static const double lineHeight = 1.6;

  /// The style of [b] drawn at [scale] screen points per page unit.
  static TextStyle style(TextBox b, double scale) =>
      TextStyle(fontSize: b.size * scale, height: lineHeight, color: strokeColor(b.color));

  /// The page area [b] covers (page units), at least one line tall.
  static Rect rectOf(TextBox b) {
    final tp = TextPainter(
      text: TextSpan(text: b.text.isEmpty ? ' ' : b.text, style: style(b, 1)),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: b.width);
    final h = tp.height;
    tp.dispose();
    return Rect.fromLTWH(b.at.dx, b.at.dy, b.width, h);
  }

  /// What the tutor reads from [b]: one line per paragraph (a typed line break starts a new
  /// one), each with the page area it covers. IDs are `<box id>.<n>`.
  static List<TextLineObject> tutorLines(TextBox b, String pageId) {
    final out = <TextLineObject>[];
    var y = b.at.dy;
    final paragraphs = b.text.split('\n');
    for (var i = 0; i < paragraphs.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: paragraphs[i].isEmpty ? ' ' : paragraphs[i], style: style(b, 1)),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: b.width);
      final h = tp.height, w = tp.width;
      tp.dispose();
      final text = paragraphs[i].trim();
      if (text.isNotEmpty) {
        out.add(TextLineObject(
          objectId: '${b.id}.$i',
          pageId: pageId,
          bounds: Bounds(b.at.dx, y, b.at.dx + w, y + h),
          text: text.length > maxTutorLine ? text.substring(0, maxTutorLine) : text,
        ));
      }
      y += h;
    }
    return out;
  }

  /// The longest line the tutor takes (the protocol's limit for a confirmed line).
  static const int maxTutorLine = 120;

  /// The box under [p] (page units), the newest on top, or null.
  static TextBox? hit(List<TextBox> boxes, Offset p, {double slop = 6}) {
    for (final b in boxes.reversed) {
      if (rectOf(b).inflate(slop).contains(p)) return b;
    }
    return null;
  }
}

/// The typed notes of a page, drawn in fitted page coordinates (inside the page's zoom).
/// [hidden] is the box being edited; [moving] is shifted by [moveBy] while it is dragged.
class TextBoxesLayer extends StatelessWidget {
  const TextBoxesLayer({
    super.key,
    required this.boxes,
    required this.fitted,
    this.hidden,
    this.moving,
    this.moveBy = Offset.zero,
    this.riding = const {},
    this.ridingMatrix,
  });

  final List<TextBox> boxes;
  final PageTransform fitted;
  final String? hidden, moving;
  final Offset moveBy; // page units

  /// Notes moving with a lasso selection, placed by [ridingMatrix] until it is committed.
  final Set<String> riding;
  final List<double>? ridingMatrix;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(clipBehavior: Clip.none, children: [
        for (final b in boxes)
          if (b.id != hidden)
            () {
              final m = ridingMatrix;
              final at = b.id == moving
                  ? b.at + moveBy
                  : m != null && riding.contains(b.id)
                      ? Lasso.mapPoint(m, b.at)
                      : b.at;
              final o = fitted.toScreen(at.dx, at.dy);
              return Positioned(
                left: o.dx,
                top: o.dy,
                width: b.width * fitted.scale,
                child: Text(b.text, style: TextBoxes.style(b, fitted.scale)),
              );
            }(),
      ]),
    );
  }
}
