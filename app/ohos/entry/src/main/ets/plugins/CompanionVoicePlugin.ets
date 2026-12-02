// dsh/companion_voice：手机自己的朗读通道（普通 TTS 与预取的音频文件），与 dsh/speech 的 PCM 通话通道并存。
// TTS 用 Core Speech Kit，引擎在首次 ready/speak 时才加载；文件播放用 AVPlayer。
// 不与 dsh/speech 的 PCM 流共用播放槽：两路各自由 Dart 编排，通话路由由 OhosCallRoute 的 app 级会话负责。
// UNCOMPILED_HMS: public Kit surface follows the Core Speech Kit reference; device loading is unverified.
import { BusinessError } from '@ohos.base';
import fs from '@ohos.file.fs';
import media from '@ohos.multimedia.media';
import type { textToSpeech } from '@kit.CoreSpeechKit';
import {
  Any, FlutterPlugin, FlutterPluginBinding, MethodCall, MethodChannel, MethodResult
} from '@ohos/flutter_ohos';
import { loadTextToSpeechKit, TextToSpeechKit } from './HmsKits';

const CHANNEL = 'dsh/companion_voice';

class VoiceClip {
  readonly id: string;
  readonly player: media.AVPlayer;
  readonly file: fs.File;
  started: boolean = false;
  ended: boolean = false;
  constructor(id: string, player: media.AVPlayer, file: fs.File) {
    this.id = id; this.player = player; this.file = file;
  }
}

export default class CompanionVoicePlugin implements FlutterPlugin {
  private static currentPlugin: CompanionVoicePlugin | null = null;
  private binding: FlutterPluginBinding | null = null;
  private methods: MethodChannel | null = null;
  private speech: textToSpeech.TextToSpeechEngine | null = null;
  private creating: Promise<textToSpeech.TextToSpeechEngine> | null = null;
  private language: string = '';
  private unavailable: boolean = false;
  private attached: boolean = false;
  private speaking: Map<string, string> = new Map<string, string>();
  private clip: VoiceClip | null = null;
  private serial: number = 0;
  private epoch: number = 0;
  private readonly listener: textToSpeech.SpeakListener;

  constructor() {
    // onStart/onComplete/onStop/onError 是当前 Kit 类型里的全部朗读回调；没有 range，故不发 range。
    this.listener = {
      onStart: (requestId: string, _response: textToSpeech.StartResponse): void => this.heard(requestId, 'start'),
      onComplete: (requestId: string, _response: textToSpeech.CompleteResponse): void => this.heard(requestId, 'done'),
      onStop: (requestId: string, _response: textToSpeech.StopResponse): void => this.heard(requestId, 'stopped'),
      onError: (requestId: string, _errorCode: number, _errorMessage: string): void => this.heard(requestId, 'error')
    };
  }

