import AVFoundation
import Darwin
import Flutter
import Foundation
import XCTest
@testable import Runner

private final class VoiceTestAudioBackend: IOSAudioSessionBackend {
  enum Failure: Error { case synthetic }
  var configuration = IOSAudioSessionConfiguration(category: .ambient, mode: .default, options: [])
  var configurations: [IOSAudioSessionConfiguration] = []
  var activations: [Bool] = []
  var failConfigure = false, failActivation = false
  var onConfigure: ((IOSAudioSessionConfiguration) -> Void)?
  var onDeactivate: (() -> Void)?
  func configure(_ value: IOSAudioSessionConfiguration) throws {
    precondition(Thread.isMainThread)
    configurations.append(value)
    if failConfigure { throw Failure.synthetic }
    configuration = value
    onConfigure?(value)
  }
  func activate(_ value: Bool) throws {
    precondition(Thread.isMainThread)
    activations.append(value)
    if value && failActivation { throw Failure.synthetic }
    if !value { onDeactivate?() }
  }
}

/// A minimal messenger that records outgoing method replies/events and keeps the
/// single channel handler so tests can observe registration and unregistration.
private final class VoiceTestMessenger: NSObject, FlutterBinaryMessenger {
  var sent: [Data?] = []
  var order: [String] = []
  var handler: FlutterBinaryMessageHandler?
  private var next: FlutterBinaryMessengerConnection = 0
  private var current: FlutterBinaryMessengerConnection = 0

  func send(onChannel channel: String, message: Data?) {
    sent.append(message)
    order.append("send")
  }
  func send(onChannel channel: String, message: Data?, binaryReply: FlutterBinaryReply?) {
    sent.append(message)
    order.append("send")
  }
  func setMessageHandlerOnChannel(_ channel: String,
                                  binaryMessageHandler handler: FlutterBinaryMessageHandler?)
    -> FlutterBinaryMessengerConnection {
    next += 1
    current = next
    self.handler = handler
    order.append(handler == nil ? "handler:nil" : "handler:set")
    return current
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
    if connection == current {
      current = 0
      handler = nil
    }
    order.append("cleanup")
  }
}

/// The production engine and audio lease with synthetic speech, clip and loader
/// adapters. Utterances are real AVSpeechUtterance objects, never spoken here.
/// Two loader tests construct a player from synthetic bytes but never call play.
/// These tests cannot establish audible speech, OS activation, microphone-dialog
/// absence, interruption timing, codec coverage or real-device playback. Apple
/// execution is a separate acceptance gate.
@MainActor
final class IOSVoicePlaybackTests: XCTestCase {
  private enum Failure: Error { case synthetic }

  @MainActor
  private final class Speech: IOSVoiceSpeechOutput {
    var onEvent: ((AVSpeechUtterance, IOSVoiceSpeechEvent) -> Void)?
    var voices = ["zh-CN": "synthetic-zh", "en-US": "synthetic-en"]
    var selected: [String] = []
    var made: [(voice: String, utterance: AVSpeechUtterance)] = []
    var submitted: [AVSpeechUtterance] = []
    var stops = 0
    var failConstruction = false
    var onSpeak: ((AVSpeechUtterance) -> Void)?
    func voiceIdentifier(language: String) -> String? { selected.append(language); return voices[language] }
    func utterance(text: String, voice: String, rate: Float, pitch: Float) -> AVSpeechUtterance? {
      guard !failConstruction else { return nil }
      let value = AVSpeechUtterance(string: text)
      value.rate = rate; value.pitchMultiplier = pitch
      made.append((voice, value))
      return value
    }
    func speak(_ utterance: AVSpeechUtterance) { submitted.append(utterance); onSpeak?(utterance) }
    func stop() { stops += 1 }
    func send(_ index: Int, _ event: IOSVoiceSpeechEvent) { onEvent?(submitted[index], event) }
  }

