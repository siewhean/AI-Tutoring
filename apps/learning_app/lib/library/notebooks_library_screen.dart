import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import '../notebook/page_painters.dart';
import 'handwriting_search.dart';
import 'notebook_library.dart';

/// Apple Notes / Goodnotes-inspired Library screen for browsing, creating,
/// searching, renaming, and deleting notebooks.
class NotebooksLibraryScreen extends StatefulWidget {
  const NotebooksLibraryScreen({
    super.key,
    required this.store,
    required this.onOpenNotebook,
    this.reviewQueue,
    this.reviewBank,
    this.onStartReview,
    this.onOpenSearchHit,
    this.handwritingSearch,
  });

  final NotebookLibraryStore store;
  final void Function(NotebookMeta notebook) onOpenNotebook;

  /// Opens a notebook at the page where a search found the words, marked.
  final void Function(SearchHit hit)? onOpenSearchHit;

  /// Searches handwriting; one for [store] by default.
  final HandwritingSearch? handwritingSearch;
  final ReviewQueueController? reviewQueue;
  final ReviewBank? reviewBank;
  final void Function(String equation, String prompt)? onStartReview;

  @override
  State<NotebooksLibraryScreen> createState() => _NotebooksLibraryScreenState();
}

class _NotebooksLibraryScreenState extends State<NotebooksLibraryScreen> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

  // Words in the student's writing: read after a short pause in typing; a newer query
  // stops an older search.
  late final HandwritingSearch _writing = widget.handwritingSearch ?? HandwritingSearch(widget.store);
  List<SearchHit> _hits = const [];
  bool _searching = false;
  int _generation = 0;
  Timer? _debounce;

  void _queryChanged(String v) {
    setState(() => _query = v);
    _debounce?.cancel();
    final gen = ++_generation;
    if (v.trim().length < 2) {
      setState(() {
        _hits = const [];
        _searching = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      if (!mounted || gen != _generation) return;
      setState(() => _searching = true);
      final hits = await _writing.search(v, cancelled: () => gen != _generation);
      if (!mounted || gen != _generation) return;
      setState(() {
        _hits = hits;
        _searching = false;
      });
    });
  }

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_changed);
    widget.reviewQueue?.addListener(_changed);
  }

  @override
  void dispose() {
    widget.store.removeListener(_changed);
    widget.reviewQueue?.removeListener(_changed);
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _openReview() async {
    final queue = widget.reviewQueue;
    final bank = widget.reviewBank;
    if (queue == null || bank == null) return;
    await Navigator.of(context).push(CupertinoPageRoute<void>(
      builder: (_) => ReviewScreen(
        controller: queue,
        bank: bank,
        onStartReview: widget.onStartReview ?? (_, __) {},
      ),
    ));
  }

  Future<void> _showCreateDialog() async {
    final controller = TextEditingController();
    var colorIdx = widget.store.notebooks.length % Tokens.notebookCoverHex.length;
    final result = await showCupertinoDialog<(String, String)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => CupertinoAlertDialog(
          title: const Text('New Notebook'),
          content: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoTextField(
                  controller: controller,
                  placeholder: 'Notebook title (e.g. Algebra)',
                  autofocus: true,
                  textCapitalization: TextCapitalization.words,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.center,
                  children: [
                    for (var i = 0; i < Tokens.notebookCoverHex.length; i++)
                      Semantics(
                        button: true,
                        selected: colorIdx == i,
                        label: Tokens.notebookCoverNames[i],
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => setDialogState(() => colorIdx = i),
                          child: SizedBox.square(
                            dimension: Tokens.minTarget,
                            child: Center(
                              child: Container(
                                width: 28,
                                height: 28,
                                decoration: BoxDecoration(
                                  color: strokeColor(Tokens.notebookCoverHex[i]),
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: colorIdx == i
                                        ? CupertinoColors.label.resolveFrom(ctx)
                                        : const Color(0x00000000),
                                    width: 2.5,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            CupertinoDialogAction(
              isDefaultAction: true,
              onPressed: () => Navigator.pop(
                ctx,
                (controller.text, Tokens.notebookCoverHex[colorIdx]),
              ),
              child: const Text('Create'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (result != null) {
      final created = await widget.store.createNotebook(
        title: result.$1,
        coverColorHex: result.$2,
      );
      if (mounted) widget.onOpenNotebook(created);
    }
  }

  Future<void> _chooseSort() async {
    final store = widget.store;
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: const Text('Sort Notebooks'),
        actions: [
          for (final s in LibrarySort.values)
            CupertinoActionSheetAction(
              isDefaultAction: s == store.sort,
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(store.setSort(s));
              },
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                Text(s.label),
                if (s == store.sort) ...[
                  const SizedBox(width: 8),
                  const Icon(CupertinoIcons.checkmark_alt, size: 18),
                ],
              ]),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
      ),
    );
  }

  Future<void> _showNotebookMenu(NotebookMeta nb) async {
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (ctx) => CupertinoActionSheet(
        title: Text(nb.title),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_renameNotebook(nb));
            },
            child: const Text('Rename Notebook'),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.pop(ctx);
              unawaited(_confirmDelete(nb));
            },
            child: const Text('Delete Notebook'),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
      ),
    );
  }

  Future<void> _renameNotebook(NotebookMeta nb) async {
    final controller = TextEditingController(text: nb.title);
    final next = await showCupertinoDialog<String>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('Rename Notebook'),
        content: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: CupertinoTextField(
            controller: controller,
            autofocus: true,
            textCapitalization: TextCapitalization.words,
          ),
        ),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          CupertinoDialogAction(
            isDefaultAction: true,
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (next != null && next.trim().isNotEmpty) {
      await widget.store.renameNotebook(nb.id, next);
    }
  }

  Future<void> _confirmDelete(NotebookMeta nb) async {
    final ok = await showCupertinoDialog<bool>(
      context: context,
      builder: (ctx) => CupertinoAlertDialog(
        title: const Text('Delete Notebook?'),
        content: Text('"${nb.title}" and its ${nb.pageIds.length == 1 ? 'page' : '${nb.pageIds.length} pages'} '
            'will be deleted from this iPad. This can\'t be undone.'),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          CupertinoDialogAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.store.deleteNotebook(nb.id);
    }
  }

  String _relativeTime(DateTime dt) {
    final diff = DateTime.now().toUtc().difference(dt.toUtc());
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inHours < 1) return '${diff.inMinutes}m ago';
    if (diff.inDays < 1) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dt.month}/${dt.day}/${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final all = widget.store.sorted;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? all
        : [
            for (final nb in all)
              if (nb.title.toLowerCase().contains(q)) nb
          ];
    final dueCount = widget.reviewQueue?.due.length ?? 0;
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);

    return CupertinoPageScaffold(
      backgroundColor: Tokens.canvasBackdrop.resolveFrom(context),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final cols = box.maxWidth >= 1050 ? 4 : (box.maxWidth >= 680 ? 3 : 2);
            return Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Notebooks',
                          style: CupertinoTheme.of(context).textTheme.navLargeTitleTextStyle,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (widget.reviewQueue != null && widget.reviewBank != null) ...[
                        FluidPressable(
                          child: CupertinoButton(
                            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            color: dueCount > 0
                                ? Tokens.tutorAccent.resolveFrom(context)
                                : CupertinoColors.tertiarySystemFill.resolveFrom(context),
                            borderRadius: BorderRadius.circular(20),
                            onPressed: _openReview,
                            child: Text(
                              dueCount > 0 ? 'Review ($dueCount)' : 'Review',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: dueCount > 0
                                    ? Tokens.onTutorAccent.resolveFrom(context)
                                    : CupertinoColors.label.resolveFrom(context),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                      ],
                      Semantics(
                        button: true,
                        label: 'New Notebook',
                        child: FluidPressable(
                          child: CupertinoButton(
                            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            color: Tokens.tutorAccent.resolveFrom(context),
                            borderRadius: BorderRadius.circular(20),
                            onPressed: _showCreateDialog,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(CupertinoIcons.add, size: 18, color: Tokens.onTutorAccent.resolveFrom(context)),
                                const SizedBox(width: 6),
                                Text(
                                  'New',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                    color: Tokens.onTutorAccent.resolveFrom(context),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 8, 12),
                  child: Row(children: [
                    Expanded(
                      child: CupertinoSearchTextField(
                        controller: _search,
                        placeholder: 'Search notebooks and writing',
                        onChanged: _queryChanged,
                      ),
                    ),
                    Semantics(
                      button: true,
                      label: 'Sort, ${widget.store.sort.label}',
                      child: CupertinoButton(
                        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        onPressed: _chooseSort,
                        child: const ExcludeSemantics(child: Icon(CupertinoIcons.arrow_up_arrow_down, size: 20)),
                      ),
                    ),
                  ]),
                ),
                Expanded(
                  child: CustomScrollView(slivers: [
                    if (filtered.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        sliver: SliverGrid(
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 16,
                            childAspectRatio: 0.78,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            childCount: filtered.length,
                            (context, index) {
                              final nb = filtered[index];
                              return _NotebookCard(
                                notebook: nb,
                                cover: widget.store.coverFile(nb.id),
                                coverVersion: widget.store.coverVersion(nb.id),
                                subtitle: '${nb.pageIds.length} ${nb.pageIds.length == 1 ? 'page' : 'pages'} · '
                                    '${_relativeTime(nb.updatedAt)}',
                                onTap: () => widget.onOpenNotebook(nb),
                                onMore: () => unawaited(_showNotebookMenu(nb)),
                              );
                            },
                          ),
                        ),
                      ),
                    if (q.length >= 2) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                          child: Row(children: [
                            Text(
                              'In Your Writing',
                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: secondary),
                            ),
                            const SizedBox(width: 8),
                            if (_searching) const CupertinoActivityIndicator(radius: 8),
                          ]),
                        ),
                      ),
                      if (!_searching && _hits.isEmpty)
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                            child: Text('No pages with these words', style: TextStyle(color: secondary)),
                          ),
                        ),
                      SliverList.builder(
                        itemCount: _hits.length,
                        itemBuilder: (context, i) => _SearchHitRow(
                          hit: _hits[i],
                          onTap: () => widget.onOpenSearchHit?.call(_hits[i]),
                        ),
                      ),
                      const SliverToBoxAdapter(child: SizedBox(height: 24)),
                    ] else if (filtered.isEmpty)
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Center(child: Text('No matching notebooks', style: TextStyle(color: secondary))),
                      ),
                  ]),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// One place a search found the words: the notebook and page, and the line itself.
class _SearchHitRow extends StatelessWidget {
  const _SearchHitRow({required this.hit, required this.onTap});
  final SearchHit hit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        label: '${hit.notebook.title}, page ${hit.pageIndex + 1}: ${hit.text}',
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: const BoxConstraints(minHeight: Tokens.minTarget),
            decoration: BoxDecoration(
              color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
              borderRadius: BorderRadius.circular(12),
            ),
            child: ExcludeSemantics(
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      hit.text,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17, color: CupertinoColors.label.resolveFrom(context)),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${hit.notebook.title} · Page ${hit.pageIndex + 1}',
                      style: TextStyle(fontSize: 13, color: CupertinoColors.secondaryLabel.resolveFrom(context)),
                    ),
                  ]),
                ),
                Icon(CupertinoIcons.chevron_right, size: 16, color: CupertinoColors.tertiaryLabel.resolveFrom(context)),
              ]),
            ),
          ),
        ),
      );
}

