import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/glass_surface.dart';
import '../design/tokens.dart';

/// What the tutor is doing. The strip is hidden in [idle].
enum TutorPhase {
  idle,
  reading,
  checking,
  speaking,
  yourTurn,

  /// The tutor finished; its last words (or a notice) stay in the strip.
  said,
  unavailable,
}

/// The caption strip under the toolbar. It always says "AI tutor" first
/// (HIG generative-ai.md: communicate where your app uses AI), names what is
/// happening instead of a vague spinner, and keeps Stop one tap away.
class TutorCaption extends StatelessWidget {
  const TutorCaption({
    super.key,
    required this.phase,
    this.detail,
    this.message,
    this.onStop,
    this.onTypeReply,
    this.onNotWhatIWrote,
    this.onSolveTransfer,
    this.onToggleTutorInk,
    this.onOpenConversation,
    this.tutorInkHidden = false,
  });

  final TutorPhase phase;
  final String? detail; // preceding SPEAK diagram explanation, rendered from the content pack
  final String? message; // rendered from the content pack, never model text
  final VoidCallback? onStop;
  final VoidCallback? onTypeReply;
  final VoidCallback? onNotWhatIWrote;
  final VoidCallback? onSolveTransfer;
  final VoidCallback? onToggleTutorInk;
  final VoidCallback? onOpenConversation;
  final bool tutorInkHidden;

  String get _status => switch (phase) {
        TutorPhase.idle => '',
        TutorPhase.reading => 'Reading your line',
        TutorPhase.checking => 'Checking each step',
        TutorPhase.speaking => '',
        TutorPhase.yourTurn =>
          onTypeReply == null ? 'Your turn — fix your line, then tap Mark' : 'Your turn',
        TutorPhase.said => '',
        TutorPhase.unavailable => 'The tutor is offline. Your notebook still works.',
      };

  @override
  Widget build(BuildContext context) {
    if (phase == TutorPhase.idle) return const SizedBox.shrink();
    final theme = CupertinoTheme.of(context);
    final body = theme.textTheme.textStyle; // Body style, scales with the text size setting
    final secondary = body.copyWith(color: CupertinoColors.secondaryLabel.resolveFrom(context));
    final active = phase == TutorPhase.reading || phase == TutorPhase.checking || phase == TutorPhase.speaking;

    return Semantics(
      container: true,
      liveRegion: true,
      label: 'AI tutor',
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Tokens.gap, vertical: 4),
        child: GlassSurface(
          borderRadius: 14,
          padding: const EdgeInsets.symmetric(horizontal: Tokens.gapL, vertical: Tokens.gap),
          child: SizedBox(
            width: double.infinity,
            child: Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: Tokens.gapL,
              runSpacing: Tokens.gap,
              children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(CupertinoIcons.sparkles, size: 20, color: Tokens.tutorAccent.resolveFrom(context)),
                  const SizedBox(width: Tokens.gap),
                  Text('AI tutor', style: body.copyWith(fontWeight: FontWeight.w600)),
                ]),
                if (_status.isNotEmpty) Text(_status, style: secondary),
                if (detail != null && detail != message) Text(detail!, style: secondary),
                if (message != null)
                  Text(
                    message!,
                    style: detail != null && detail != message ? body.copyWith(fontWeight: FontWeight.w500) : body,
                  ),
                if (phase == TutorPhase.yourTurn && onTypeReply != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onTypeReply,
                    child: const Text('Type Reply'),
                  ),
                if (onSolveTransfer != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onSolveTransfer,
                    child: const Text('Solve Transfer on Page'),
                  ),
                if (onNotWhatIWrote != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onNotWhatIWrote,
                    child: const Text("That's Not What I Wrote"),
                  ),
                if (onToggleTutorInk != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onToggleTutorInk,
                    child: Text(tutorInkHidden ? 'Show Tutor Ink' : 'Hide Tutor Ink'),
                  ),
                if (onOpenConversation != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onOpenConversation,
                    child: Text('Open Chat', style: TextStyle(color: Tokens.tutorAccent.resolveFrom(context))),
                  ),
                if (phase == TutorPhase.unavailable && onStop != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onStop,
                    child: const Text('Close'),
                  ),
                if (active && onStop != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    onPressed: onStop,
                    child: const Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(CupertinoIcons.stop_fill, size: 18),
                      SizedBox(width: 6),
                      Text('Stop'),
                    ]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
