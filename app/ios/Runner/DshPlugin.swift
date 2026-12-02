import Flutter
import UIKit

// The remote client's native side: `dsh/app`, `dsh/links`, and the voice channels.
// Everything that belonged to the on-device engine (files, media, notifications,
// phone control, live activities, companion widget) is deliberately absent.

final class DshPlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private static var instance: DshPlugin?

  private let links: LinksChannel
  private let keep: [AnyObject]

  static func register(with registrar: any FlutterPluginRegistrar) {
    let plugin = DshPlugin(registrar: registrar)
    instance = plugin
    registrar.addSceneDelegate(plugin)
  }

  private init(registrar: any FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let links = LinksChannel(messenger: messenger)
    self.links = links
    keep = [
      AppChannel(messenger: messenger),
      links,
      VoiceChannel(messenger: messenger),
      IOSSpeechChannel(messenger: messenger),
    ]
    super.init()
  }

  // Optional requirements, called by selector: spelled out, since a Swift name that
  // missed one would compile and simply never be called.
  @objc(scene:willConnectToSession:options:)
  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    connectionOptions?.urlContexts.forEach { open($0.url) }
    return false
  }

  @objc(scene:openURLContexts:)
  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    URLContexts.forEach { open($0.url) }
    return !URLContexts.isEmpty
  }

  private func open(_ url: URL) {
    links.open(url)
  }
}

func arguments(_ call: FlutterMethodCall) -> [String: Any] {
  call.arguments as? [String: Any] ?? [:]
}

func onMain(_ work: @escaping () -> Void) {
  DispatchQueue.main.async(execute: work)
}

func openAppSettings(_ address: String, result: @escaping FlutterResult) {
  guard let url = URL(string: address) else { return result(false) }
  UIApplication.shared.open(url) { result($0) }
}

// MARK: - dsh/app

private final class AppChannel {
  private let channel: FlutterMethodChannel

  init(messenger: any FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dsh/app", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getTimeZoneId": result(TimeZone.current.identifier)
      // iOS doesn't let an app bring itself forward.
      case "bringToFront": result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
}

// MARK: - dsh/links

/// Incoming `dshgo://` links and files opened with the app. Files are copied into
/// the cache on one serial queue, so links reach Dart in the order they arrived even
/// when a large file comes before a small one.
private final class LinksChannel {
  private let channel: FlutterMethodChannel
  private let copies = DispatchQueue(label: "dsh.links")
  private var ready = false
  private var held: [[String: String]] = []

  init(messenger: any FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "dsh/links", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "ready", let self else { return result(FlutterMethodNotImplemented) }
      self.ready = true
      self.held.forEach { self.channel.invokeMethod("link", arguments: $0) }
      self.held.removeAll()
      result(true)
    }
    // New opened files queue after old cached copies are removed.
    copies.async {
      let manager = FileManager.default
      if let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first {
        try? manager.removeItem(at: caches.appendingPathComponent("links", isDirectory: true))
      }
    }
  }

  func open(_ url: URL) {
    copies.async { [weak self] in
      let link = url.isFileURL ? Self.copied(url) : ["uri": url.absoluteString]
      onMain {
        guard let self else { return }
        if self.ready {
          self.channel.invokeMethod("link", arguments: link)
        } else {
          self.held.append(link)
        }
      }
    }
  }

  /// Keeps the sender's file name in a folder of its own. The access granted for an
  /// opened file ends with this call, so the copy is what Dart gets.
  private static func copied(_ url: URL) -> [String: String] {
    let name = url.lastPathComponent
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    do {
      let manager = FileManager.default
      let folder = try manager.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        .appendingPathComponent("links/\(UUID().uuidString)", isDirectory: true)
      try manager.createDirectory(at: folder, withIntermediateDirectories: true)
      let copy = folder.appendingPathComponent(name)
      try manager.copyItem(at: url, to: copy)
      return ["uri": copy.absoluteString]
    } catch {
      return ["error": "unreadable", "name": name]
    }
  }
}
