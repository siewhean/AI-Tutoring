import 'dart:async';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'conversation/conversation_model.dart';
import 'learning_progress/evidence_store.dart';
import 'learning_progress/review_bank.dart';
import 'learning_progress/review_queue.dart';
import 'library/notebook_library.dart';
import 'library/notebooks_library_screen.dart';
import 'notebook/notebook_controller.dart';
import 'notebook/notebook_document.dart';
import 'notebook/notebook_screen.dart';
import 'tutor_session/tutor_session.dart';
import 'tutor_session/tutor_setup.dart';

void main() => runApp(const LearningApp());

class LearningApp extends StatelessWidget {
  const LearningApp({super.key});

  @override
  Widget build(BuildContext context) {
    return const CupertinoApp(
      title: 'AI Learning Notebook',
      debugShowCheckedModeBanner: false,
      home: _AppRoot(),
    );
  }
}

class _AppRoot extends StatefulWidget {
  const _AppRoot();

  @override
  State<_AppRoot> createState() => _AppRootState();
}

class _AppRootState extends State<_AppRoot> {
  late final Future<(Directory, NotebookLibraryStore, ReviewQueueController?, ReviewBank?)> _init = _boot();

  Future<(Directory, NotebookLibraryStore, ReviewQueueController?, ReviewBank?)> _boot() async {
    final docs = await getApplicationDocumentsDirectory();
    final library = await NotebookLibraryStore.open(docs);
    final (_, queue, bank) = await TutorSetup.openProgress(docs);
    return (docs, library, queue, bank);
  }

  void _openNotebook(
    BuildContext context,
    Directory docs,
    NotebookLibraryStore store,
    NotebookMeta meta,
    ReviewQueueController? queue,
    ReviewBank? bank, {
    int? page,
    Rect? found,
  }) {
    Navigator.of(context).push(CupertinoPageRoute<void>(
      builder: (_) => _NotebookWorkspaceRoute(
        docs: docs,
        store: store,
        meta: meta,
        reviewQueue: queue,
        reviewBank: bank,
        initialPage: page,
        initialFound: found,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(Directory, NotebookLibraryStore, ReviewQueueController?, ReviewBank?)>(
      future: _init,
      builder: (context, snap) {
        if (snap.hasError) {
          return CupertinoPageScaffold(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('Could not open notebooks: ${snap.error}'),
              ),
            ),
          );
        }
        if (!snap.hasData) {
          return const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator()));
        }
        final (docs, store, queue, bank) = snap.data!;
        return NotebooksLibraryScreen(
          store: store,
          reviewQueue: queue,
          reviewBank: bank,
          onOpenNotebook: (nb) => _openNotebook(context, docs, store, nb, queue, bank),
          onOpenSearchHit: (hit) =>
              _openNotebook(context, docs, store, hit.notebook, queue, bank, page: hit.pageIndex, found: hit.box),
          onStartReview: (eq, prompt) {
            final target = store.notebooks.first;
            Navigator.of(context).push(CupertinoPageRoute<void>(
              builder: (_) => _NotebookWorkspaceRoute(
                docs: docs,
                store: store,
                meta: target,
                reviewQueue: queue,
                reviewBank: bank,
                initialReview: (equation: eq, prompt: prompt),
              ),
            ));
          },
        );
      },
    );
  }
}

class _NotebookWorkspaceRoute extends StatefulWidget {
  const _NotebookWorkspaceRoute({
    required this.docs,
    required this.store,
    required this.meta,
    this.reviewQueue,
    this.reviewBank,
    this.initialReview,
    this.initialPage,
    this.initialFound,
  });

  final Directory docs;
  final NotebookLibraryStore store;
  final NotebookMeta meta;
  final ReviewQueueController? reviewQueue;
  final ReviewBank? reviewBank;
  final ({String equation, String prompt})? initialReview;
  final int? initialPage;
  final Rect? initialFound;

  @override
  State<_NotebookWorkspaceRoute> createState() => _NotebookWorkspaceRouteState();
}

