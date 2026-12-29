import Foundation
import CoreGraphics
import CoreImage
import ImageIO

enum CyanError: LocalizedError {
    case decode, raw, size, preset, state, render
    var errorDescription: String? {
        switch self {
        case .decode: return "无法读取图片，请检查照片是否损坏或尚未下载。"
        case .raw: return "系统未能解码这款相机或压缩方式的 RAW。可试用无损 DNG。"
        case .size: return "此照片尺寸过大，原图最多支持 6800 万像素。"
        case .preset: return "胶片预设资源不完整。"
        case .state: return "编辑参数无效，请检查项目与蒙版。"
        case .render: return "图片渲染失败，请降低输出尺寸后再试。"
        }
    }
}

final class CyanPhoto {
    let original: CGImage
    var width: Int { original.width }
    var height: Int { original.height }
    private let frame: UnsafeMutableRawPointer
    private let lock = NSLock()
    private var analysis: CyanAnalysis?
    var faces: [CGRect] {
        lock.lock(); defer { lock.unlock() }
        return analysis?.subjects.map(\.bounds) ?? []
    }

    var faceIndices: IndexSet {
        lock.lock(); defer { lock.unlock() }
        guard let people = analysis?.subjects else {return []}
        return IndexSet(people.indices.filter {people[$0].isFace})
    }

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let codec = CIContext(options: [.cacheIntermediates: false])
    private static let stocks = NSCache<NSNumber, NSData>()
    private static let rawTypes: Set<String> = [
        "dng", "nef", "nrw", "crw", "cr2", "cr3", "arw", "sr2", "srf",
        "rw2", "orf", "raf", "pef", "iiq", "3fr", "erf", "rwl", "mos"
    ]

    private static func valid(_ width: Int, _ height: Int) -> Bool {
        width > 0 && height > 0 && width <= 65535 && height <= 65535 &&
            width * height <= 68_000_000
    }

    private static func decode(_ url: URL, _ edge: Int) throws -> CGImage {
        let source = CGImageSourceCreateWithURL(url as CFURL, nil)
        let uti = source.flatMap { CGImageSourceGetType($0) as String? } ?? ""
        let isRaw = rawTypes.contains(url.pathExtension.lowercased()) ||
            uti.lowercased().contains("raw-image") || uti.lowercased().contains("dng")
        if isRaw {
            // Use the system RAW decoder, never the lower-resolution embedded JPEG.
            guard let raw = CIRAWFilter(imageURL: url) else { throw CyanError.raw }
            let side = max(raw.nativeSize.width, raw.nativeSize.height)
            guard side > 0 && side <= 65535 else { throw CyanError.size }
            if edge > 0 { raw.scaleFactor = min(1, Float(edge) / Float(side)) }
            guard let output = raw.outputImage else { throw CyanError.raw }
            return try fromCI(output)
        }
        guard let source,
              let meta = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = meta[kCGImagePropertyPixelWidth] as? Int,
              let h = meta[kCGImagePropertyPixelHeight] as? Int else { throw CyanError.decode }
        if edge > 0 && max(w, h) > edge {
            let opts: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: edge,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true
            ]
            if let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) {
                return preview
            }
        }
        guard valid(w, h) else { throw CyanError.size }
        let orientation = Int32(meta[kCGImagePropertyOrientation] as? Int ?? 1)
        guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CyanError.decode }
        if orientation == 1 { return full }
        return try fromCI(CIImage(cgImage: full).oriented(forExifOrientation: orientation))
    }

    private static func fromCI(_ image: CIImage) throws -> CGImage {
        let rect = image.extent.integral
        guard valid(Int(rect.width), Int(rect.height)) else { throw CyanError.size }
        guard let decoded = codec.createCGImage(image, from: rect, format: .RGBA16,
                                               colorSpace: sRGB, deferred: false) else {
            throw CyanError.decode
        }
        return decoded
    }

    convenience init(url: URL, maxEdge: Int = 0) throws {
        try self.init(image: Self.decode(url, maxEdge))
    }

    init(image: CGImage) throws {
        let w = image.width, h = image.height
        guard Self.valid(w, h) else { throw CyanError.size }
        original = image
        let info = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 16,
                                      bytesPerRow: w * 8, space: Self.sRGB, bitmapInfo: info) else {
            throw CyanError.decode
        }
        // The editing pipeline is opaque. Flatten alpha over paper white once.
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        if ![CGImageAlphaInfo.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo) {
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(rect)
        }
        context.draw(image, in: rect)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt16.self),
              let value = cyanCreate(pixels, Int32(w), Int32(h)) else { throw CyanError.decode }
        frame = value
    }

    deinit { cyanRelease(frame) }

    func detect() {
        lock.lock()
        if analysis == nil { analysis = CyanAnalysis(image: original) }
        lock.unlock()
    }

    // Reuse the preview's normalized observations and masks on the full-resolution
    // source. Both photos must represent the same upright original.
    func reuseAnalysis(from preview: CyanPhoto) {
        guard self !== preview else { return }
        preview.lock.lock()
        let snapshot = preview.analysis
        preview.lock.unlock()
        guard let snapshot else { return }
        lock.lock(); analysis = snapshot; lock.unlock()
    }

    private static func stock(_ cube: Int) throws -> Data {
        if cube == 0 { return Data() }
        let key = NSNumber(value: cube)
        if let file = stocks.object(forKey: key) { return file as Data }
        let name = "film\(cube)"
        guard let url = Bundle.main.url(forResource: name, withExtension: "lut")
                ?? Bundle.main.url(forResource: name, withExtension: "lut", subdirectory: "assets"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count == 48*48*48*6 else { throw CyanError.preset }
        stocks.countLimit = 6
        stocks.setObject(data as NSData, forKey: key)
        return data
    }

    func render(_ edit: CyanEdit, overlay: Int = -1, depth: Int = 8) throws -> CGImage {
        guard [8,16].contains(depth), (-1..<edit.layers.count).contains(overlay),
              edit.layers.count <= 12, edit.brushes.count <= 20000,
              let film = CyanCatalog.films.first(where: { $0.id == edit.filmID }) else {
            throw CyanError.state
        }
        let cube = try Self.stock(film.cube)
        let matrix = edit.geometry.matrix(width, height)
        let w = Int(matrix[0]), h = Int(matrix[1])
        guard Self.valid(w, h) else { throw CyanError.size }
        lock.lock()
        let info = analysis
        lock.unlock()
        let packet = try CyanPacket(edit, info, matrix, film, overlay, width, height)
        let p3 = edit.grade.levels[101] > 0
        let space = p3 ? CGColorSpace(name: CGColorSpace.displayP3)! : Self.sRGB
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue |
            (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        let stride = w * depth / 2
        guard let target = CGContext(data: nil, width: w, height: h, bitsPerComponent: depth,
                                     bytesPerRow: stride, space: space, bitmapInfo: flags),
              let pixels = target.data?.assumingMemoryBound(to: UInt8.self) else {
            throw CyanError.render
        }
        let ok = cube.withUnsafeBytes { lut in
            packet.planes.withUnsafeBufferPointer { masks in
                cyanDraw(frame, packet.values, packet.values.count,
                         lut.bindMemory(to: UInt8.self).baseAddress, lut.count,
                         masks.baseAddress, masks.count, Int32(depth), pixels, stride * h)
            }
        }
        guard ok == 1, let result = target.makeImage() else { throw CyanError.render }
        return result
    }
}
