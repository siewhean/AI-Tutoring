import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tokens.dart';

/// Where this page sits in the notebook and how to move. Null callbacks hide or disable
/// their buttons.
class PageNav {
  const PageNav({required this.number, required this.count, this.onPrevious, this.onNext, this.onAdd});

  final int number; // 1-based
  final int count;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;
  final VoidCallback? onAdd;
}

/// A small floating bar at the bottom of the page: previous, "Page 2 of 3", next, and a new
/// page after the last one. Kept low and centred, away from the writing hand's resting spot
/// at either side.
class PageNavBar extends StatelessWidget {
  const PageNavBar({super.key, required this.nav});
  final PageNav nav;

  @override
  Widget build(BuildContext context) {
    final label = CupertinoColors.label.resolveFrom(context);
    final faint = CupertinoColors.tertiaryLabel.resolveFrom(context);

    Widget button(IconData icon, String name, VoidCallback? onTap) => Semantics(
          button: true,
          enabled: onTap != null,
          label: name,
          child: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
            onPressed: onTap,
            child: ExcludeSemantics(child: Icon(icon, size: 22, color: onTap == null ? faint : label)),
          ),
        );

    final last = nav.number == nav.count;
    return Container(
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
        borderRadius: BorderRadius.circular(22),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 10, offset: Offset(0, 2))],
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        button(CupertinoIcons.chevron_up, 'Previous page', nav.number > 1 ? nav.onPrevious : null),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              'Page ${nav.number} of ${nav.count}',
              style: TextStyle(color: label),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
        if (last)
          button(CupertinoIcons.plus, 'New page', nav.onAdd)
        else
          button(CupertinoIcons.chevron_down, 'Next page', nav.onNext),
      ]),
    );
  }
}
