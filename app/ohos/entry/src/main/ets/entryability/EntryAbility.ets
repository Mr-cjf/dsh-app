import { FlutterAbility, FlutterEngine } from '@ohos/flutter_ohos';
import AppLinksPlugin from '../plugins/AppLinksPlugin';
import ConnectivityPlugin from '../plugins/ConnectivityPlugin';
import SecretsPlugin from '../plugins/SecretsPlugin';
import VoicePlugin from '../plugins/VoicePlugin';
import SpeechPlugin from '../plugins/SpeechPlugin';
import CompanionVoicePlugin from '../plugins/CompanionVoicePlugin';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';

export default class EntryAbility extends FlutterAbility {
  onForeground(): void {
    VoicePlugin.onForeground(this);
    SpeechPlugin.onForeground(this);
    super.onForeground();
  }

  onBackground(): void {
    VoicePlugin.onBackground(this);
    SpeechPlugin.onBackground(this);
    super.onBackground();
  }

  onDestroy(): void {
    VoicePlugin.onBackground(this);
    SpeechPlugin.onBackground(this);
    super.onDestroy();
  }

  configureFlutterEngine(flutterEngine: FlutterEngine) {
    // 首个 want 由 AppLinksPlugin 在 attach 时取走，必须先于引擎启动注册。
    flutterEngine.getPlugins()?.add(new AppLinksPlugin())
    super.configureFlutterEngine(flutterEngine)
    flutterEngine.getPlugins()?.add(new ConnectivityPlugin())
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    flutterEngine.getPlugins()?.add(new SecretsPlugin())
    flutterEngine.getPlugins()?.add(new VoicePlugin())
    flutterEngine.getPlugins()?.add(new SpeechPlugin())
    flutterEngine.getPlugins()?.add(new CompanionVoicePlugin())
  }
}
