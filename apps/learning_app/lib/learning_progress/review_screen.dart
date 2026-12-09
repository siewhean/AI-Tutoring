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
  const ReviewScreen({super.key, required this.controller, required this.bank, this.onStartReview});

  final ReviewQueueController controller;
  final ReviewBank bank;
  final void Function(String equation, String prompt)? onStartReview;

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
                              conceptId: s.conceptId,
                              onStartReview: onStartReview),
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
      required this.conceptId,
      this.onStartReview});

  final ReviewQueueController controller;
  final ReviewBank bank;
  final String conceptId;
  final void Function(String equation, String prompt)? onStartReview;

  @override
  Widget build(BuildContext context) {
    final itemId = controller.itemFor(conceptId);
    final text = itemId == null ? null : bank.render(conceptId, itemId);
    final equation = itemId == null ? null : bank.equationText(conceptId, itemId);
    final theme = CupertinoTheme.of(context).textTheme;
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('Review'), previousPageTitle: 'Review'),
      child: SafeArea(
        child: SingleChildScrollView(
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
              if (onStartReview != null && text != null && equation != null) ...[
                CupertinoButton.filled(
                  minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                  onPressed: () {
                    onStartReview!(equation, text);
                    Navigator.of(context).popUntil((r) => r.isFirst);
                  },
                  child: const Text('Solve in Notebook'),
                ),
                const SizedBox(height: Tokens.gap),
              ],
              Semantics(
                hint:
                    'Moves this review to tomorrow. Nothing is recorded against you.',
                child: onStartReview != null && text != null && equation != null
                    ? CupertinoButton(
                        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                        onPressed: () async {
                          final nav = Navigator.of(context);
                          await controller.postpone(conceptId);
                          nav.pop();
                        },
                        child: const Text('Postpone'),
                      )
                    : CupertinoButton.filled(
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
