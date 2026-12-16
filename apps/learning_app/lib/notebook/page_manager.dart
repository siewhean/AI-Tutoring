import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../library/notebook_library.dart' show DeletedPage;
import 'notebook_controller.dart';
import 'notebook_document.dart';
import 'page_painters.dart';

/// Every page of a notebook as a small picture, in order: tap one to go there, drag the
/// handle to reorder, duplicate or delete (a deleted page can be put back with Undo, and its
/// ink is never destroyed), or add a page at the end.
class PageManagerScreen extends StatefulWidget {
  const PageManagerScreen({super.key, required this.document, required this.onOpenPage});

  final NotebookDocumentController document;

  /// Called with a page index when a page is tapped; the screen closes itself first.
  final void Function(int index) onOpenPage;

  @override
  State<PageManagerScreen> createState() => _PageManagerScreenState();
}

class _PageManagerScreenState extends State<PageManagerScreen> {
  NotebookDocumentController get doc => widget.document;

  DeletedPage? _deleted; // the last page deleted, while Undo is offered
  int _deletedNumber = 0;
  Timer? _undoTimer;
  bool _busy = false; // one change at a time

  /// How long Undo stays on screen after a delete.
  static const Duration undoTime = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    doc.addListener(_changed);
  }

  @override
  void dispose() {
    doc.removeListener(_changed);
    _undoTimer?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _run(Future<void> Function() change) async {
    if (_busy) return;
    _busy = true;
    try {
      await change();
    } finally {
      _busy = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _delete(int index) => _run(() async {
        final d = await doc.deletePage(index);
        _undoTimer?.cancel();
        _deleted = d;
        _deletedNumber = index + 1;
        _undoTimer = Timer(undoTime, () {
          if (mounted) setState(() => _deleted = null);
        });
      });

  Future<void> _undo() => _run(() async {
        final d = _deleted;
        if (d == null) return;
        _undoTimer?.cancel();
        _deleted = null;
        await doc.restorePage(d);
      });

  Future<void> _duplicate(int index) => _run(() async {
        _deleted = null;
        await doc.duplicatePage(index);
      });

  Future<void> _move(int from, int to) => _run(() async {
        _deleted = null;
        await doc.movePage(from, to);
      });

  Future<void> _add() => _run(() async {
        _deleted = null;
        await doc.addPage();
      });

  void _open(int index) {
    Navigator.of(context).pop();
    widget.onOpenPage(index);
  }

  @override
  Widget build(BuildContext context) {
    final count = doc.pageCount;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text(count == 1 ? '1 Page' : '$count Pages'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: SafeArea(
        child: Stack(children: [
          ReorderableList(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 120),
            itemCount: count,
            onReorderItem: (from, to) => unawaited(_move(from, to)),
            itemBuilder: (context, i) => _PageRow(
              key: ValueKey(doc.pages[i]),
              index: i,
              count: count,
              page: doc.pages[i],
              current: i == doc.activePageIndex,
              onOpen: () => _open(i),
              onDuplicate: () => unawaited(_duplicate(i)),
              onDelete: count > 1 ? () => unawaited(_delete(i)) : null,
              onMove: (to) => unawaited(_move(i, to)),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: Tokens.gap,
            child: Center(
              child: _deleted != null
                  ? GlassSurface(
                      borderRadius: 22,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Text('Page $_deletedNumber deleted'),
                        CupertinoButton(
                          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                          onPressed: () => unawaited(_undo()),
                          child: const Text('Undo', style: TextStyle(fontWeight: FontWeight.w600)),
                        ),
                      ]),
                    )
                  : CupertinoButton.filled(
                      onPressed: () => unawaited(_add()),
                      child: const Row(mainAxisSize: MainAxisSize.min, children: [
                        Icon(CupertinoIcons.plus, size: 20),
                        SizedBox(width: 6),
                        Text('Add Page'),
                      ]),
                    ),
            ),
          ),
        ]),
      ),
    );
  }
}

class _PageRow extends StatelessWidget {
  const _PageRow({
    super.key,
    required this.index,
    required this.count,
    required this.page,
    required this.current,
    required this.onOpen,
    required this.onDuplicate,
    required this.onDelete,
    required this.onMove,
  });

  final int index, count;
  final NotebookController page;
  final bool current;
  final VoidCallback onOpen, onDuplicate;
  final VoidCallback? onDelete; // null for the only page
  final void Function(int to) onMove;

  static const double thumbWidth = 96;

  @override
  Widget build(BuildContext context) {
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final accent = CupertinoColors.activeBlue.resolveFrom(context);
    final name = 'Page ${index + 1}';
    Widget icon(IconData data, String what, VoidCallback? onTap, {bool destructive = false}) => Semantics(
          button: true,
          enabled: onTap != null,
          label: '$what $name',
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: onTap,
            child: ExcludeSemantics(
              child: Icon(data,
                  size: 22,
                  color: onTap == null
                      ? CupertinoColors.tertiaryLabel.resolveFrom(context)
                      : destructive
                          ? CupertinoColors.destructiveRed.resolveFrom(context)
                          : label),
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Semantics(
        customSemanticsActions: {
          if (index > 0) const CustomSemanticsAction(label: 'Move Up'): () => onMove(index - 1),
          if (index < count - 1) const CustomSemanticsAction(label: 'Move Down'): () => onMove(index + 1),
        },
        child: Row(children: [
          ReorderableDragStartListener(
            index: index,
            child: Semantics(
              label: 'Reorder $name',
              child: SizedBox(
                width: Tokens.minTarget,
                height: Tokens.minTarget,
                child: Icon(CupertinoIcons.line_horizontal_3, color: secondary),
              ),
            ),
          ),
          Semantics(
            button: true,
            label: current ? '$name, current page' : name,
            child: GestureDetector(
              onTap: onOpen,
              child: Container(
                width: thumbWidth,
                height: thumbWidth * Tokens.pageHeight / Tokens.pageWidth,
                decoration: BoxDecoration(
                  border: Border.all(
                      color: current ? accent : CupertinoColors.separator.resolveFrom(context), width: current ? 2 : 1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: ExcludeSemantics(
                    child: ListenableBuilder(
                      listenable: page,
                      builder: (context, _) => CustomPaint(
                        painter: CommittedInkPainter(
                          page: page.page,
                          revision: page.revision,
                          paper: Tokens.paper(context),
                          rule: Tokens.rule(context),
                          paperStyle: page.paper,
                          eraseVersion: 0,
                          lines: null,
                          region: null,
                          showTutorInk: page.showTutorInk,
                          backgroundImage: page.backgroundImage,
                          backgroundVersion: page.backgroundVersion,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: ExcludeSemantics(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(name, style: TextStyle(color: label, fontSize: 17)),
                if (current) Text('Current page', style: TextStyle(color: secondary, fontSize: 13)),
              ]),
            ),
          ),
          icon(CupertinoIcons.plus_square_on_square, 'Duplicate', onDuplicate),
          icon(CupertinoIcons.trash, 'Delete', onDelete, destructive: true),
        ]),
      ),
    );
  }
}
