import 'package:cupertino_ui/cupertino_ui.dart';

import '../design/tokens.dart';
import 'clarify.dart';

/// The clarify and correction sheet (C06). For each line the tutor could not
/// read it shows the pack's prompt, then either the readings to pick from with
/// "That's Not What I Wrote", or a text field when there are no readings (the
/// server dropped any that could give the answer away, D01). Send returns the
/// answers by label.
class ClarifySheet extends StatefulWidget {
  const ClarifySheet({
    super.key,
    required this.form,
    required this.prompt,
    required this.onSend,
    required this.onCancel,
    this.printed = false,
  });

  /// The lines were read from a picture (a worksheet photo or document), not the student's
  /// writing, so the wording speaks of what the picture says.
  final bool printed;

  final ClarifyForm form;

  /// The pack's `clarify.confirm_line` text for a line position.
  final String Function(int position) prompt;

  final void Function(Map<String, String> answers) onSend;
  final VoidCallback onCancel;

  @override
  State<ClarifySheet> createState() => _ClarifySheetState();
}

class _ClarifySheetState extends State<ClarifySheet> {
  final Map<String, TextEditingController> _fields = {};

  @override
  void initState() {
    super.initState();
    widget.form.addListener(_changed);
  }

  @override
  void dispose() {
    widget.form.removeListener(_changed);
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _changed() => setState(() {});

  TextEditingController _field(String label) => _fields.putIfAbsent(label, TextEditingController.new);

  @override
  Widget build(BuildContext context) {
    final body = CupertinoTheme.of(context).textTheme.textStyle;
    final form = widget.form;
    return CupertinoPopupSurface(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(Tokens.gapL),
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final e in form.entries) ...[
                Text(widget.prompt(e.position), style: body.copyWith(fontWeight: FontWeight.w600)),
                const SizedBox(height: Tokens.gap),
                if (!e.typing) ...[
                  for (var i = 0; i < e.line.candidates.length; i++)
                    CupertinoButton(
                      key: ValueKey('candidate-${e.label}-$i'),
                      minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                      padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                      alignment: Alignment.centerLeft,
                      onPressed: () => form.choose(e.label, i),
                      child: Row(children: [
                        Icon(e.chosen == i ? CupertinoIcons.check_mark_circled_solid : CupertinoIcons.circle, size: 22),
                        const SizedBox(width: Tokens.gap),
                        Flexible(child: Text(e.line.candidates[i], semanticsLabel: '${widget.printed ? 'It says' : 'I wrote'} ${e.line.candidates[i]}')),
                      ]),
                    ),
                  CupertinoButton(
                    key: ValueKey('not-mine-${e.label}'),
                    minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                    padding: const EdgeInsets.symmetric(horizontal: Tokens.gap),
                    alignment: Alignment.centerLeft,
                    onPressed: () => form.notWhatIWrote(e.label),
                    child: Text(widget.printed ? "That's Not What It Says" : "That's Not What I Wrote"),
                  ),
                ] else
                  CupertinoTextField(
                    key: ValueKey('type-${e.label}'),
                    controller: _field(e.label),
                    placeholder: widget.printed ? 'Line ${e.position}, as printed' : 'Line ${e.position}, as you wrote it',
                    maxLength: maxConfirmedLength,
                    autocorrect: false,
                    enableSuggestions: false,
                    onChanged: (t) => form.type(e.label, t),
                  ),
                const SizedBox(height: Tokens.gapL),
              ],
              Wrap(alignment: WrapAlignment.end, spacing: Tokens.gap, runSpacing: Tokens.gap, children: [
                CupertinoButton(
                  minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                  onPressed: widget.onCancel,
                  child: const Text('Cancel'),
                ),
                CupertinoButton.filled(
                  key: const ValueKey('clarify-send'),
                  minimumSize: const Size(Tokens.minTarget, Tokens.minTarget),
                  onPressed: form.complete ? () => widget.onSend(form.answers()) : null,
                  child: const Text('Send'),
                ),
              ]),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
