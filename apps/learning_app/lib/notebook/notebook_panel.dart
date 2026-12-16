import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;

import '../design/tokens.dart';
import 'notebook_prefs.dart';
import 'paper.dart';

/// The notebook's More panel: a popover-style card under the top bar's right end with quick
/// tiles, switches that change in place, and visual pickers, in place of a long list of
/// words. Tapping outside or Done closes it.
Future<void> showNotebookPanel(BuildContext context, {required WidgetBuilder builder}) {
  return Navigator.of(context).push(RawDialogRoute<void>(
    barrierDismissible: true,
    barrierLabel: 'Close',
    barrierColor: const Color(0x1F000000),
    transitionDuration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 160),
    transitionBuilder: (context, a, _, child) => FadeTransition(opacity: a, child: child),
    pageBuilder: (context, _, __) {
      final pad = MediaQuery.paddingOf(context);
      final size = MediaQuery.sizeOf(context);
      return Align(
        alignment: Alignment.topRight,
        child: Padding(
          padding: EdgeInsets.only(top: pad.top + 52, right: Tokens.gap + pad.right, left: Tokens.gap),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 380, maxHeight: size.height - pad.top - 52 - Tokens.gapL),
            child: Container(
              decoration: BoxDecoration(
                color: CupertinoColors.systemGroupedBackground.resolveFrom(context),
                borderRadius: BorderRadius.circular(18),
                boxShadow: const [BoxShadow(color: Color(0x33000000), blurRadius: 30, offset: Offset(0, 8))],
              ),
              clipBehavior: Clip.antiAlias,
              child: builder(context),
            ),
          ),
        ),
      );
    },
  ));
}

/// The panel's body: a title bar with Done, then [children] scrolling below it.
class PanelBody extends StatelessWidget {
  const PanelBody({super.key, required this.title, required this.children});
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = CupertinoTheme.of(context).textTheme;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 0),
        child: Row(children: [
          Expanded(child: Semantics(header: true, child: Text(title, style: theme.navTitleTextStyle))),
          CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Done', style: TextStyle(fontWeight: FontWeight.w600)),
          ),
        ]),
      ),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ),
    ]);
  }
}

/// A titled group of rows on a rounded card.
class PanelSection extends StatelessWidget {
  const PanelSection({super.key, this.title, required this.children});
  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Container(
          height: 0.5,
          margin: const EdgeInsets.only(left: 52),
          color: CupertinoColors.separator.resolveFrom(context),
        ));
      }
      rows.add(children[i]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
          child: Text(title!.toUpperCase(),
              style: TextStyle(fontSize: 13, color: CupertinoColors.secondaryLabel.resolveFrom(context))),
        )
      else
        const SizedBox(height: 12),
      Container(
        decoration: BoxDecoration(
          color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
          borderRadius: BorderRadius.circular(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows),
      ),
    ]);
  }
}

