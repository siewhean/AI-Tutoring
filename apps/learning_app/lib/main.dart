import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'learning_progress/review_bank.dart';
import 'learning_progress/review_queue.dart';
import 'notebook/notebook_controller.dart';
import 'notebook/notebook_screen.dart';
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
  late final Future<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)> _controller = _open();

  Future<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)> _open() async {
    final dir = await getApplicationDocumentsDirectory();
    final c = await NotebookController.open(File('${dir.path}/notebooks/p1.jsonl'));
    final (store, queue, bank) = await TutorSetup.openProgress(dir);
    final tutor = await TutorSetup.open(c, dir, evidenceStore: store, reviewQueue: queue);
    return (c, tutor, queue, bank);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<(NotebookController, TutorSession?, ReviewQueueController?, ReviewBank?)>(
      future: _controller,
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
        if (!snap.hasData) return const CupertinoPageScaffold(child: Center(child: CupertinoActivityIndicator()));
        final (controller, tutor, reviewQueue, reviewBank) = snap.data!;
        return NotebookScreen(
          controller: controller,
          tutor: tutor,
          reviewQueue: reviewQueue,
          reviewBank: reviewBank,
          title: 'Linear equations, page 1',
        );
      },
    );
  }
}
