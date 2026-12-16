import 'dart:io';
import 'dart:math';
import 'dart:ui' show Offset, Rect, Size;
import 'dart:ui' as ui show Codec, FrameInfo, Image, ImageByteFormat, instantiateImageCodec;

import 'package:flutter/foundation.dart';
import 'package:universal_ink/universal_ink.dart';

import '../ai_writing/ink_stage.dart';
import '../design/tokens.dart';
import 'clipboard.dart';
import 'custom_colours.dart';
import 'notebook_prefs.dart';
import 'eraser.dart';
import 'lasso.dart';
import 'item_layer.dart';
import 'paper.dart';
import 'photos.dart';
import 'text_boxes.dart';
import 'text_layer.dart';
import 'zoom_strip.dart';
import 'pencil_input.dart';

/// Pen, eraser and lasso. The lasso picks ink to move, resize, delete, duplicate, recolour,
/// or set as the question for Mark (it replaced the rectangle "Select Question" tool).
enum Tool { pen, highlighter, eraser, lasso, text }

/// Owns one page through its [SemanticNotebook]: the operation log on disk, the
/// live strokes, the line objects and the question region. Every change goes
/// through [SemanticNotebook.apply], so the rules in packages/universal_ink
/// (rising revision, no reused IDs, AI never touching student ink) always hold.
class NotebookController extends ChangeNotifier {
  NotebookController._(this.notebook, this.text, this.photos, [this._bgFile]) {
    _syncTutorView();
    text.addListener(_syncTutorView);
    photos.addListener(_picturesChanged);
  }

  // Printed text read from the pictures in a question box and confirmed by the student.
  List<TextLineObject> _printed = const [];
  String? _printedFor; // the question region it was read for

  /// The question region whose printed text has been read and confirmed, if any.
  String? get printedReadFor => _printedFor;

  /// Keeps [lines] (printed text the student confirmed) as lines the tutor reads for
  /// [regionId]. They go when the pictures change.
  void setPrintedLines(String regionId, List<TextLineObject> lines) {
    _printed = List.of(lines);
    _printedFor = regionId;
    _syncTutorView();
    notifyListeners();
  }

  void _picturesChanged() {
    _printed = const [];
    _printedFor = null;
    _syncTutorView();
  }

  /// Where the imported document sits on the page (page units), or null for none.
  Rect? get backgroundFrame {
    final img = backgroundImage;
    if (img == null) return null;
    const box = Rect.fromLTRB(16, 16, Tokens.pageWidth - 16, Tokens.pageHeight - 16);
    final s = min(box.width / img.width, box.height / img.height);
    return Rect.fromLTWH(box.left, box.top, img.width * s, img.height * s);
  }

  /// Whether a photo or the imported document lies under [area] (page units).
  bool picturesUnder(Rect area) =>
      (backgroundFrame?.overlaps(area) ?? false) || photos.photos.any((p) => p.frame.overlaps(area));

  /// Tells the page's semantic layer what is on the page besides ink: typed lines the tutor
  /// reads as written, and photos and notes it must not write over.
  void _syncTutorView() {
    notebook.textLines = [
      for (final b in text.boxes) ...TextBoxes.tutorLines(b, notebook.pageId),
      if (_printedFor != null && notebook.byId(_printedFor!)?.isLive == true) ..._printed,
    ];
    notebook.blocked = [
      for (final b in text.boxes) _bounds(TextBoxes.rectOf(b)),
      for (final p in photos.photos) _bounds(p.frame),
    ];
  }

  static Bounds _bounds(Rect r) => Bounds(r.left, r.top, r.right, r.bottom);

  static Future<NotebookController> open(File file, {String pageId = 'p1'}) async {
    final nb = await SemanticNotebook.open(file, pageId: pageId, width: Tokens.pageWidth, height: Tokens.pageHeight);
    final bgFile = File('${OpStore.basePath(file)}.bg.png');
    final text = await TextLayer.open(File('${OpStore.basePath(file)}.text.json'));
    final photos = await PhotoLayer.open(OpStore.basePath(file));
    final c = NotebookController._(nb, text, photos, bgFile);
    await c._loadBackgroundFromDisk();
    return c;
  }

  final SemanticNotebook notebook;

  /// Typed notes on this page, saved beside the ink. Undo and Redo take back text and ink
  /// steps in the order they happened.
  final TextLayer text;

  /// Photos on this page, under the ink. Undo and Redo take them back in turn with the rest.
  final PhotoLayer photos;
  final File? _bgFile;
  ui.Image? backgroundImage;
  int backgroundVersion = 0;

  bool get hasBackground => backgroundImage != null;

  /// Whether anything is on this page yet: the student's ink, a typed note or a photo.
  bool get hasContent =>
      text.boxes.isNotEmpty ||
      photos.items.isNotEmpty ||
      page.strokes.values.any((s) => s.layer == InkLayer.studentInk);

  Future<void> _loadBackgroundFromDisk() async {
    final f = _bgFile;
    if (f == null || !await f.exists()) return;
    try {
      final bytes = await f.readAsBytes();
      backgroundImage = await _decodePng(bytes);
      backgroundVersion++;
    } on Object {
      // Never block opening a page on a corrupt background cache.
    }
  }

  static Future<ui.Image> _decodePng(Uint8List bytes) async {
    final ui.Codec codec = await ui.instantiateImageCodec(bytes);
    final ui.FrameInfo frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  }

  /// Sets or replaces the page's worksheet background PNG without touching ink
  /// strokes, line objects, or revision.
  Future<void> setBackgroundPng(Uint8List pngBytes) async {
    final img = await _decodePng(pngBytes);
    final f = _bgFile;
    if (f != null) {
      await f.parent.create(recursive: true);
      await f.writeAsBytes(pngBytes, flush: true);
    }
    backgroundImage?.dispose();
    backgroundImage = img;
    backgroundVersion++;
    _picturesChanged();
    notifyListeners();
  }

  /// Removes any imported worksheet background image without touching student ink.
  Future<void> clearBackground() async {
    final f = _bgFile;
    if (f != null && await f.exists()) {
      await f.delete();
    }
    if (backgroundImage == null) return;
    backgroundImage?.dispose();
    backgroundImage = null;
    backgroundVersion++;
    _picturesChanged();
    notifyListeners();
  }

  /// Where the tutor writes on this page (C05). Its commits are the AI's own
  /// ink and repaint the page, but they are not student edits.
  late final InkLessonStage stage = InkLessonStage(notebook: notebook, newId: newId)..addListener(notifyListeners);

