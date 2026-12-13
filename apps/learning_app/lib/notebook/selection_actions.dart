import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import 'notebook_controller.dart';
import 'page_painters.dart';

/// Actions for the lasso selection, floating just above it (or below when there is no room).
class SelectionActions extends StatelessWidget {
  const SelectionActions({super.key, required this.controller});
  final NotebookController controller;

  static const double width = 360, height = 52;

  static Widget positioned({
    required NotebookController controller,
    required Rect box,
    required PageTransform t,
    required Size view,
  }) {
    final top = t.toScreen(box.left, box.top), bottom = t.toScreen(box.right, box.bottom);
    final left = ((top.dx + bottom.dx) / 2 - width / 2).clamp(8.0, math.max(8.0, view.width - width - 8)).toDouble();
    var y = top.dy - height - 10;
    if (y < 8) y = math.min(bottom.dy + 10, view.height - height - 8);
    return Positioned(left: left, top: y, child: SelectionActions(controller: controller));
  }

  @override
  Widget build(BuildContext context) {
    final c = controller;
    final label = CupertinoColors.label.resolveFrom(context);
    Widget action(String name, IconData icon, Future<void> Function() run) => Semantics(
          button: true,
          label: name,
          child: CupertinoButton(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: run,
            child: ExcludeSemantics(child: Icon(icon, color: label, size: 22)),
          ),
        );
    return OriginPopover(
      child: GlassSurface(
        borderRadius: 14,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: SizedBox(
          height: height,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                onPressed: c.setQuestionFromSelection,
                child: Text('Set as Question', style: TextStyle(color: Tokens.tutorAccent.resolveFrom(context))),
              ),
              action('Duplicate', CupertinoIcons.plus_square_on_square, c.duplicateSelection),
              action('Delete', CupertinoIcons.trash, c.deleteSelection),
              for (var i = 0; i < Tokens.penColorHex.length; i++)
                Semantics(
                  button: true,
                  label: 'Make ${Tokens.penColorNames[i]}',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => c.recolorSelection(Tokens.penColorHex[i]),
                    child: SizedBox(
                      width: Tokens.minTarget,
                      height: Tokens.minTarget,
                      child: Center(
                        child: Container(
                          width: 20,
                          height: 20,
                          decoration: BoxDecoration(shape: BoxShape.circle, color: strokeColor(Tokens.penColorHex[i])),
                        ),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}
