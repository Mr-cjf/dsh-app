/// Frozen SDK contract for the mux state machine that will replace the
/// imperative bookkeeping inside [DshMux].
///
/// This library is the Dart-facing half of the split: a synchronous,
/// side-effect-free core ([MuxMachine]) that turns typed inputs into ordered
/// typed actions ([MuxAction]). The Dart shell executes the actions against
/// the carrier, completers, stream controllers and timers. A later generation
/// moves the core to Rust (FRB) without changing these SDK names; Rust types
/// will be generated as `Core*` / `Api*`, so no Dart type here is prefixed.
///
/// Division of ownership (frozen by this contract):
/// * Core: connection phase, attempt/link/effect tokens, first-item `ready`
///   acceptance, generation numbers, retry counters and logical timers,
///   waiter membership, pending/opening/opened/terminal stream flows, the
///   uplink queue and pending-request order.
/// * Dart shell: `DshCarrier` / `DshMuxLink` instances, `Completer`s and
///   `StreamController`s, UUID generation (`MuxStreamId` values), the
///   [MuxObjectTable] for payloads/errors/events, the single immutable
///   `MuxGeneration` instance and all read-only projections.
///
/// Hard rules carried by the types:
/// * [MuxMachine.step] is synchronous and never awaits. A returned [MuxTurn]
///   is ordered and may be interrupted by a re-entrant step caused by an
///   effect callback (a link may deliver a frame or a loss from inside
///   `start` / `open` / `send`).
/// * Every I/O effect carries a `MuxLinkToken` (and `MuxAttemptToken` when it
///   opens an attempt) plus a `MuxEffectToken`. The shell reports exactly one
///   [IoOutcome] (or the dedicated `LinkOpened` / `LinkOpenFailed` /
///   `LinkStarted` completion); outcomes for an evicted attempt/link/effect
///   are rejected by the core and never revive old state.
/// * Effects settle as soon as the shell has a definite result. `start`,
///   `open`, `sendItem`, `endUplink` and `cancel` are synchronous `void`
///   carrier calls: the shell reports the matching outcome from inside the
///   action (a re-entrant [MuxMachine.step]) before running the next action.
///   `openLink` is a `Future` and settles as `LinkOpened` / `LinkOpenFailed`;
///   `start` settles as `LinkStarted`; `close` returns a `Future` and may
///   settle later. The core emits a dependent link effect only after the
///   previous one settled.
/// * Wire stream ids stay the UUID string produced by Dart ([MuxStreamId]);
///   attempt/link/effect/timer tokens are separate opaque integers.
/// * Generation numbers are `BigInt` (u64 in Rust). The Dart adapter narrows
///   once when constructing the legacy `MuxGeneration` (its `number` is an
///   `int`); nothing here is a global large integer.
/// * Payloads cross the boundary only as [MuxObjectRef] ids into the
///   [MuxObjectTable]. Error `details`, unknown `raw` maps, explicit JSON
///   `null` and original exception/cause objects are never JSON round-tripped;
///   [MuxPayloadAbsent] distinguishes "no value" from a ref that holds null.
/// * This file imports nothing, in particular not `mux.dart`: the legacy
///   `MuxGeneration` identity must stay a single Dart instance and the
///   eventual `mux.dart` integration must not create an import cycle.
/// * The machine owns generation numbers and ready acceptance. The legacy
///   `MuxReadyState` path stays compatible only while no machine is installed
///   and must never be combined with a native machine factory.
library;

/// Creates one machine per `DshMux`. The factory is constructed by `DshMux`
/// from its real `MuxOptions` plus `carrier.supportsUplink`; application code
/// never guesses uplink capability.
typedef MuxMachineFactory = MuxMachine Function(MuxMachineConfig config);

/// The synchronous core. Implementations must not perform I/O, await, or
/// touch the carrier; they only consume [MuxInput] and emit [MuxAction]s.
abstract interface class MuxMachine {
  /// Advances the core and returns the ordered actions to execute.
  ///
  /// May be called re-entrantly from inside an action callback (for example a
  /// link that synchronously reports a frame from `open`). Inputs are
  /// processed in call order. Calling `step` after [dispose] is a caller bug.
  MuxTurn step(MuxInput input);