  LineIndex get lines => notebook.lines;
  final _rand = Random();
  int _counter = 0;

  Tool tool = Tool.pen;

  /// Fingers scroll by default; this setting lets a finger draw (HIG: let people choose).
  bool fingerDraws = false;

  /// The student's selected question region in page units, if any.
  Region? get questionRegion {
    final q = notebook.questionRegion;
    return q == null ? null : Region(q.bounds.x0, q.bounds.y0, q.bounds.x1, q.bounds.y1);
  }

  /// Rises whenever the question region changes; a tutor envelope planned under
  /// an older epoch must not play.
  int get cancelEpoch => notebook.cancelEpoch;

  /// Shows the line objects with their L1, L2 labels: exactly what a Mark turn would send.
  bool showLines = false;

  /// This page's paper. Set by the notebook (each page keeps its own); never copied between
  /// pages with the tool settings.
  PaperStyle get paper => _paper;
  PaperStyle _paper = PaperStyle.ruled;
  set paper(PaperStyle p) {
    if (p == _paper) return;
    _paper = p;
    notifyListeners();
  }

  /// Controls visibility of the tutor's ink and stage layer without touching student strokes.
  bool showTutorInk = true;

  bool get hasTutorInk =>
      stage.isAnimating ||
      stage.marks.isNotEmpty ||
      stage.typeset.isNotEmpty ||
      page.strokes.values.any((s) => s.layer != InkLayer.studentInk);

  PageLog get page => notebook.page;
  int get revision => notebook.revision;
  int get recoveredTornBytes => notebook.recoveredTornBytes;

  /// Operations set aside on open because they broke a rule (D21).
  int get quarantinedOps => notebook.quarantinedOps;

  /// The lines a Mark would send, in label order: the crop of the question
  /// region, or every live line when no region is chosen.
  List<LineObject> markLines() {
    final q = notebook.questionRegion;
    if (q == null) return lines.liveLines();
    final plan = notebook.planCrop(questionRegionId: q.objectId);
    return [for (final id in plan.labels.values) lines.objects[id]!];
  }

  /// A fresh ID: the client owns every ID and never reuses one.
  String newId(String prefix) {
    _counter++;
    final r = _rand.nextInt(1 << 32).toRadixString(16).padLeft(8, '0');
    return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$_counter-$r';
  }

  /// Ops made by one gesture (a partial erase can split several strokes) share a group, so
  /// one Undo or Redo takes or restores the whole gesture. Undo and Redo ops join the group of
  /// the op they target.
  final Map<String, int> _opGroup = {};
  int _groups = 0;

  final Set<Future<void>> _inflight = {};

  /// True when no operation is being written to disk.
  bool get isIdle => _inflight.isEmpty;

  /// What each op did, in words for the Undo and Redo notes ("Undo Erase"). Undo and Redo
  /// ops carry the words of the op they target. Ops loaded from disk have none.
  final Map<String, String> _opLabel = {};

  static String? _labelOf(OpPayload p) => switch (p) {
        AddStroke(:final stroke) => stroke.isHighlight ? 'Highlight' : 'Drawing',
        EraseStrokes() || SplitStroke() => 'Erase',
        TransformStrokes() => 'Move',
        _ => null,
      };

  // Every step on this page gets the next number, so Undo can tell whether the newest step
  // was ink or text. Ink loaded from disk has none and counts as older than anything new.
  int _seq = 0;
  int _fresh = 0; // the number of the newest new step (not an undo or redo)
  final Map<String, int> _opSeq = {};

  // Steps across ink, notes and photos that one Undo takes back together (moving a lasso
  // selection of ink and a photo): each step's seq maps to its bundle.
  int? _bundle;
  int _bundles = 0;
  final Map<int, int> _bundleOfSeq = {};

  int _nextSeq() {
    final q = ++_seq;
    if (_bundle != null) _bundleOfSeq[q] = _bundle!;
    return q;
  }

  /// Runs [body]; every step it makes is one Undo.
  Future<void> _together(Future<void> Function() body) async {
    final was = _bundle;
    if (was != null) return body(); // already inside one
    _bundle = ++_bundles;
    try {
      await body();
    } finally {
      _bundle = was;
    }
  }

  Future<String> _append(OpPayload payload, {int? group, String? label}) async {
    final op = NotebookOp(
      opId: newId('op'),
      pageId: page.pageId,
      seq: page.revision + 1,
      author: InkAuthor.student,
      payload: payload,
    );
    // The page changes before the first await inside apply; only the disk write is pending.
    final write = notebook.apply(op);
    if (group != null) _opGroup[op.opId] = group;
    _opSeq[op.opId] = _nextSeq();
    if (payload is! Undo && payload is! Redo) {
      _fresh = _seq;
      for (final (layer, _) in _sides) {
        layer.clearRedo(); // a new step ends what Redo could bring back
      }
    }
    final words = switch (payload) {
      Undo(:final targetOpId) || Redo(:final targetOpId) => _opLabel[targetOpId],
      _ => label ?? _labelOf(payload),
    };
    if (words != null) _opLabel[op.opId] = words;
    notifyListeners(); // repaint now, so quick taps each show at once
    _inflight.add(write);
    try {
      await write;
    } finally {
      _inflight.remove(write);
    }
    onStudentEdit?.call(page.revision, false);
    notifyListeners();
    return op.opId;
  }

  /// Called after every student operation and question region change (not
  /// after the AI's own ink), so the lesson player can stop a group that is
  /// playing. The tutor session sets it.
  void Function(int revision, bool questionChanged)? onStudentEdit;

  /// Commit a finished pen stroke (or highlighter mark when [highlight]). Points are already in
  /// page units and are stored exactly as written: smoothing happens only when drawing
  /// (stroke_outline.dart), so the tutor, text recognition and the Python replay see real ink.
  Future<void> commitStroke(List<InkPoint> points, {required String tool, bool highlight = false}) async {
    if (points.isEmpty) return;
    // Clamp to the page so a stroke that slides off the edge is kept, not refused.
    final clamped = [
      for (final p in points)
        p.moved(p.x.clamp(0, Tokens.pageWidth).toDouble(), p.y.clamp(0, Tokens.pageHeight).toDouble())
    ];
    await _append(AddStroke(Stroke(
      strokeId: newId('s'),
      layer: InkLayer.studentInk,
      tool: tool,
      // pen-2: smoothed variable-width outline (stroke_outline.dart); highlighter-1: even width,
      // translucent, drawn behind the ink and never read as handwriting.
      brushVersion: highlight ? 'highlighter-1' : 'pen-2',
      width: highlight ? highlightWidth : penWidth,
      color: highlight ? highlightHex : penHex,
      points: clamped,
    )));
  }

