import Foundation
import Libbox
import Network
import NetworkExtension

// Adapted from sing-box-for-apple (GPL-3.0), trimmed for this app.

func runBlocking<T>(_ block: @escaping () async throws -> T) throws -> T {
  let semaphore = DispatchSemaphore(value: 0)
  var result: Result<T, Error>!
  Task.detached {
    do { result = .success(try await block()) } catch { result = .failure(error) }
    semaphore.signal()
  }
  semaphore.wait()
  return try result.get()
}

class PlatformInterface: NSObject, LibboxPlatformInterfaceProtocol {
  private unowned let tunnel: PacketTunnelProvider
  private var networkSettings: NEPacketTunnelNetworkSettings?
  private var nwMonitor: NWPathMonitor?

  init(_ tunnel: PacketTunnelProvider) {
    self.tunnel = tunnel
  }

  func reset() {
    networkSettings = nil
  }

  public func openTun(_ options: LibboxTunOptionsProtocol?, ret0_: UnsafeMutablePointer<Int32>?) throws {
    guard let options else { throw NSError(domain: "nil options", code: 0) }
    guard let ret0_ else { throw NSError(domain: "nil return pointer", code: 0) }

    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
    if options.getAutoRoute() {
      settings.mtu = NSNumber(value: options.getMTU())

      let dnsServer = try options.getDNSServerAddress()
      let dnsSettings = NEDNSSettings(servers: [dnsServer.value])
      dnsSettings.matchDomains = [""]
      dnsSettings.matchDomainsNoSearch = true
      settings.dnsSettings = dnsSettings

      var v4Addr: [String] = []
      var v4Mask: [String] = []
      let v4It = options.getInet4Address()!
      while v4It.hasNext() {
        let p = v4It.next()!
        v4Addr.append(p.address())
        v4Mask.append(p.mask())
      }
      let v4 = NEIPv4Settings(addresses: v4Addr, subnetMasks: v4Mask)
      var v4Routes: [NEIPv4Route] = []
      let v4RouteIt = options.getInet4RouteAddress()!
      if v4RouteIt.hasNext() {
        while v4RouteIt.hasNext() {
          let p = v4RouteIt.next()!
          v4Routes.append(NEIPv4Route(destinationAddress: p.address(), subnetMask: p.mask()))
        }
      } else {
        v4Routes.append(NEIPv4Route.default())
      }
      var v4Exclude: [NEIPv4Route] = []
      let v4ExIt = options.getInet4RouteExcludeAddress()!
      while v4ExIt.hasNext() {
        let p = v4ExIt.next()!
        v4Exclude.append(NEIPv4Route(destinationAddress: p.address(), subnetMask: p.mask()))
      }
      v4.includedRoutes = v4Routes
      v4.excludedRoutes = v4Exclude
      settings.ipv4Settings = v4

      var v6Addr: [String] = []
      var v6Prefix: [NSNumber] = []
      let v6It = options.getInet6Address()!
      while v6It.hasNext() {
        let p = v6It.next()!
        v6Addr.append(p.address())
        v6Prefix.append(NSNumber(value: p.prefix()))
      }
      if !v6Addr.isEmpty {
        let v6 = NEIPv6Settings(addresses: v6Addr, networkPrefixLengths: v6Prefix)
        var v6Routes: [NEIPv6Route] = []
        let v6RouteIt = options.getInet6RouteAddress()!
        if v6RouteIt.hasNext() {
          while v6RouteIt.hasNext() {
            let p = v6RouteIt.next()!
            v6Routes.append(NEIPv6Route(destinationAddress: p.address(), networkPrefixLength: NSNumber(value: p.prefix())))
          }
        } else {
          v6Routes.append(NEIPv6Route.default())
        }
        v6.includedRoutes = v6Routes
        settings.ipv6Settings = v6
      }
    }

    networkSettings = settings
    try runBlocking { [self] in
      try await tunnel.setTunnelNetworkSettings(settings)
    }

    if let fd = tunnel.packetFlow.value(forKeyPath: "socket.fileDescriptor") as? Int32 {
      ret0_.pointee = fd
      return
    }
    let fd = LibboxGetTunnelFileDescriptor()
    if fd != -1 {
      ret0_.pointee = fd
    } else {
      throw NSError(domain: "missing file descriptor", code: 0)
    }
  }

