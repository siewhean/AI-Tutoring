import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/fluid_motion.dart';
import '../design/glass_surface.dart';
import '../design/tokens.dart';
import '../notebook/tutor_caption.dart';
import '../tutor_session/tutor_session.dart';
import 'conversation_model.dart';

/// Dedicated AI Tutor conversation pane paired alongside the Notes canvas.
///
/// Strictly closed-output: renders only [ConversationLog] entries populated from
/// signed `ContentPack` cards, fixed local notices, and student actions/queries.
class ConversationPanel extends StatefulWidget {
  const ConversationPanel({
    super.key,
    required this.log,
    required this.tutor,
    required this.onMark,
    required this.onHint,
    required this.onClose,
    this.onJumpToPage,
    this.onToggleTutorInk,
    this.tutorInkHidden = false,
    this.hasTutorInk = false,
  });

  final ConversationLog log;
  final TutorSession? tutor;
  final VoidCallback onMark;
  final VoidCallback onHint;
  final VoidCallback onClose;
  final void Function(int pageNumber)? onJumpToPage;
  final VoidCallback? onToggleTutorInk;
  final bool tutorInkHidden;
  final bool hasTutorInk;

  @override
  State<ConversationPanel> createState() => _ConversationPanelState();
}

class _ConversationPanelState extends State<ConversationPanel> {
  final TextEditingController _composer = TextEditingController();
  final ScrollController _scroll = ScrollController();
  int _lastEntryCount = 0;

  @override
  void initState() {
    super.initState();
    _lastEntryCount = widget.log.entries.length;
    widget.log.addListener(_changed);
    widget.tutor?.addListener(_changed);
  }