  /// Releases core-internal state. The Dart shell still owns and clears the
  /// [MuxObjectTable], carrier and timers; [dispose] does not emit actions.
  void dispose();
}

/// One synchronous step result: ordered actions plus an optional rejection of
/// the synchronous API call that produced the input (for example
/// `MuxStream.send` on a closed stream).
final class MuxTurn {
  MuxTurn(List<MuxAction> actions, {this.rejection, this.claim})
    : actions = List<MuxAction>.unmodifiable(actions) {
    assert(rejection == null || actions.isEmpty, 'a rejected call must not change state');
  }

  final List<MuxAction> actions;

  /// Set when the API call cannot be accepted. The adapter maps it to the
  /// legacy exception; the core state is unchanged.
  final MuxRejection? rejection;

  /// Turn-level claim decision, mirroring the Rust `ApiMuxTurn.claim`
  /// `Option<bool>`:
  /// * `null` — not a claim turn (the ordinary case);
  /// * `true` — a ticket was granted exactly once and its action may run;
  /// * `false` — the ticket was revoked; the shell skips every ticketed action
  ///   in this turn without reporting an outcome, but still executes any
  ///   [ReleaseObjects] the kernel emits as cleanup.
  ///
  /// The Dart reference machine never sets it (it has no ticket mechanism);
  /// a native machine produces it for [ClaimAction] inputs.
  final bool? claim;
}

/// Synchronous API rejections, expressed without importing Dart exception
/// types. Mapping in the Dart shell:
/// * [muxClosed] -> `DshClosedException('mux closed')`
/// * [streamClosed] -> `StateError('stream <endpoint> is closed')`
/// * [unsupportedUplink] -> `UnsupportedError` (checked first, as today)
enum MuxRejection { muxClosed, streamClosed, unsupportedUplink }

/// Immutable snapshot of the options a machine needs. The Dart shell builds it
/// from the real `MuxOptions` (microsecond values) plus
/// `carrier.supportsUplink`.
final class MuxMachineConfig {
  MuxMachineConfig({
    required this.readyTimeoutMicros,
    required this.pingIntervalMicros,
    required List<int> retryCapsMicros,
    required this.autoReconnect,
    required this.supportsUplink,
  }) : retryCapsMicros = List<int>.unmodifiable(retryCapsMicros) {
    assert(retryCapsMicros.isNotEmpty, 'retryCaps must have at least one tier');
    assert(retryCapsMicros.every((cap) => cap >= 0), 'retry caps are non-negative');
  }

  /// Deadline for the `$events` `ready` item after the link opens.
  final int readyTimeoutMicros;

  /// Carrier ping cadence; informational for `carrier.openLink(options)`,
  /// the core does not schedule pings itself.
  final int pingIntervalMicros;

  /// Backoff caps per retry tier, in order; the last one repeats.
  final List<int> retryCapsMicros;

  final bool autoReconnect;

  /// Mirrors `DshCarrier.supportsUplink`. `SendItemRequested` on a machine
  /// without uplink is rejected with [MuxRejection.unsupportedUplink];
  /// `EndUplinkRequested` is a no-op.
  final bool supportsUplink;
}

/// Core connection phase, mapped 1:1 to the legacy `DshConnectionState`.
enum MuxConnectionState { idle, connecting, connected, reconnecting, unauthorized, closed }

/// Why a logical timer was armed. The core owns the deadline and the token;
/// the shell only turns [ArmTimer] into a real `Timer` on the injected
/// monotonic clock and reports [TimerFired].
enum MuxTimerPurpose { readyTimeout, retryBackoff, waiterTimeout }

/// Result report for one executed I/O effect.
enum MuxIoStatus { ok, failed }

/// Stable Dart-side id of one retained object. Never reused; ids are monotonic
/// per [MuxObjectTable]. Zero-cost wrapper over the table index.
extension type const MuxObjectRef(int value) {}

/// Wire logical-stream id: the RFC 4122 UUID string generated by Dart and sent
/// as `streamId` (`$events` included). Not a numeric surrogate.
extension type const MuxStreamId(String value) {}

