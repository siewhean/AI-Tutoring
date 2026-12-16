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

  static Color paper(BuildContext c) => CupertinoTheme.brightnessOf(c) == Brightness.dark ? paperDark : paperLight;
  static Color rule(BuildContext c) => CupertinoTheme.brightnessOf(c) == Brightness.dark ? ruleDark : ruleLight;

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
  static const double penMinWidth = 0.8;
  static const double penMaxWidth = 12.0;

  // Pen choices: first three stay Black, Blue, Red for backward compatibility.
  // Contrast measured on #FFFFFF and on paperDark #ECECE8.
  static const penColorHex = [
    '#1C1C1E',
    '#0B57D0',
    '#C5221F',
    '#1E7E34',
    '#6A1B9A',
    '#B45309',
  ];
  static const penColorNames = ['Black', 'Blue', 'Red', 'Green', 'Purple', 'Amber'];
  static const penWidths = [1.6, penWidth, 4.0];

  static const sizeNames = ['Fine', 'Medium', 'Bold'];

  /// The drawing tools' names, in the order of the Tool enum.
  static const toolNames = ['Pen', 'Highlighter', 'Eraser', 'Lasso', 'Text'];

  /// Highlighter: translucent colours drawn behind ink (schema-valid #RRGGBB; the translucency
  /// comes from brush_version), three quick widths and a slider range, in page units.
  static const highlightColorHex = [
    '#FFE042',
    '#7CE89A',
    '#7AD7FF',
    '#FF9ECF',
    '#FFB86C',
  ];
  static const highlightColorNames = ['Yellow', 'Mint', 'Sky', 'Rose', 'Amber'];
  static const double highlightOpacity = 0.36;
  static const highlightWidths = [12.0, 18.0, 28.0];
  static const double highlightMinWidth = 8.0;
  static const double highlightMaxWidth = 36.0;

  // Eraser radius in page units.
  static const eraserRadii = [5.0, 10.0, 20.0];
  static const double eraserMinRadius = 4.0;
  static const double eraserMaxRadius = 32.0;
  static const double marginX = 64;

  // Multi-page & notebook library layout.
  static const double pageGap = 24.0;
  static const notebookCoverHex = [
    '#3634A3',
    '#0B57D0',
    '#1E7E34',
    '#B45309',
    '#C5221F',
    '#5E5CE6',
    '#0E7490',
    '#374151',
  ];
  static const notebookCoverNames = [
    'Indigo',
    'Cobalt',
    'Forest',
    'Amber',
    'Crimson',
    'Violet',
    'Teal',
    'Slate',
  ];

  // Translucent chrome & canvas backdrop.
  static const glassBackground = CupertinoDynamicColor.withBrightness(
    color: Color(0xCCFFFFFF),
    darkColor: Color(0xCC1C1C1E),
  );
  static const glassBorder = CupertinoDynamicColor.withBrightness(
    color: Color(0x1F000000),
    darkColor: Color(0x26FFFFFF),
  );
  static const canvasBackdrop = CupertinoDynamicColor.withBrightness(
    color: Color(0xFFF2F2F7),
    darkColor: Color(0xFF141416),
  );
}
