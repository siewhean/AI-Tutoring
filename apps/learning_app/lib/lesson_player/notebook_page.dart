import 'package:universal_ink/universal_ink.dart';

import 'lesson_player.dart';

/// A [SemanticNotebook] as the lesson player sees it: the page ID, its
/// revision and its live semantic objects, read fresh on every call so an
/// envelope is always checked against the page as it is now.
class NotebookPage implements PlayerPage {
  NotebookPage(this.notebook);
  final SemanticNotebook notebook;

  @override
  String get pageId => notebook.pageId;

  @override
  int get revision => notebook.revision;

  @override
  Map<String, Object?> objectsContext() => {
        for (final o in notebook.live())
          o.objectId: {'kind': wireKind(o.kind), 'created_rev': o.createdRev, 'invalidated_rev': o.invalidatedRev},
      };

  @override
  bool isLive(String objectId) => notebook.byId(objectId)?.isLive ?? false;

  static String wireKind(SemanticKind k) => switch (k) {
        SemanticKind.line => 'line',
        SemanticKind.questionRegion => 'question_region',
        SemanticKind.exampleRegion => 'example_region',
      };
}
