import Foundation

enum CameraBrand: String, Codable, CaseIterable {
    case ricoh = "理光", nikon = "尼康", canon = "佳能", sony = "索尼"
    var host: String {
        switch self {
        case .ricoh: return "192.168.0.1"
        case .nikon: return "192.168.1.1"
        case .canon: return "192.168.1.2:8080"
        case .sony: return "192.168.122.1:10000"
        }
    }
    fileprivate var token: String {
        switch self {
        case .ricoh: return "ricoh"
        case .nikon: return "nikon"
        case .canon: return "canon"
        case .sony: return "sony"
        }
    }
}
enum CameraFilter: String, CaseIterable {
    case all, raw, jpg, video

    var title: String {
        switch self {
        case .all: return "全部"
        case .raw: return "RAW"
        case .jpg: return "JPG"
        case .video: return "视频"
        }
    }
}
struct CameraItem: Identifiable, Equatable {
    let id: String
    let name: String
    let size: Int64
    let kind: String
    let deletable: Bool
    var isVideo: Bool { kind == "video" }
    var canDelete: Bool {
        deletable && ["raw","jpg","other"].contains(kind) && !name.isEmpty && !name.contains("\0")
    }
}
struct CameraPage {
    let items: [CameraItem]
    let next: Int
}
struct CameraChoice:Decodable {let id:String, title:String}
struct CameraControl:Decodable {
    let key:String, label:String, value:String, title:String, choices:[CameraChoice]
}
struct CameraControls:Decodable {
    let orientation: String?
    let mode:String, battery:String, remaining:Int, focus:Bool, controls:[CameraControl]
}

private struct LinkFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Use on a single I/O queue. Cancellation and progress are safe from the main thread.
final class CameraLink {
    let brand: CameraBrand
    private var session: UnsafeMutableRawPointer?
    private let lock = NSLock()
    private let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    init(brand: CameraBrand, host: String) {
        self.brand = brand
        let defaults = UserDefaults.standard
        let key = "cameraInitiator"
        let uuid = defaults.string(forKey:key) ?? UUID().uuidString
        defaults.set(uuid, forKey:key)
        let address = host.trimmingCharacters(in:.whitespacesAndNewlines)
        session = cw_create(brand.token, address.isEmpty ? brand.host : address, uuid, 0)
    }
    private func call(_ op: CWOp, _ item: Int64 = 0, _ path: String = "") throws -> String {
        guard let ptr = session else { throw LinkFailure("请重新连接相机") }
        let status = cw_call(ptr, Int32(op.rawValue), item, path)
        let message = String(cString:cw_text(ptr))
        if status != 0 { throw LinkFailure(message) }
        return message
    }
    func connect() throws -> String { try call(CW_CONNECT) }
    func list(_ offset: Int, filter:CameraFilter = .all) throws -> CameraPage {
        let body = try call(CW_LIST, Int64(offset), filter.rawValue)
        let page = try JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String:Any]
        guard let rows = page?["items"] as? [[String:Any]], let next = page?["next"] as? Int else {
            throw LinkFailure("无法读取相机目录")
        }
        return CameraPage(items:rows.compactMap { row in
            guard let id = row["id"] as? NSNumber, let name = row["name"] as? String else { return nil }
            return CameraItem(id:id.stringValue, name:name, size:(row["size"] as? NSNumber)?.int64Value ?? 0,
                              kind:row["kind"] as? String ?? "", deletable:row["deletable"] as? Bool ?? false)
        }, next:next)
    }
    func remove(_ item:CameraItem) throws {
        guard item.canDelete, let id = Int64(item.id), id >= 0 else {throw LinkFailure("不能删除此文件")}
        _ = try call(CW_DELETE,id,item.name)
    }
    private func image(_ op:CWOp, _ id:Int64) throws -> Data {
        defer { try? FileManager.default.removeItem(at:temp) }
        _ = try call(op,id,temp.path)
        return try Data(contentsOf:temp)
    }
    func thumbnail(_ item:CameraItem) throws -> Data { try image(CW_THUMB, Int64(item.id) ?? -1) }
    func download(_ item:CameraItem,to url:URL) throws {
        guard !item.isVideo else {throw LinkFailure("视频仅支持浏览")}
        guard url.isFileURL, !FileManager.default.fileExists(atPath:url.path) else {throw LinkFailure("下载目标不可用")}
        _ = try call(CW_DOWNLOAD,Int64(item.id) ?? -1,url.path)
    }
    var received: Int64 {
        lock.lock(); defer {lock.unlock()}
        return session.map {cw_received($0)} ?? 0
    }
    func live(_ on:Bool) throws { _ = try call(on ? CW_START:CW_STOP) }
    // The native buffer is borrowed only until the next PTP command. Take one
    // owned copy on this serial queue, never write a live frame to the sandbox.
    private func nikonPreview(_ op:CWOp) throws -> Data? {
        guard let ptr = session, brand == .nikon else {throw LinkFailure("请重新连接尼康")}
        var bytes: UnsafePointer<UInt8>?
        var count = 0
        guard cw_nikon_preview(ptr,Int32(op.rawValue),&bytes,&count) == 0 else {
            throw LinkFailure(String(cString:cw_text(ptr)))
        }
        guard let bytes, count > 0 else {return nil}
        return Data(bytes:bytes,count:count)
    }
    func nikonCover() throws -> Data? {try nikonPreview(CW_THUMB)}
    func frame() throws -> Data {
        if brand != .nikon {return try image(CW_FRAME,0)}
        guard let data = try nikonPreview(CW_FRAME) else {throw LinkFailure("未收到取景画面")}
        return data
    }
    func previewSize(_ wanted:Int = 0) throws -> Int {
        guard let ptr = session, brand == .nikon, (0...3).contains(wanted) else {return 0}
        let size = cw_nikon_preview_size(ptr,Int32(wanted))
        guard size >= 0 else {throw LinkFailure(String(cString:cw_text(ptr)))}
        return Int(size)
    }
    func nikonAlive() -> Bool {
        guard let ptr = session, brand == .nikon else {return false}
        return cw_nikon_keepalive(ptr) == 0
    }
    func capture() throws { _ = try call(CW_SHOOT) }
    private func commands(_ op:CWOp,_ args:[String:String]) throws -> CameraControls {
        let raw=try JSONSerialization.data(withJSONObject:args)
        let text=try call(op,0,String(decoding:raw,as:UTF8.self))
        return try JSONDecoder().decode(CameraControls.self,from:Data(text.utf8))
    }
    func controls() throws -> CameraControls {try commands(CW_CONTROLS,[:])}
    func setControl(_ key:String,value:String) throws -> CameraControls {
        try commands(CW_ADJUST,["key":key,"value":value])
    }
    func focus(_ x:Double,_ y:Double) throws {
        guard (0...1).contains(x), (0...1).contains(y) else {throw LinkFailure("请点按取景区域")}
        _ = try call(CW_FOCUS,Int64((x*100).rounded())*1000 + Int64((y*100).rounded()))
    }
    func cancel() {
        lock.lock(); defer {lock.unlock()}
        if let ptr = session {cw_cancel(ptr)}
    }
    func close() {
        lock.lock()
        let ptr = session
        session = nil
        lock.unlock()
        if let ptr { cw_destroy(ptr) }
        try? FileManager.default.removeItem(at:temp)
    }
    deinit {close()}
}
