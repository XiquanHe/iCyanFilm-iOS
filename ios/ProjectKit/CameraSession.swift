import Foundation
import Combine
import ImageIO

/// One camera connection, one blocking operation at a time. Switching pages
/// cancels the thumbnail pump without starting a second network connection.
@MainActor
final class CameraSession: ObservableObject {
    @Published private(set) var model: String?
    @Published private(set) var items: [CameraItem] = []
    @Published private(set) var thumbnails: [String:CGImage] = [:]
    @Published private(set) var filter: CameraFilter = .all
    @Published private(set) var revision = UUID()
    @Published private(set) var deleting = false
    @Published private(set) var pages = [0]
    @Published private(set) var next = -1
    @Published private(set) var frame: CGImage?
    @Published private(set) var live = false
    @Published private(set) var automatic = !CameraConnection.saved.isEmpty
    @Published private(set) var latestImage: CGImage?
    @Published private(set) var latestName: String?
    private var appeared = false
    @Published private(set) var busy: String?
    @Published private(set) var download: CameraItem?
    @Published var error: String?
    @Published private(set) var notice: String?

    @Published private(set) var controls: CameraControls?
    @Published private(set) var adjusting = false
    @Published private(set) var focusPoint: CGPoint?
    @Published private(set) var focusReady = false
    @Published private(set) var quality:NikonQuality = .auto
    @Published private(set) var currentSize = 0
    @Published private(set) var unavailableSizes = Set<Int>()
    @Published private(set) var selectedBrand:CameraBrand?
    private var adaptive = NikonPreviewPolicy()
    private var confirmed:CameraConnection?
    private var heartbeat:Task<Void,Never>?
    private var retries = 0
    var nikonPreview:Bool {live && link?.brand == .nikon}
    private var firstNames: Set<String>?
    private var clearFocus: Task<Void,Never>?
    var full: Bool { controls?.remaining == 0 }
    var canShoot: Bool { !full && busy == nil && !adjusting }
    private let queue = DispatchQueue(label:"studio.luma.camera",qos:.userInitiated)
    private var link: CameraLink?
    private var task: Task<Void,Never>?
    var received: Int64 { link?.received ?? 0 }