  /// Student strokes whose points pass within [radius] page units of [p].
  List<String> hitTest(double x, double y, {double radius = 10}) {
    final r2 = radius * radius;
    final hits = <String>[];
    for (final s in page.strokes.values) {
      if (s.layer != InkLayer.studentInk) continue;
      if (eraseHighlightOnly && !s.isHighlight) continue;
      final b = s.bounds;
      if (x < b.x0 - radius || x > b.x1 + radius || y < b.y0 - radius || y > b.y1 + radius) continue;
      for (final pt in s.points) {
        final dx = pt.x - x, dy = pt.y - y;
        if (dx * dx + dy * dy <= r2) {
          hits.add(s.strokeId);
          break;
        }
      }
    }
    return hits;
  }

  /// One erase operation per eraser gesture, so one Undo brings the whole gesture back.
  Future<void> eraseStrokes(Set<String> ids) async {
    final live = ids.where(page.strokes.containsKey).toList();
    if (live.isEmpty) return;
    await _append(EraseStrokes(live));
  }

  /// What a partial erase along [path] would leave of each student stroke it touches:
  /// stroke ID to surviving pieces (empty when the whole stroke goes). Used for the live
  /// preview and for the commit, so they always agree.
  Map<String, List<List<InkPoint>>> partialEraseResult(List<Offset> path, double radius, {Iterable<String>? only}) {
    final out = <String, List<List<InkPoint>>>{};
    for (final id in only ?? page.strokes.keys) {
      final s = page.strokes[id];
      if (s == null || s.layer != InkLayer.studentInk) continue;
      if (eraseHighlightOnly && !s.isHighlight) continue;
      final cut = PartialErase.cut(s.points, s.width, path, radius);
      if (cut != null) out[id] = cut;
    }
    return out;
  }

  /// Commits a partial erase gesture: strokes erased whole go in one erase op, strokes cut
  /// in two or more go in one split op each, and all of them form one undo group.
  Future<void> commitPartialErase(Map<String, List<List<InkPoint>>> result) async {
    if (result.isEmpty) return;
    final group = ++_groups;
    final gone = [
      for (final e in result.entries)
        if (e.value.isEmpty && page.strokes.containsKey(e.key)) e.key
    ];
    if (gone.isNotEmpty) await _append(EraseStrokes(gone), group: group);
    for (final e in result.entries) {
      final orig = page.strokes[e.key];
      if (e.value.isEmpty || orig == null) continue;
      await _append(
          SplitStroke(orig.strokeId, [
            for (final piece in e.value)
              Stroke(
                strokeId: newId('s'),
                layer: orig.layer,
                tool: orig.tool,
                brushVersion: orig.brushVersion,
                width: orig.width,
                color: orig.color,
                points: piece,
                parentStrokeIds: [orig.strokeId],
              ),
          ]),
          group: group);
    }
  }

  bool get canUndo => page.undoCandidate(InkAuthor.student) != null || _sides.any((s) => s.$1.undoSeq != null);
  bool get canRedo => _inkRedo != null || _sides.any((s) => s.$1.redoSeq != null);

  /// What sits beside the ink, each with the word its Undo note uses.
  List<(ItemLayer<Object>, String)> get _sides => [(text, 'Typing'), (photos, 'Photo')];

  /// The ink Redo would bring back, unless a newer step (such as typing) came after it.
  String? get _inkRedo {
    final t = page.redoCandidate(InkAuthor.student);
    return t == null || (_opSeq[t] ?? 0) < _fresh ? null : t;
  }

  /// The layer whose step Undo takes back, when it is newer than the ink it would otherwise
  /// undo; null to undo ink.
  (ItemLayer<Object>, String)? get _undoSide => _newest(page.undoCandidate(InkAuthor.student), (l) => l.undoSeq);

  /// The layer whose step Redo brings back, when it was undone after the ink; null for ink.
  (ItemLayer<Object>, String)? get _redoSide => _newest(_inkRedo, (l) => l.redoSeq);

  (ItemLayer<Object>, String)? _newest(String? inkOp, int? Function(ItemLayer<Object>) seqOf) {
    var best = inkOp == null ? 0 : (_opSeq[inkOp] ?? 0);
    (ItemLayer<Object>, String)? pick;
    for (final side in _sides) {
      final q = seqOf(side.$1);
      if (q != null && q > best) {
        best = q;
        pick = side;
      }
    }
    return pick;
  }

  Future<void> _sideStep(Future<void> Function(int seq) step) async {
    _fresh = _nextSeq();
    await step(_seq);
    onStudentEdit?.call(page.revision, false);
    notifyListeners();
  }

  /// Adds, changes or (with empty text) removes a typed note. One undo step.
  Future<void> putText(TextBox box) => _sideStep((seq) => text.put(box, seq));

  Future<void> removeText(String id) => _sideStep((seq) => text.remove(id, seq));

  /// Saves a photo that was moved, resized or cropped. One undo step.
  Future<void> putPhoto(PagePhoto photo) => _sideStep((seq) => photos.putItem(photo, seq));

  Future<void> removePhoto(String id) => _sideStep((seq) => photos.remove(id, seq));

  /// The note a two-finger tap shows before undoing: "Undo Erase", or "Nothing to undo".
  String get undoNote {
    final side = _undoSide;
    if (side != null) return 'Undo ${side.$2}';
    final t = page.undoCandidate(InkAuthor.student);
    if (t == null) return 'Nothing to undo';
    final words = _opLabel[t];
    return words == null ? 'Undo' : 'Undo $words';
  }

  /// The note a three-finger tap shows before redoing: "Redo Move", or "Nothing to redo".
  String get redoNote {
    final side = _redoSide;
    if (side != null) return 'Redo ${side.$2}';
    final t = _inkRedo;
    if (t == null) return 'Nothing to redo';
    final words = _opLabel[t];
    return words == null ? 'Redo' : 'Redo $words';
  }

  int? get _undoSeqNext {
    final side = _undoSide;
    if (side != null) return side.$1.undoSeq;
    final t = page.undoCandidate(InkAuthor.student);
    return t == null ? null : _opSeq[t];
  }