/// Wire request id (`eventId`) of a waterfall/approval/question event.
extension type const MuxRequestId(String value) {}

/// Id of one ready waiter created by the shell for a `ready()` call.
extension type const MuxWaiterId(int value) {}

/// One physical link-open attempt decided by the core.
extension type const MuxAttemptToken(int value) {}

/// One physical link instance accepted by the core from `LinkOpened`.
extension type const MuxLinkToken(int value) {}

/// One executed I/O effect (open/start/openEvents/openStream/sendItem/
/// endUplink/cancelStream/closeLink). Used to reject stale [IoOutcome]s.
extension type const MuxEffectToken(int value) {}

/// One logical timer armed by the core. Distinct from attempt/link/effect.
extension type const MuxTimerToken(int value) {}

/// One jitter sampling request. Distinct from attempt/link/effect/timer.
extension type const MuxJitterToken(int value) {}

/// A payload passed across the boundary. Absence and explicit null are
/// different cases:
/// * [MuxPayloadAbsent]: the wire/API value is missing;
/// * [MuxPayloadRef] pointing at an object that happens to be `null`: the
///   value is present and is JSON `null`.
sealed class MuxPayload {
  const MuxPayload();

  /// Shared constant for "no value".
  static const MuxPayload absent = MuxPayloadAbsent();
}

final class MuxPayloadAbsent extends MuxPayload {
  const MuxPayloadAbsent();
}

final class MuxPayloadRef extends MuxPayload {
  const MuxPayloadRef(this.ref);

  final MuxObjectRef ref;
}

/// Error classification. Rust never invents Dart exceptions; the Dart shell
/// maps these fields to `DshException` subclasses and prefers [cause] (the
/// original Dart object) when present.
enum MuxErrorKind {
  closed,
  transport,
  protocol,
  carrierLost,
  remote,
  http,
  refused,

  /// Anything the carrier threw that is not a `DshException`.
  unknown,
}

/// Protocol description of one failure plus references to the original Dart
/// objects. `details` keeps the exact `error.details` object (usually a map),
/// `cause` keeps the original exception/cause object; neither is serialized.
final class MuxError {
  const MuxError({
    required this.kind,
    required this.message,
    this.code,
    this.httpStatus,
    this.details = MuxPayload.absent,
    this.cause = MuxPayload.absent,
  });

  final MuxErrorKind kind;
  final String message;

  /// Remote `code` or carrier refusal code, when the wire/carrier supplied one.
  final String? code;

  /// HTTP status for [MuxErrorKind.http].
  final int? httpStatus;

  /// Original `error.details` value, by reference.
  final MuxPayload details;

  /// Original cause / exception object, by reference.
  final MuxPayload cause;

  /// HTTP 401/403 or a carrier refusal: retrying cannot succeed without user
  /// action, the mux stops in [MuxConnectionState.unauthorized].
  bool get isUnauthorized =>
      kind == MuxErrorKind.refused || (kind == MuxErrorKind.http && (httpStatus == 401 || httpStatus == 403));
}

/// Payload of a committed ready generation. `number` is a u64 in Rust; the
/// Dart shell narrows it once when building the legacy `MuxGeneration`.
final class MuxGenerationInfo {
  MuxGenerationInfo({required this.number, required this.clientId, required this.home})
    : assert(number >= BigInt.one, 'generations start at 1');

  final BigInt number;
  final String clientId;
  final String home;
}

/// Metadata of the accepted `ready` item.
final class MuxReadyInfo {
  const MuxReadyInfo({required this.clientId, required this.home});

  final String clientId;
  final String home;
}

/// What the core needs to know about one parsed `$events` item; the parsed
/// `HostEvent` object itself stays in Dart behind [MuxHostEvent.eventRef].
enum MuxHostEventKind {
  /// First item of a generation; a non-`ready` item before the first ready is
  /// a protocol failure, and a repeated `ready` while a generation is live is
  /// published as an ordinary host event.
  ready,

  /// `approval/request` waterfall: enters pending requests.
  approvalRequest,

  /// `user-questions/request` waterfall: enters pending requests.
  userQuestionRequest,

  /// `cancel` item or local resolution: leaves pending requests.
  requestCancelled,