/// A row that does something when tapped: an icon, a label, and a chevron when it opens more.
class PanelRow extends StatelessWidget {
  const PanelRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.opens = false,
    this.destructive = false,
    this.detail,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool opens;
  final bool destructive;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final colour =
        destructive ? CupertinoColors.systemRed.resolveFrom(context) : CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      button: true,
      container: true,
      label: detail == null ? label : '$label, $detail',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ExcludeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Tokens.minTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Row(children: [
                SizedBox(
                    width: 26,
                    child: Icon(icon,
                        size: 22, color: destructive ? colour : CupertinoColors.systemBlue.resolveFrom(context))),
                const SizedBox(width: 12),
                Expanded(child: Text(label, style: TextStyle(fontSize: 17, color: colour))),
                if (detail != null) Text(detail!, style: TextStyle(fontSize: 17, color: secondary)),
                if (opens) ...[
                  const SizedBox(width: 6),
                  Icon(CupertinoIcons.chevron_forward,
                      size: 16, color: CupertinoColors.tertiaryLabel.resolveFrom(context)),
                ],
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row with a switch that changes in place; tapping anywhere on the row flips it.
class PanelSwitch extends StatelessWidget {
  const PanelSwitch({super.key, required this.icon, required this.label, required this.value, required this.onChanged});
  final IconData icon;
  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onChanged(!value),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Tokens.minTarget),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(children: [
              SizedBox(width: 26, child: Icon(icon, size: 22, color: CupertinoColors.systemBlue.resolveFrom(context))),
              const SizedBox(width: 12),
              Expanded(
                  child:
                      Text(label, style: TextStyle(fontSize: 17, color: CupertinoColors.label.resolveFrom(context)))),
              CupertinoSwitch(value: value, onChanged: onChanged),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Square tiles for quick actions (Insert Photo, Take Photo, Paste, Import Worksheet).
class PanelTiles extends StatelessWidget {
  const PanelTiles({super.key, required this.tiles});
  final List<(IconData, String, VoidCallback)> tiles;

  @override
  Widget build(BuildContext context) {
    if (tiles.isEmpty) return const SizedBox.shrink();
    final bg = CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context);
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    final label = CupertinoColors.label.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Wrap(spacing: 8, runSpacing: 8, children: [
        for (final (icon, name, run) in tiles)
          Semantics(
            button: true,
            container: true,
            label: name,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: run,
              child: ExcludeSemantics(
                child: Container(
                  width: 82,
                  constraints: const BoxConstraints(minHeight: 76),
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                  decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Icon(icon, size: 26, color: blue),
                    const SizedBox(height: 6),
                    Text(name, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: label, height: 1.15)),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

/// The four papers as small pictures of themselves; the current one is outlined.
class PaperPicker extends StatelessWidget {
  const PaperPicker({super.key, required this.value, required this.onChanged});
  final PaperStyle value;
  final ValueChanged<PaperStyle> onChanged;

  @override
  Widget build(BuildContext context) {
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    final label = CupertinoColors.label.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Row(children: [
        for (final p in PaperStyle.values)
          Expanded(
            child: Semantics(
              button: true,
              selected: p == value,
              container: true,
              label: '${p.label} paper',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => onChanged(p),
                child: ExcludeSemantics(
                  child: Column(children: [
                    Container(
                      width: 52,
                      height: 66,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                            color: p == value ? blue : CupertinoColors.separator.resolveFrom(context),
                            width: p == value ? 2.5 : 1),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: CustomPaint(painter: _PaperSample(p, Tokens.paper(context), Tokens.rule(context))),
                    ),
                    const SizedBox(height: 4),
                    Text(p.label,
                        style: TextStyle(
                            fontSize: 13,
                            color: p == value ? blue : label,
                            fontWeight: p == value ? FontWeight.w600 : null)),
                  ]),
                ),
              ),
            ),
          ),
      ]),
    );
  }
}

class _PaperSample extends CustomPainter {
  _PaperSample(this.style, this.paper, this.rule);
  final PaperStyle style;
  final Color paper, rule;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = paper);
    final line = Paint()
      ..color = rule
      ..strokeWidth = 1;
    switch (style) {
      case PaperStyle.blank:
        break;
      case PaperStyle.ruled:
        for (var y = 12.0; y < size.height; y += 8) {
          canvas.drawLine(Offset(4, y), Offset(size.width - 4, y), line);
        }
      case PaperStyle.grid:
        for (var y = 6.0; y < size.height; y += 8) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
        }
        for (var x = 6.0; x < size.width; x += 8) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), line);
        }
      case PaperStyle.dots:
        for (var y = 6.0; y < size.height; y += 8) {
          for (var x = 6.0; x < size.width; x += 8) {
            canvas.drawCircle(Offset(x, y), 1, Paint()..color = rule);
          }
        }
    }
  }

  @override
  bool shouldRepaint(_PaperSample old) => old.style != style || old.paper != paper || old.rule != rule;
}

/// Where the drawing tools sit, picked on a small picture of the screen: six spots, the
/// current one filled.
class ToolPlacePicker extends StatelessWidget {
  const ToolPlacePicker({super.key, required this.value, required this.onChanged});
  final ToolPlace value;
  final ValueChanged<ToolPlace> onChanged;

  static Alignment _spot(ToolPlace p) => switch (p) {
        ToolPlace.topLeft => Alignment.topLeft,
        ToolPlace.topRight => Alignment.topRight,
        ToolPlace.left => Alignment.centerLeft,
        ToolPlace.right => Alignment.centerRight,
        ToolPlace.bottomLeft => Alignment.bottomLeft,
        ToolPlace.bottomRight => Alignment.bottomRight,
      };