  int? get _redoSeqNext {
    final side = _redoSide;
    if (side != null) return side.$1.redoSeq;
    final t = _inkRedo;
    return t == null ? null : _opSeq[t];
  }

  Future<void> undo() => _stepBundle(() => _undoSeqNext, _undoOne);

  Future<void> redo() => _stepBundle(() => _redoSeqNext, _redoOne);

  /// Takes one step, and the rest of its bundle with it.
  Future<void> _stepBundle(int? Function() next, Future<void> Function() one) async {
    final b = _bundleOfSeq[next()];
    final was = _bundle;
    _bundle = b;
    try {
      await one();
      while (b != null && _bundleOfSeq[next()] == b) {
        await one();
      }
    } finally {
      _bundle = was;
    }
  }

  Future<void> _undoOne() async {
    final side = _undoSide;
    if (side != null) {
      await side.$1.undo(_nextSeq());
      notifyListeners();
      return;
    }
    var t = page.undoCandidate(InkAuthor.student);
    final g = t == null ? null : _opGroup[t];
    while (t != null) {
      await _append(Undo(t), group: g);
      t = page.undoCandidate(InkAuthor.student);
      if (g == null || t == null || _opGroup[t] != g) break;
    }
  }

  Future<void> _redoOne() async {
    final side = _redoSide;
    if (side != null) {
      await side.$1.redo(_nextSeq());
      notifyListeners();
      return;
    }
    var t = _inkRedo;
    final g = t == null ? null : _opGroup[t];
    while (t != null) {
      await _append(Redo(t), group: g);
      t = page.redoCandidate(InkAuthor.student);
      if (g == null || t == null || _opGroup[t] != g) break;
    }
  }

  /// Saved custom colours, shared by every page and notebook (the library sets this).
  CustomColours colours = CustomColours.memory();

  /// Notebook settings shared by every page and notebook (the library sets this).
  NotebookPrefs prefs = NotebookPrefs.memory();

  /// Pen choices: a preset colour (or a custom one, which wins while set), one of three quick
  /// sizes, and the width the slider fine-tunes.
  int penColor = 0;
  String? penCustom;
  String get penHex => penCustom ?? Tokens.penColorHex[penColor];
  String get penColorName =>
      penCustom == null ? Tokens.penColorNames[penColor] : 'Custom ${ColourField.describe(penCustom!)}';
  int penSize = 1;
  final List<double> _penWidths = [...Tokens.penWidths];
  double get penWidth => _penWidths[penSize];
  List<double> get penWidths => List.unmodifiable(_penWidths);

  /// Pen draw-and-hold turns lines and shapes clean (pen options switch; on by default).
  bool snapShapes = true;

  void setSnapShapes(bool on) {
    snapShapes = on;
    notifyListeners();
  }

  /// Highlighter choices, as for the pen. Holding still straightens the mark.
  int highlightColor = 0;
  String? highlightCustom;
  String get highlightHex => highlightCustom ?? Tokens.highlightColorHex[highlightColor];
  String get highlightColorName => highlightCustom == null
      ? Tokens.highlightColorNames[highlightColor]
      : 'Custom ${ColourField.describe(highlightCustom!)}';
  int highlightSize = 1;
  final List<double> _highlightWidths = [...Tokens.highlightWidths];
  double get highlightWidth => _highlightWidths[highlightSize];
  List<double> get highlightWidths => List.unmodifiable(_highlightWidths);

  EraserMode eraserMode = EraserMode.partial;
  int eraserSize = 1;
  final List<double> _eraserRadii = [...Tokens.eraserRadii];
  double get eraserRadius => _eraserRadii[eraserSize];
  List<double> get eraserRadii => List.unmodifiable(_eraserRadii);
  bool eraseHighlightOnly = false;

  /// The tool whose options popover is open, if any. Tapping the active pen, highlighter,
  /// or eraser again opens it; any other tap or a pen-down on the page closes it.
  Tool? optionsFor;

  void tapTool(Tool t) {
    if (t == tool && _hasOptions(t)) {
      optionsFor = optionsFor == t ? null : t;
      notifyListeners();
      return;
    }
    // With one tool's options open, switching tools shows the new tool's options instead
    // (one popover at a time). Tools without options close them.
    final keepOpen = optionsFor != null;
    setTool(t);
    optionsFor = keepOpen && _hasOptions(t) ? t : null;
    notifyListeners();
  }

  static bool _hasOptions(Tool t) => t == Tool.pen || t == Tool.highlighter || t == Tool.eraser || t == Tool.lasso;

  /// The lasso picks by a drawn loop (freeform) or by a dragged rectangle.
  bool lassoBoxed = false;

  void setLassoBoxed(bool boxed) {
    lassoBoxed = boxed;
    notifyListeners();
  }

  void closeOptions() {
    if (optionsFor == null) return;
    optionsFor = null;
    notifyListeners();
  }

  void setPenColor(int i) {
    penColor = i;
    penCustom = null;
    notifyListeners();
  }

  /// Draws with [hex], a colour from the picker or a saved custom swatch.
  void setPenCustom(String hex) {
    penCustom = hex.toUpperCase();
    notifyListeners();
  }

  void setHighlightCustom(String hex) {
    highlightCustom = hex.toUpperCase();
    notifyListeners();
  }

  void setPenSize(int i) {
    penSize = i;
    notifyListeners();
  }

  /// The slider fine-tunes the width of the quick size in use; the other two keep theirs.
  void setPenWidth(double w) {
    _penWidths[penSize] = w.clamp(Tokens.penMinWidth, Tokens.penMaxWidth).toDouble();
    notifyListeners();
  }

  void setHighlightColor(int i) {
    highlightColor = i;
    highlightCustom = null;
    notifyListeners();
  }

  void setHighlightSize(int i) {
    highlightSize = i;
    notifyListeners();
  }

  /// The slider fine-tunes the width of the quick size in use; the other two keep theirs.
  void setHighlightWidth(double w) {
    _highlightWidths[highlightSize] = w.clamp(Tokens.highlightMinWidth, Tokens.highlightMaxWidth).toDouble();
    notifyListeners();
  }

  /// The pen or highlighter set-up in use (the highlighter's while it is the tool, else the
  /// pen's), as the favourites row saves it.
  PenFavourite get currentSetup => tool == Tool.highlighter
      ? PenFavourite(highlight: true, hex: highlightHex.toUpperCase(), width: highlightWidth)
      : PenFavourite(highlight: false, hex: penHex.toUpperCase(), width: penWidth);

