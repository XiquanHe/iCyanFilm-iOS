import Foundation
import Network
#if os(iOS)
import NetworkExtension
#endif

/// Compare only the current local Wi-Fi route. No address discovery, host
/// probes, cellular fallback, location request or Wi-Fi configuration.
struct CameraWiFi: Codable, Equatable {
    let address: UInt32
    let mask: UInt32
    let gateway: UInt32?
    let ssid: String?
    let bssid: String?

    static func ip(_ host:String) -> UInt32? {
        var raw = in_addr()
        let address = String(host.prefix(while:{$0 != ":"}))
        guard !address.contains("\0"), inet_pton(AF_INET,address,&raw) == 1 else {return nil}
        return UInt32(bigEndian:raw.s_addr)
    }

    func contains(_ host:String) -> Bool {
        guard let target = Self.ip(host), target != address, mask != 0 else {return false}
        let first = target >> 24
        guard first == 10 || target >> 20 == 0xAC1 || target >> 16 == 0xC0A8 || target >> 16 == 0xA9FE else {return false}
        return target & mask == address & mask
    }

    private static func interface(_ name:String,gateway:UInt32?) -> CameraWiFi? {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else {return nil}
        defer {freeifaddrs(first)}
        var next = first
        while let it = next {
            let value = it.pointee
            next = value.ifa_next
            guard String(cString:value.ifa_name) == name, let local = value.ifa_addr, let mask = value.ifa_netmask,
                  Int32(local.pointee.sa_family) == AF_INET, value.ifa_flags & UInt32(IFF_UP) != 0 else {continue}
            func number(_ p:UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to:sockaddr_in.self,capacity:1) {UInt32(bigEndian:$0.pointee.sin_addr.s_addr)}
            }
            return CameraWiFi(address:number(local),mask:number(mask),gateway:gateway,ssid:nil,bssid:nil)
        }
        return nil
    }

    private final class Once: @unchecked Sendable {
        // Both callers execute on the serial NWPathMonitor queue.
        var finished = false
    }
    static func current() async -> CameraWiFi? {
        let route:CameraWiFi? = await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor(requiredInterfaceType:.wifi)
            let queue = DispatchQueue(label:"studio.luma.camera.route")
            let state = Once()
            @Sendable func finish(_ result:CameraWiFi?) {
                guard !state.finished else {return}
                state.finished = true
                monitor.cancel()
                continuation.resume(returning:result)
            }
            monitor.pathUpdateHandler = { path in
                let wifi = path.availableInterfaces.first(where:{$0.type == .wifi})
                // A camera AP can assign a Wi-Fi IPv4 address without offering
                // a default route or Internet connectivity.
                #if os(iOS)
                let name = wifi?.name ?? "en0"
                #else
                guard let name = wifi?.name else {finish(nil);return}
                #endif
                let gateway = path.gateways.compactMap { endpoint -> UInt32? in
                    guard case let .hostPort(.ipv4(ip),_) = endpoint else {return nil}
                    return Self.ip(ip.debugDescription)
                }.first
                finish(interface(name,gateway:gateway))
            }
            monitor.start(queue:queue)
            queue.asyncAfter(deadline:.now()+0.8) {finish(nil)}
        }
        #if os(iOS)
        // This call can return nil. Never request location or hotspot entitlements.
        if let route, let network = await NEHotspotNetwork.fetchCurrent() {
            let id = network.bssid.lowercased()
            return CameraWiFi(address:route.address,mask:route.mask,gateway:route.gateway,
                              ssid:network.ssid.isEmpty ? nil:network.ssid,
                              bssid:id.isEmpty || ["00:00:00:00:00:00","02:00:00:00:00:00"].contains(id) ? nil:id)
        }
        #endif
        return route
    }
}

struct CameraConnection: Codable, Equatable {
    let brand: CameraBrand
    let host: String
    let model: String
    let wifi: CameraWiFi

