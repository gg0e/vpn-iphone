import NetworkExtension

/// Test tunnel: it only brings the VPN up (so iOS shows the VPN icon) and routes
/// no traffic, so the internet keeps working normally. The real proxy core
/// (sing-box) replaces this once the certificate is confirmed to support VPN.
class PacketTunnelProvider: NEPacketTunnelProvider {
  override func startTunnel(
    options: [String: NSObject]?, completionHandler: @escaping (Error?) -> Void
  ) {
    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
    let ipv4 = NEIPv4Settings(addresses: ["10.255.0.2"], subnetMasks: ["255.255.255.255"])
    ipv4.includedRoutes = []
    settings.ipv4Settings = ipv4
    settings.mtu = 1500
    setTunnelNetworkSettings(settings) { error in completionHandler(error) }
  }

  override func stopTunnel(
    with reason: NEProviderStopReason, completionHandler: @escaping () -> Void
  ) {
    completionHandler()
  }
}