  /// Whether [f] is what the pen or highlighter is drawing with now.
  bool isCurrentSetup(PenFavourite f) =>
      (f.highlight ? tool == Tool.highlighter : tool == Tool.pen) && currentSetup.matches(f);

  /// Draws with a saved set-up: picks its tool and colour, and the quick size nearest its
  /// width, set to that width. Open options follow to the favourite's tool.
  void useFavourite(PenFavourite f) {
    final presets = f.highlight ? Tokens.highlightColorHex : Tokens.penColorHex;
    final preset = presets.indexWhere((h) => h.toUpperCase() == f.hex);
    final widths = f.highlight ? _highlightWidths : _penWidths;
    var size = 0;
    for (var i = 1; i < widths.length; i++) {
      if ((widths[i] - f.width).abs() < (widths[size] - f.width).abs()) size = i;
    }
    if (f.highlight) {
      highlightColor = preset < 0 ? highlightColor : preset;
      highlightCustom = preset < 0 ? f.hex : null;
      highlightSize = size;
      _highlightWidths[size] = f.width.clamp(Tokens.highlightMinWidth, Tokens.highlightMaxWidth).toDouble();
    } else {
      penColor = preset < 0 ? penColor : preset;
      penCustom = preset < 0 ? f.hex : null;
      penSize = size;
      _penWidths[size] = f.width.clamp(Tokens.penMinWidth, Tokens.penMaxWidth).toDouble();
    }
    final t = f.highlight ? Tool.highlighter : Tool.pen;
    final keepOpen = optionsFor != null;
    setTool(t);
    if (keepOpen) optionsFor = t;
    notifyListeners();
  }

  void setEraserMode(EraserMode m) {
    eraserMode = m;
    notifyListeners();
  }

  void setEraserSize(int i) {
    eraserSize = i;
    notifyListeners();
  }

  /// The slider fine-tunes the radius of the quick size in use; the other two keep theirs.
  void setEraserRadius(double r) {
    _eraserRadii[eraserSize] = r.clamp(Tokens.eraserMinRadius, Tokens.eraserMaxRadius).toDouble();
    notifyListeners();
  }

  void setEraseHighlightOnly(bool v) {
    eraseHighlightOnly = v;
    notifyListeners();
  }

  /// Where a search found the words on this page (page units), marked until the next touch.
  Rect? found;

  void showFound(Rect? box) {
    if (found == box) return;
    found = box;
    notifyListeners();
  }

  /// Zoom writing: whether the magnified pane is open (the same on every page), and where
  /// its box sits on this page (page units). The pane sets the box's size from its own.
  bool stripOpen = false;
  Offset stripAt = const Offset(ZoomStrip.margin, 96);
  Size stripSize = const Size(400, 80);
  Rect get stripRect => stripAt & stripSize;

  /// Opens or closes the pane; [at] puts the box there (top-left, page units) on opening.
  void setStripOpen(bool open, {Offset? at}) {
    if (open && at != null) stripAt = ZoomStrip.clampAt(at, stripSize);
    if (stripOpen == open && at == null) return;
    stripOpen = open;
    notifyListeners();
  }

  void moveStripTo(Offset at) {
    final next = ZoomStrip.clampAt(at, stripSize);
    if (next == stripAt) return;
    stripAt = next;
    notifyListeners();
  }

  void setStripSize(Size size) {
    if (size == stripSize) return;
    stripSize = size;
    stripAt = ZoomStrip.clampAt(stripAt, size);
    notifyListeners();
  }

  void stepStrip(int direction) => moveStripTo(ZoomStrip.step(stripAt, stripSize, direction));
  void stripNewLine() => moveStripTo(ZoomStrip.newLine(stripAt, stripSize));

  /// Copies active tool & brush preferences from [other] without altering page ink.
  void copyToolSettingsFrom(NotebookController other) {
    tool = other.tool;
    previousTool = other.previousTool;
    fingerDraws = other.fingerDraws;
    colours = other.colours;
    prefs = other.prefs;
    penColor = other.penColor;
    penCustom = other.penCustom;
    penSize = other.penSize;
    _penWidths.setAll(0, other._penWidths);
    snapShapes = other.snapShapes;
    highlightColor = other.highlightColor;
    highlightCustom = other.highlightCustom;
    highlightSize = other.highlightSize;
    _highlightWidths.setAll(0, other._highlightWidths);
    eraserMode = other.eraserMode;
    eraserSize = other.eraserSize;
    _eraserRadii.setAll(0, other._eraserRadii);
    eraseHighlightOnly = other.eraseHighlightOnly;
    lassoBoxed = other.lassoBoxed;
    showLines = other.showLines;
    showTutorInk = other.showTutorInk;
    stripOpen = other.stripOpen;
    stripSize = other.stripSize;
    notifyListeners();
  }

  /// Student strokes picked by the lasso. Strokes removed since (by undo, erase) drop out.
  Set<String> get selection => {
        for (final id in _selection)
          if (page.strokes[id]?.layer == InkLayer.studentInk) id,
      };
  Set<String> _selection = {};

  Iterable<Stroke> get selectedStrokes => [for (final id in selection) page.strokes[id]!];

  /// Typed notes and photos the lasso took along with the ink (they move, resize, copy and
  /// delete with it). A photo picked on its own is [selectedPhoto] instead.
  List<TextBox> get selectedTexts => [
        for (final b in text.boxes)
          if (_texts.contains(b.id)) b
      ];
  List<PagePhoto> get selectedPhotos => [
        for (final ph in photos.photos)
          if (_photos.contains(ph.id)) ph
      ];
  Set<String> _texts = {}, _photos = {};

  /// Whether the lasso has picked anything that moves as a group.
  /// The tools in the toolbar: the student's order, without the ones they hid.
  List<Tool> get shownTools => [
        for (final name in prefs.toolOrder)
          if (!prefs.hiddenTools.contains(name)) Tool.values.byName(name)
      ];

  bool get hasSelection => selection.isNotEmpty || selectedTexts.isNotEmpty || selectedPhotos.isNotEmpty;

  /// Whether notes or photos ride with the ink (which then cannot be turned).
  bool get selectionHasItems => selectedTexts.isNotEmpty || selectedPhotos.isNotEmpty;

  /// The area the selection covers (page units): its ink's points, its notes and photos.
  Rect? get selectionBounds {
    Rect? r = Lasso.pointBounds(selectedStrokes);
    for (final b in selectedTexts) {
      final tr = TextBoxes.rectOf(b);
      r = r == null ? tr : r.expandToInclude(tr);
    }
    for (final ph in selectedPhotos) {
      r = r == null ? ph.frame : r.expandToInclude(ph.frame);
    }
    return r;
  }

