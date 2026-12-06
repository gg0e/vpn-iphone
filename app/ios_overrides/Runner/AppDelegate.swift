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
      case "connect":
        let args = call.arguments as? [String: Any]
        guard let config = args?["config"] as? String else {
          return result(FlutterError(code: "args", message: "missing config", details: nil))
        }
        connect(config, result)
      case "disconnect":
        manager?.connection.stopVPNTunnel()
        result(nil)
      case "status": status(result)
      case "lastError": lastError(result)
      case "logs": logs(result)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Find the packet-tunnel extension inside the app, whatever bundle id the signer gave it.
  private static func extensionBundleId() -> String? {
    guard let url = Bundle.main.builtInPlugInsURL,
      let items = try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
    else { return nil }
    for item in items where item.pathExtension == "appex" {
      guard let bundle = Bundle(url: item),
        let ext = bundle.infoDictionary?["NSExtension"] as? [String: Any],
        ext["NSExtensionPointIdentifier"] as? String == "com.apple.networkextension.packet-tunnel"
      else { continue }
      return bundle.bundleIdentifier
    }
    return nil
  }

  private static func fail(_ result: @escaping FlutterResult, _ stage: String, _ error: Error) {
    let e = error as NSError
    DispatchQueue.main.async {
      result(FlutterError(code: stage, message: "\(stage): \(e.domain) \(e.code) - \(e.localizedDescription)", details: nil))
    }
  }

  private static func connect(_ config: String, _ result: @escaping FlutterResult) {
    guard let extId = extensionBundleId() else {
      return result(FlutterError(code: "no_ext", message: "ملحق الـVPN مو موجود داخل التطبيق", details: nil))
    }
    NETunnelProviderManager.loadAllFromPreferences { list, error in
      if let error = error { return fail(result, "load", error) }
      let m = list?.first ?? NETunnelProviderManager()
      let proto = NETunnelProviderProtocol()
      proto.providerBundleIdentifier = extId
      proto.serverAddress = "sing-box"
      proto.providerConfiguration = ["config": config]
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

  private static func withManager(_ body: @escaping (NETunnelProviderManager?) -> Void) {
    if let m = manager { return body(m) }
    NETunnelProviderManager.loadAllFromPreferences { list, _ in
      manager = list?.first
      body(manager)
    }
  }

  private static func status(_ result: @escaping FlutterResult) {
    withManager { m in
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
  }

  private static func lastError(_ result: @escaping FlutterResult) {
    withManager { m in
      guard let m, #available(iOS 16.0, *) else {
        return DispatchQueue.main.async { result(nil) }
      }
      m.connection.fetchLastDisconnectError { error in
        DispatchQueue.main.async { result(error?.localizedDescription) }
      }
    }
  }

  private static func logs(_ result: @escaping FlutterResult) {
    withManager { m in
      guard let session = m?.connection as? NETunnelProviderSession else {
        return DispatchQueue.main.async { result("") }
      }
      do {
        try session.sendProviderMessage(Data("logs".utf8)) { data in
          let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
          DispatchQueue.main.async { result(text) }
        }
      } catch {
        DispatchQueue.main.async { result("\(error.localizedDescription)") }
      }
    }
  }
}
