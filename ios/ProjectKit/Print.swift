import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import CoreText

enum FileStyle: String, CaseIterable {
    case jpg = "JPG", png = "PNG", png16 = "PNG 16 位", tiff = "TIFF 16 位"
    var type: UTType {
        switch self { case .jpg: return .jpeg; case .tiff: return .tiff; default: return .png }
    }
    var depth: Int { self == .tiff || self == .png16 ? 16 : 8 }
    var suffix: String { self == .jpg ? "jpg" : self == .tiff ? "tiff" : "png" }
}
enum PhotoOutput {
    static func write(_ image: CGImage, at url: URL, _ format: FileStyle = .jpg, quality: Double = 0.95) throws {
        guard let output = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil)
        else { throw StudioFailure("无法创建导出文件。") }
        let properties = [kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary
        CGImageDestinationAddImage(output, image, format == .jpg ? properties : nil)
        if !CGImageDestinationFinalize(output) { throw StudioFailure("保存失败，请检查储存空间。") }
    }
    static func thumb(_ url: URL, size: Int = 420) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString:Any] = [kCGImageSourceCreateThumbnailFromImageAlways:true,
                                       kCGImageSourceCreateThumbnailWithTransform:true,
                                       kCGImageSourceThumbnailMaxPixelSize:size]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    static func cameraInfo(_ url: URL) -> String {
        guard let src = CGImageSourceCreateWithURL(url as CFURL,nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src,0,nil) as? [CFString:Any] else { return "" }
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString:Any]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString:Any]
        var info = [String]()
        if let model = tiff?[kCGImagePropertyTIFFModel] as? String { info.append(model) }
        if let f = exif?[kCGImagePropertyExifFocalLength] as? Double { info.append(String(format:"%.0f mm",f)) }
        if let a = exif?[kCGImagePropertyExifFNumber] as? Double { info.append(String(format:"f/%.1f",a)) }
        if let t = exif?[kCGImagePropertyExifExposureTime] as? Double, t > 0 {
            info.append(t < 1 ? "1/\(Int((1/t).rounded())) s" : String(format:"%.1f s",t))
        }
        if let iso = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first { info.append("ISO \(iso)") }
        return info.joined(separator:"   ")
    }
    static func canvas(_ w: Int, _ h: Int, depth: Int = 8, space: CGColorSpace? = nil) throws -> CGContext {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue | (depth == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)
        guard w > 0, h > 0, w*h <= 70_000_000, let c = CGContext(data:nil,width:w,height:h,
            bitsPerComponent:depth,bytesPerRow:0,space:space ?? CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:info)
        else { throw StudioFailure("尺寸过大，请降低输出尺寸。") }
        c.interpolationQuality = .high
        return c
    }
    static func scaled(_ image: CGImage, maxEdge: Int) throws -> CGImage {
        let ratio = CGFloat(maxEdge)/CGFloat(max(image.width,image.height))
        if ratio >= 1 || ratio <= 0 {return image}
        let w = max(1,Int(CGFloat(image.width)*ratio)), h = max(1,Int(CGFloat(image.height)*ratio))
        let c = try canvas(w,h,depth:image.bitsPerComponent,space:image.colorSpace)
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h))
        guard let cg = c.makeImage() else {throw StudioFailure("缩放失败。")}
        return cg
    }
    static let borders = ["无框","留白","暗房","拍立得","电影齿孔","日落渐变","相机铭牌"]
    static let fonts = ["PingFangSC-Medium","Caveat-Regular","GreatVibes-Regular","MaShanZheng-Regular","ZhiMangXing-Regular","Menlo-Regular"]
    static func decorate(_ img: CGImage, _ d: Decoration, camera: String) throws -> CGImage {
        if d.border == 0 && d.stamp.isEmpty {return img}
        let unit = CGFloat(min(img.width,img.height))
        let pad = d.border == 0 ? 0 : CGFloat(Int(unit * (d.border == 4 ? 0.08 : 0.055)))
        let bottom = d.border == 3 || d.border == 6 ? unit*0.16 : pad
        let w = CGFloat(img.width) + 2*pad, h = CGFloat(img.height) + bottom + pad
        let c = try canvas(Int(w),Int(h),depth:img.bitsPerComponent,space:img.colorSpace)
        let rect = CGRect(x:0,y:0,width:w,height:h)
        c.setFillColor(CGColor(gray:d.border == 2 || d.border == 4 ? 0.065 : 0.985,alpha:1))
        c.fill(rect)
        if d.border == 5 {
            let colors = [CGColor(srgbRed:0.98,green:0.51,blue:0.27,alpha:1),CGColor(srgbRed:0.24,green:0.67,blue:0.70,alpha:1)]
            if let gradient = CGGradient(colorsSpace:CGColorSpace(name:CGColorSpace.sRGB),colors:colors as CFArray,locations:nil) {
                c.drawLinearGradient(gradient,start:.zero,end:CGPoint(x:w,y:h),options:[])
            }
        }
        if d.border == 4 && pad > 0 {
            c.setFillColor(CGColor(gray:0.96,alpha:1))
            let count = max(2,Int(w/pad)), length = pad*0.45
            for i in 0..<count {
                let x = w*(CGFloat(i)+0.5)/CGFloat(count)-length/2
                for y in [pad/2,h-pad/2] {
                    c.addPath(CGPath(roundedRect:CGRect(x:x,y:y-length/2,width:length,height:length),
                                     cornerWidth:length*0.12,cornerHeight:length*0.12,transform:nil))
                    c.fillPath()
                }
            }
        }
        c.draw(img,in:CGRect(x:pad,y:bottom,width:CGFloat(img.width),height:CGFloat(img.height)))
        func stamp(_ text: String, _ font: String, _ size: CGFloat, _ x: CGFloat, _ y: CGFloat, _ ink: CGFloat, _ alpha: CGFloat, _ track: CGFloat) {
            let attributes = [kCTFontAttributeName:CTFontCreateWithName(font as CFString,size,nil),
                              kCTKernAttributeName:track, kCTForegroundColorAttributeName:CGColor(gray:ink,alpha:alpha)] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil,text as CFString,attributes)!)
            let bounds = CTLineGetBoundsWithOptions(line,[.useGlyphPathBounds])
            let k = min(1,w*0.92/max(1,bounds.width))
            let cx = max(bounds.width*k/2,min(w-bounds.width*k/2,x))
            let cy = max(bounds.height*k/2,min(h-bounds.height*k/2,y))
            c.saveGState(); c.translateBy(x:cx,y:cy); c.scaleBy(x:k,y:k)
            c.textPosition = CGPoint(x:-bounds.midX,y:-bounds.midY)
            CTLineDraw(line,c)
            c.restoreGState()
        }
        if d.border == 6 {
            stamp(camera.isEmpty ? "iCyan Film" : camera,"HelveticaNeue-Medium",unit*0.035,w/2,bottom/2,0.13,1,unit*0.001)
        }
        if !d.stamp.isEmpty {
            let size = unit*(0.011+0.001*d.size)
            stamp(String(d.stamp.prefix(120)),fonts[d.font],size,d.x*w,(1-d.y)*h,d.black ? 0.05 : 1,d.alpha/100,d.tracking*size*0.01)
        }
        guard let result = c.makeImage() else {throw StudioFailure("无法合成相框。")}
        return result
    }
}