  private final class Clip: IOSVoiceClip {
    let duration: TimeInterval
    @MainActor var onEnd: ((IOSVoiceClip, IOSVoiceClipEnd) -> Void)?
    var result = true
    var inlineEnd: IOSVoiceClipEnd?
    var onPlay: (@MainActor () -> Void)?
    var plays = 0, stops = 0
    init(duration: TimeInterval = 1) { self.duration = duration }
    @MainActor func play() -> Bool {
      plays += 1
      onPlay?()
      if let inlineEnd { onEnd?(self, inlineEnd) }
      return result
    }
    @MainActor func stop() { stops += 1; onEnd = nil }
    @MainActor func end(_ event: IOSVoiceClipEnd = .done) { onEnd?(self, event) }
  }

  @MainActor
  private final class Loader: IOSVoiceClipLoading {
    struct Request {
      let id: String, path: String
      let cancellation: IOSVoiceCancellation
      let complete: @MainActor (Result<IOSVoiceClip, Error>) -> Void
    }
    var requests: [Request] = []
    func load(id: String, path: String, cancellation: IOSVoiceCancellation,
              completion: @escaping @MainActor (Result<IOSVoiceClip, Error>) -> Void) {
      requests.append(Request(id: id, path: path, cancellation: cancellation, complete: completion))
    }
    func finish(_ index: Int, _ clip: Clip) { requests[index].complete(.success(clip)) }
    func fail(_ index: Int) { requests[index].complete(.failure(Failure.synthetic)) }
  }

  @MainActor
  private final class Fixture {
    let speech = Speech(), loader = Loader(), session = VoiceTestAudioBackend()
    let coordinator: IOSAudioSessionCoordinator
    var time: TimeInterval? = 100
    var events: [IOSVoicePlaybackEvent] = []
    var answers: [(String, Bool)] = []
    var order: [String] = []
    var engine: IOSVoicePlaybackEngine!
    var onEvent: ((IOSVoicePlaybackEvent) -> Void)?
    init() {
      coordinator = IOSAudioSessionCoordinator(session: session)
      let audio = IOSVoiceAudioLease(coordinator: coordinator)
      engine = IOSVoicePlaybackEngine(speech: speech, loader: loader, audio: audio, now: { [weak self] in self?.time })
      engine.emit = { [weak self] event in
        guard let self else { return }
        self.events.append(event); self.order.append("\(event.type):\(event.id)")
        self.onEvent?(event)
      }
    }
    func ready() { XCTAssertTrue(engine.ready(language: "zh-CN")) }
    @discardableResult func say(_ id: String, _ text: String = "synthetic 中文", flush: Bool = false) -> Bool {
      var value: Bool?
      engine.speak(["id": id, "text": text, "flush": flush, "pitch": 1.12, "rate": 1.0]) {
        value = $0; self.answers.append((id, $0)); self.order.append("reply:\(id):\($0)")
      }
      XCTAssertNotNil(value)
      return value == true
    }
    func play(_ id: String) {
      engine.play(["id": id, "path": "/synthetic-cache/companion-voice-\(id).wav"]) {
        self.answers.append((id, $0)); self.order.append("reply:\(id):\($0)")
      }
    }
    func terminals(_ id: String) -> [IOSVoicePlaybackEvent] {
      events.filter { $0.id == id && ["done", "stopped", "error"].contains($0.type) }
    }
  }

