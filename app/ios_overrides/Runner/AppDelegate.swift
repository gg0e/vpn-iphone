import Flutter
import NetworkExtension
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = self.registrar(forPlugin: "VpnBridge") {
      VpnBridge.register(messenger: registrar.messenger())
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

final class VpnBridge {
  private static var manager: NETunnelProviderManager?

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "vpn_bridge", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "connect": connect(result)
      case "disconnect":
        manager?.connection.stopVPNTunnel()
        result(nil)
      case "status": status(result)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Find the packet-tunnel extension inside the app, whatever bundle id the signer gave it.
  private static func extensionBundleId() -> String? {
    guard let url = Bundle.main.builtInPlugInsURL,
      let items = try? FileManager.default.contentsOfDirectory(
        at: url, includingPropertiesForKeys: nil)
    else { return nil }
    for item in items where item.pathExtension == "appex" {
      guard let bundle = Bundle(url: item),
        let ext = bundle.infoDictionary?["NSExtension"] as? [String: Any],
        ext["NSExtensionPointIdentifier"] as? String
          == "com.apple.networkextension.packet-tunnel"
      else { continue }
      return bundle.bundleIdentifier
    }
    return nil
  }

  private static func fail(_ result: @escaping FlutterResult, _ stage: String, _ error: Error) {
    let e = error as NSError
    DispatchQueue.main.async {
      result(
        FlutterError(
          code: stage,
          message: "\(stage): \(e.domain) \(e.code) - \(e.localizedDescription)",
          details: nil))
    }
  }

  private static func connect(_ result: @escaping FlutterResult) {
    guard let extId = extensionBundleId() else {
      result(FlutterError(code: "no_ext", message: "ملحق الـVPN مو موجود داخل التطبيق", details: nil))
      return
    }
    NETunnelProviderManager.loadAllFromPreferences { list, error in
      if let error = error { return fail(result, "load", error) }
      let m = list?.first ?? NETunnelProviderManager()
      let proto = NETunnelProviderProtocol()
      proto.providerBundleIdentifier = extId
      proto.serverAddress = "Test"
      m.protocolConfiguration = proto
      m.localizedDescription = "VPN"
      m.isEnabled = true
      m.saveToPreferences { error in
        if let error = error { return fail(result, "save", error) }
        m.loadFromPreferences { error in
          if let error = error { return fail(result, "reload", error) }
          do {
            try m.connection.startVPNTunnel()
            manager = m
            DispatchQueue.main.async { result(nil) }
          } catch {
            fail(result, "start", error)
          }
        }
      }
    }
  }

  private static func status(_ result: @escaping FlutterResult) {
    func send(_ m: NETunnelProviderManager?) {
      let s: String
      switch m?.connection.status ?? .disconnected {
      case .connected: s = "connected"
      case .connecting: s = "connecting"
      case .disconnecting: s = "disconnecting"
      case .reasserting: s = "reasserting"
      case .invalid: s = "invalid"
      default: s = "disconnected"
      }
      DispatchQueue.main.async { result(s) }
    }
    if let m = manager { return send(m) }
    NETunnelProviderManager.loadAllFromPreferences { list, _ in
      manager = list?.first
      send(manager)
    }
  }
}
