import 'stroke.dart';

/// One entry in a page's append only operation log (schema 2.1).
/// `seq` is the page revision after the operation; it rises by exactly 1.
sealed class OpPayload {
  const OpPayload();
}

class AddStroke extends OpPayload {
  const AddStroke(this.stroke);
  final Stroke stroke;
}

class EraseStrokes extends OpPayload {
  const EraseStrokes(this.strokeIds);
  final List<String> strokeIds;
}

class SplitStroke extends OpPayload {
  const SplitStroke(this.strokeId, this.replacements);
  final String strokeId;
  final List<Stroke> replacements;
}

class TransformStrokes extends OpPayload {
  const TransformStrokes(this.strokeIds, this.matrix);
  final List<String> strokeIds;
  final List<double> matrix;
}

class Undo extends OpPayload {
  const Undo(this.targetOpId);
  final String targetOpId;
}

class Redo extends OpPayload {
  const Redo(this.targetOpId);
  final String targetOpId;
}

class NotebookOp {
  const NotebookOp({
    required this.opId,
    required this.pageId,
    required this.seq,
    required this.author,
    required this.payload,
  });

  final String opId;
  final String pageId;
  final int seq;
  final InkAuthor author;
  final OpPayload payload;

  String get kind => switch (payload) {
        AddStroke() => 'add_stroke',
        EraseStrokes() => 'erase_strokes',
        SplitStroke() => 'split_stroke',
        TransformStrokes() => 'transform',
        Undo() => 'undo',
        Redo() => 'redo',
      };

  factory NotebookOp.fromJson(Map<String, dynamic> j) {
    final p = j['payload'] as Map<String, dynamic>;
    List<String> ids(String k) => [for (final v in p[k] as List) v as String];
    final OpPayload payload = switch (j['kind'] as String) {
      'add_stroke' => AddStroke(Stroke.fromJson(p['stroke'] as Map<String, dynamic>)),
      'erase_strokes' => EraseStrokes(ids('stroke_ids')),
      'split_stroke' => SplitStroke(p['stroke_id'] as String, [
          for (final r in p['replacements'] as List) Stroke.fromJson(r as Map<String, dynamic>)
        ]),
      'transform' => TransformStrokes(ids('stroke_ids'), [for (final v in p['matrix'] as List) (v as num).toDouble()]),
      'undo' => Undo(p['target_op_id'] as String),
      'redo' => Redo(p['target_op_id'] as String),
      final k => throw FormatException('unknown op kind $k'),
    };
    return NotebookOp(
      opId: j['op_id'] as String,
      pageId: j['page_id'] as String,
      seq: j['seq'] as int,
      author: authorFromJson(j['author'] as String),
      payload: payload,
    );
  }

  Map<String, dynamic> toJson() => {
        'schema_version': '2.1',
        'op_id': opId,
        'page_id': pageId,
        'seq': seq,
        'author': authorToJson(author),
        'kind': kind,
        'payload': switch (payload) {
          AddStroke(:final stroke) => {'stroke': stroke.toJson()},
          EraseStrokes(:final strokeIds) => {'stroke_ids': strokeIds},
          SplitStroke(:final strokeId, :final replacements) => {
              'stroke_id': strokeId,
              'replacements': [for (final r in replacements) r.toJson()],
            },
          TransformStrokes(:final strokeIds, :final matrix) => {'stroke_ids': strokeIds, 'matrix': matrix},
          Undo(:final targetOpId) => {'target_op_id': targetOpId},
          Redo(:final targetOpId) => {'target_op_id': targetOpId},
        },
      };
}
