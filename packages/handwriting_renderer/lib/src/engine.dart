import 'package:universal_ink/universal_ink.dart';

import 'glyphs.dart';
import 'layout.dart';
import 'templates.dart';
import 'timeline.dart';

/// Brush recorded on every AI teaching stroke.
class AiPen {
  AiPen._();
  static const String tool = 'generated';
  static const String brushVersion = 'ai-pen-1';
  static const String color = '#3634A3'; // Tokens.tutorInk
  static const double width = 2.5;
}

/// The AI writing and layout engine (C05, ARCHITECTURE 4.5).
///
/// Invariants (chapter 24):
/// * a card is laid out inside its region, below what is already written
///   there, and never draws outside it;
/// * the same text, template, params and region give the same strokes;
/// * ink and cursor come from one clock ([PenTimeline.at]);
/// * [commit] writes `ai_teaching` strokes only, authored by the AI, so the
///   operation log would refuse any attempt to touch student ink;
/// * a character with no glyph makes the card typeset, and a typeset card
///   commits nothing.
class AiWritingEngine {
  AiWritingEngine({GlyphAtlas? atlas, double padding = 8, double minCap = 12})
      : text = TextLayout(atlas: atlas, padding: padding, minCap: minCap) {
    templates = Templates(text);
  }

  final TextLayout text;
  late final Templates templates;

  /// Largest cap height for an EQUATION card, in page units.
  static const double equationCap = 28;

  /// Largest cap height for a WRITE card (a concept note), in page units.
  static const double noteCap = 18;

  /// Lays out the rendered text of a WRITE or EQUATION card in [region],
  /// starting at [top] (default: the region's top). Throws [LayoutError].
  LaidOutCard layoutCard(String actionType, String renderedText, Bounds region, {double? top, double? maxCap}) {
    final cap = maxCap ?? (actionType == 'EQUATION' ? equationCap : noteCap);
    return text.layout(
      renderedText,
      region: region,
      top: top,
      maxCap: cap,
      minCapOverride: cap < text.minCap ? cap : null,
    );
  }

  /// Lays out a DRAW card's [template] with the card's [params] in [region].
  /// [caption] is the card's rendered pack text. Throws [LayoutError].
  LaidOutCard layoutTemplate(String template, Map<String, Object?> params, Bounds region,
          {required String caption, double? top, double? targetCapHeight}) =>
      templates.layout(template, params, region: region, top: top, targetCapHeight: targetCapHeight, caption: caption);

  /// The playback clock for [card] over [durationMs].
  PenTimeline play(LaidOutCard card, {required int durationMs}) => PenTimeline(card, durationMs: durationMs);

  /// One `add_stroke` operation per stroke of [card], on the `ai_teaching`
  /// layer, with seqs from [nextSeq]. [newId] gives fresh IDs (the client owns
  /// every ID); it is called with `op` or `s`. Point times are the pen's times
  /// from [timeline] (or a fresh one over [durationMs]) plus [startMs].
  List<NotebookOp> commit(
    LaidOutCard card, {
    required String pageId,
    required int nextSeq,
    required String Function(String prefix) newId,
    PenTimeline? timeline,
    int durationMs = 0,
    int startMs = 0,
    double strokeWidth = AiPen.width,
  }) {
    if (!card.isInk) return const [];
    final times = (timeline ?? PenTimeline(card, durationMs: durationMs)).pointTimes;
    final ops = <NotebookOp>[];
    for (var i = 0; i < card.strokes.length; i++) {
      final s = card.strokes[i];
      ops.add(NotebookOp(
        opId: newId('op'),
        pageId: pageId,
        seq: nextSeq + i,
        author: InkAuthor.ai,
        payload: AddStroke(Stroke(
          strokeId: newId('s'),
          layer: InkLayer.aiTeaching,
          tool: AiPen.tool,
          brushVersion: AiPen.brushVersion,
          width: strokeWidth,
          color: AiPen.color,
          points: [for (var j = 0; j < s.length; j++) InkPoint(s[j].x, s[j].y, startMs + times[i][j])],
        )),
      ));
    }
    return ops;
  }
}