  void select(Set<String> ids, {Set<String> texts = const {}, Set<String> photoIds = const {}}) {
    _selection = Set.of(ids);
    _texts = Set.of(texts);
    _photos = Set.of(photoIds);
    selectedPhoto = null;
    croppingPhoto = false;
    notifyListeners();
  }

  void clearSelection() {
    if (_selection.isEmpty && _texts.isEmpty && _photos.isEmpty && selectedPhoto == null) return;
    _selection = {};
    _texts = {};
    _photos = {};
    selectedPhoto = null;
    croppingPhoto = false;
    notifyListeners();
  }

  /// The photo the lasso has picked (a tap on it), if any, and whether its edges are being
  /// cropped rather than its corners resizing it.
  String? selectedPhoto;
  bool croppingPhoto = false;

  void selectPhoto(String? id) {
    _selection = {};
    _texts = {};
    _photos = {};
    selectedPhoto = id;
    croppingPhoto = false;
    notifyListeners();
  }

  void setCropping(bool on) {
    if (selectedPhoto == null || croppingPhoto == on) return;
    croppingPhoto = on;
    notifyListeners();
  }

  /// Puts the picture in [bytes] on the page, as large as fits in [area] (page units; the
  /// part of the page in view), and picks it with the lasso so it can be moved straight away.
  Future<PagePhoto> insertPhoto(Uint8List bytes, {Rect? area}) async {
    final img = await PhotoLayer.decode(bytes);
    const page = Rect.fromLTWH(0, 0, Tokens.pageWidth, Tokens.pageHeight);
    final room = area?.intersect(page);
    final frame =
        PhotoGeometry.place(img.width.toDouble(), img.height.toDouble(), room == null || room.isEmpty ? page : room);
    final photo = PagePhoto(id: newId('ph'), frame: frame);
    await _sideStep((seq) => photos.add(photo, bytes, seq, image: img));
    setTool(Tool.lasso);
    selectPhoto(photo.id);
    return photo;
  }

  /// Locks or unlocks the picked photo. One undo step.
  Future<void> setPhotoLocked(bool locked) async {
    final id = selectedPhoto;
    final photo = id == null ? null : photos.byId(id);
    if (photo == null || photo.locked == locked) return;
    croppingPhoto = false;
    await putPhoto(photo.copyWith(locked: locked));
  }

  Future<void> deleteSelectedPhoto() async {
    final id = selectedPhoto;
    if (id == null) return;
    selectedPhoto = null;
    croppingPhoto = false;
    notifyListeners(); // the handles go at once, before the save
    await removePhoto(id);
  }

  /// Moves the selection by [delta] page units, kept inside the page. One undo step.
  Future<void> moveSelection(Offset delta) async {
    final ids = selection.toList();
    final pts = selectionBounds;
    if (pts == null) return;
    final d = Lasso.clampMove(pts, delta, Tokens.pageWidth, Tokens.pageHeight);
    if (d.distance < 0.01) return;
    await _transformItems(Lasso.translate(d), () async {
      if (ids.isNotEmpty) await _append(TransformStrokes(ids, Lasso.translate(d)));
    });
  }

  /// Runs [ink] and moves the notes and photos riding with it by [m] (a move or a resize),
  /// all as one Undo.
  Future<void> _transformItems(List<double> m, Future<void> Function() ink) async {
    final texts = selectedTexts, pics = selectedPhotos;
    if (texts.isEmpty && pics.isEmpty) return ink();
    await _together(() async {
      await ink();
      for (final b in texts) {
        await putText(b.copyWith(at: Lasso.mapPoint(m, b.at)));
      }
      for (final ph in pics) {
        await putPhoto(ph.copyWith(frame: Lasso.mapFrame(m, ph.frame)));
      }
    });
  }

  /// Turns the selection by [angle] radians about [anchor]; nothing happens if any ink would
  /// leave the page. One undo step.
  Future<void> rotateSelection(Offset anchor, double angle) async {
    final ids = selection.toList();
    if (ids.isEmpty || angle.abs() < 0.001) return;
    final m = Lasso.rotateAbout(anchor, angle);
    if (!Lasso.fitsPage(selectedStrokes, m, Tokens.pageWidth, Tokens.pageHeight)) return;
    await _append(TransformStrokes(ids, m), label: 'Rotate');
  }

  /// The selection as two fingers are moving it (page matrix), shown until they lift.
  List<double>? get pinchMatrix => _pinchMatrix;
  List<double>? _pinchMatrix;

  /// Counts finished two-finger moves; [lastPinch] is the newest one's matrix, so a page can
  /// move what it draws around the selection with it.
  int pinchCount = 0;
  List<double>? lastPinch;

  /// Shows the selection moved by [m] while two fingers hold it; null hides the preview.
  void previewPinch(List<double>? m) {
    if (_pinchMatrix == m) return;
    _pinchMatrix = m;
    notifyListeners();
  }

  /// Whether every stroke of the selection stays on the page under [m].
  bool selectionFits(List<double> m) => Lasso.fitsPage(selectedStrokes, m, Tokens.pageWidth, Tokens.pageHeight);

  /// Moves, turns and scales the selection by [m] (two fingers on it), notes and photos
  /// riding along. Nothing happens if any ink would leave the page. One undo step.
  Future<void> transformSelection(List<double> m) async {
    _pinchMatrix = null;
    final ids = selection.toList();
    final still = (m[0] - 1).abs() < 0.002 && m[1].abs() < 0.002 && m[4].abs() < 0.3 && m[5].abs() < 0.3;
    if (!hasSelection || still || !selectionFits(m)) {
      notifyListeners();
      return;
    }
    lastPinch = m;
    pinchCount++;
    await _transformItems(m, () async {
      if (ids.isNotEmpty) await _append(TransformStrokes(ids, m), label: 'Transform');
    });
    notifyListeners();
  }

  /// Scales the selection about [anchor], kept inside the page. One undo step.
  Future<void> scaleSelection(Offset anchor, double scale) async {
    final ids = selection.toList();
    final pts = selectionBounds;
    if (pts == null) return;
    final s = Lasso.clampScale(pts, anchor, scale, Tokens.pageWidth, Tokens.pageHeight);
    if ((s - 1).abs() < 0.005) return;
    final m = Lasso.scaleAbout(anchor, s);
    await _transformItems(m, () async {
      if (ids.isNotEmpty) await _append(TransformStrokes(ids, m), label: 'Resize');
    });
  }

