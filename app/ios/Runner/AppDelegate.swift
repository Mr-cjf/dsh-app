import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  /// Speech output behind `dsh/companion_voice`. Its initializer registers the
  /// method handler on the engine's messenger before returning, so Dart's first
  /// `ready` call always finds a handler; it is replaced, never doubled, when the
  /// engine is rebuilt.
  private var voicePlayback: IOSVoicePlayback?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "DshPlugin") {
      DshPlugin.register(with: registrar)
    }
    // A rebuilt engine brings a new messenger. The previous instance settles its
    // terminal events on the old messenger and unregisters its handler before
    // the new one takes over the channel. The lifecycle adapter is published
    // under its own key: the engine calls its detach synchronously during
    // dealloc, on no guaranteed thread, where a plugin-registered object would
    // not be reached and the old messenger could outlive this delegate.
    voicePlayback?.dispose()
    let playback = IOSVoicePlayback(messenger: engineBridge.applicationRegistrar.messenger())
    voicePlayback = playback
    let lifecycle = IOSVoicePlaybackLifecycle(playback: playback)
    engineBridge.pluginRegistry.registrar(forPlugin: "DshVoicePlaybackLifecycle")?
      .publish(lifecycle)
  }

  override func applicationWillTerminate(_ application: UIApplication) {
    voicePlayback?.dispose()
    voicePlayback = nil
    super.applicationWillTerminate(application)
  }
}
