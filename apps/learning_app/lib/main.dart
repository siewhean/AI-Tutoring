import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'learning_progress/review_bank.dart';
import 'learning_progress/review_queue.dart';
import 'notebook/notebook_controller.dart';
import 'notebook/notebook_screen.dart';
import 'notebook/page_nav.dart';
import 'tutor_session/tutor_session.dart';
import 'tutor_session/tutor_setup.dart';

void main() => runApp(const LearningApp());

class LearningApp extends StatelessWidget {
  const LearningApp({super.key});

  @override
  Widget build(BuildContext context) {
    // No app level appearance switch: the app follows the system light or dark setting.
    return const CupertinoApp(
      title: 'AI Learning Notebook',
      debugShowCheckedModeBanner: false,
      home: _Home(),
    );
  }
}

class _Home extends StatefulWidget {
  const _Home();

  @override
  State<_Home> createState() => _HomeState();
}

class _HomeState extends State<_Home> {
  // Pages are files p1.jsonl, p2.jsonl, ... in the notebooks folder; each has its own
  // operation log, progress store, and tutor session.
  int _page = 1;
  int _count = 1;
  late Future<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)> _current = _start();

  Future<Directory> _docs() => getApplicationDocumentsDirectory();

  Future<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)> _start() async {
    final dir = Directory('${(await _docs()).path}/notebooks');
    if (await dir.exists()) {
      final numbers = [
        for (final f in dir.listSync().whereType<File>())
          int.tryParse(RegExp(r'p(\d+)\.jsonl$').firstMatch(f.path)?.group(1) ?? ''),
      ].whereType<int>();
      if (numbers.isNotEmpty) _count = numbers.reduce((a, b) => a > b ? a : b);
    }
    return _open(_page);
  }

  Future<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)> _open(int n) async {
    final docs = await _docs();
    final c = await NotebookController.open(File('${docs.path}/notebooks/p$n.jsonl'), pageId: 'p$n');
    final (store, queue, bank) = await TutorSetup.openProgress(docs);
    final tutor = await TutorSetup.open(c, docs, evidenceStore: store, reviewQueue: queue);
    return (c, tutor, queue, bank);
  }

  /// Opens page [n] and closes the one being left once its screen is gone.
  Future<void> _go(int n) async {
    final old = _current;
    setState(() {
      _page = n;
      if (n > _count) _count = n;
      _current = _open(n);
    });
    final (c, tutor, _, _) = await old;
    tutor?.stop();
    await WidgetsBinding.instance.endOfFrame;
    tutor?.dispose();
    await c.close();
    c.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)>(
      future: _current,
      builder: (context, snap) {
        if (snap.hasError) {
          return CupertinoPageScaffold(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text('This notebook could not be opened: ${snap.error}. '
                    'Your other notebooks are not affected.'),
              ),
            ),
          );
        }
        if (!snap.hasData || snap.connectionState != ConnectionState.done) {
          return const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator()));
        }
        final (controller, tutor, reviewQueue, reviewBank) = snap.data!;
        return NotebookScreen(
          key: ValueKey(_page),
          controller: controller,
          tutor: tutor,
          reviewQueue: reviewQueue,
          reviewBank: reviewBank,
          title: 'Linear equations, page $_page',
          pages: PageNav(
            number: _page,
            count: _count,
            onPrevious: () => _go(_page - 1),
            onNext: () => _go(_page + 1),
            onAdd: () => _go(_count + 1),
          ),
        );
      },
    );
  }
}
