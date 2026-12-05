import 'dart:async';

import 'package:dsh_client/dsh_client.dart';

/// One physical link a [ScriptedCarrier] handed out, with every wire call
/// recorded so a test can assert exactly what the execution layer did.
class ScriptedMuxLink implements DshMuxLink {
  ScriptedMuxLink({this.log, this.onOpen, this.onStart, this.onSendItem, this.onClose});

  /// Shared, ordered record of every wire call (`open:`, `item:`, `end:`,
  /// `cancel:`, `close:`) so a test can assert the shell's execution order.
  final List<String>? log;

  /// Synchronous hook run inside [open]; returning a frame emulates a link
  /// that answers before `open` returns (re-entrant delivery).
  void Function(ScriptedMuxLink link, String streamId, Map<String, Object?> frame)? onOpen;
  final void Function(ScriptedMuxLink link)? onStart;
  final void Function(ScriptedMuxLink link, String streamId, Object? value)? onSendItem;
  final void Function(ScriptedMuxLink link, int code, String reason)? onClose;

  DshMuxFrameHandler? _frame;
  DshMuxLossHandler? _lost;

  final List<String> openedEndpoints = <String>[];
  final List<(String, Map<String, Object?>)> openedPayloads = <(String, Map<String, Object?>)>[];
  final List<(String, Object?)> sentItems = <(String, Object?)>[];
  final List<String> endedUplinks = <String>[];
  final List<String> cancels = <String>[];
  final List<(int, String)> closes = <(int, String)>[];
  int starts = 0;

  /// Ids that were opened with the `$events` endpoint.
  String? eventsId;
  Map<String, Object?> eventsPayload = const <String, Object?>{};

  bool get isStarted => _frame != null;

  /// Delivers one downlink frame; returns false when the link was never
  /// started (the mux cannot route anything before `start`).
  bool frame(Map<String, Object?> frame) {
    final handler = _frame;
    if (handler == null) return false;
    handler(frame);
    return true;
  }

  /// Reports link loss to the mux.
  bool lose([String message = 'link lost']) {
    final handler = _lost;
    if (handler == null) return false;
    handler(DshCarrierLostException(message), null);
    return true;
  }

  void ready({String clientId = 'scripted-client', String home = '/home/scripted'}) {
    frame({
      'type': 'item',
      'streamId': eventsId,
      'value': {
        'type': 'ready',
        'clientId': clientId,
        'host': {'home': home},
      },
    });
  }

  void item(String streamId, Object? value) =>
      frame({'type': 'item', 'streamId': streamId, 'value': value});

  void end(String streamId) => frame({'type': 'end', 'streamId': streamId});

  @override
  void start({required DshMuxFrameHandler onFrame, required DshMuxLossHandler onLost}) {
    starts++;
    _frame = onFrame;
    _lost = onLost;
    onStart?.call(this);
  }

  @override
  void open(String streamId, String endpoint, Map<String, Object?> payload) {
    openedEndpoints.add(endpoint);
    openedPayloads.add((streamId, payload));
    log?.add('open:$endpoint');
    if (endpoint == hostEventsEndpoint) {
      eventsId = streamId;
      eventsPayload = payload;
    }
    onOpen?.call(this, streamId, {
      'type': 'open',
      'streamId': streamId,
      'endpoint': endpoint,
      'payload': payload,
    });
  }

  @override
  void sendItem(String streamId, Object? value) {
    sentItems.add((streamId, value));
    log?.add('item:$streamId');
    onSendItem?.call(this, streamId, value);
  }

  @override
  void endUplink(String streamId) {
    endedUplinks.add(streamId);
    log?.add('end:$streamId');
  }

  @override
  void cancel(String streamId) {
    cancels.add(streamId);
    log?.add('cancel:$streamId');
  }

  @override
  Future<void> close(int code, String reason) async {
    closes.add((code, reason));
    log?.add('close:$code');
    onClose?.call(this, code, reason);
  }
}