  public func usePlatformAutoDetectControl() -> Bool { false }

  public func autoDetectControl(_: Int32) throws {}

  public func findConnectionOwner(
    _: Int32, sourceAddress _: String?, sourcePort _: Int32, destinationAddress _: String?,
    destinationPort _: Int32, ret0_ _: UnsafeMutablePointer<Int32>?
  ) throws {
    throw NSError(domain: "not implemented", code: 0)
  }

  public func packageName(byUid _: Int32, error _: NSErrorPointer) -> String { "" }

  public func uid(byPackageName _: String?, ret0_ _: UnsafeMutablePointer<Int32>?) throws {
    throw NSError(domain: "not implemented", code: 0)
  }

  public func useProcFS() -> Bool { false }

  public func writeLog(_ message: String?) {
    guard let message else { return }
    tunnel.appendLog(message)
  }

  public func startDefaultInterfaceMonitor(_ listener: LibboxInterfaceUpdateListenerProtocol?) throws {
    guard let listener else { return }
    let monitor = NWPathMonitor()
    nwMonitor = monitor
    let semaphore = DispatchSemaphore(value: 0)
    monitor.pathUpdateHandler = { path in
      self.onUpdateDefaultInterface(listener, path)
      semaphore.signal()
      monitor.pathUpdateHandler = { path in
        self.onUpdateDefaultInterface(listener, path)
      }
    }
    monitor.start(queue: DispatchQueue.global())
    semaphore.wait()
  }

  private func onUpdateDefaultInterface(_ listener: LibboxInterfaceUpdateListenerProtocol, _ path: Network.NWPath) {
    if path.status == .unsatisfied || path.availableInterfaces.isEmpty {
      listener.updateDefaultInterface("", interfaceIndex: -1, isExpensive: false, isConstrained: false)
    } else {
      let i = path.availableInterfaces.first!
      listener.updateDefaultInterface(
        i.name, interfaceIndex: Int32(i.index), isExpensive: path.isExpensive, isConstrained: path.isConstrained)
    }
  }

  public func closeDefaultInterfaceMonitor(_: LibboxInterfaceUpdateListenerProtocol?) throws {
    nwMonitor?.cancel()
    nwMonitor = nil
  }

  public func getInterfaces() throws -> LibboxNetworkInterfaceIteratorProtocol {
    guard let nwMonitor else { throw NSError(domain: "NWMonitor not started", code: 0) }
    let path = nwMonitor.currentPath
    if path.status == .unsatisfied { return InterfaceArray([]) }
    var list: [LibboxNetworkInterface] = []
    for it in path.availableInterfaces {
      let iface = LibboxNetworkInterface()
      iface.name = it.name
      iface.index = Int32(it.index)
      switch it.type {
      case .wifi: iface.type = LibboxInterfaceTypeWIFI
      case .cellular: iface.type = LibboxInterfaceTypeCellular
      case .wiredEthernet: iface.type = LibboxInterfaceTypeEthernet
      default: iface.type = LibboxInterfaceTypeOther
      }
      list.append(iface)
    }
    return InterfaceArray(list)
  }

  class InterfaceArray: NSObject, LibboxNetworkInterfaceIteratorProtocol {
    private var iterator: IndexingIterator<[LibboxNetworkInterface]>
    private var nextValue: LibboxNetworkInterface?
    init(_ array: [LibboxNetworkInterface]) { iterator = array.makeIterator() }
    func hasNext() -> Bool {
      nextValue = iterator.next()
      return nextValue != nil
    }
    func next() -> LibboxNetworkInterface? { nextValue }
  }

  public func underNetworkExtension() -> Bool { true }

  public func includeAllNetworks() -> Bool { false }

  public func clearDNSCache() {
    guard let networkSettings else { return }
    tunnel.reasserting = true
    tunnel.setTunnelNetworkSettings(nil) { _ in }
    tunnel.setTunnelNetworkSettings(networkSettings) { _ in }
    tunnel.reasserting = false
  }

  public func readWIFIState() -> LibboxWIFIState? { nil }

  public func send(_: LibboxNotification?) throws {}
}
