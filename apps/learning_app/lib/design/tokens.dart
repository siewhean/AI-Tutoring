import 'package:cupertino_ui/cupertino_ui.dart';

/// Design tokens from docs/design/notebook-screen.md.
/// One colour, one meaning: indigo is the tutor and nothing else.
class Tokens {
  Tokens._();

  // Page. Stays paper coloured in the dark appearance, only softened, so ink keeps its contrast.
  static const paperLight = Color(0xFFFFFFFF);
  static const paperDark = Color(0xFFECECE8);
  static const ruleLight = Color(0xFFD1D1D6); // decorative only, 1.52:1 on purpose
  static const ruleDark = Color(0xFFC7C7CC);

  // Ink. Same in both appearances because it sits on paper.
  static const studentInk = Color(0xFF1C1C1E); // 17.01:1 on white
  static const tutorInk = Color(0xFF3634A3); // 9.65:1 on white, 8.14:1 on paperDark

  /// Mark button and tutor accents in the chrome.
  static const tutorAccent = CupertinoDynamicColor.withBrightness(
    color: Color(0xFF3634A3), // white label on it: 9.65:1
    darkColor: Color(0xFFA5A3FF), // black label on it: 9.28:1; on #1C1C1E: 7.52:1
  );
  static const onTutorAccent = CupertinoDynamicColor.withBrightness(
    color: Color(0xFFFFFFFF),
    darkColor: Color(0xFF000000),
  );

  static Color paper(BuildContext c) =>
      CupertinoTheme.brightnessOf(c) == Brightness.dark ? paperDark : paperLight;
  static Color rule(BuildContext c) =>
      CupertinoTheme.brightnessOf(c) == Brightness.dark ? ruleDark : ruleLight;

  // Spacing on an 8 point grid; every control at least 44 by 44 points.
  static const double minTarget = 44;
  static const double gap = 8;
  static const double gapL = 16;

  // Page geometry in logical page units (schema 2.1 page_size).
  static const double pageWidth = 768;
  static const double pageHeight = 1024;
  static const double ruleSpacing = 32;

  // Nominal student pen width in page units; pressure moves it between 0.55x and 1.45x.
  static const double penWidth = 2.5;

  // Pen choices: three colours and three sizes, no more (plan: fewer options that each feel
  // right). Contrast measured on #FFFFFF and on paperDark #ECECE8.
  static const penColorHex = ['#1C1C1E', '#0B57D0', '#C5221F']; // on white / paperDark: 17.0 / 14.4, 6.4 / 5.4, 5.8 / 4.9 to 1
  static const penColorNames = ['Black', 'Blue', 'Red'];
  static const penWidths = [1.6, penWidth, 4.0];

  /// Highlighter: three translucent colours and three widths (page units), drawn behind ink.
  static const List<String> highlightColorHex = ['#FFD60A', '#34C759', '#FF6FAE'];
  static const List<String> highlightColorNames = ['Yellow', 'Green', 'Pink'];
  static const List<double> highlightWidths = [10, 16, 24];
  static const double highlightOpacity = 0.38;
  static const sizeNames = ['Fine', 'Medium', 'Bold'];

  // Eraser radius in page units.
  static const eraserRadii = [5.0, 10.0, 20.0];
  static const double marginX = 64;
}