  /// Copies the selection, then deletes it.
  Future<void> cutSelection() async {
    if (await copySelection()) await deleteSelection();
  }

  Future<void> deleteSelection() async {
    final ids = selection.toList();
    final texts = selectedTexts, pics = selectedPhotos;
    if (ids.isEmpty && texts.isEmpty && pics.isEmpty) return;
    _selection = {};
    _texts = {};
    _photos = {};
    await _together(() async {
      if (ids.isNotEmpty) await _append(EraseStrokes(ids), label: 'Delete');
      for (final b in texts) {
        await removeText(b.id);
      }
      for (final ph in pics) {
        await removePhoto(ph.id);
      }
    });
  }

  /// Copies the selection a little down and right; the copies become the selection.
  Future<void> duplicateSelection() => _together(_duplicate);

  Future<void> _duplicate() async {
    final strokes = selectedStrokes.toList();
    final texts = selectedTexts, pics = selectedPhotos;
    final pts = selectionBounds;
    if (pts == null) return;
    final d = Lasso.clampMove(pts, const Offset(24, 24), Tokens.pageWidth, Tokens.pageHeight);
    final group = ++_groups;
    final copies = <String>{}, textCopies = <String>{}, photoCopies = <String>{};
    await _copyRiders(texts, [for (final ph in pics) await _photoBytes(ph)], d, textCopies, photoCopies);
    for (final s in strokes) {
      final id = newId('s');
      copies.add(id);
      await _append(
          AddStroke(Stroke(
            strokeId: id,
            layer: s.layer,
            tool: s.tool,
            brushVersion: s.brushVersion,
            width: s.width,
            color: s.color,
            points: [for (final p in s.points) p.moved(p.x + d.dx, p.y + d.dy)],
          )),
          group: group,
          label: 'Duplicate');
    }
    select(copies, texts: textCopies, photoIds: photoCopies);
  }

  /// New copies of [texts] and [pics], moved by [d]; their ids go in [textIds] and [photoIds].
  Future<void> _copyRiders(
      List<TextBox> texts, List<CopiedPhoto?> pics, Offset d, Set<String> textIds, Set<String> photoIds) async {
    for (final b in texts) {
      final id = newId('t');
      textIds.add(id);
      await putText(TextBox(id: id, at: b.at + d, text: b.text, width: b.width, size: b.size, color: b.color));
    }
    for (final cp in pics) {
      if (cp == null) continue;
      final ph = PagePhoto(id: newId('ph'), frame: cp.photo.frame.shift(d), crop: cp.photo.crop, ext: cp.photo.ext);
      photoIds.add(ph.id);
      await _sideStep((seq) => photos.add(ph, cp.bytes, seq));
    }
  }