  func testReadyOnlySelectsAVoiceAndFailureKeepsThePriorSelection() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready()
    XCTAssertFalse(f.engine.ready(language: "zz-ZZ"))
    XCTAssertFalse(f.engine.ready(language: ""))
    XCTAssertFalse(f.engine.ready(language: "zh-CN/other"))
    XCTAssertTrue(f.speech.made.isEmpty)
    XCTAssertTrue(f.speech.submitted.isEmpty)
    XCTAssertTrue(f.loader.requests.isEmpty)
    XCTAssertTrue(f.events.isEmpty)
    XCTAssertTrue(f.session.configurations.isEmpty)
    XCTAssertTrue(f.session.activations.isEmpty)
    XCTAssertTrue(f.say("v1"))
    XCTAssertEqual(f.speech.made.first?.voice, "synthetic-zh")
  }

  func testEachQueuedUtteranceCapturesVoiceRateAndPitchBeforeSubmission() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("v1", "first"))
    XCTAssertTrue(f.engine.ready(language: "en-US"))
    XCTAssertTrue(f.say("v2", "second"))
    XCTAssertEqual(f.speech.submitted.count, 1)
    XCTAssertEqual(f.speech.made.map { $0.voice }, ["synthetic-zh", "synthetic-en"])
    XCTAssertEqual(f.speech.made[1].utterance.rate, AVSpeechUtteranceDefaultSpeechRate)
    XCTAssertEqual(f.speech.made[1].utterance.pitchMultiplier, Float(1.12), accuracy: 0.0001)
    XCTAssertFalse(f.speech.made[0].utterance === f.speech.made[1].utterance)
    f.speech.send(0, .start); f.speech.send(0, .done)
    XCTAssertEqual(f.speech.submitted.map(\.speechString), ["first", "second"])
    f.speech.send(0, .cancelled) // Already completed; cannot terminate v2.
    f.speech.send(1, .start); f.speech.send(1, .done); f.speech.send(1, .done)
    XCTAssertEqual(f.events.map(\.type), ["start", "done", "start", "done"])
    XCTAssertEqual(f.session.activations, [true, false])
  }

  func testUTF16RangesAreUnchangedForEmojiAndCombiningMarks() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("v1", "A😀e\u{301}中"))
    XCTAssertEqual(f.speech.submitted[0].speechString.utf16.count, 6)
    XCTAssertEqual(f.speech.submitted[0].speechString.count, 4)
    f.speech.send(0, .range(NSRange(location: 1, length: 2)))
    f.speech.send(0, .start)
    f.speech.send(0, .range(NSRange(location: 3, length: 2)))
    f.speech.send(0, .range(NSRange(location: 5, length: 1)))
    f.speech.send(0, .range(NSRange(location: NSNotFound, length: 1)))
    f.speech.send(0, .range(NSRange(location: Int.max, length: Int.max)))
    f.speech.send(0, .range(NSRange(location: 5, length: 2)))
    f.speech.send(0, .range(NSRange(location: 0, length: 0)))
    XCTAssertEqual(f.events, [
      IOSVoicePlaybackEvent(type: "start", id: "v1"),
      IOSVoicePlaybackEvent(type: "range", id: "v1", start: 1, end: 3),
      IOSVoicePlaybackEvent(type: "range", id: "v1", start: 3, end: 5),
      IOSVoicePlaybackEvent(type: "range", id: "v1", start: 5, end: 6),
    ])
  }

  func testAnIDCannotBeAcceptedTwiceWhileItStillNamesLiveWork() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("same"))
    XCTAssertFalse(f.say("same", "replacement", flush: true))
    f.play("same")
    XCTAssertTrue(f.loader.requests.isEmpty)
    XCTAssertEqual(f.speech.submitted.count, 1)
    XCTAssertTrue(f.events.isEmpty)
  }

  func testReusingAnIDAfterStopCannotAdoptOldUtteranceOrPlayerCallbacks() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("same")); f.engine.stop()
    XCTAssertTrue(f.say("same", "new"))
    f.speech.send(0, .start); f.speech.send(0, .range(NSRange(location: 0, length: 1)))
    f.speech.send(0, .done); f.speech.send(0, .cancelled)
    XCTAssertEqual(f.terminals("same").count, 1)
    f.speech.send(1, .done)
    f.play("same"); let first = Clip(); f.loader.finish(0, first)
    let late = first.onEnd
    f.engine.stop()
    f.play("same"); let next = Clip(); f.loader.finish(1, next)
    late?(first, .done)
    XCTAssertEqual(f.terminals("same").map(\.type), ["stopped", "done", "stopped"])
    next.end()
    XCTAssertEqual(f.terminals("same").map(\.type), ["stopped", "done", "stopped", "done"])
  }

  func testPlayReturningFalseHasNoEventsEvenWithAnInlineAndLateError() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); f.play("same")
    let clip = Clip(); clip.result = false; clip.inlineEnd = .error
    var late: ((IOSVoiceClip, IOSVoiceClipEnd) -> Void)?
    clip.onPlay = { late = clip.onEnd }
    f.loader.finish(0, clip)
    XCTAssertEqual(f.answers.map { $0.1 }, [false])
    XCTAssertTrue(f.events.isEmpty)
    XCTAssertTrue(f.say("same", "Dart fallback"))
    late?(clip, .error); late?(clip, .done)
    XCTAssertTrue(f.events.isEmpty)
    XCTAssertEqual(f.speech.submitted.last?.speechString, "Dart fallback")
    f.speech.send(0, .start); f.speech.send(0, .done)
    XCTAssertEqual(f.terminals("same").map(\.type), ["done"])
  }

  func testAcceptedInlineClipCompletionFollowsTrueThenStartThenOneTerminal() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.play("clip"); let clip = Clip(); clip.inlineEnd = .done
    f.loader.finish(0, clip)
    XCTAssertEqual(f.order, ["reply:clip:true", "start:clip", "done:clip"])
    XCTAssertFalse(f.engine.hasWork)
  }

  func testStopDuringReadResolvesFalseAndLatePreparationCannotStart() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); f.play("same"); f.engine.stop()
    XCTAssertEqual(f.answers.map { $0.1 }, [false])
    XCTAssertTrue(f.loader.requests[0].cancellation.isCancelled)
    XCTAssertTrue(f.say("same", "fallback"))
    let old = Clip(); f.loader.finish(0, old)
    XCTAssertEqual(old.plays, 0)
    XCTAssertEqual(old.stops, 1)
    XCTAssertEqual(f.answers.map { $0.1 }, [false, true])
    XCTAssertTrue(f.events.isEmpty)
  }

  func testStopSettlesBothDomainsExactlyOnceWithoutDependingOnDelegates() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("a")); XCTAssertTrue(f.say("b"))
    f.play("clip"); let clip = Clip(); f.loader.finish(0, clip)
    let late = clip.onEnd
    f.engine.stop(); f.engine.stop()
    f.speech.send(0, .done); f.speech.send(0, .cancelled); late?(clip, .error)
    for id in ["a", "b", "clip"] { XCTAssertEqual(f.terminals(id).map(\.type), ["stopped"]) }
    XCTAssertFalse(f.engine.hasWork)
    XCTAssertEqual(f.session.activations, [true, false])
  }

  func testDisposeSettlesPendingAndAcceptedWorkAndAllLateCallbacksStaySilent() {
    let f = Fixture()
    f.ready(); XCTAssertTrue(f.say("voice")); XCTAssertTrue(f.say("queued"))
    f.play("clip"); let clip = Clip(); f.loader.finish(0, clip)
    let late = clip.onEnd
    f.play("pending"); f.engine.dispose()
    let savedEvents = f.events, savedAnswers = f.answers.count
    f.engine.dispose(); f.engine.stop(); f.engine.poll()
    f.speech.send(0, .done); late?(clip, .error)
    let prepared = Clip(); f.loader.finish(1, prepared)
    XCTAssertEqual(prepared.plays, 0)
    XCTAssertEqual(f.events, savedEvents)
    XCTAssertEqual(f.answers.count, savedAnswers)
    for id in ["voice", "queued", "clip"] { XCTAssertEqual(f.terminals(id).map(\.type), ["stopped"]) }
    XCTAssertEqual(f.answers.last?.0, "pending"); XCTAssertEqual(f.answers.last?.1, false)
    XCTAssertFalse(f.engine.ready(language: "zh-CN"))
    XCTAssertFalse(f.say("new")); f.play("newClip")
    XCTAssertEqual(f.loader.requests.count, 2)
    XCTAssertEqual(f.session.activations, [true, false])
  }

  func testRecordingPreemptionStopsAcceptedOutputsBeforeItsFirstSetter() throws {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("voice")); XCTAssertTrue(f.say("queued"))
    f.play("clip"); let clip = Clip(); f.loader.finish(0, clip)
    let late = clip.onEnd
    let stops = f.speech.stops
    var checkedRecordingSetter = false
    f.session.onConfigure = { value in
      guard value == .recording else { return }
      checkedRecordingSetter = true
      XCTAssertGreaterThan(f.speech.stops, stops)
      XCTAssertEqual(clip.stops, 1)
      for id in ["voice", "queued", "clip"] {
        XCTAssertEqual(f.terminals(id).map(\.code), ["audio-replaced"])
      }
    }
    let recording = IOSAudioSessionLease(role: .recording, coordinator: f.coordinator)
    try recording.acquire(); defer { recording.release() }
    XCTAssertTrue(checkedRecordingSetter)
    let events = f.events
    f.speech.send(0, .done); late?(clip, .error)
    recording.release(); f.engine.poll()
    XCTAssertEqual(f.events, events)
    XCTAssertEqual(f.speech.submitted.count, 1)
    XCTAssertEqual(clip.plays, 1)
    f.session.onConfigure = nil
  }

  func testHeldRecordingRejectsNewSpeechAndClipBeforeDecode() throws {
    let f = Fixture(); defer { f.engine.dispose() }
    let recording = IOSAudioSessionLease(role: .recording, coordinator: f.coordinator)
    try recording.acquire(); defer { recording.release() }
    let configurations = f.session.configurations, activations = f.session.activations
    f.ready()
    XCTAssertFalse(f.say("voice"))
    f.play("clip")
    XCTAssertEqual(f.answers.map { $0.1 }, [false, false])
    XCTAssertTrue(f.loader.requests.isEmpty)
    XCTAssertTrue(f.speech.submitted.isEmpty)
    XCTAssertTrue(f.events.isEmpty)
    XCTAssertEqual(f.session.configurations, configurations)
    XCTAssertEqual(f.session.activations, activations)
    recording.release()
    XCTAssertTrue(f.say("fresh"))
  }

  func testInterruptionRetiresBothDomainsAndEndedNeverReplaysOldWork() throws {
    let f = Fixture(); defer { f.engine.dispose() }
    f.ready(); XCTAssertTrue(f.say("voice")); XCTAssertTrue(f.say("queued"))
    f.play("clip"); let clip = Clip(); f.loader.finish(0, clip)
    let late = clip.onEnd
    f.coordinator.interruptionBegan()
    for id in ["voice", "queued", "clip"] {
      XCTAssertEqual(f.terminals(id), [IOSVoicePlaybackEvent(type: "stopped", id: id, code: "interrupted")])
    }
    XCTAssertFalse(f.say("during"))
    f.coordinator.interruptionEnded(); f.engine.poll()
    let events = f.events
    f.speech.send(0, .done); late?(clip, .done)
    XCTAssertEqual(f.events, events)
    XCTAssertEqual(f.speech.submitted.count, 1)
    XCTAssertEqual(clip.plays, 1)
    XCTAssertTrue(f.say("new"))
  }

  func testResetWithoutAnyLeaseRequiresExplicitEntryRecoveryBeforeAutomaticWork() {
    let f = Fixture(); defer { f.engine.dispose() }
    f.coordinator.mediaServicesReset()
    f.ready() // Capability/voice readiness never clears the audio reset gate.
    XCTAssertFalse(f.say("before"))
    f.play("beforeClip")
    f.coordinator.retry(userInitiated: false)
    f.coordinator.interruptionEnded()
    XCTAssertFalse(f.say("afterForeground"))
    XCTAssertTrue(f.loader.requests.isEmpty)
    XCTAssertTrue(f.session.activations.isEmpty)
    XCTAssertEqual(f.coordinator.blocker(for: .companion), .userActionRequired)
    // This models the policy used after valid native Voice/Media entry guards.
    // It is not a Flutter permission-flow or physical-user-tap test.
    f.coordinator.retry(userInitiated: true)
    XCTAssertTrue(f.say("newEntry"))
    XCTAssertEqual(f.speech.submitted.count, 1)
  }

  func testRouteLossRetiresAudibleWorkAndPendingDecode() throws {
    let f = Fixture(); defer { f.engine.dispose() }
    let availability = f.coordinator.availabilityGeneration
    f.ready(); XCTAssertTrue(f.say("voice")); XCTAssertTrue(f.say("queued"))
    f.play("clip"); let clip = Clip(); f.loader.finish(0, clip)
    let late = clip.onEnd
    f.play("pending")
    f.coordinator.routeLost()
    for id in ["voice", "queued", "clip"] {
      XCTAssertEqual(f.terminals(id), [IOSVoicePlaybackEvent(type: "stopped", id: id, code: "route-lost")])
    }
    XCTAssertEqual(f.answers.last?.0, "pending")
    XCTAssertEqual(f.answers.last?.1, false)
    XCTAssertTrue(f.loader.requests[1].cancellation.isCancelled)
    XCTAssertEqual(clip.stops, 1)
    XCTAssertEqual(f.coordinator.availabilityGeneration, availability)
    XCTAssertEqual(f.session.configurations, [.sharedOutput])
    XCTAssertEqual(f.session.activations, [true])
    let events = f.events
    f.speech.send(0, .done); late?(clip, .done)
    let pending = Clip(); f.loader.finish(1, pending)
    XCTAssertEqual(pending.plays, 0)
    XCTAssertEqual(f.events, events)
  }

  // MARK: - Messenger lifetime gate

  private func call(_ method: String, _ arguments: [String: Any]? = nil) -> FlutterMethodCall {
    FlutterMethodCall(methodName: method, arguments: arguments)
  }

  func testDisposeSettlesTerminalsAndPendingFalseBeforeUnregistering() {
    let messenger = VoiceTestMessenger()
    let f = Fixture()
    let playback = IOSVoicePlayback(messenger: messenger, engine: f.engine)
    var replies: [Bool?] = []
    let reply: FlutterResult = { replies.append($0 as? Bool) }

    playback.receive(call("ready", ["language": "zh-CN"]), result: reply)
    playback.receive(call("speak", ["id": "voice", "text": "synthetic", "flush": false,
      "pitch": 1, "rate": 1]), result: reply)
    playback.receive(call("play", ["id": "clip",
      "path": "/synthetic-cache/companion-voice-clip.wav"]), result: reply)
    let clip = Clip()
    f.loader.finish(0, clip)
    playback.receive(call("play", ["id": "pending",
      "path": "/synthetic-cache/companion-voice-pending.wav"]), result: reply)

    XCTAssertEqual(replies, [true, true, true])
    XCTAssertEqual(messenger.sent.count, 4)
    XCTAssertNotNil(messenger.handler)

    playback.dispose()

    XCTAssertEqual(replies, [true, true, true, false])
    XCTAssertEqual(messenger.sent.count, 7)
    XCTAssertEqual(messenger.order.last, "cleanup")
    XCTAssertNil(messenger.handler)
    XCTAssertEqual(f.speech.stops, 1)
    XCTAssertEqual(clip.stops, 1)
    XCTAssertTrue(f.loader.requests[1].cancellation.isCancelled)
    XCTAssertEqual(f.session.activations, [true, false])
    XCTAssertFalse(f.engine.hasWork)

    playback.dispose()
    playback.closeCommunication()
    XCTAssertEqual(messenger.sent.count, 7)
    XCTAssertEqual(replies.count, 4)
  }

  func testBackgroundDetachClosesCommunicationBeforeScheduledCleanup() async {
    let messenger = VoiceTestMessenger()
    let f = Fixture()
    let playback = IOSVoicePlayback(messenger: messenger, engine: f.engine)
    let lifecycle = IOSVoicePlaybackLifecycle(playback: playback)
    var replies: [Bool?] = []
    let reply: FlutterResult = { replies.append($0 as? Bool) }

    playback.receive(call("ready", ["language": "zh-CN"]), result: reply)
    playback.receive(call("speak", ["id": "voice", "text": "synthetic", "flush": false,
      "pitch": 1, "rate": 1]), result: reply)
    playback.receive(call("play", ["id": "clip",
      "path": "/synthetic-cache/companion-voice-clip.wav"]), result: reply)
    let clip = Clip()
    f.loader.finish(0, clip)
    playback.receive(call("play", ["id": "pending",
      "path": "/synthetic-cache/companion-voice-pending.wav"]), result: reply)

    let sent = messenger.sent.count
    let detached = expectation(description: "detach returned")
    DispatchQueue.global().async {
      lifecycle.detach()
      detached.fulfill()
    }
    await fulfillment(of: [detached], timeout: 5)

    // The gate closed synchronously on the background thread.
    XCTAssertEqual(messenger.sent.count, sent)
    XCTAssertEqual(replies.count, 3)
    let requests = f.loader.requests.count
    playback.receive(call("play", ["id": "afterClose",
      "path": "/synthetic-cache/companion-voice-afterClose.wav"]), result: reply)
    XCTAssertEqual(f.loader.requests.count, requests)
    f.speech.send(0, .done)
    XCTAssertEqual(messenger.sent.count, sent)

    // The scheduled MainActor cleanup stops resources and releases the lease.
    for _ in 0..<100 where f.engine.hasWork {
      await Task.yield()
    }
    XCTAssertFalse(f.engine.hasWork)
    XCTAssertEqual(clip.stops, 1)
    XCTAssertEqual(f.speech.stops, 1)
    XCTAssertTrue(f.loader.requests[1].cancellation.isCancelled)
    XCTAssertEqual(f.session.activations, [true, false])
    XCTAssertEqual(messenger.sent.count, sent)

    // A load finishing after close cannot start; its pending reply stays silent.
    let late = Clip()
    f.loader.finish(1, late)
    XCTAssertEqual(late.plays, 0)
    XCTAssertEqual(late.stops, 1)
    XCTAssertEqual(messenger.sent.count, sent)
    XCTAssertEqual(replies.count, 3)

    lifecycle.detach()
    playback.dispose()
    XCTAssertEqual(messenger.sent.count, sent)
  }

  func testLateDetachOfRetiredAdapterLeavesSuccessorRegistered() {
    let messenger = VoiceTestMessenger()
    let first = Fixture()
    let old = IOSVoicePlayback(messenger: messenger, engine: first.engine)
    let retired = IOSVoicePlaybackLifecycle(playback: old)
    var oldReplies: [Bool?] = []
    old.receive(call("ready", ["language": "zh-CN"]),
                result: { oldReplies.append($0 as? Bool) })
    old.dispose()
    XCTAssertNil(messenger.handler)
    XCTAssertEqual(oldReplies, [true])

    let second = Fixture()
    let current = IOSVoicePlayback(messenger: messenger, engine: second.engine)
    var replies: [Bool?] = []
    let reply: FlutterResult = { replies.append($0 as? Bool) }
    current.receive(call("ready", ["language": "zh-CN"]), result: reply)
    XCTAssertEqual(replies, [true])
    XCTAssertNotNil(messenger.handler)

    let sent = messenger.sent.count
    retired.detach()
    XCTAssertEqual(messenger.sent.count, sent)
    XCTAssertNotNil(messenger.handler)
    current.receive(call("ready", ["language": "en-US"]), result: reply)
    XCTAssertEqual(replies, [true, true])
    current.dispose()
    XCTAssertNil(messenger.handler)
    XCTAssertEqual(messenger.sent.count, sent + 1)
  }

  private func cache() throws -> URL {
    let value = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-voice-playback-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
    return value
  }
  private func read(_ file: URL, root: URL, id: String = "v1",
                    cancellation: IOSVoiceCancellation = IOSVoiceCancellation()) throws -> Data {
    try IOSVoiceFileLoader.read(id: id, path: file.path, cachesPath: root.path, cancellation: cancellation)
  }

  func testProductionReadUsesTheExactLocalLeafAndDoesNotChangeOrDeleteIt() throws {
    let root = try cache(); defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("companion-voice-v1.bin")
    let data = Data([0, 1, 2, 128, 255])
    try data.write(to: file)
    XCTAssertEqual(try read(file, root: root), data)
    XCTAssertEqual(try Data(contentsOf: file), data)
    XCTAssertThrowsError(try read(file, root: root, id: "v2"))
    XCTAssertThrowsError(try read(file, root: root, id: "../v1"))
    XCTAssertThrowsError(try IOSVoiceFileLoader.read(id: "v1", path: "https://example.invalid/audio.wav",
      cachesPath: root.path, cancellation: IOSVoiceCancellation()))
    XCTAssertThrowsError(try read(root.appendingPathComponent("../companion-voice-v1.bin"), root: root))
  }

  func testProductionReadRejectsEmptyOverLimitDirectoriesAndFinalSymlinks() throws {
    let root = try cache(); defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("companion-voice-v1.wav")
    try Data().write(to: file)
    XCTAssertThrowsError(try read(file, root: root))
    let descriptor = Darwin.open(file.path, O_WRONLY | O_CLOEXEC)
    XCTAssertGreaterThanOrEqual(descriptor, 0)
    guard descriptor >= 0 else { return }
    XCTAssertEqual(ftruncate(descriptor, off_t(IOSVoiceFileLoader.maxBytes + 1)), 0)
    Darwin.close(descriptor)
    XCTAssertThrowsError(try read(file, root: root))
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    XCTAssertThrowsError(try read(file, root: root))
    try FileManager.default.removeItem(at: file)
    let target = root.appendingPathComponent("synthetic-other.wav")
    try Data([1, 2, 3]).write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    XCTAssertThrowsError(try read(file, root: root))
    XCTAssertEqual(try Data(contentsOf: target), Data([1, 2, 3]))
  }

  func testProductionLoaderRejectsSyntheticInvalidAudioAndCompletesOnMainActor() async throws {
    let root = try cache(); defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("companion-voice-v1.bin")
    let bytes = Data("synthetic non-audio; no user file".utf8)
    try bytes.write(to: file)
    let loader = IOSVoiceFileLoader(cachesPath: root.path)
    let done = expectation(description: "bounded invalid-audio load")
    loader.load(id: "v1", path: file.path, cancellation: IOSVoiceCancellation()) { result in
      XCTAssertTrue(Thread.isMainThread)
      if case .success(let clip) = result { clip.stop(); XCTFail("invalid bytes should not produce a player") }
      done.fulfill()
    }
    await fulfillment(of: [done], timeout: 10)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }

  func testProductionLoaderConstructsSyntheticPCMWithoutPlayingIt() async throws {
    let root = try cache(); defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("companion-voice-v1.wav")
    // 50 ms of silent 16 kHz mono PCM16, generated here, never played.
    let samples = 800, count = samples * 2
    var bytes = Data()
    func tag(_ value: String) { bytes.append(contentsOf: value.utf8) }
    func number<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
    }
    tag("RIFF"); number(UInt32(36 + count)); tag("WAVE"); tag("fmt "); number(UInt32(16))
    number(UInt16(1)); number(UInt16(1)); number(UInt32(16_000)); number(UInt32(32_000))
    number(UInt16(2)); number(UInt16(16)); tag("data"); number(UInt32(count))
    bytes.append(Data(repeating: 0, count: count))
    try bytes.write(to: file)
    let loader = IOSVoiceFileLoader(cachesPath: root.path)
    let done = expectation(description: "synthetic PCM metadata load only")
    loader.load(id: "v1", path: file.path, cancellation: IOSVoiceCancellation()) { result in
      XCTAssertTrue(Thread.isMainThread)
      switch result {
      case .success(let clip):
        XCTAssertEqual(clip.duration, 0.05, accuracy: 0.001)
        clip.stop()
      case .failure: XCTFail("generated PCM should initialize; no playback was requested")
      }
      done.fulfill()
    }
    await fulfillment(of: [done], timeout: 10)
    XCTAssertEqual(try Data(contentsOf: file), bytes)
  }
}