/// A [DshCarrier] that hands out [ScriptedMuxLink]s and can fail `openLink`
/// with a chosen error.
class ScriptedCarrier extends DshCarrier {
  ScriptedCarrier({this.uplink = true, this.kindLabel = 'scripted', this.log});

  final bool uplink;
  final String kindLabel;

  /// Shared, ordered record of every wire call across all links.
  final List<String>? log;

  /// Links created so far, in open order.
  final List<ScriptedMuxLink> links = <ScriptedMuxLink>[];

  /// Errors to raise from the next `openLink` calls, oldest first.
  final List<Object> openFailures = <Object>[];

  /// Synchronous per-link hooks handed to each new link.
  void Function(ScriptedMuxLink link)? configureLink;

  int openLinkCalls = 0;

  ScriptedMuxLink get lastLink => links.last;

  @override
  String get kind => kindLabel;
  @override
  DshTracer? get tracer => null;
  @override
  bool get supportsUplink => uplink;
  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) async =>
      const RpcOk(null);

  @override
  Future<DshMuxLink> openLink(MuxOptions options) async {
    openLinkCalls++;
    if (openFailures.isNotEmpty) throw openFailures.removeAt(0);
    final link = ScriptedMuxLink(log: log);
    configureLink?.call(link);
    links.add(link);
    return link;
  }

  @override
  Future<void> close() async {}
}

/// A [MuxMachine] whose whole behaviour is a test script: it records every
/// input/turn and returns whatever the scenario decided. It holds no state of
/// its own, so anything the shell decides on its own shows up as a wrong
/// observation.
class ScriptedMuxMachine implements MuxMachine {
  ScriptedMuxMachine(this.config, this.script);

  final MuxMachineConfig config;
  final MuxTurn Function(ScriptedMuxMachine machine, MuxInput input) script;

  final List<MuxInput> inputs = <MuxInput>[];
  final List<MuxTurn> turns = <MuxTurn>[];
  int disposes = 0;
  bool disposed = false;

  /// Convenience counters so a scenario can stop after N inputs.
  int get steps => inputs.length;

  /// The inputs whose runtime type is [T], in arrival order.
  List<T> ofType<T extends MuxInput>() => inputs.whereType<T>().toList();

  @override
  MuxTurn step(MuxInput input) {
    inputs.add(input);
    final turn = script(this, input);
    turns.add(turn);
    return turn;
  }

  @override
  void dispose() {
    disposes++;
    disposed = true;
  }
}

/// Small helpers for building scripted turns.
MuxTurn turn([List<MuxAction> actions = const <MuxAction>[], MuxRejection? rejection]) =>
    MuxTurn(actions, rejection: rejection);

MuxError scriptedError([
  String message = 'scripted failure',
  MuxErrorKind kind = MuxErrorKind.carrierLost,
]) => MuxError(kind: kind, message: message);

/// The `$events` frame the shell parses into a [MuxHostFrame] ready event.
Map<String, Object?> readyFrame({
  String clientId = 'scripted-client',
  String home = '/home/scripted',
}) => {
  'type': 'ready',
  'clientId': clientId,
  'host': {'home': home},
};

/// Returns the effect token of the first action of type [T] in [turn].
MuxEffectToken effectOf<T extends MuxAction>(MuxTurn turn) {
  for (final action in turn.actions) {
    if (action is T) {
      return switch (action) {
        OpenLink(:final effect) => effect,
        StartLink(:final effect) => effect,
        OpenEvents(:final effect) => effect,
        OpenStream(:final effect) => effect,
        SendItem(:final effect) => effect,
        EndUplink(:final effect) => effect,
        CancelStream(:final effect) => effect,
        CloseLink(:final effect) => effect,
        _ => throw StateError('$T carries no effect'),
      };
    }
  }
  throw StateError('no $T action in turn');
}
