// Writes an SVG sheet of every glyph, the golden equation, a balance scale,
// a number line and a concept note, for a person to look at.
// Usage: dart run tool/preview_svg.dart > preview.svg
import 'package:handwriting_renderer/handwriting_renderer.dart';
import 'package:universal_ink/universal_ink.dart';

void main() {
  final e = AiWritingEngine();
  final out = StringBuffer()
    ..writeln('<svg xmlns="http://www.w3.org/2000/svg" width="768" height="1024" viewBox="0 0 768 1024">')
    ..writeln('<rect width="768" height="1024" fill="#fff"/>');
  void region(Bounds b) => out.writeln('<rect x="${b.x0}" y="${b.y0}" width="${b.width}" height="${b.height}" '
      'fill="none" stroke="#c7c7cc" stroke-dasharray="4 4"/>');
  void card(LaidOutCard c) {
    for (final s in c.strokes) {
      if (s.length == 1) {
        out.writeln('<circle cx="${s.first.x}" cy="${s.first.y}" r="1.4" fill="#3634A3"/>');
      } else {
        out.writeln('<polyline fill="none" stroke="#3634A3" stroke-width="${AiPen.width}" stroke-linecap="round" '
            'stroke-linejoin="round" points="${s.map((p) => '${p.x},${p.y}').join(' ')}"/>');
      }
    }
  }

  final sheet = BuiltInGlyphs.instance.characters.where((c) => c != ' ').join(' ');
  const r0 = Bounds(16, 16, 752, 220);
  region(r0);
  card(e.text.layout(sheet, region: r0, maxCap: 20));

  const r1 = Bounds(16, 240, 316, 440);
  region(r1);
  final eq = e.layoutCard('EQUATION', '2y + 4 = 12', r1);
  card(eq);
  card(e.layoutTemplate('balance_scale', {'a': 2, 'b': 4, 'c': 12, 'v': 'y'}, r1,
      caption: 'Both pans of the balance hold the same amount.', top: eq.bounds.y1));

  const r2 = Bounds(340, 240, 752, 440);
  region(r2);
  final note = e.layoutCard('WRITE',
      'An equation is a balance. Undo the steps in reverse order, and do each one to both sides so it stays level.', r2);
  card(note);

  const r3 = Bounds(16, 460, 752, 600);
  region(r3);
  final step = e.layoutCard('EQUATION', 'Taking 4 from both sides gives 2y = 8.', r3);
  card(step);
  card(e.layoutTemplate('number_line', {'a': 2, 'b': 4, 'c': 12}, r3, caption: '', top: step.bounds.y1));
  out.writeln('</svg>');
  print(out);
}