  /// Unknown waterfall with an `eventId`: enters pending requests.
  pendingUnknown,

  /// Everything else (emit events, unknown items without an event id):
  /// published only, never pending.
  other,
}

/// Parsed `$events` item plus the protocol metadata the core needs.
final class MuxHostEvent {
  const MuxHostEvent({required this.eventRef, required this.kind, this.requestId, this.ready})
    : assert(
        (kind == MuxHostEventKind.ready) == (ready != null),
        'only ready carries MuxReadyInfo',
      ),
      assert(
        (kind != MuxHostEventKind.approvalRequest &&
                kind != MuxHostEventKind.userQuestionRequest &&
                kind != MuxHostEventKind.requestCancelled) ||
            requestId != null,
        'pending-mutating kinds carry a request id',
      );

  /// The parsed `HostEvent` instance, retained in [MuxObjectTable].
  final MuxObjectRef eventRef;
  final MuxHostEventKind kind;

  /// `eventId` for approval/question/cancel and unknown waterfalls.
  final MuxRequestId? requestId;

  /// Present exactly for [MuxHostEventKind.ready].
  final MuxReadyInfo? ready;
}

/// One inbound mux frame, already decoded by the Dart shell.
sealed class MuxFrame {
  const MuxFrame();
}

/// `{type: item}` on a logical stream. [value] preserves absent vs null.
final class MuxItemFrame extends MuxFrame {
  const MuxItemFrame(this.value);

  final MuxPayload value;
}

/// `{type: end}` on a logical stream.
final class MuxEndFrame extends MuxFrame {
  const MuxEndFrame();
}

/// `{type: error}` on a logical stream; details/cause stay by reference.
final class MuxErrorFrame extends MuxFrame {
  const MuxErrorFrame(this.error);

  final MuxError error;
}

/// A parsed `$events` item.
final class MuxHostFrame extends MuxFrame {
  const MuxHostFrame(this.event);

  final MuxHostEvent event;
}

// ---------------------------------------------------------------------------
// Inputs
// ---------------------------------------------------------------------------

/// One synchronous event fed to [MuxMachine.step].
///
/// Every input carries the shell's monotonic clock reading in microseconds so
/// the core can compute deadlines deterministically; the core never reads a
/// clock itself. Payload-bearing inputs transfer their [MuxObjectRef]s to the
/// core: the core either keeps them reachable through later actions or releases
/// them with [ReleaseObjects]. The shell must not release a ref it handed over.
sealed class MuxInput {
  const MuxInput(this.nowMicros);

  final int nowMicros;
}

/// `DshMux.ready()` was called. The shell already registered a waiter id and
/// retained nothing; [timeoutMicros] is the per-call timeout (null = only the
/// machine-wide ready timeout applies).
///
/// Semantics: in [MuxConnectionState.connected] the waiter completes with the
/// current generation; in [MuxConnectionState.unauthorized] it fails
/// immediately with the last error; in [MuxConnectionState.closed] it fails
/// with the closed error; otherwise it joins the waiter set and the machine
/// starts connecting when idle.
final class ReadyRequested extends MuxInput {
  const ReadyRequested(super.nowMicros, {required this.waiter, this.timeoutMicros});

  final MuxWaiterId waiter;
  final int? timeoutMicros;
}

/// The shell timer armed for a waiter deadline fired. The core fails that
/// waiter (if it is still waiting) with a transport error carrying the
/// machine's last failure as description; the shell's projection supplies the
/// legacy cause object, the core leaves `cause` absent.
final class WaiterTimedOut extends MuxInput {
  const WaiterTimedOut(super.nowMicros, this.waiter);

  final MuxWaiterId waiter;
}

/// `DshMux.reconnect()` was called: abandon the current generation/link and
/// start a new attempt regardless of [MuxMachineConfig.autoReconnect].
final class ReconnectRequested extends MuxInput {
  const ReconnectRequested(super.nowMicros);
}

/// `DshMux.close()` was called. Terminal: fail streams, pending opens and
/// waiters, close the link (code 1000) and publish [MuxConnectionState.closed].
final class CloseRequested extends MuxInput {
  const CloseRequested(super.nowMicros);
}

