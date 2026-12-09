/// Review screen: today's due concepts; tapping one shows its review item, rendered locally from
/// the signed content pack, with a Postpone button. No network. Every control has a text label
/// and a 44 point target.
library;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tokens.dart';
import 'retention_engine.dart';
import 'review_bank.dart';
import 'review_queue.dart';

class ReviewScreen extends StatelessWidget {
  const ReviewScreen({super.key, required this.controller, required this.bank});

  final ReviewQueueController controller;
  final ReviewBank bank;

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('Review')),
      child: SafeArea(
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) {
            final due = controller.due;
            if (due.isEmpty) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(Tokens.gapL),
                  child: Text(
                    'Nothing to review today.',
                    style: CupertinoTheme.of(context).textTheme.textStyle,
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }
            return ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(Tokens.gapL),
                  child: Semantics(
                    header: true,
                    child: Text(
                        due.length == 1
                            ? '1 review due today'
                            : '${due.length} reviews due today',
                        style: CupertinoTheme.of(context)
                            .textTheme
                            .navTitleTextStyle),
                  ),
                ),
                CupertinoListSection.insetGrouped(
                  children: [
                    for (final s in due)
                      CupertinoListTile(
                        title: Text(s.conceptId),
                        subtitle: Text('Due ${formatDay(s.due)}'),
                        trailing: const CupertinoListTileChevron(),
                        onTap: () =>
                            Navigator.of(context).push(CupertinoPageRoute<void>(
                          builder: (_) => ReviewItemScreen(
                              controller: controller,
                              bank: bank,
                              conceptId: s.conceptId),
                        )),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class ReviewItemScreen extends StatelessWidget {
  const ReviewItemScreen(
      {super.key,
      required this.controller,
      required this.bank,
      required this.conceptId});

  final ReviewQueueController controller;
  final ReviewBank bank;
  final String conceptId;

  @override
  Widget build(BuildContext context) {
    final itemId = controller.itemFor(conceptId);
    final text = itemId == null ? null : bank.render(conceptId, itemId);
    final theme = CupertinoTheme.of(context).textTheme;
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('Review'), previousPageTitle: 'Review'),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(Tokens.gapL),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(conceptId, style: theme.tabLabelTextStyle),
              const SizedBox(height: Tokens.gap),
              Semantics(
                liveRegion: true,
                child: Text(
                    text ??
                        'No review question is available for this topic yet.',
                    style: theme.navLargeTitleTextStyle),
              ),
              const SizedBox(height: Tokens.gapL * 2),
              Semantics(
                hint:
                    'Moves this review to tomorrow. Nothing is recorded against you.',
                child: CupertinoButton.filled(
                  minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                  onPressed: () async {
                    final nav = Navigator.of(context);
                    await controller.postpone(conceptId);
                    nav.pop();
                  },
                  child: const Text('Postpone'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
