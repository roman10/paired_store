import FlutterMacOS
import Foundation
import SystemConfiguration

/// Announces the listener that Dart runs. Bonjour never receives a pairing
/// code or any device's credentials.
public final class PairedStorePlugin: NSObject, FlutterPlugin, NetServiceDelegate {
  private var service: NetService?
  private var publication: FlutterResult?
  private var timeout: DispatchWorkItem?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "paired_store", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(PairedStorePlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "advertise":
      guard let arguments = call.arguments as? [String: Any],
        let type = arguments["type"] as? String,
        type.range(of: "^_[A-Za-z0-9-]{1,15}\\._tcp$", options: .regularExpression) != nil,
        let name = arguments["name"] as? String,
        name.range(of: "^[A-Za-z0-9_-]{1,63}$", options: .regularExpression) != nil,
        let port = arguments["port"] as? Int,
        (1...65535).contains(port)
      else {
        return result(FlutterError(code: "invalid_argument", message: nil, details: nil))
      }
      advertise(type: type, name: name, port: port, result: result)
    case "stop":
      withdraw()
      result(nil)
    case "localAddress":
      result(Self.localAddress())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func advertise(type: String, name: String, port: Int, result: @escaping FlutterResult) {
    if let service, service.name == name, service.port == port, publication == nil {
      return result(nil)
    }

    withdraw()
    let service = NetService(
      domain: "local.", type: "\(type).", name: name, port: Int32(port))
    self.service = service
    publication = result
    service.delegate = self

    let timeout = DispatchWorkItem { [weak self] in
      self?.withdraw(error: FlutterError(code: "lan_discovery_timeout", message: nil, details: nil))
    }
    self.timeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: timeout)

    // Clients search for this exact name, so don't allow the OS
    // to automatically rename the advertisement if a name is already taken.
    service.publish(options: .noAutoRename)
  }

  private func completePublication(_ value: Any?) {
    timeout?.cancel()
    timeout = nil
    let result = publication
    publication = nil
    result?(value)
  }

  private func withdraw(error: FlutterError? = nil) {
    service?.delegate = nil
    service?.stop()
    service = nil
    if publication != nil {
      completePublication(
        error ?? FlutterError(code: "lan_discovery_cancelled", message: nil, details: nil))
    }
  }

  public func netServiceDidPublish(_ sender: NetService) {
    guard service === sender else { return }
    completePublication(nil)
  }

  public func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
    guard service === sender else { return }
    withdraw(error: FlutterError(code: "lan_discovery_failed", message: nil, details: errorDict))
  }

  /// Prefer the system's primary physical network interface. With a VPN as
  /// the primary route, fall back to an active Wi-Fi/Ethernet interface.
  private static func localAddress() -> String? {
    let store = SCDynamicStoreCreate(nil, "paired_store" as CFString, nil, nil)
    let network = SCDynamicStoreCopyValue(
      store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
    let primary = network?[kSCDynamicStorePropNetPrimaryInterface as String] as? String

    var addresses: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addresses) == 0, let addresses else { return nil }
    defer { freeifaddrs(addresses) }

    var candidates: [(name: String, host: String, linkLocal: Bool)] = []
    var current: UnsafeMutablePointer<ifaddrs>? = addresses
    while let interface = current?.pointee {
      current = interface.ifa_next
      let name = String(cString: interface.ifa_name)
      let flags = interface.ifa_flags
      guard name.hasPrefix("en"),
        flags & UInt32(IFF_UP | IFF_RUNNING) == UInt32(IFF_UP | IFF_RUNNING),
        let address = interface.ifa_addr,
        address.pointee.sa_family == AF_INET
      else { continue }

      var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      guard getnameinfo(
        address, socklen_t(address.pointee.sa_len), &buffer, socklen_t(buffer.count),
        nil, 0, NI_NUMERICHOST) == 0
      else { continue }

      let host = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
      let octets = host.split(separator: ".").compactMap { UInt8($0) }
      guard octets.count == 4 else { continue }
      let linkLocal = octets[0] == 169 && octets[1] == 254
      let isPrivate = octets[0] == 10 ||
        (octets[0] == 172 && (16...31).contains(octets[1])) ||
        (octets[0] == 192 && octets[1] == 168)
      if isPrivate || linkLocal {
        candidates.append((name, host, linkLocal))
      }
    }

    return candidates.sorted { first, second in
      if first.linkLocal != second.linkLocal { return !first.linkLocal }
      if (first.name == primary) != (second.name == primary) { return first.name == primary }
      return first.name < second.name
    }.first?.host
  }
}