/// `MuxStream` open request from the public API. [payload] references the
/// `{'args': ...}` map handed to `link.open`; [endpoint] is the session
/// endpoint. The core generates/records the stream state; while no link is
/// usable the stream stays queued and is retried on the next accepted ready.
final class OpenStreamRequested extends MuxInput {
  const OpenStreamRequested(
    super.nowMicros, {
    required this.stream,
    required this.endpoint,
    required this.payload,
  });

  final MuxStreamId stream;
  final String endpoint;
  final MuxObjectRef payload;
}

/// `MuxStream.send()` was called. Ownership of [value] passes to the core.
/// Rejections are returned through [MuxTurn.rejection] with the same
/// precedence as today: unsupported uplink first, then closed stream.
final class SendItemRequested extends MuxInput {
  const SendItemRequested(super.nowMicros, {required this.stream, required this.value});

  final MuxStreamId stream;
  final MuxObjectRef value;
}

/// `MuxStream.endUplink()` was called. Non-sticky: repeated calls are
/// accepted, and sending after end is still allowed (matches today).
final class EndUplinkRequested extends MuxInput {
  const EndUplinkRequested(super.nowMicros, {required this.stream});

  final MuxStreamId stream;
}

/// `MuxStream.cancel()` was called. Only a dispatched/opened, live stream
/// emits a wire `cancel`; a queued open is simply dropped locally.
final class CancelStreamRequested extends MuxInput {
  const CancelStreamRequested(super.nowMicros, {required this.stream});

  final MuxStreamId stream;
}

/// The shell's `carrier.openLink` returned a link for [attempt]. The link is
/// not listening yet; the core records it and emits `StartLink`.
final class LinkOpened extends MuxInput {
  const LinkOpened(super.nowMicros, {required this.attempt, required this.link});

  final MuxAttemptToken attempt;
  final MuxLinkToken link;
}

/// `carrier.openLink` failed for [attempt]. HTTP 401/403/refusal is terminal
/// (`unauthorized`); other failures schedule a retry per config.
final class LinkOpenFailed extends MuxInput {
  const LinkOpenFailed(super.nowMicros, {required this.attempt, required this.failure});

  final MuxAttemptToken attempt;
  final MuxError failure;
}

/// The shell's `link.start(...)` completed; the link is now listening.
/// [eventsStreamId] is the `$events` stream id this attempt opened (generated
/// by Dart before the step that emitted `StartLink`/`OpenEvents`).
final class LinkStarted extends MuxInput {
  const LinkStarted(super.nowMicros, {required this.link, required this.eventsStreamId});

  final MuxLinkToken link;
  final MuxStreamId eventsStreamId;
}

/// One decoded frame arrived on [link] for logical stream [stream].
///
/// May be reported synchronously from inside `open`/`sendItem`/`start`; such
/// inputs are processed before the shell continues, and their actions precede
/// the outcome of the enclosing effect. A frame whose stream is unknown,
/// terminal or already cancelled is ignored (its referenced objects are
/// released by the core).
final class FrameReceived extends MuxInput {
  const FrameReceived(super.nowMicros, {required this.link, required this.stream, required this.frame});

  final MuxLinkToken link;
  final MuxStreamId stream;
  final MuxFrame frame;
}

/// The link reported `onLost`. The core invalidates the attempt/link tokens,
/// fails live streams (not queued opens), settles waiters and either goes
/// `reconnecting` (running with auto reconnect) or `idle`.
final class LinkLost extends MuxInput {
  const LinkLost(super.nowMicros, {required this.link, required this.failure});

  final MuxLinkToken link;
  final MuxError failure;
}

/// One logical timer fired. Stale timers (superseded tokens) are rejected.
final class TimerFired extends MuxInput {
  const TimerFired(super.nowMicros, this.timer);

  final MuxTimerToken timer;
}

/// The shell sampled its `Random` for a [SampleJitter] request.
/// [sample] is in `[0, 1)`; the core owns the 50%-100% mapping and rounding.
final class JitterSampled extends MuxInput {
  const JitterSampled(super.nowMicros, {required this.jitter, required this.sample})
    : assert(sample >= 0 && sample < 1, 'sample must be uniform in [0, 1)');