  @override
  Widget build(BuildContext context) {
    final blue = CupertinoColors.systemBlue.resolveFrom(context);
    final faint = CupertinoColors.tertiarySystemFill.resolveFrom(context);
    final edge = CupertinoColors.separator.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Column(children: [
        AspectRatio(
          aspectRatio: 4 / 3,
          child: Container(
            decoration: BoxDecoration(
              color: Tokens.paper(context),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: edge),
            ),
            padding: const EdgeInsets.all(6),
            child: Stack(children: [
              for (final p in ToolPlace.values)
                Align(
                  alignment: _spot(p),
                  child: Semantics(
                    button: true,
                    selected: p == value,
                    container: true,
                    label: 'Tools ${p.label}',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => onChanged(p),
                      child: ExcludeSemantics(
                        child: SizedBox(
                          width: p.vertical ? Tokens.minTarget : 88,
                          height: p.vertical ? 88 : Tokens.minTarget,
                          child: Center(
                            child: Container(
                              width: p.vertical ? 16 : 72,
                              height: p.vertical ? 72 : 16,
                              decoration: BoxDecoration(
                                color: p == value ? blue : faint,
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        Text('Tools: ${value.label}. You can also drag the tools by their handle.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: CupertinoColors.secondaryLabel.resolveFrom(context))),
      ]),
    );
  }
}

/// One tool in [ToolListEditor]: its name in settings, what it is called, and its picture.
typedef ToolEntry = ({String id, String label, Widget glyph});

/// The toolbar's tools in their order, each with a switch to show or hide it and a handle
/// to drag it up or down. VoiceOver users move a tool with the Move Up and Move Down actions.
class ToolListEditor extends StatelessWidget {
  const ToolListEditor({
    super.key,
    required this.tools,
    required this.hidden,
    required this.onReorder,
    required this.onHidden,
  });

  final List<ToolEntry> tools;
  final Set<String> hidden;
  final ValueChanged<List<String>> onReorder;
  final void Function(String id, bool hidden) onHidden;

  void _move(int from, int to) {
    final ids = [for (final t in tools) t.id];
    final id = ids.removeAt(from);
    ids.insert(to.clamp(0, ids.length), id);
    onReorder(ids);
  }

  @override
  Widget build(BuildContext context) {
    final shown = tools.length - hidden.length;
    return ReorderableList(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: tools.length,
      onReorderItem: _move,
      itemBuilder: (context, i) {
        final t = tools[i];
        final on = !hidden.contains(t.id);
        return Semantics(
          key: ValueKey(t.id),
          container: true,
          customSemanticsActions: {
            if (i > 0) const CustomSemanticsAction(label: 'Move Up'): () => _move(i, i - 1),
            if (i < tools.length - 1) const CustomSemanticsAction(label: 'Move Down'): () => _move(i, i + 1),
          },
          child: Container(
            color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
            constraints: const BoxConstraints(minHeight: Tokens.minTarget),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            child: Row(children: [
              SizedBox(width: 26, height: 26, child: t.glyph),
              const SizedBox(width: 12),
              Expanded(
                  child:
                      Text(t.label, style: TextStyle(fontSize: 17, color: CupertinoColors.label.resolveFrom(context)))),
              Semantics(
                container: true,
                label: 'Show ${t.label}',
                child: CupertinoSwitch(
                  value: on,
                  // The last tool shown stays: there is always something to write with.
                  onChanged: on && shown <= 1 ? null : (v) => onHidden(t.id, !v),
                ),
              ),
              ReorderableDragStartListener(
                index: i,
                child: Semantics(
                  container: true,
                  label: 'Reorder ${t.label}',
                  child: SizedBox(
                    width: Tokens.minTarget,
                    height: Tokens.minTarget,
                    child: Icon(CupertinoIcons.line_horizontal_3,
                        color: CupertinoColors.tertiaryLabel.resolveFrom(context)),
                  ),
                ),
              ),
            ]),
          ),
        );
      },
    );
  }
}
