/// The typed errors the tutor client can report. Each one maps to a
/// [TutorUiState]; none of them carries server text, so nothing the server
/// writes in an error body can reach the student (closed output).
enum TutorErrorCode {
  /// A later page revision was already answered, or the open question closed.
  stale,

  /// The turn belongs to a cancel epoch that has since risen; drop it.
  epoch,

  /// The open question does not accept this kind of reply.
  wrongInput,

  /// Another turn on this session is still running.
  busy,

  /// The daily turn cap or the monthly model budget is reached.
  quota,

  /// The network or the model provider is unavailable.
  offline,

  /// The tutor is switched off on the server (kill switch).
  disabled,

  /// The session timed out or is unknown; start a new one.
  expired,

  /// The token is missing, revoked or expired, or the invite was refused.
  forbidden,

  /// The device's content pack differs from the server's.
  pack,

  /// The request broke the contract (a client bug), or it was too large.
  badRequest,

  /// The server's answer broke the contract.
  protocol;

  /// The code for a server `error` value, or null if it is not one we know.
  static TutorErrorCode? fromWire(Object? wire) => switch (wire) {
        'stale' => stale,
        'epoch' => epoch,
        'wrong_input' => wrongInput,
        'busy' => busy,
        'quota' => quota,
        'offline' => offline,
        'disabled' => disabled,
        'expired' => expired,
        'forbidden' => forbidden,
        'pack' => pack,
        'bad_request' || 'too_large' || 'idempotency_mismatch' => badRequest,
        _ => null,
      };

  /// What the notebook shows for this error. The words for each state come
  /// from the content pack, never from the error.
  TutorUiState get uiState => switch (this) {
        stale => TutorUiState.markAgain,
        epoch => TutorUiState.none,
        wrongInput => TutorUiState.chooseInput,
        busy => TutorUiState.tryAgain,
        quota => TutorUiState.restForToday,
        offline => TutorUiState.offline,
        disabled => TutorUiState.paused,
        expired => TutorUiState.restartSession,
        forbidden => TutorUiState.signIn,
        pack => TutorUiState.updateContent,
        badRequest => TutorUiState.tryAgain,
        protocol => TutorUiState.tryAgain,
      };
}

/// The notebook states a tutor error can put the screen in.
enum TutorUiState {
  /// Nothing to show: a late answer from a cancelled turn was dropped.
  none,

  /// The page changed since the request; the student marks again.
  markAgain,

  /// Offer only the reply inputs the open question accepts.
  chooseInput,

  /// A short "try again" with a retry button.
  tryAgain,

  /// The tutor is resting for today; the notebook still works.
  restForToday,

  /// No connection; the notebook still works offline.
  offline,

  /// The tutor is paused by the operator.
  paused,

  /// Start a new session quietly and let the student retry.
  restartSession,

  /// The device needs a new invite.
  signIn,

  /// The content pack must be updated before tutoring.
  updateContent,
}

/// The result of one logical turn.
sealed class TurnOutcome {
  const TurnOutcome();
}

/// The server answered with a lesson event envelope that passed the turn
/// response schema. The lesson player validates it against the page before
/// playing it.
class EnvelopeOutcome extends TurnOutcome {
  const EnvelopeOutcome(this.envelope, this.verdict);
  final Map<String, Object?> envelope;
  final Map<String, Object?>? verdict;
}

/// One line the tutor could not read with confidence.
typedef ClarifyLine = ({String label, List<String> candidates, String problem});

/// The server needs the student to confirm what some lines say. An empty
/// candidate list means the student types the line.
class ClarifyOutcome extends TurnOutcome {
  const ClarifyOutcome(this.lines);
  final List<ClarifyLine> lines;
}

/// The turn failed with a typed error. [acceptedInputs] is set for
/// [TutorErrorCode.wrongInput]; [serverPackSha256] for [TutorErrorCode.pack].
class ErrorOutcome extends TurnOutcome {
  const ErrorOutcome(this.code, {this.acceptedInputs, this.serverPackSha256});
  final TutorErrorCode code;
  final Set<String>? acceptedInputs;
  final String? serverPackSha256;

  TutorUiState get uiState => code.uiState;

  @override
  String toString() => 'ErrorOutcome(${code.name})';
}

/// Thrown by redeem, start and cancel for a typed error.
class TutorException implements Exception {
  const TutorException(this.code, {this.serverPackSha256});
  final TutorErrorCode code;
  final String? serverPackSha256;

  @override
  String toString() => 'TutorException(${code.name})';
}