  final MuxJitterToken jitter;
  final double sample;
}

/// Completion of one I/O effect. Exactly one outcome per effect token; an
/// outcome for an evicted token is ignored by the core. [failure] is present
/// exactly when [status] is [MuxIoStatus.failed].
final class IoOutcome extends MuxInput {
  const IoOutcome(super.nowMicros, {required this.effect, required this.status, this.failure})
    : assert((status == MuxIoStatus.failed) == (failure != null), 'failure iff failed');

  final MuxEffectToken effect;
  final MuxIoStatus status;
  final MuxError? failure;
}

/// A pending request left the pending set without a wire `cancel` frame
/// (`DshMux.resolvePendingRequest`). The core removes [requestId] if it is
/// pending and publishes [cancelledEvent] unconditionally, matching the legacy
/// method even when the id was not pending. If the machine is closed the event
/// is not published and the ref is released instead.
final class ResolvePendingRequest extends MuxInput {
  const ResolvePendingRequest(super.nowMicros, {required this.requestId, required this.cancelledEvent});

  final MuxRequestId requestId;
  final MuxObjectRef cancelledEvent;
}

/// The shell asks permission to run one ticketed action before touching the
/// carrier. Mirrors the Rust `ClaimAction { ticket }` input.
///
/// A ticket is granted exactly once; [MuxTurn.claim] reports the outcome
/// (`true` = run now, `false` = revoked, skip). Network-action tickets equal
/// their [MuxEffectToken] value; local projections (`PublishGeneration` /
/// `PublishHostEvent`) carry their own ticket.
final class ClaimAction extends MuxInput {
  const ClaimAction(super.nowMicros, this.ticket);

  final int ticket;
}

/// One ticketed action finished executing; the shell reports it so the core can
/// settle the ticket and release its pinned refs. Mirrors the Rust
/// `ActionDone { ticket }` input, used for the two local projections.
final class ActionDone extends MuxInput {
  const ActionDone(super.nowMicros, this.ticket);

  final int ticket;
}

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

/// One ordered instruction from the core to the Dart shell.
///
/// Execution contract:
/// * Execute actions strictly in list order, synchronously, before running
///   another [MuxMachine.step]. Do not merge, reorder or defer them.
/// * Execution may call back into [MuxMachine.step] (a link delivering a frame
///   or a loss from inside `open` / `sendItem` / `start`, a controller
///   callback). Such inputs are handled immediately; the nested actions run
///   before the enclosing action returns. The core rejects outcomes whose
///   attempt/link/effect/timer token was evicted by that re-entrancy.
/// * A ref is valid until a [ReleaseObjects] action names it. Resolve refs
///   inside the action that needs them ([DeliverItem], [FailStream],
///   [PublishHostEvent], error details/cause); a later lookup must throw
///   ([MuxObjectTable.lookup] raises [StateError] after release).
sealed class MuxAction {
  const MuxAction();
}

/// Project the connection phase onto `DshMux.state`.
final class PublishState extends MuxAction {
  const PublishState(this.state);

  final MuxConnectionState state;
}

/// Build and keep the single Dart `MuxGeneration` instance for a new ready
/// generation: `number.toInt()`, `clientId`, `home`. The core has already
/// incremented its `BigInt` counter; the shell asserts the narrowing range.
final class CommitGeneration extends MuxAction {
  const CommitGeneration(this.generation);

  final MuxGenerationInfo generation;
}

/// Drop the Dart `MuxGeneration` instance of [number] (link loss / close /
/// reconnect). The adapter must not rebuild it later: `identical(provenance)`
/// is a Dart-side identity and is not reconstructible across FFI.
final class RevokeGeneration extends MuxAction {
  const RevokeGeneration(this.number);

  final BigInt number;
}

/// Complete one ready waiter with the committed generation. The shell must
/// complete with the very instance created for that [CommitGeneration].
final class CompleteWaiter extends MuxAction {
  const CompleteWaiter({required this.waiter, required this.generation});

  final MuxWaiterId waiter;
  final MuxGenerationInfo generation;
}

