// UNCOMPILED_HMS: public Kit names follow the Core Speech Kit reference; device loading
// remains unverified. Type imports do not load a Kit: the Kit loads only at first use.
import type { speechRecognizer, textToSpeech } from '@kit.CoreSpeechKit';

export class SpeechKit {
  createEngine: (params: speechRecognizer.CreateEngineParams) => Promise<speechRecognizer.SpeechRecognitionEngine>;
  constructor(api: ESObject) {
    this.createEngine = (params: speechRecognizer.CreateEngineParams): Promise<speechRecognizer.SpeechRecognitionEngine> => api.createEngine(params);
  }
}

export class TextToSpeechKit {
  createEngine: (params: textToSpeech.CreateEngineParams) => Promise<textToSpeech.TextToSpeechEngine>;
  constructor(api: ESObject) {
    this.createEngine = (params: textToSpeech.CreateEngineParams): Promise<textToSpeech.TextToSpeechEngine> => api.createEngine(params);
  }
}

let speechLoading: Promise<SpeechKit> | null = null;
let textToSpeechLoading: Promise<TextToSpeechKit> | null = null;

export function loadSpeechKit(): Promise<SpeechKit> {
  if (speechLoading === null) {
    speechLoading = import('./HmsSpeechKit').then((module: ESObject): SpeechKit => {
      const api: ESObject = module.speechRecognizer;
      if (api === undefined) throw new Error('Core Speech Kit is unavailable');
      return new SpeechKit(api);
    }).catch((error: Error): SpeechKit => {
      speechLoading = null;
      throw error as Error;
    });
  }
  return speechLoading;
}

export function loadTextToSpeechKit(): Promise<TextToSpeechKit> {
  if (textToSpeechLoading === null) {
    textToSpeechLoading = import('./HmsTextToSpeech').then((module: ESObject): TextToSpeechKit => {
      const api: ESObject = module.textToSpeech;
      if (api === undefined) throw new Error('Core Speech Kit textToSpeech is unavailable');
      return new TextToSpeechKit(api);
    }).catch((error: Error): TextToSpeechKit => {
      textToSpeechLoading = null;
      throw error as Error;
    });
  }
  return textToSpeechLoading;
}