    private static let key = "camera.successfulNetworks.v1"
    static var saved: [CameraConnection] {
        guard let data = UserDefaults.standard.data(forKey:key) else {return []}
        return (try? JSONDecoder().decode([CameraConnection].self,from:data)) ?? []
    }
    var endpoint: String {
        let parts = host.split(separator:":")
        let port: Int
        switch brand {
        case .ricoh: port = 80
        case .nikon: port = 15740
        case .canon: port = 8080
        case .sony: port = 10000
        }
        guard let address = parts.first else {return host}
        let explicit = parts.count == 2 ? Int(parts[1]):nil
        return String(address) + ":" + String(explicit ?? port)
    }

    struct Candidate {
        let brand: CameraBrand
        let host: String
        let models: Set<String>
    }

    /// A retry is tied to this confirmed session, never the most recently
    /// remembered host. Reject a changed Wi-Fi or ambiguous saved routes.
    func permitsRetry(on route:CameraWiFi,among devices:[Self]) -> Bool {
        guard brand == .nikon, !model.isEmpty,
              Self.match(route,among:[self]) != nil,
              let known = Self.match(route,among:devices) else {return false}
        return known.brand == brand && known.host == endpoint && known.models.contains(model)
    }

    func remember() {
        guard wifi.contains(host), !model.isEmpty else {return}
        var devices = Self.saved.filter { item in
            let old = item.wifi
            let sameNetwork = wifi.mask == old.mask && wifi.address & wifi.mask == old.address & old.mask
                && wifi.gateway == old.gateway && wifi.ssid == old.ssid && wifi.bssid == old.bssid
            return !(sameNetwork && item.endpoint == endpoint && item.brand == brand && item.model == model)
        }
        devices.append(self)
        if let data = try? JSONEncoder().encode(Array(devices.suffix(24))) {
            UserDefaults.standard.set(data,forKey:Self.key)
        }
    }

    static func match(_ current:CameraWiFi,among devices:[Self]) -> Candidate? {
        let candidates = devices.filter { item in
            let old = item.wifi
            guard current.contains(item.host), current.mask == old.mask,
                  old.gateway == current.gateway, old.ssid == current.ssid, old.bssid == current.bssid else {return false}
            if current.ssid != nil || current.bssid != nil {return true}
            // A common private subnet alone must never trigger a connection.
            guard old.address & old.mask == current.address & current.mask, let camera = CameraWiFi.ip(item.host) else {return false}
            if let gateway = current.gateway {return camera == gateway}
            return camera == CameraWiFi.ip(item.brand.host)
        }
        // Different bodies can expose the same protocol and gateway. One
        // handshake identifies the body without trying devices in saved order.
        guard let only = candidates.first,
              candidates.allSatisfy({$0.brand == only.brand && $0.endpoint == only.endpoint}) else {return nil}
        return Candidate(brand:only.brand,host:only.endpoint,models:Set(candidates.map(\.model)))
    }
}

enum NikonQuality: Int, CaseIterable {
    case auto = 0, fast, balanced, fine
    var title: String {
        switch self {
        case .auto: return "自动"
        case .fast: return "流畅"
        case .balanced: return "均衡"
        case .fine: return "高清"
        }
    }
    var target:Int {self == .auto ? Self.balanced.rawValue:rawValue}
}

/// Only frame receipt time counts. Alert presentation, JPEG decoding and UI
/// drawing must never by themselves cause a network-quality downgrade.
struct NikonPreviewPolicy {
    private var slow = 0
    private var fast = 0
    private var lastChange: TimeInterval?

    mutating func changed(at time:TimeInterval) {
        slow = 0; fast = 0; lastChange = time
    }
    mutating func next(size:Int,transfer:TimeInterval,now:TimeInterval) -> Int? {
        let since = lastChange.map {now - $0} ?? .infinity
        if size == NikonQuality.balanced.rawValue {
            fast = 0
            slow = transfer > 0.18 ? slow + 1:0
            if since >= 4 && (slow >= 3 || transfer > 0.65) {
                return NikonQuality.fast.rawValue
            }
        } else if size == NikonQuality.fast.rawValue {
            slow = 0
            fast = transfer < 0.075 ? fast + 1:0
            if since >= 12 && fast >= 18 {return NikonQuality.balanced.rawValue}
        }
        return nil
    }
}