  @override
  void didUpdateWidget(ConversationPanel old) {
    super.didUpdateWidget(old);
    if (old.log != widget.log) {
      old.log.removeListener(_changed);
      widget.log.addListener(_changed);
    }
    if (old.tutor != widget.tutor) {
      old.tutor?.removeListener(_changed);
      widget.tutor?.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.log.removeListener(_changed);
    widget.tutor?.removeListener(_changed);
    _composer.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final count = widget.log.entries.length;
    final added = count > _lastEntryCount;
    _lastEntryCount = count;
    setState(() {});
    if (!added) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : const Duration(milliseconds: 220),
          curve: FluidMotion.easeOut,
        );
      }
    });
  }

  void _submit() {
    final t = widget.tutor;
    final text = _composer.text.trim();
    if (t == null || text.isEmpty) return;
    if (t.canTypeReply) {
      _composer.clear();
      unawaited(t.reply(text));
    } else if (t.canAsk) {
      _composer.clear();
      unawaited(t.ask(text));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tutor;
    final phase = t?.phase ?? TutorPhase.unavailable;
    final active = phase == TutorPhase.reading || phase == TutorPhase.checking || phase == TutorPhase.speaking;
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final tutorAccent = Tokens.tutorAccent.resolveFrom(context);
    final entries = widget.log.entries;

    return GlassSurface(
      borderRadius: 18,
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: Tokens.glassBorder.resolveFrom(context))),
            ),
            child: Row(
              children: [
                Icon(CupertinoIcons.sparkles, size: 18, color: tutorAccent),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('AI Tutor', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: label)),
                      Text(
                        _statusText(t, phase),
                        style: TextStyle(fontSize: 12, color: secondary),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (t != null && t.hasSpeech)
                  Semantics(
                    button: true,
                    label: t.speechEnabled ? 'Mute Tutor Voice' : 'Unmute Tutor Voice',
                    child: CupertinoButton(
                      minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                      padding: EdgeInsets.zero,
                      onPressed: t.toggleSpeech,
                      child: Icon(
                        t.speechEnabled ? CupertinoIcons.speaker_2 : CupertinoIcons.speaker_slash,
                        size: 20,
                        color: label,
                      ),
                    ),
                  ),
                if (widget.hasTutorInk && widget.onToggleTutorInk != null)
                  Semantics(
                    button: true,
                    label: widget.tutorInkHidden ? 'Show Tutor Ink' : 'Hide Tutor Ink',
                    child: CupertinoButton(
                      minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                      padding: EdgeInsets.zero,
                      onPressed: widget.onToggleTutorInk,
                      child: Icon(
                        widget.tutorInkHidden ? CupertinoIcons.eye_slash : CupertinoIcons.eye,
                        size: 20,
                        color: label,
                      ),
                    ),
                  ),
                Semantics(
                  button: true,
                  label: 'Close Conversation',
                  child: CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: EdgeInsets.zero,
                    onPressed: widget.onClose,
                    child: Icon(CupertinoIcons.xmark_circle_fill, size: 22, color: secondary),
                  ),
                ),
              ],
            ),
          ),

          // Message Timeline
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(CupertinoIcons.chat_bubble_2, size: 32, color: tutorAccent.withAlpha(180)),
                          const SizedBox(height: 10),
                          Text(
                            'Write your working on the page, box the question, then tap Mark.',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 14, color: secondary),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      final isLast = index == entries.length - 1;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: _EntryBubble(
                          entry: entry,
                          onJumpToPage: widget.onJumpToPage,
                          notWhatIWrote: isLast && t?.correctableLabel != null ? t!.notWhatIWrote : null,
                          solveTransfer:
                              isLast && t?.pendingTransfer != null ? () => unawaited(t!.focusTransferItem()) : null,
                        ),
                      );
                    },
                  ),
          ),

          // Active Thinking / Speaking Status Bar
          if (active)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              color: tutorAccent.withAlpha(20),
              child: Row(
                children: [
                  const CupertinoActivityIndicator(radius: 8),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      phase == TutorPhase.reading
                          ? 'Reading your line...'
                          : (phase == TutorPhase.checking ? 'Checking each step...' : 'Explaining on page...'),
                      style: TextStyle(fontSize: 13, color: tutorAccent, fontWeight: FontWeight.w500),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: t?.stop,
                    child:
                        Text('Stop', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: tutorAccent)),
                  ),
                ],
              ),
            ),

          // Quick Action Chips + Inline Composer
          Container(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: Tokens.glassBorder.resolveFrom(context))),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    _QuickChip(
                      label: active ? 'Stop' : 'Mark Work',
                      accent: true,
                      onPressed: active ? t?.stop : widget.onMark,
                    ),
                    _QuickChip(
                      label: 'Hint',
                      onPressed: active ? null : widget.onHint,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: CupertinoTextField(
                        controller: _composer,
                        maxLength: 500,
                        enabled: t != null,
                        placeholder:
                            t == null ? 'Tutor offline' : (t.canTypeReply ? 'Reply to tutor...' : 'Ask the tutor...'),
                        textInputAction: TextInputAction.send,
                        onSubmitted: (_) => _submit(),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Semantics(
                      button: true,
                      label: 'Send message',
                      child: FluidPressable(
                        enabled: t != null,
                        child: CupertinoButton(
                          minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                          padding: EdgeInsets.zero,
                          color: tutorAccent,
                          borderRadius: BorderRadius.circular(22),
                          onPressed: t == null ? null : _submit,
                          child:
                              Icon(CupertinoIcons.arrow_up, size: 20, color: Tokens.onTutorAccent.resolveFrom(context)),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _statusText(TutorSession? t, TutorPhase phase) {
    if (t == null) return 'Offline · Notebook still works';
    return switch (phase) {
      TutorPhase.idle => 'Ready',
      TutorPhase.reading => 'Reading your line',
      TutorPhase.checking => 'Checking each step',
      TutorPhase.speaking => 'Writing & speaking',
      TutorPhase.yourTurn => t.canTypeReply ? 'Waiting for your reply' : 'Your turn on page',
      TutorPhase.said => 'Ready',
      TutorPhase.unavailable => 'Offline',
    };
  }
}

class _EntryBubble extends StatelessWidget {
  const _EntryBubble({
    required this.entry,
    this.onJumpToPage,
    this.notWhatIWrote,
    this.solveTransfer,
  });

  final ConversationEntry entry;
  final void Function(int pageNumber)? onJumpToPage;
  final VoidCallback? notWhatIWrote;
  final VoidCallback? solveTransfer;

  @override
  Widget build(BuildContext context) {
    final label = CupertinoColors.label.resolveFrom(context);
    final secondary = CupertinoColors.secondaryLabel.resolveFrom(context);
    final tutorAccent = Tokens.tutorAccent.resolveFrom(context);

    if (entry.role == ConversationRole.student) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 270),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: tutorAccent.withAlpha(24),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tutorAccent.withAlpha(45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(entry.text, style: TextStyle(fontSize: 14, color: label)),
              if (onJumpToPage != null)
                Semantics(
                  button: true,
                  label: 'Jump to page ${entry.pageNumber}',
                  child: CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    onPressed: () => onJumpToPage!(entry.pageNumber),
                    child: Text(
                      'Page ${entry.pageNumber}',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: tutorAccent),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    if (entry.role == ConversationRole.system) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: CupertinoColors.tertiarySystemFill.resolveFrom(context),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(entry.text, style: TextStyle(fontSize: 13, color: secondary)),
      );
    }

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(context),
        borderRadius: BorderRadius.circular(14),
        border: Border(left: BorderSide(color: tutorAccent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (entry.detail != null && entry.detail != entry.text) ...[
            Text(entry.detail!, style: TextStyle(fontSize: 13, color: secondary)),
            const SizedBox(height: 6),
          ],
          Text(
            entry.text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: label),
          ),
          if (notWhatIWrote != null || solveTransfer != null) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (solveTransfer != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    color: tutorAccent.withAlpha(24),
                    borderRadius: BorderRadius.circular(10),
                    onPressed: solveTransfer,
                    child: Text('Solve Transfer on Page', style: TextStyle(fontSize: 13, color: tutorAccent)),
                  ),
                if (notWhatIWrote != null)
                  CupertinoButton(
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    onPressed: notWhatIWrote,
                    child: Text("That's Not What I Wrote", style: TextStyle(fontSize: 13, color: secondary)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _QuickChip extends StatelessWidget {
  const _QuickChip({required this.label, this.onPressed, this.accent = false});

  final String label;
  final VoidCallback? onPressed;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final tutorAccent = Tokens.tutorAccent.resolveFrom(context);
    return FluidPressable(
      enabled: onPressed != null,
      child: CupertinoButton(
        minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        color: accent ? tutorAccent.withAlpha(26) : CupertinoColors.tertiarySystemFill.resolveFrom(context),
        borderRadius: BorderRadius.circular(16),
        onPressed: onPressed,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: accent ? tutorAccent : CupertinoColors.label.resolveFrom(context),
          ),
        ),
      ),
    );
  }
}