  getUniqueClassName(): string { return 'DshCompanionVoicePlugin'; }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    CompanionVoicePlugin.currentPlugin?.retire();
    this.methods?.setMethodCallHandler(null);
    CompanionVoicePlugin.currentPlugin = this;
    this.binding = binding;
    this.attached = true;
    this.methods = new MethodChannel(binding.getBinaryMessenger(), CHANNEL);
    this.methods.setMethodCallHandler({ onMethodCall: (call: MethodCall, result: MethodResult): void => {
      this.handle(call, result);
    } });
  }

  onDetachedFromEngine(binding: FlutterPluginBinding): void {
    if (this.binding !== binding) return;
    this.retire();
    this.methods?.setMethodCallHandler(null);
    this.binding = null; this.methods = null; this.attached = false;
    if (CompanionVoicePlugin.currentPlugin === this) CompanionVoicePlugin.currentPlugin = null;
  }

  private handle(call: MethodCall, result: MethodResult): void {
    if (call.method === 'ready') {
      const language: Any = call.argument('language');
      const tag: string = typeof language === 'string' && language.length > 0 ? language : 'zh-CN';
      this.ready(tag).then((value: boolean): void => this.reply(result, value), (): void => this.reply(result, false));
      return;
    }
    if (call.method === 'speak') {
      const id: Any = call.argument('id');
      const text: Any = call.argument('text');
      if (typeof id !== 'string' || typeof text !== 'string') { this.reply(result, false); return; }
      const flush: Any = call.argument('flush');
      const pitch: Any = call.argument('pitch');
      const rate: Any = call.argument('rate');
      const high: number = typeof pitch === 'number' ? pitch : 1.12;
      const pace: number = typeof rate === 'number' ? rate : 1.0;
      this.speak(id, text, flush === true, high, pace).then((value: boolean): void => this.reply(result, value),
        (): void => this.reply(result, false));
      return;
    }
    if (call.method === 'play') {
      const id: Any = call.argument('id');
      const path: Any = call.argument('path');
      if (typeof id !== 'string' || typeof path !== 'string' || path.length === 0) { this.reply(result, false); return; }
      this.play(id, path).then((value: boolean): void => this.reply(result, value), (): void => this.reply(result, false));
      return;
    }
    if (call.method === 'stop') {
      this.stop();
      this.reply(result, true);
      return;
    }
    try { result.notImplemented(); } catch (_) { /* retired Flutter transport */ }
  }

  private reply(result: MethodResult, value: Any): void {
    try { result.success(value); } catch (_) { /* retired transport; exactly one reply attempt */ }
  }

  private async ready(language: string): Promise<boolean> {
    if (this.unavailable) return false;
    if (this.speech !== null) return this.language === language;
    this.language = language;
    try {
      await this.ensureEngine();
      return true;
    } catch (_) {
      return false;
    }
  }

  private ensureEngine(): Promise<textToSpeech.TextToSpeechEngine> {
    if (this.speech !== null) return Promise.resolve(this.speech);
    if (this.unavailable) return Promise.reject(new Error('textToSpeech is unavailable'));
    if (this.creating !== null) return this.creating;
    if (this.language.length === 0) this.language = 'zh-CN';
    const creating: Promise<textToSpeech.TextToSpeechEngine> = this.createEngine(this.language);
    this.creating = creating;
    creating.then((): void => {
      if (this.creating === creating) this.creating = null;
    }, (): void => {
      if (this.creating === creating) this.creating = null;
    });
    return creating;
  }

  private createEngine(language: string): Promise<textToSpeech.TextToSpeechEngine> {
    return loadTextToSpeechKit().then((kit: TextToSpeechKit): Promise<textToSpeech.TextToSpeechEngine> => {
      const params: textToSpeech.CreateEngineParams = { language: language, person: 0, online: 1 };
      return kit.createEngine(params);
    }).then((engine: textToSpeech.TextToSpeechEngine): textToSpeech.TextToSpeechEngine => {
      if (!this.attached) {
        try { engine.shutdown(); } catch (_) {}
        throw new Error('textToSpeech engine detached');
      }
      engine.setListener(this.listener);
      this.speech = engine;
      return engine;
    }).catch((error: Error): textToSpeech.TextToSpeechEngine => {
      // 引擎建不起来（Kit 不可用、语言包缺失、无网）时 ready 回 false，不虚构可用性。
      this.unavailable = true;
      throw error as Error;
    });
  }

  private async speak(id: string, text: string, flush: boolean, pitch: number, rate: number): Promise<boolean> {
    if (flush) this.stop();
    const requestedAt: number = this.epoch;
    let engine: textToSpeech.TextToSpeechEngine;
    try {
      engine = await this.ensureEngine();
    } catch (_) {
      return false;
    }
    if (requestedAt !== this.epoch) return false;
    // 一次只出一声：文件朗读让位给这句 TTS。
    const clip: VoiceClip | null = this.clip;
    if (clip !== null) this.finishClip(clip, 'stopped');
    const token: string = `${++this.serial}:${id}`;
    this.speaking.set(token, id);
    const params: textToSpeech.SpeakParams = {
      requestId: token,
      extraParams: { speed: rate, pitch: pitch }
    };
    try {
      engine.speak(text, params);
    } catch (_) {
      this.speaking.delete(token);
      return false;
    }
    return true;
  }

  private async play(id: string, path: string): Promise<boolean> {
    this.stop();
    const requestedAt: number = this.epoch;
    let file: fs.File;
    try {
      file = fs.openSync(path, fs.OpenMode.READ_ONLY);
    } catch (_) {
      return false;
    }
    if (requestedAt !== this.epoch) { this.closeFile(file); return false; }
    let player: media.AVPlayer;
    try {
      player = await media.createAVPlayer();
    } catch (_) {
      this.closeFile(file);
      return false;
    }
    if (requestedAt !== this.epoch) {
      this.stopPlayer(player, file);
      return false;
    }
    const clip: VoiceClip = new VoiceClip(id, player, file);
    this.clip = clip;
    player.on('stateChange', (state: string): void => { this.clipState(clip, state); });
    player.on('completed', (): void => { this.finishClip(clip, 'done'); });
    player.on('error', (_error: BusinessError): void => { this.finishClip(clip, 'error'); });
    try {
      const source: media.AVFileDescriptor = { fd: file.fd, offset: 0, length: file.statSync().size };
      player.fdSrc = source;
    } catch (_) {
      this.clip = null; clip.ended = true;
      this.stopPlayer(player, file);
      return false;
    }
    return true;
  }

  private clipState(clip: VoiceClip, state: string): void {
    if (this.clip !== clip || clip.ended) return;
    if (state === 'initialized') {
      clip.player.prepare().catch((): void => { this.finishClip(clip, 'error'); });
    } else if (state === 'prepared') {
      clip.player.play().catch((): void => { this.finishClip(clip, 'error'); });
    } else if (state === 'playing' && !clip.started) {
      clip.started = true;
      this.emit('start', clip.id);
    }
  }

  private finishClip(clip: VoiceClip, type: string): void {
    if (this.clip !== clip || clip.ended) return;
    this.clip = null; clip.ended = true;
    this.stopPlayer(clip.player, clip.file);
    this.emit(type, clip.id);
  }

  private stop(): void {
    this.epoch++;
    const ids: Set<string> = new Set<string>();
    for (const value: string of this.speaking.values()) ids.add(value);
    this.speaking.clear();
    const engine: textToSpeech.TextToSpeechEngine | null = this.speech;
    if (engine !== null) { try { engine.stop(); } catch (_) {} }
    const clip: VoiceClip | null = this.clip;
    if (clip !== null) {
      this.clip = null; clip.ended = true;
      ids.add(clip.id);
      this.stopPlayer(clip.player, clip.file);
    }
    // 每个 id 只发一次终结事件；引擎随后的 onStop 因 token 已删而忽略。
    for (const id: string of ids) this.emit('stopped', id);
  }

  private heard(token: string, type: string): void {
    const id: string | undefined = this.speaking.get(token);
    if (id === undefined) return;
    if (type === 'start') { this.emit(type, id); return; }
    this.speaking.delete(token);
    for (const value: string of this.speaking.values()) {
      if (value === id) return;
    }
    this.emit(type, id);
  }

  private emit(type: string, id: string): void {
    const methods: MethodChannel | null = this.methods;
    if (methods === null) return;
    const event: Map<string, Any> = new Map<string, Any>([['type', type], ['id', id]]);
    try { methods.invokeMethod('event', event); } catch (_) { /* retired Flutter transport */ }
  }

  private stopPlayer(player: media.AVPlayer, file: fs.File): void {
    const release = (): void => {
      this.releasePlayer(player).then((): void => this.closeFile(file), (): void => this.closeFile(file));
    };
    try {
      player.stop().then(release, release);
    } catch (_) {
      release();
    }
  }

  private releasePlayer(player: media.AVPlayer): Promise<void> {
    try {
      return player.release().catch((): void => {});
    } catch (_) {
      return Promise.resolve();
    }
  }

  private closeFile(file: fs.File): void {
    try { fs.closeSync(file); } catch (_) {}
  }

  private abandonClip(): void {
    const clip: VoiceClip | null = this.clip;
    if (clip === null) return;
    this.clip = null; clip.ended = true;
    this.stopPlayer(clip.player, clip.file);
  }

  private retire(): void {
    this.attached = false;
    this.epoch++;
    this.speaking.clear();
    this.abandonClip();
    const engine: textToSpeech.TextToSpeechEngine | null = this.speech;
    this.speech = null; this.creating = null; this.language = ''; this.unavailable = false;
    if (engine !== null) {
      try { engine.stop(); } catch (_) {}
      try { engine.shutdown(); } catch (_) {}
    }
  }
}