    private func io<T>(_ operation:@escaping () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let value:T = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with:Result {try autoreleasepool(invoking:operation)})
            }
        }
        try Task.checkCancellation()
        return value
    }

    func suspend() {
        disconnect()
        appeared = false
        automatic = !CameraConnection.saved.isEmpty
    }

    func open(nikonOnly:Bool = false) {
        guard !appeared, link == nil, busy == nil else {return}
        appeared = true
        guard automatic else {return}
        recognizeWiFi(nikonOnly:nikonOnly)
    }

    func recognizeWiFi(nikonOnly:Bool) {
        guard link == nil, busy == nil else {return}
        notice = nil
        busy = "识别当前 Wi-Fi"
        task = Task {
            let wifi = await CameraWiFi.current()
            guard !Task.isCancelled else {return}
            guard let wifi, let entry = CameraConnection.match(wifi,among:CameraConnection.saved),
                  !nikonOnly || entry.brand == .nikon else {
                automatic = false; busy = nil
                if nikonOnly {
                    notice = "未识别到已连接过的尼康。请确认已加入相机热点，首次使用请点「连接相机」。"
                }
                return
            }
            await establish(entry.brand,host:entry.host,wifi:wifi,expected:entry.models)
        }
    }

    func connect(_ brand:CameraBrand,host:String) {
        guard busy == nil, link == nil else {return}
        let address = host.trimmingCharacters(in:.whitespacesAndNewlines)
        busy = "正在连接"+brand.rawValue
        error = nil
        task = Task {
            let wifi = await CameraWiFi.current()
            guard !Task.isCancelled else {return}
            await establish(brand,host:address.isEmpty ? brand.host:address,wifi:wifi,expected:nil)
        }
    }

    private func establish(_ brand:CameraBrand,host:String,wifi:CameraWiFi?,expected:Set<String>?) async {
        busy = "正在连接" + brand.rawValue
        selectedBrand = brand
        do {
            let camera = try await io {CameraLink(brand:brand,host:host)}
            link = camera
            let type = try await io {try camera.connect()}
            if let expected, !expected.contains(type) {throw StudioFailure("相机型号与当前网络的记录不一致。")}
            if let wifi {
                let record = CameraConnection(brand:brand,host:host,model:type,wifi:wifi)
                record.remember()
                confirmed = record
            }
            model = type.isEmpty ? brand.rawValue:type
            automatic = false
            watchAlbum(camera)
            await activate(camera)
        } catch {
            guard !Task.isCancelled else {return}
            disconnect()
            if expected == nil {self.error = error.localizedDescription}
            else {notice = "未能确认当前 Wi-Fi 下的相机，请手动连接。"}
        }
    }

    func disconnect() {
        task?.cancel()
        task = nil
        heartbeat?.cancel(); heartbeat = nil
        confirmed = nil; retries = 0
        if let camera = link {
            // A cancelled native client can no longer be reused. Destruction
            // runs after any in-flight socket call on the same serial queue.
            if live && (busy == nil || camera.brand == .nikon) {
                queue.async {try? camera.live(false);camera.close()}
            } else if camera.brand == .nikon && busy == nil {
                // Finish the command and close the idle PTP session normally.
                queue.async {camera.close()}
            } else {
                camera.cancel()
                queue.async {camera.close()}
            }
        }
        link = nil; busy = nil; model = nil; download = nil; notice = nil; error = nil
        items = []; thumbnails = [:]; pages = [0]; next = -1; firstNames = nil
        filter = .all; revision = UUID(); deleting = false
        automatic = false; latestImage = nil; latestName = nil
        quality = .auto; currentSize = 0; unavailableSizes = []
        controls = nil; clearLive()
    }

    /// The stream itself keeps the session active. In the idle album we send
    /// one read on the shared command queue, never another live-view request.
    private func watchAlbum(_ camera:CameraLink) {
        heartbeat?.cancel()
        guard camera.brand == .nikon else {return}
        heartbeat = Task { [weak self,weak camera] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:10_000_000_000)
                guard !Task.isCancelled, let self, let camera, self.link === camera else {return}
                guard !self.live && self.busy == nil && !self.adjusting else {continue}
                let alive = try? await self.io {camera.nikonAlive()}
                guard !Task.isCancelled, self.link === camera else {return}
                if alive == false && self.busy == nil && !self.live {
                    self.recover(camera,returnToLive:false)
                    return
                }
            }
        }
    }

    /// Only reconnect a previously confirmed Nikon route. A retry never
    /// retains a pending exposure, change, download, or deletion.
    private func recover(_ camera:CameraLink,returnToLive:Bool) {
        guard link === camera, camera.brand == .nikon else {return}
        let original = confirmed
        let used = retries
        let previous = error ?? notice
        disconnect()
        guard let record = original, used < 3 else {
            notice = [previous,"尼康连接已中断，请确认相机热点后手动连接。"].compactMap{$0}.joined(separator:"\n")
            return
        }
        retries = used
        automatic = true
        busy = "等待尼康 Wi-Fi"
        task = Task {
            for delay:UInt64 in [1,2,4,8,12] {
                guard retries < 3 else {break}
                try? await Task.sleep(nanoseconds:delay * 1_000_000_000)
                guard !Task.isCancelled else {return}
                guard let wifi = await CameraWiFi.current(),
                      record.permitsRetry(on:wifi,among:CameraConnection.saved) else {continue}
                guard !Task.isCancelled else {return}
                retries += 1
                busy = "正在重连尼康 \(retries)/3"
                let next = CameraLink(brand:.nikon,host:record.host)
                link = next
                do {
                    let type = try await io {try next.connect()}
                    guard !Task.isCancelled else {return}
                    let route = await CameraWiFi.current()
                    guard !Task.isCancelled else {return}
                    guard type == record.model, let route,
                          record.permitsRetry(on:route,among:CameraConnection.saved) else {break}
                    confirmed = record
                    model = type; automatic = false
                    watchAlbum(next)
                    let message = previous ?? "已重新连接 \(type)"
                    if returnToLive {
                        notice = message
                        await activate(next,reconnecting:true)
                    } else {
                        load([0])
                        notice = message
                    }
                    return
                } catch {
                    guard !Task.isCancelled else {return}
                    link = nil
                    queue.async {next.close()}
                    busy = "等待尼康 Wi-Fi"
                }
            }
            guard !Task.isCancelled else {return}
            disconnect()
            notice = [previous,"未能重新连接原来的尼康。请打开机身热点，加入同一 Wi-Fi 后再试。"].compactMap{$0}.joined(separator:"\n")
        }
    }

    private func disconnected(_ camera:CameraLink) async -> Bool {
        guard camera.brand == .nikon, link === camera else {return false}
        let alive = try? await io {camera.nikonAlive()}
        return !Task.isCancelled && alive == false
    }

    nonisolated private static func decode(_ data:Data,edge:Int) throws -> CGImage {
        let options:[CFString:Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,
            kCGImageSourceThumbnailMaxPixelSize:edge,
            kCGImageSourceShouldCacheImmediately:true
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        else {throw StudioFailure("相机没有返回可显示的图像。")}
        return image
    }

    private func clearLive() {
        clearFocus?.cancel()
        clearFocus = nil
        frame = nil; live = false; adjusting = false
        focusPoint = nil; focusReady = false
    }

    private func readControls(_ camera:CameraLink) async {
        if let value = try? await io({ try camera.controls() }) { controls = value }
    }

    private func show(_ page:CameraPage, history:[Int], camera:CameraLink) async {
        pages = history
        next = history.contains(page.next) ? -1:page.next
        items = page.items
        if history == [0], filter == .all { firstNames = Set(page.items.map(\.name)) }
        thumbnails = [:]
        busy = nil
        for item in page.items {
            if Task.isCancelled {return}
            // RAW originals remain selectable without an embedded thumbnail.
            if let thumb = try? await io({try Self.decode(camera.thumbnail(item),edge:360)}) {
                thumbnails[item.id] = thumb
            }
        }
    }

    func selectFilter(_ value:CameraFilter) {
        guard link != nil, busy == nil, !live, value != filter else {return}
        filter = value
        load([0])
    }

    func load(_ history:[Int]) {
        guard let camera = link, !deleting, let offset = history.last, offset >= 0 else {return}
        let selected = filter
        revision = UUID()
        items = []; thumbnails = [:]; pages = [0]; next = -1
        task?.cancel()
        busy = "读取相机相册"; notice = nil; error = nil
        task = Task {
            do {
                if live {
                    try await io {try camera.live(false)}
                    clearLive()
                }
                if offset == 0 {await readControls(camera)}
                // Rebuild the unfiltered shutter baseline after removing a file
                // that might otherwise expose an older photo on the first page.
                if offset == 0, selected != .all, firstNames == nil,
                   let base = try? await io({try camera.list(0)}) {
                    firstNames = Set(base.items.map(\.name))
                }
                let page = try await io {try camera.list(offset,filter:selected)}
                await show(page,history:history,camera:camera)
            } catch {
                guard !Task.isCancelled else {return}
                if await disconnected(camera) {
                    recover(camera,returnToLive:false)
                    return
                }
                guard !Task.isCancelled else {return}
                clearLive()
                busy = nil
                self.error = error.localizedDescription
            }
        }
    }

    func remove(_ item:CameraItem,from page:UUID) {
        guard let camera = link, busy == nil, !live, !deleting, page == revision,
              item.canDelete, items.filter({$0.id == item.id}) == [item] else {return}
        task?.cancel()
        revision = UUID()
        deleting = true; busy = "正在从相机删除"; error = nil; notice = nil
        task = Task {
            let result: String
            do {
                // One confirmation authorizes exactly one request. A lost
                // response is not a reason to issue another delete.
                try await io {try camera.remove(item)}
                result = "已从相机删除 \(item.name)"
            } catch {
                guard !Task.isCancelled else {return}
                result = "\(item.name)\n" + error.localizedDescription
            }
            deleting = false
            firstNames = nil
            load([0])
            notice = result
        }
    }

    func importPhoto(_ item:CameraItem, deliver:@escaping (URL)->Void) {
        guard let camera = link, busy == nil, !live, !item.isVideo, items.contains(item) else {return}
        task?.cancel()
        busy = "下载原片"; download = item; error = nil; notice = nil
        task = Task {
            // Camera-supplied paths never select a local file or directory.
            let suffix = (item.name as NSString).pathExtension.filter{$0.isASCII && ($0.isLetter || $0.isNumber)}.prefix(12)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(suffix.isEmpty ? "jpg":String(suffix))
            do {
                try await io {
                    try camera.download(item,to:url)
                    _ = try CyanPhoto(url:url,maxEdge:320)
                }
                disconnect()
                deliver(url)
            } catch {
                try? FileManager.default.removeItem(at:url)
                guard !Task.isCancelled else {return}
                busy = nil; download = nil; self.error = error.localizedDescription
            }
        }
    }

    func startLive() {
        guard let camera = link, busy == nil, !live else {return}
        task?.cancel()
        revision = UUID()
        busy = "开启实时取景"; error = nil; notice = nil
        task = Task {await activate(camera)}
    }

    private func updateLatest(_ camera:CameraLink,page:CameraPage?,preferred:CameraItem? = nil) async {
        if let page {firstNames = Set(page.items.map(\.name))}
        let item = preferred ?? page?.items.first(where:{!$0.isVideo})
        latestName = nil; latestImage = nil
        if let item, let thumb = try? await io({try Self.decode(camera.thumbnail(item),edge:180)}) {
            latestImage = thumb
            latestName = item.name
        }
    }

    private func fallback(_ camera:CameraLink) async {
        if await disconnected(camera) {
            recover(camera,returnToLive:true)
            return
        }
        guard !Task.isCancelled else {return}
        try? await io {try camera.live(false)}
        guard !Task.isCancelled else {return}
        clearLive()
        let previous = notice
        load([0])
        notice = [previous,"实时取景不可用，已切换到相册。"].compactMap{$0}.joined(separator:"\n")
    }

    /// A refusal is local to the requested size. Do not advertise it as
    /// applied, keep retrying it, or disable the rest of the viewfinder.
    private func applyPreview(_ size:Int,to camera:CameraLink) async throws -> Bool {
        let actual = try await io {try camera.previewSize(size)}
        if actual == size {
            currentSize = actual
            return true
        }
        unavailableSizes.insert(size)
        currentSize = try await io {try camera.previewSize()}
        notice = "机身未接受该预览档位，已保留当前画质。"
        return false
    }

    func setQuality(_ choice:NikonQuality) {
        guard nikonPreview, let camera = link, busy == nil, !adjusting, currentSize > 0,
              quality != choice, !unavailableSizes.contains(choice.rawValue) else {return}
        task?.cancel()
        adjusting = true
        task = Task {
            do {
                if choice == .auto && (currentSize == 1 || currentSize == 2) {
                    quality = choice
                } else if try await applyPreview(choice.target,to:camera) {
                    quality = choice
                }
                adaptive = NikonPreviewPolicy()
                adjusting = false
                await stream(camera)
            } catch {
                guard !Task.isCancelled else {return}
                adjusting = false
                await fallback(camera)
            }
        }
    }

    private func activate(_ camera:CameraLink,after page:CameraPage? = nil,preferred:CameraItem? = nil,
                          reconnecting:Bool = false) async {
        do {
            if let page {
                await updateLatest(camera,page:page,preferred:preferred)
            } else if camera.brand == .sony {
                // Listing Sony media switches the body to Contents Transfer.
                // Finish that operation before enabling Remote Shooting.
                let initial = try? await io {try camera.list(0)}
                guard !Task.isCancelled else {return}
                await updateLatest(camera,page:initial)
            }
            if camera.brand == .nikon {
                adaptive = NikonPreviewPolicy()
                currentSize = try await io {try camera.previewSize()}
            }
            try await io {try camera.live(true)}
            live = true
            if camera.brand == .nikon && !reconnecting && currentSize > 0 &&
                quality.target != currentSize && !unavailableSizes.contains(quality.target) {
                let applied = try await applyPreview(quality.target,to:camera)
                if !applied {quality = .auto}
            }
            await readControls(camera)
            frame = try await io {try Self.decode(camera.frame(),edge:1440)}
            busy = nil
            if page == nil && camera.brand != .sony {
                // Present the first live frame before requesting any thumbnails.
                adjusting = true
                if camera.brand == .nikon {
                    if latestImage == nil, let cover = try? await io({ () throws -> CGImage? in
                        guard let data = try camera.nikonCover() else {return nil}
                        return try Self.decode(data,edge:180)
                    }) {latestImage = cover}
                } else {
                    let initial = try? await io {try camera.list(0)}
                    guard !Task.isCancelled else {return}
                    await updateLatest(camera,page:initial)
                }
                guard !Task.isCancelled else {return}
                adjusting = false
            }
            await stream(camera)
        } catch {
            guard !Task.isCancelled else {return}
            await fallback(camera)
        }
    }

    private func stream(_ camera:CameraLink) async {
        var failures = 0
        var refresh = ProcessInfo.processInfo.systemUptime + 1.2
        while live && !Task.isCancelled {
            if controls?.orientation != nil && ProcessInfo.processInfo.systemUptime >= refresh {
                await readControls(camera)
                guard !Task.isCancelled else {return}
                refresh = ProcessInfo.processInfo.systemUptime + 1.2
            }
            let start = ProcessInfo.processInfo.systemUptime
            do {
                let (image,transfer) = try await io { () throws -> (CGImage,TimeInterval) in
                    let begin = ProcessInfo.processInfo.systemUptime
                    let bytes = try camera.frame()
                    let elapsed = ProcessInfo.processInfo.systemUptime - begin
                    return (try Self.decode(bytes,edge:1440),elapsed)
                }
                frame = image
                let now = ProcessInfo.processInfo.systemUptime
                if camera.brand == .nikon, quality == .auto,
                   let wanted = adaptive.next(size:currentSize,transfer:transfer,now:now),
                   !unavailableSizes.contains(wanted) {
                    adjusting = true
                    defer {if !Task.isCancelled {adjusting = false}}
                    _ = try await applyPreview(wanted,to:camera)
                    adaptive.changed(at:ProcessInfo.processInfo.systemUptime)
                }
                failures = 0
            } catch {
                guard !Task.isCancelled else {return}
                failures += 1
                if failures >= (camera.brand == .nikon ? 2:4) {
                    await fallback(camera)
                    return
                }
            }
            // Do not impose an extra 65 ms on a slow Wi-Fi transfer.
            let elapsed = ProcessInfo.processInfo.systemUptime - start
            let delay = failures > 0 ? 0.24 : camera.brand == .nikon ? max(0,1.0/30 - elapsed):0.065
            if delay > 0 {try? await Task.sleep(nanoseconds:UInt64(delay * 1_000_000_000))}
        }
    }

    func set(_ control:CameraControl,to choice:CameraChoice) {
        guard let camera = link, live, busy == nil, !adjusting,
              let actual = controls?.controls.first(where:{$0.key == control.key}),
              actual.value != choice.id, actual.choices.contains(where:{$0.id == choice.id})
        else {return}
        task?.cancel()
        adjusting = true
        task = Task {
            do {
                controls = try await io {try camera.setControl(actual.key,value:choice.id)}
            } catch {
                guard !Task.isCancelled else {return}
                await readControls(camera)
                guard !Task.isCancelled else {return}
                self.error = error.localizedDescription
            }
            adjusting = false
            await stream(camera)
        }
    }

    func focus(at point:CGPoint) {
        guard let camera = link, live, busy == nil, !adjusting, controls?.focus == true else {return}
        task?.cancel()
        clearFocus?.cancel()
        adjusting = true; focusReady = false; focusPoint = point
        task = Task {
            do {
                try await io {try camera.focus(Double(point.x),Double(point.y))}
                focusReady = true
                clearFocus = Task {
                    try? await Task.sleep(nanoseconds:1_400_000_000)
                    guard !Task.isCancelled else {return}
                    focusPoint = nil
                }
            } catch {
                guard !Task.isCancelled else {return}
                focusPoint = nil
                self.error = error.localizedDescription
            }
            adjusting = false
            await stream(camera)
        }
    }

    func capture() {
        guard let camera = link, canShoot else {return}
        task?.cancel()
        busy = "正在拍照"; error = nil; notice = nil
        task = Task {
            // Do not infer a successful exposure from a storage counter, a
            // transient item ID or a successful shutter acknowledgement.
            if firstNames == nil && camera.brand == .nikon {
                // Delay the full-page shutter baseline until a real shutter
                // gesture. Opening a large card should not block live view.
                if let base = try? await io({try camera.list(0)}) {
                    firstNames = Set(base.items.map(\.name))
                }
                guard !Task.isCancelled else {return}
            }
            let before = firstNames
            await readControls(camera)
            guard !Task.isCancelled else {return}
            if full {
                busy = nil
                if live {await stream(camera)}
                return
            }
            do {
                try await io {try camera.capture()}
            } catch {
                guard !Task.isCancelled else {return}
                await readControls(camera)
                guard !Task.isCancelled else {return}
                busy = nil
                self.error = error.localizedDescription
                if live {await stream(camera)}
                return
            }
            filter = .all; revision = UUID()
            busy = "正在核对新照片"
            if live {
                try? await io {try camera.live(false)}
                guard !Task.isCancelled else {return}
                focusPoint = nil
            }
            var latest: CameraPage?
            var fresh: CameraItem?
            for delay:UInt64 in [400,700,1200,1800] {
                try? await Task.sleep(nanoseconds:delay * 1_000_000)
                guard !Task.isCancelled else {return}
                if let page = try? await io({try camera.list(0)}) {
                    latest = page
                    guard let before else {break}
                    fresh = page.items.first { !$0.isVideo && !before.contains($0.name) }
                    if fresh != nil {break}
                }
            }
            await readControls(camera)
            guard !Task.isCancelled else {return}
            if let fresh {
                notice = "相册新增 \(fresh.name)"
            } else {
                notice = "尚未确认新照片，请刷新相册或检查相机。"
            }
            if live {
                await activate(camera,after:latest,preferred:fresh)
            } else if let latest {
                await show(latest,history:[0],camera:camera)
            } else {
                items = []; thumbnails = [:]; pages = [0]; next = -1; firstNames = nil
                busy = nil
            }
        }
    }
}