class _NotebookWorkspaceRouteState extends State<_NotebookWorkspaceRoute> {
  NotebookDocumentController? _doc;
  final ConversationLog _conversation = ConversationLog();
  // One tutor per page, kept by the page itself so reordering pages keeps each page's tutor.
  final Map<NotebookController, TutorSession?> _tutors = {};
  final Set<NotebookController> _openingTutors = {};
  EvidenceStore? _evidenceStore;
  ReviewQueueController? _cachedQueue;
  int _lastActiveIdx = -1;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _ensureTutorForPage(int index) async {
    final doc = _doc;
    if (doc == null || index < 0 || index >= doc.pageCount) return;
    final page = doc.pages[index];
    if (_tutors.containsKey(page) || !_openingTutors.add(page)) return;
    try {
      final session = await TutorSetup.open(
        page,
        widget.docs,
        evidenceStore: _evidenceStore,
        reviewQueue: _cachedQueue ?? widget.reviewQueue,
        conversationLog: _conversation,
        pageNumber: index + 1,
      );
      if (mounted) {
        setState(() => _tutors[page] = session);
      } else {
        session?.dispose();
      }
    } finally {
      _openingTutors.remove(page);
    }
  }

  Future<void> _open() async {
    NotebookDocumentController? opened;
    try {
      opened = await NotebookDocumentController.open(widget.store, widget.meta);
      unawaited(widget.store.touchNotebook(widget.meta.id)); // it moves to the front of Recently Opened
      final (evidenceStore, queue, _) = await TutorSetup.openProgress(widget.docs);
      _evidenceStore = evidenceStore;
      _cachedQueue = queue;
      _doc = opened;
      _lastActiveIdx = opened.activePageIndex;
      await _ensureTutorForPage(0);
      final first = _tutors[opened.pages.first];
      if (widget.initialReview != null && first != null) {
        first.startReviewItem(
          equation: widget.initialReview!.equation,
          prompt: widget.initialReview!.prompt,
        );
      }
      if (!mounted) {
        _doc = null;
        await _disposeAll(opened);
        return;
      }
      opened.addListener(_onDocChanged);
      setState(() {});
    } on Object catch (e) {
      _doc = null;
      if (opened != null) await _disposeAll(opened);
      if (mounted) setState(() => _error = e);
    }
  }

  void _onDocChanged() {
    final doc = _doc;
    if (doc == null) return;
    // A deleted page's tutor stops with it.
    final gone = [
      for (final c in _tutors.keys)
        if (!doc.pages.contains(c)) c
    ];
    for (final c in gone) {
      _tutors.remove(c)
        ?..stop()
        ..dispose();
    }
    final idx = doc.activePageIndex;
    if (idx != _lastActiveIdx || !_tutors.containsKey(doc.activeController)) {
      _lastActiveIdx = idx;
      unawaited(_ensureTutorForPage(idx));
    }
  }

  Future<void> _disposeAll(NotebookDocumentController doc) async {
    for (final t in _tutors.values) {
      t?.stop();
      t?.dispose();
    }
    _tutors.clear();
    try {
      await doc.saveCover();
    } on Object {
      // The library keeps the plain cover.
    }
    await doc.close();
  }

  @override
  void dispose() {
    final doc = _doc;
    if (doc != null) {
      doc.removeListener(_onDocChanged);
      unawaited(widget.store.touchNotebook(widget.meta.id));
      unawaited(_disposeAll(doc));
    }
    _conversation.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return CupertinoPageScaffold(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('This notebook could not be opened: $_error'),
          ),
        ),
      );
    }
    final doc = _doc;
    if (doc == null) {
      return const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator()));
    }
    final freshMeta = widget.store.byId(widget.meta.id) ?? widget.meta;
    return NotebookScreen.document(
      document: doc,
      title: '${freshMeta.title}, page ${doc.activePageIndex + 1}',
      tutorForPage: (idx) => idx < doc.pageCount ? _tutors[doc.pages[idx]] : null,
      conversationLog: _conversation,
      reviewQueue: widget.reviewQueue,
      reviewBank: widget.reviewBank,
      initialPage: widget.initialPage,
      initialFound: widget.initialFound,
    );
  }
}
