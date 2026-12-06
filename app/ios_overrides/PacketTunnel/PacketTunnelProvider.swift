import Foundation
import Libbox
import NetworkExtension

/// Runs the sing-box core with the config the app saved in providerConfiguration.
class PacketTunnelProvider: NEPacketTunnelProvider {
  private var service: LibboxBoxService?
  private var platform: PlatformInterface?
  private var logLines: [String] = []
  private let logLock = NSLock()

  func appendLog(_ line: String) {
    logLock.lock()
    logLines.append(line)
    if logLines.count > 300 { logLines.removeFirst(logLines.count - 300) }
    logLock.unlock()
  }

  private func makeError(_ message: String) -> NSError {
    NSError(domain: "VPN", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
  }

  override func startTunnel(options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void) {
    guard let proto = protocolConfiguration as? NETunnelProviderProtocol,
      let config = proto.providerConfiguration?["config"] as? String
    else {
      completionHandler(makeError("ماكو إعدادات، افتح التطبيق واضغط اتصال"))
      return
    }
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("sing-box", isDirectory: true)
      try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

      let setup = LibboxSetupOptions()
      setup.basePath = base.path
      setup.workingPath = base.appendingPathComponent("work").path
      setup.tempPath = base.appendingPathComponent("tmp").path
      var error: NSError?
      LibboxSetup(setup, &error)
      if let error {
        completionHandler(makeError("setup: \(error.localizedDescription)"))
        return
      }
      LibboxSetMemoryLimit(true)

      let platform = PlatformInterface(self)
      self.platform = platform
      let service = LibboxNewService(config, platform, &error)
      if let error {
        completionHandler(makeError("config: \(error.localizedDescription)"))
        return
      }
      guard let service else {
        completionHandler(makeError("create service failed"))
        return
      }
      do {
        try service.start()
      } catch {
        completionHandler(makeError("start: \(error.localizedDescription)"))
        return
      }
      self.service = service
      completionHandler(nil)
    }
  }

  override func stopTunnel(with reason: NEProviderStopReason, completionHandler: @escaping () -> Void) {
    try? service?.close()
    service = nil
    platform?.reset()
    completionHandler()
  }

  override func handleAppMessage(_ messageData: Data, completionHandler: ((Data?) -> Void)?) {
    logLock.lock()
    let text = logLines.joined(separator: "\n")
    logLock.unlock()
    completionHandler?(Data(text.utf8))
  }
}