  /// A photo's picture, to copy: its file, or for a page kept in memory its image as PNG.
  Future<CopiedPhoto?> _photoBytes(PagePhoto photo) async {
    final f = photos.pictureFile(photo);
    if (f != null && await f.exists()) return CopiedPhoto(photo, await f.readAsBytes());
    final png = await photos.image(photo.id)?.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) return null;
    return CopiedPhoto(
        PagePhoto(id: photo.id, frame: photo.frame, crop: photo.crop, ext: 'png'), png.buffer.asUint8List());
  }

  /// Where Copy puts things: the app's one clipboard, unless a test gives its own.
  NotebookClipboard clipboard = NotebookClipboard.instance;

  /// Copies what the lasso has picked (the ink, or the photo). False when nothing is picked.
  Future<bool> copySelection() async {
    final id = selectedPhoto;
    final photo = id == null ? null : photos.byId(id);
    if (photo != null) {
      final cp = await _photoBytes(photo);
      if (cp == null) return false;
      clipboard.put(cp);
      return true;
    }
    final strokes = selectedStrokes.toList();
    final texts = selectedTexts;
    final pics = [
      for (final ph in selectedPhotos)
        if (await _photoBytes(ph) case final cp?) cp
    ];
    final b = selectionBounds;
    if (b == null) return false;
    clipboard.put(CopiedInk(strokes, b, texts: texts, photos: pics));
    return true;
  }

  bool get canPaste => !clipboard.isEmpty;

  /// Pastes the clipboard centred on [at] (page units) and kept on the page; the lasso picks
  /// what was pasted so it can be moved straight away. One undo step.
  Future<bool> paste(Offset at) async {
    var done = false;
    await _together(() async => done = await _paste(at));
    return done;
  }

  Future<bool> _paste(Offset at) async {
    final clip = clipboard.clip;
    switch (clip) {
      case null:
        return false;
      case CopiedInk():
        final to = NotebookClipboard.placeAt(clip.bounds, at, Tokens.pageWidth, Tokens.pageHeight);
        final d = to.topLeft - clip.bounds.topLeft;
        final group = ++_groups;
        final copies = <String>{}, textCopies = <String>{}, photoCopies = <String>{};
        await _copyRiders(clip.texts, clip.photos, d, textCopies, photoCopies);
        for (final s in clip.strokes) {
          final id = newId('s');
          copies.add(id);
          await _append(
              AddStroke(Stroke(
                strokeId: id,
                layer: InkLayer.studentInk,
                tool: s.tool,
                brushVersion: s.brushVersion,
                width: s.width,
                color: s.color,
                points: [for (final p in s.points) p.moved(p.x + d.dx, p.y + d.dy)],
              )),
              group: group,
              label: 'Paste');
        }
        setTool(Tool.lasso);
        select(copies, texts: textCopies, photoIds: photoCopies);
      case CopiedPhoto():
        final frame = NotebookClipboard.placeAt(clip.photo.frame, at, Tokens.pageWidth, Tokens.pageHeight);
        final photo = PagePhoto(id: newId('ph'), frame: frame, crop: clip.photo.crop, ext: clip.photo.ext);
        await _sideStep((seq) => photos.add(photo, clip.bytes, seq));
        setTool(Tool.lasso);
        selectPhoto(photo.id);
    }
    return true;
  }

  /// Copies [strokes] (another page's student ink) onto this page as they are, as one undo
  /// step. Used to duplicate a page.
  Future<void> copyInk(Iterable<Stroke> strokes) async {
    final group = ++_groups;
    for (final s in strokes) {
      if (s.layer != InkLayer.studentInk) continue;
      await _append(
          AddStroke(Stroke(
            strokeId: newId('s'),
            layer: s.layer,
            tool: s.tool,
            brushVersion: s.brushVersion,
            width: s.width,
            color: s.color,
            points: s.points,
          )),
          group: group,
          label: 'Duplicate Page');
    }
  }

  /// Copies this page's worksheet background, if it has one, to [other].
  Future<void> copyBackgroundTo(NotebookController other) async {
    final f = _bgFile;
    if (f == null || !await f.exists()) return;
    await other.setBackgroundPng(await f.readAsBytes());
  }

  /// Whether everything selected is highlighter (so recolouring offers highlighter colours).
  bool get selectionIsHighlight => selection.isNotEmpty && selectedStrokes.every((s) => s.isHighlight);

  /// Recolours the selection (one split per stroke, keeping lineage). One undo step. A pen
  /// colour changes the ink and leaves highlighter marks as they are; when only highlighter
  /// is selected, [hex] is a highlighter colour and changes the marks.
  Future<void> recolorSelection(String hex) => _restyleSelection(hex: hex, label: 'Colour Change');

  /// Sets the selection's tip width to quick size [size] (Fine, Medium, Bold): pen widths for
  /// ink, highlighter widths when only highlighter is selected. One undo step.
  Future<void> setSelectionWidth(int size) {
    final w = (selectionIsHighlight ? Tokens.highlightWidths : Tokens.penWidths)[size];
    return _restyleSelection(width: w, label: 'Width Change');
  }

  /// The quick size every selected stroke has, or null when they differ or none matches.
  int? get selectionWidthSize {
    final widths = selectionIsHighlight ? Tokens.highlightWidths : Tokens.penWidths;
    int? size;
    for (final s in selectedStrokes) {
      if (s.isHighlight != selectionIsHighlight) continue;
      final i = widths.indexWhere((w) => (w - s.width).abs() < 0.05);
      if (i < 0 || (size != null && size != i)) return null;
      size = i;
    }
    return size;
  }

  /// Redraws one stroke through new [points] (a snapped line or shape edited by its ends or
  /// corners), keeping its colour, width and lineage. One undo step; it stays selected.
  Future<void> reshapeStroke(String id, List<InkPoint> points) async {
    final s = page.strokes[id];
    if (s == null || points.length < 2) return;
    final nid = newId('s');
    await _append(
        SplitStroke(id, [
          Stroke(
            strokeId: nid,
            layer: s.layer,
            tool: s.tool,
            brushVersion: s.brushVersion,
            width: s.width,
            color: s.color,
            points: points,
            parentStrokeIds: [id],
          ),
        ]),
        label: 'Edit Shape');
    select({nid});
  }

  Future<void> _restyleSelection({String? hex, double? width, required String label}) async {
    final highlights = selectionIsHighlight;
    final strokes = [
      for (final s in selectedStrokes)
        if (s.isHighlight == highlights && ((hex != null && s.color != hex) || (width != null && s.width != width))) s
    ];
    if (strokes.isEmpty) return;
    final group = ++_groups;
    final next = Set.of(selection);
    for (final s in strokes) {
      final id = newId('s');
      await _append(
          SplitStroke(s.strokeId, [
            Stroke(
              strokeId: id,
              layer: s.layer,
              tool: s.tool,
              brushVersion: s.brushVersion,
              width: width ?? s.width,
              color: hex ?? s.color,
              points: s.points,
              parentStrokeIds: [s.strokeId],
            ),
          ]),
          group: group,
          label: label);
      next
        ..remove(s.strokeId)
        ..add(id);
    }
    select(next);
  }

  /// Makes the selected ink the question region that Mark reads.
  Future<void> setQuestionFromSelection() async {
    final b = Lasso.inkBounds(selectedStrokes);
    if (b == null) return;
    double cx(double v) => v.clamp(0.0, Tokens.pageWidth).toDouble();
    double cy(double v) => v.clamp(0.0, Tokens.pageHeight).toDouble();
    await setQuestionRegion(Region(cx(b.left - 6), cy(b.top - 6), cx(b.right + 6), cy(b.bottom + 6)));
    clearSelection();
  }

  /// The tool before the current one, for the Pencil's "switch to previous" double tap.
  Tool previousTool = Tool.pen;

  void setTool(Tool t) {
    if (t == tool) return;
    if (t != Tool.lasso) {
      _selection = {};
      selectedPhoto = null;
      croppingPhoto = false;
    }
    previousTool = tool;
    tool = t;
    notifyListeners();
  }

  /// Apple Pencil double tap, following the user's iPad setting.
  void pencilDoubleTap(PencilTapAction action) {
    switch (action) {
      case PencilTapAction.switchEraser:
        final keepOpen = optionsFor != null;
        setTool(tool == Tool.eraser ? (previousTool == Tool.eraser ? Tool.pen : previousTool) : Tool.eraser);
        optionsFor = keepOpen && _hasOptions(tool) ? tool : null;
      case PencilTapAction.switchPrevious:
        final keepOpen = optionsFor != null;
        setTool(previousTool);
        optionsFor = keepOpen && _hasOptions(tool) ? tool : null;
      case PencilTapAction.showColorPalette:
        // Opens (or closes) the options of the tool in hand. The lasso and text have none.
        if (tool == Tool.lasso || tool == Tool.text) break;
        optionsFor = optionsFor == tool ? null : tool;
      case PencilTapAction.ignore:
        return;
    }
    notifyListeners();
  }

  /// A new region gets a new object ID; line objects do not change (D10).
  Future<void> setQuestionRegion(Region? r) async {
    if (r == null) {
      await notebook.clearQuestionRegion();
    } else {
      await notebook.setQuestionRegion(r.bounds);
    }
    onStudentEdit?.call(page.revision, true);
    notifyListeners();
  }

  void toggleLines() {
    showLines = !showLines;
    notifyListeners();
  }

  void toggleTutorInk() {
    showTutorInk = !showTutorInk;
    notifyListeners();
  }

  /// Closes the page once every pending write has finished, so leaving a page right after a
  /// stroke never cuts its write short.
  Future<void> close() async {
    while (_inflight.isNotEmpty) {
      await Future.wait(List.of(_inflight)).catchError((Object _) => const <void>[]);
    }
    await notebook.close();
  }

  @override
  void dispose() {
    backgroundImage?.dispose();
    backgroundImage = null;
    stage.removeListener(notifyListeners);
    stage.dispose();
    photos.dispose();
    super.dispose();
  }
}
