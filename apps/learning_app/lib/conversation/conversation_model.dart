import 'package:flutter/foundation.dart';

enum ConversationRole { student, tutor, system }

enum ConversationEntryKind {
  markSummary,
  studentAsk,
  studentReply,
  tutorStep,
  tutorQuestion,
  clarifyPrompt,
  transferOffer,
  notice,
}

/// One chronological entry in the AI Tutor conversation pane.
/// Every tutor-authored string comes strictly from the signed ContentPack or fixed
/// local notices (`TutorSession.noticeFor`), never unverified model text.
@immutable
class ConversationEntry {
  const ConversationEntry({
    required this.id,
    required this.role,
    required this.kind,
    required this.text,
    required this.timestamp,
    this.detail,
    this.pageNumber = 1,
  });

  final String id;
  final ConversationRole role;
  final ConversationEntryKind kind;
  final String text;
  final String? detail;
  final int pageNumber;
  final DateTime timestamp;
}

class ConversationLog extends ChangeNotifier {
  final List<ConversationEntry> _entries = [];
  int _counter = 0;

  List<ConversationEntry> get entries => List.unmodifiable(_entries);
  bool get isEmpty => _entries.isEmpty;

  void append({
    required ConversationRole role,
    required ConversationEntryKind kind,
    required String text,
    String? detail,
    int pageNumber = 1,
    DateTime? timestamp,
    bool dedupeSameLast = false,
  }) {
    final clean = text.trim();
    if (clean.isEmpty) return;
    if (dedupeSameLast && _entries.isNotEmpty) {
      final last = _entries.last;
      if (last.role == role && last.kind == kind && last.text == clean && last.detail == detail) {
        return;
      }
    }
    _counter++;
    _entries.add(ConversationEntry(
      id: 'c-$_counter',
      role: role,
      kind: kind,
      text: clean,
      detail: detail?.trim().isEmpty == true ? null : detail?.trim(),
      pageNumber: pageNumber,
      timestamp: timestamp ?? DateTime.now(),
    ));
    notifyListeners();
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }
}