class _NotebookCard extends StatelessWidget {
  const _NotebookCard({
    required this.notebook,
    required this.cover,
    required this.coverVersion,
    required this.subtitle,
    required this.onTap,
    required this.onMore,
  });

  final NotebookMeta notebook;

  /// A picture of page 1 (when the notebook has been opened and closed on this build).
  final File cover;
  final int coverVersion;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final spine = strokeColor(notebook.coverColorHex);
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);

    return FluidPressable(
      child: GestureDetector(
        onTap: onTap,
        child: GlassSurface(
          borderRadius: 16,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                  decoration: BoxDecoration(
                    color: Tokens.paper(context),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Tokens.glassBorder.resolveFrom(context)),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Row(
                      children: [
                        Container(width: 14, color: spine),
                        Expanded(
                          child: _Cover(
                            key: ValueKey((notebook.id, coverVersion)),
                            file: cover,
                            placeholder: CustomPaint(
                              painter: _MiniRuledPaperPainter(Tokens.rule(context)),
                              child: const SizedBox.expand(),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 2, 4, 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            notebook.title,
                            style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: label),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: TextStyle(fontSize: 12, color: secondary),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Semantics(
                      container: true, // its own VoiceOver stop, apart from opening the notebook
                      button: true,
                      label: 'Notebook options for ${notebook.title}',
                      child: CupertinoButton(
                        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                        padding: EdgeInsets.zero,
                        onPressed: onMore,
                        child: Icon(CupertinoIcons.ellipsis, size: 20, color: secondary),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Page 1's picture, read once (a new [key] reads it again); ruled paper until then, or
/// when the notebook has none yet.
class _Cover extends StatefulWidget {
  const _Cover({super.key, required this.file, required this.placeholder});
  final File file;
  final Widget placeholder;

  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  Uint8List? _bytes;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      if (!await widget.file.exists()) return;
      final bytes = await widget.file.readAsBytes();
      if (mounted) setState(() => _bytes = bytes);
    } on Object {
      // Keep the plain cover.
    }
  }

  @override
  Widget build(BuildContext context) {
    final b = _bytes;
    if (b == null) return widget.placeholder;
    return ExcludeSemantics(
      child: Image.memory(b, fit: BoxFit.cover, alignment: Alignment.topCenter, gaplessPlayback: true),
    );
  }
}

class _MiniRuledPaperPainter extends CustomPainter {
  _MiniRuledPaperPainter(this.ruleColor);
  final Color ruleColor;

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = ruleColor.withAlpha(140)
      ..strokeWidth = 0.8;
    for (var y = 18.0; y < size.height; y += 14.0) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
  }

  @override
  bool shouldRepaint(_MiniRuledPaperPainter old) => old.ruleColor != ruleColor;
}
