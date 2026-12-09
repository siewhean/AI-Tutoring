import 'package:flutter/foundation.dart';

import '../tutor/turn_outcome.dart';

/// Longest confirmed line the turn request schema allows.
const int maxConfirmedLength = 120;

/// One line of a clarify reply as the student answers it (C06, D01 client
/// half). The candidates are the server's gated readings of the student's own
/// writing; an empty list means the student types the line.
class ClarifyEntry {
  ClarifyEntry(this.line) : typing = line.candidates.isEmpty;

  final ClarifyLine line;

  /// True when the text field is shown: no candidates, or the student said
  /// "That's not what I wrote".
  bool typing;

  /// The candidate the student picked, while not [typing].
  int? chosen;

  /// What the student typed, while [typing].
  String typed = '';

  String get label => line.label;

  /// The line's number as the student sees it in the margin (L3 is 3).
  int get position => int.parse(label.substring(1));

  /// The confirmed text, or null if this line is not answered yet.
  String? get answer {
    final t = (typing ? typed : (chosen == null ? '' : line.candidates[chosen!])).trim();
    if (t.isEmpty || t.length > maxConfirmedLength) return null;
    return t;
  }
}

/// The state of the clarify sheet: one entry per line the tutor could not
/// read. Nothing the student confirms here is model text they did not see:
/// a pick is a reading shown to them, and typed text is their own.
class ClarifyForm extends ChangeNotifier {
  ClarifyForm(ClarifyOutcome outcome) : entries = [for (final l in outcome.lines) ClarifyEntry(l)];

  final List<ClarifyEntry> entries;

  ClarifyEntry _entry(String label) => entries.firstWhere((e) => e.label == label);

  void choose(String label, int candidate) {
    final e = _entry(label);
    e
      ..typing = false
      ..chosen = candidate;
    notifyListeners();
  }

  /// "That's not what I wrote": drop the readings and type the line.
  void notWhatIWrote(String label) {
    final e = _entry(label);
    e
      ..typing = true
      ..chosen = null;
    notifyListeners();
  }

  void type(String label, String text) {
    _entry(label).typed = text;
    notifyListeners();
  }

  /// Send is offered once every line has an answer.
  bool get complete => entries.every((e) => e.answer != null);

  /// Label to confirmed text, for [LineConfirmations.confirmAll].
  Map<String, String> answers() => {
        for (final e in entries)
          if (e.answer != null) e.label: e.answer!,
      };
}

/// What the student has confirmed a line says, kept by line object ID so it
/// survives a new crop (labels are renumbered per crop) and is forgotten as
/// soon as the line changes (its object is no longer live).
class LineConfirmations {
  final Map<String, String> _byObject = {};

  Map<String, String> get byObject => Map.unmodifiable(_byObject);

  bool get isEmpty => _byObject.isEmpty;

  void confirm(String objectId, String text) {
    final t = text.trim();
    if (t.isEmpty || t.length > maxConfirmedLength) throw ArgumentError.value(text, 'text', 'must be 1 to 120 characters');
    _byObject[objectId] = t;
  }

  /// Confirms [answers] (label to text) using the label map of the crop they
  /// were asked about. Labels not in [labels] are ignored.
  void confirmAll(Map<String, String> answers, Map<String, String> labels) {
    answers.forEach((label, text) {
      final id = labels[label];
      if (id != null) confirm(id, text);
    });
  }

  /// Drops confirmations of lines that are no longer live.
  void forgetDead(bool Function(String objectId) isLive) => _byObject.removeWhere((id, _) => !isLive(id));

  void clear() => _byObject.clear();

  /// [request] with the confirmations for the lines in its crop: L1 (always
  /// the question line) as `question.confirmed_text`, the rest as
  /// `confirmed_lines`. The server reads no confirmed line with the model.
  Map<String, Object?> applyTo(Map<String, Object?> request) {
    final crop = request['crop'];
    if (crop is! Map || _byObject.isEmpty) return request;
    final labels = (crop['labels'] as Map).cast<String, String>();
    final lines = <String, String>{};
    String? question;
    labels.forEach((label, id) {
      final t = _byObject[id];
      if (t == null) return;
      if (label == 'L1') {
        question = t;
      } else {
        lines[label] = t;
      }
    });
    final out = Map<String, Object?>.of(request);
    if (question != null) {
      out['question'] = {...(request['question']! as Map).cast<String, Object?>(), 'confirmed_text': question};
    }
    if (lines.isNotEmpty) out['confirmed_lines'] = lines;
    return out;
  }
}