/// Fail one ready waiter (closed, unauthorized, transport, timeout, refusal).
final class FailWaiter extends MuxAction {
  const FailWaiter({required this.waiter, required this.error});

  final MuxWaiterId waiter;
  final MuxError error;
}

/// `carrier.openLink(options)` for [attempt]. The link completion arrives as
/// [LinkOpened] or [LinkOpenFailed] (not [IoOutcome]); the shell stores the
/// attempt/link/effect triple until then.
final class OpenLink extends MuxAction {
  const OpenLink({required this.attempt, required this.link, required this.effect, this.ticket});

  final MuxAttemptToken attempt;
  final MuxLinkToken link;
  final MuxEffectToken effect;

  /// Non-null when this action is a claim turn's single ticketed action: the
  /// shell must obtain [ClaimAction] with this ticket before calling the
  /// carrier. Network ticket equals [effect]; `null` means untracked.
  final int? ticket;
}

/// `link.start(onFrame: ..., onLost: ...)` for an accepted link. `start` is a
/// synchronous `void`; it settles as [LinkStarted], not [IoOutcome]. Frames and
/// losses raised from inside it are reported first and are processed before the
/// enclosing `StartLink`. The shell generates the `$events` UUID and reports it
/// in [LinkStarted].
final class StartLink extends MuxAction {
  const StartLink({required this.link, required this.effect, this.ticket});

  final MuxLinkToken link;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.open(streamId: eventsStreamId, endpoint: '$events', payload)` for the
/// host-event stream. The events stream id is the one the shell generated for
/// this attempt and reported in [LinkStarted].
final class OpenEvents extends MuxAction {
  const OpenEvents({required this.link, required this.stream, required this.effect, this.ticket});

  final MuxLinkToken link;
  final MuxStreamId stream;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.close(code, reason)`. Codes remain the legacy ones: 1000 close(),
/// 4000 reconnect, 4001 ready timeout, 4002 protocol failure, 4003 `$events`
/// ended.
final class CloseLink extends MuxAction {
  const CloseLink({required this.link, required this.effect, required this.code, required this.reason, this.ticket});

  final MuxLinkToken link;
  final MuxEffectToken effect;
  final int code;
  final String reason;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.open(streamId, endpoint, payload)` for one logical stream. Emitted
/// one per open, in request order, only for streams that were never
/// dispatched. A stream is `opened` only after [IoOutcome] with
/// [MuxIoStatus.ok]; while pending it may still receive inbound frames. The
/// core waits for that outcome before dispatching the next queued open. A
/// dispatched or partially successful open is never replayed on the next
/// link.
final class OpenStream extends MuxAction {
  const OpenStream({
    required this.link,
    required this.stream,
    required this.endpoint,
    required this.payload,
    required this.effect,
    this.ticket,
  });

  final MuxLinkToken link;
  final MuxStreamId stream;
  final String endpoint;
  final MuxObjectRef payload;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.sendItem(streamId, value)` for a queued uplink item.
final class SendItem extends MuxAction {
  const SendItem({
    required this.link,
    required this.stream,
    required this.value,
    required this.effect,
    this.ticket,
  });

