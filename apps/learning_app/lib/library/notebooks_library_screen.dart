import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../learning_progress/review_screen.dart';
import '../notebook/page_painters.dart';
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
  });

  final NotebookLibraryStore store;
  final void Function(NotebookMeta notebook) onOpenNotebook;
  final ReviewQueueController? reviewQueue;
  final ReviewBank? reviewBank;
  final void Function(String equation, String prompt)? onStartReview;

  @override
  State<NotebooksLibraryScreen> createState() => _NotebooksLibraryScreenState();
}

class _NotebooksLibraryScreenState extends State<NotebooksLibraryScreen> {
  final TextEditingController _search = TextEditingController();
  String _query = '';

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
        content: Text('Delete "${nb.title}" and all ${nb.pageIds.length} page(s)? This cannot be undone.'),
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
    final all = widget.store.notebooks;
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? all
        : [
            for (final nb in all)
              if (nb.title.toLowerCase().contains(q)) nb
          ];
    final dueCount = widget.reviewQueue?.due.length ?? 0;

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
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: CupertinoSearchTextField(
                    controller: _search,
                    placeholder: 'Search notebooks',
                    onChanged: (v) => setState(() => _query = v),
                  ),
                ),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Text(
                            'No matching notebooks',
                            style: TextStyle(color: CupertinoColors.secondaryLabel.resolveFrom(context)),
                          ),
                        )
                      : GridView.builder(
                          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: cols,
                            crossAxisSpacing: 16,
                            mainAxisSpacing: 16,
                            childAspectRatio: 0.78,
                          ),
                          itemCount: filtered.length,
                          itemBuilder: (context, index) {
                            final nb = filtered[index];
                            return _NotebookCard(
                              notebook: nb,
                              subtitle: '${nb.pageIds.length} ${nb.pageIds.length == 1 ? 'page' : 'pages'} · '
                                  '${_relativeTime(nb.updatedAt)}',
                              onTap: () => widget.onOpenNotebook(nb),
                              onMore: () => unawaited(_showNotebookMenu(nb)),
                            );
                          },
                        ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _NotebookCard extends StatelessWidget {
  const _NotebookCard({
    required this.notebook,
    required this.subtitle,
    required this.onTap,
    required this.onMore,
  });

  final NotebookMeta notebook;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    final cover = strokeColor(notebook.coverColorHex);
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
                        Container(width: 14, color: cover),
                        Expanded(
                          child: CustomPaint(
                            painter: _MiniRuledPaperPainter(Tokens.rule(context)),
                            child: const SizedBox.expand(),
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
