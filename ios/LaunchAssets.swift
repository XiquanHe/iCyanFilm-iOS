// Build-time catalog packaging. Leave the opaque app icon unchanged and
// derive only the launch artwork from the original day and night masters.
import Foundation
import CoreGraphics
import ImageIO

let art = URL(fileURLWithPath:CommandLine.arguments[1])
let catalog = URL(fileURLWithPath:CommandLine.arguments[2])
let space = CGColorSpace(name:CGColorSpace.sRGB)!
let rgba = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

func canvas(_ edge:Int) -> CGContext {
    CGContext(data:nil,width:edge,height:edge,bitsPerComponent:8,bytesPerRow:edge*4,
              space:space,bitmapInfo:rgba)!
}

func foreground(_ source:CGImage,day:Bool) -> CGImage {
    let width = source.width
    precondition(width == source.height)
    let ctx = canvas(width)
    ctx.draw(source,in:CGRect(x:0,y:0,width:width,height:width))
    let bytes = ctx.data!.assumingMemoryBound(to:UInt8.self)
    let count = width * width
    var distance = [UInt8](repeating:0,count:count)
    for i in 0..<count {
        let r = bytes[4*i], g = bytes[4*i+1], b = bytes[4*i+2]
        distance[i] = day ? 255 - min(r,g,b):max(r,g,b)
    }
    // Follow the exterior matte rather than keying all white/black pixels.
    // A small second pocket lies between the shoes and their shadow. The
    // enclosed white hood and coat, the face and the eye stay opaque.
    var matte = [Bool](repeating:false,count:count)
    var todo = [Int]()
    func visit(_ i:Int) {
        guard !matte[i],distance[i] <= 15 else {return}
        matte[i] = true
        todo.append(i)
    }
    visit(0)
    visit((width*625/885)*width + width*395/885)
    while let i = todo.popLast() {
        if i%width > 0 {visit(i-1)}
        if i%width < width-1 {visit(i+1)}
        if i >= width {visit(i-width)}
        if i < count-width {visit(i+width)}
    }
    for i in 0..<count {
        let offset = i*4
        if matte[i] {
            bytes[offset] = 0; bytes[offset+1] = 0; bytes[offset+2] = 0; bytes[offset+3] = 0
            continue
        }
        // Estimate edge coverage from the local foreground ink, then remove
        // the original white contribution before resampling premultiplied RGBA.
        guard distance[i] < 245 else {continue}
        let x = i%width, y = i/width
        var edge = false
        var peak = 192
        for row in max(0,y-2)...min(width-1,y+2) {
            for column in max(0,x-2)...min(width-1,x+2) {
                let neighbor = row*width+column
                if matte[neighbor] {edge = true}
                peak = max(peak,Int(distance[neighbor]))
            }
        }
        guard edge else {continue}
        let alpha = (255*Int(distance[i]) + peak/2) / peak
        let background = day ? 255-alpha:0
        for channel in offset..<(offset+3) {
            bytes[channel] = UInt8(clamping:Int(bytes[channel])-background)
        }
        bytes[offset+3] = UInt8(alpha)
    }
    return ctx.makeImage()!
}

for mode in ["day","night"] {
    let input = art.appendingPathComponent("wanderer_\(mode).png")
    let source = CGImageSourceCreateWithURL(input as CFURL,nil)!
    let icon = foreground(CGImageSourceCreateImageAtIndex(source,0,nil)!,day:mode == "day")
    for scale in 1...3 {
        let edge = 120 * scale
        let rect = CGRect(x:0,y:0,width:edge,height:edge)
        let ctx = canvas(edge)
        ctx.clear(rect)
        ctx.interpolationQuality = .high
        ctx.draw(icon,in:rect)
        let pixels = ctx.data!.assumingMemoryBound(to:UInt8.self)
        func alpha(_ x:Int,_ y:Int) -> UInt8 {pixels[4*((edge*y/885)*edge + edge*x/885)+3]}
        precondition(alpha(0,0)==0 && alpha(870,870)==0 && alpha(650,400)==0)
        precondition(alpha(330,140)==255 && alpha(330,470)==255)
        precondition((0..<(edge*edge)).contains {let a = pixels[$0*4+3];return a > 0 && a < 255})
        let out = catalog.appendingPathComponent("LaunchWalker.imageset/\(mode)@\(scale)x.png")
        let dest = CGImageDestinationCreateWithURL(out as CFURL,"public.png" as CFString,1,nil)!
        CGImageDestinationAddImage(dest,ctx.makeImage()!,nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}