  final MuxLinkToken link;
  final MuxStreamId stream;
  final MuxObjectRef value;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.endUplink(streamId)`.
final class EndUplink extends MuxAction {
  const EndUplink({required this.link, required this.stream, required this.effect, this.ticket});

  final MuxLinkToken link;
  final MuxStreamId stream;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// `link.cancel(streamId)` for a dispatched/open, live stream.
final class CancelStream extends MuxAction {
  const CancelStream({required this.link, required this.stream, required this.effect, this.ticket});

  final MuxLinkToken link;
  final MuxStreamId stream;
  final MuxEffectToken effect;

  /// See [OpenLink.ticket].
  final int? ticket;
}

/// Deliver one inbound item to the stream controller (resolve [value] now).
final class DeliverItem extends MuxAction {
  const DeliverItem({required this.stream, required this.value});

  final MuxStreamId stream;
  final MuxPayload value;
}

/// Close the stream controller gracefully (`{type: end}`).
final class FinishStream extends MuxAction {
  const FinishStream(this.stream);

  final MuxStreamId stream;
}

/// `addError` then close the stream controller (`{type: error}`, protocol
/// failure, link loss, ready timeout, close). Resolve details/cause refs now.
final class FailStream extends MuxAction {
  const FailStream({required this.stream, required this.error});

  final MuxStreamId stream;
  final MuxError error;
}

/// Ask the shell for one uniform random sample in `[0, 1)` for retry jitter.
final class SampleJitter extends MuxAction {
  const SampleJitter(this.jitter);

  final MuxJitterToken jitter;
}

/// Arm a real `Timer` on the injected monotonic clock for an absolute
/// [deadlineMicros]. The core owns tier choice, rounding and token eviction.
final class ArmTimer extends MuxAction {
  const ArmTimer({required this.timer, required this.deadlineMicros, required this.purpose});

  final MuxTimerToken timer;
  final int deadlineMicros;
  final MuxTimerPurpose purpose;
}

/// Cancel a timer no longer relevant (fired, superseded, or torn down).
final class CancelTimer extends MuxAction {
  const CancelTimer(this.timer);

  final MuxTimerToken timer;
}

/// Publish the committed generation on the generation stream, after the ready
/// waiters and pending opens have been started (legacy `ready` order).
final class PublishGeneration extends MuxAction {
  const PublishGeneration(this.generation, {this.ticket});

  final MuxGenerationInfo generation;

  /// Non-null when this projection is ticketed: the shell obtains
  /// [ClaimAction] with this ticket before publishing, then reports [ActionDone]
  /// with it. See [OpenLink.ticket].
  final int? ticket;
}

/// Publish a parsed `HostEvent` on the host event stream (ready, approval,
/// question, cancel, unknown/emit). Resolve [event] when executing.
final class PublishHostEvent extends MuxAction {
  const PublishHostEvent(this.event, {this.ticket});

  final MuxObjectRef event;

  /// See [PublishGeneration.ticket].
  final int? ticket;
}

/// Drop these refs from [MuxObjectTable]. Emitted only after the last action
/// that resolves them in the same batch; a later lookup throws. The core must
/// eventually release every input ref it did not keep, including refs of
/// frames/events it ignored.
final class ReleaseObjects extends MuxAction {
  ReleaseObjects(Iterable<MuxObjectRef> refs) : refs = List<MuxObjectRef>.unmodifiable(refs);

  final List<MuxObjectRef> refs;
}

// ---------------------------------------------------------------------------
// Dart-side object table
// ---------------------------------------------------------------------------

/// Retains arbitrary Dart objects (payload maps, error `details` maps, parsed
/// host events, original exception/cause objects) behind opaque
/// [MuxObjectRef]s for the core.
///
/// One table per `DshMux`, owned by the shell. The core receives refs from
/// inputs and must release them with [ReleaseObjects]; the shell resolves refs
/// only while executing actions. `retain(null)` is valid and represents an
/// explicit JSON null; absence is [MuxPayloadAbsent], never a null entry.
final class MuxObjectTable {
  final Map<MuxObjectRef, Object?> _values = <MuxObjectRef, Object?>{};
  int _next = 1;

  int get length => _values.length;

  /// Stores [value] (including null) and returns its new, never-reused ref.
  MuxObjectRef retain(Object? value) {
    final MuxObjectRef ref = MuxObjectRef(_next++);
    _values[ref] = value;
    return ref;
  }

  bool contains(MuxObjectRef ref) => _values.containsKey(ref);

  /// Returns the retained object. Throws [StateError] once released, which is
  /// the contract violation a late callback would otherwise hide.
  Object? lookup(MuxObjectRef ref) {
    if (!_values.containsKey(ref)) {
      throw StateError('object reference $ref was released');
    }
    return _values[ref];
  }

  /// Removes and returns the retained object; throws [StateError] if the ref
  /// is unknown or already released.
  Object? release(MuxObjectRef ref) {
    if (!_values.containsKey(ref)) {
      throw StateError('object reference $ref was released');
    }
    return _values.remove(ref);
  }

  /// Emergency teardown only: drops every entry without per-ref bookkeeping.
  /// Used by the shell when the core/bridge must no longer be called.
  void clear() => _values.clear();
}
