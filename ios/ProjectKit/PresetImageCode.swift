import Foundation
import ImageIO
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import zlib

/// Keep the full recipe in a standard PNG tEXt chunk. A visible QR also
/// survives typical conversion to JPEG when the recipe is small enough.
enum PresetImageCode {
    private static let signature = Data([137,80,78,71,13,10,26,10])
    private static let type = Data("tEXt".utf8)
    private static let keyword = Data("iCyanPreset\0".utf8)
    private static let maxBytes = 2*1024*1024
    private static let damaged = StudioFailure("参数图损坏，请重新选择完整原图。")

    private static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes {UInt32(crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(data.count)))}
    }
    private static func integer(_ value: UInt32) -> Data {
        withUnsafeBytes(of:value.bigEndian) {Data($0)}
    }
    private static func read(_ data: Data, at position: Int) -> Int {
        data[position..<position+4].reduce(0) {($0 << 8) | Int($1)}
    }
    static func embed(_ code: String, in url: URL) throws {
        guard code.utf8.count <= maxBytes else {throw StudioFailure("蒙版笔触过多，请减少笔触后再导出。")}
        var png = try Data(contentsOf:url)
        guard png.starts(with:signature), png.count >= 45, read(png,at:8) == 13,
              png[12..<16].elementsEqual("IHDR".utf8) else {throw damaged}
        let body = type + keyword + Data(code.utf8)
        let block = integer(UInt32(body.count-4)) + body + integer(checksum(body))
        png.insert(contentsOf:block,at:33)
        try png.write(to:url,options:.atomic)
    }
    static func embedded(in png: Data) throws -> String? {
        guard png.starts(with:signature) else {return nil}
        var offset = 8
        while offset + 12 <= png.count {
            let count = read(png,at:offset)
            let start = offset + 8
            let end = start + count
            guard end + 4 <= png.count else {throw damaged}
            let name = png[(offset+4)..<start]
            if name.elementsEqual("IDAT".utf8) || name.elementsEqual("IEND".utf8) {break}
            if name == type && png[start..<end].starts(with:keyword) {
                guard count > keyword.count, count <= maxBytes + keyword.count,
                      Int(checksum(png[(offset+4)..<end])) == read(png,at:end),
                      let code = String(data:png[(start+keyword.count)..<end],encoding:.ascii)
                else {throw damaged}
                return code
            }
            offset = end + 4
        }
        return nil
    }
    static func qr(_ code: String) -> CGImage? {
        guard code.utf8.count <= 1200 else {return nil}
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(code.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else {return nil}
        return CIContext(options:[.useSoftwareRenderer:true]).createCGImage(output,from:output.extent)
    }
    private static func detect(_ image: CGImage) -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try? VNImageRequestHandler(cgImage:image,options:[:]).perform([request])
        return request.results?.compactMap(\.payloadStringValue).first {$0.hasPrefix("ICY1:")}
    }
    private static func barcode(in data: Data) throws -> String {
        let options:[CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                      kCGImageSourceCreateThumbnailWithTransform:true,
                                      kCGImageSourceThumbnailMaxPixelSize:4096]
        guard let source = CGImageSourceCreateWithData(data as CFData,nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,options as CFDictionary)
        else {throw StudioFailure("读取图片失败，请选择参数图。")}
        // Limit Vision to the footer first. Large sheets and screenshots
        // often contain other barcodes or a lot of unrelated text.
        if image.height > image.width, let footer = image.cropping(to:CGRect(
            x:0,y:image.height-image.width,width:image.width,height:image.width)),
           let code = detect(footer) {return code}
        if let code = detect(image) {return code}
        throw StudioFailure("未找到预设码。请选用 7.1 及以后导出的参数图，保留底部二维码或选择 PNG 原图。")
    }
    static func recognize(_ url: URL) throws -> LocalPreset {
        guard let size = try url.resourceValues(forKeys:[.fileSizeKey]).fileSize,
              size > 0, size <= 128*1024*1024 else {throw StudioFailure("图片过大或为空，请选择参数图。")}
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        let code = try embedded(in:data) ?? barcode(in:data)
        let decoded = try PresetCodec.decode(code:code)
        return LocalPreset(decoded.name,from:decoded.edit,portrait:decoded.portrait)
    }
}
