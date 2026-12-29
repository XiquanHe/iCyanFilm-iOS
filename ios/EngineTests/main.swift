import Foundation
import CoreGraphics
import ImageIO

func hash(_ image: CGImage) -> UInt64 {
    guard let data = image.dataProvider?.data, let p = CFDataGetBytePtr(data) else { return 0 }
    var hash = UInt64(17)
    for i in 0..<CFDataGetLength(data) { hash = hash &* 31 &+ UInt64(p[i]) }
    return hash
}
func openPhoto(_ path: String, _ edge: Int) throws -> CyanPhoto {
    try CyanPhoto(url: URL(fileURLWithPath: path), maxEdge: edge)
}
func check() throws {
    let photo = try openPhoto("app/src/main/assets/demo.jpg", 864)
    print("Input:", photo.width, photo.height)
    let observations = CyanAnalysis(image: photo.original)
    func centerY(_ kind: Int) -> Double {
        let mask = observations.planes[(kind*512*512)..<((kind+1)*512*512)]
        var sum = 0, area = 0
        for (i,v) in mask.enumerated() { sum += (i / 512) * Int(v); area += Int(v) }
        return Double(sum) / Double(max(area,1)*512)
    }
    precondition(centerY(9) < centerY(10) && centerY(7) < centerY(9), "Face masks inverted")
    var edit = CyanEdit()
    let reference = try photo.render(edit)
    let baseline = hash(reference)
    print("Neutral:", baseline)
    let small = try openPhoto("app/src/main/assets/demo.jpg", 126)
    var hashes = Set<UInt64>()
    for film in CyanCatalog.films {
        edit.filmID = film.id
        let hash = hash(try small.render(edit))
        hashes.insert(hash)
    }
    print("Film hashes:", hashes.count)
    precondition(hashes.count == 77)
    edit.filmID = 0
    edit.grade.levels[1] = 41
    let brighter = try photo.render(edit)
    precondition(hash(brighter) != baseline)
    edit.grade = CyanGrade()
    edit.grade.curves[0] = [.zero,CGPoint(x:0.5,y:0.15),CGPoint(x:1,y:1)]
    let curve = try photo.render(edit)
    precondition(hash(curve) != baseline)
    edit.grade = CyanGrade()
    edit.geometry.turns = 1
    let turned = try photo.render(edit, depth: 16)
    precondition(turned.width == photo.height && turned.height == photo.width && turned.bitsPerComponent == 16)
    let p = CGPoint(x: 0.32, y: 0.72)
    edit.geometry = CyanGeometry(turns: 3, mirror: true, aspect: 1.5, angle: -15, vertical: 60, horizontal: -20, x: 40, y: -10, zoom: 15)
    let q = edit.geometry.source(p, width: 1350, height: 2080)
    let r = edit.geometry.display(q, width: 1350, height: 2080)
    precondition(hypot(p.x-r.x,p.y-r.y)<0.0001)
    edit.geometry = CyanGeometry()
    var layer = CyanLayer(kind: -1)
    layer.strokes = [CyanStroke(points:[p, CGPoint(x:0.5,y:0.5)],radius:0.18,erase:false)]
    layer.grade.levels[1] = -41
    edit.layers = [layer]
    let masked = try photo.render(edit)
    precondition(hash(masked) != baseline)
    edit.layers[0].enabled = false
    let off = try photo.render(edit)
    precondition(hash(off) == baseline)
    let restored = try JSONDecoder().decode(CyanEdit.self, from: JSONEncoder().encode(edit))
    precondition(restored == edit)
    // Keep a top-left stroke at the same position after crossing CoreGraphics
    // and the engine's top-first byte arrays.
    var stroke = CyanLayer(kind: -1)
    stroke.feather = 0
    stroke.strokes = [CyanStroke(points:[CGPoint(x:0.25,y:0.12)], radius:0.06, erase:false)]
    edit.layers = [stroke]
    let packet = try CyanPacket(edit,nil,edit.geometry.matrix(photo.width,photo.height),
                                CyanCatalog.films[0],0,photo.width,photo.height)
    precondition(packet.planes[61*512+128] == 255 && packet.planes[450*512+128] == 0)
    edit.layers = []
    edit.brushes = [CyanBrush(kind: 1, start:p, end:p, radius:0.12, amount:0.5, soft:0.5)]
    let brush = try photo.render(edit)
    precondition(hash(brush) != baseline)
    print("Tones, curves, geometry, masks, brushes and saved state passed.")
    edit = CyanEdit()
    photo.detect()
    print("Detected:", photo.faces.count, photo.faces)
    precondition(!photo.faces.isEmpty)
    for key in [11,12,13,62,117,128,140,166,171,185,199] {
        var value = CyanEdit()
        value.grade.levels[key] = 75
        let result = try photo.render(value)
        precondition(hash(result) != baseline, "No effect for \(key)")
    }
    for k in [0,2,3,4,5,7,9,10] {
        edit.layers = [CyanLayer(kind: k)]
        let overlay = try photo.render(edit,overlay:0)
        precondition(hash(overlay) != baseline, "No coverage for mask \(k)")
        if let folder = ProcessInfo.processInfo.environment["CYAN_INSPECT"] {
            let url = URL(fileURLWithPath:folder).appendingPathComponent("mask\(k).jpg")
            let writer = CGImageDestinationCreateWithURL(url as CFURL,"public.jpeg" as CFString,1,nil)!
            CGImageDestinationAddImage(writer,overlay,nil)
            precondition(CGImageDestinationFinalize(writer))
        }
    }
    if FileManager.default.fileExists(atPath:".tools/samples/body.jpg") {
        let body = try openPhoto(".tools/samples/body.jpg", 840)
        body.detect()
        print("Body:", body.faces)
        // This crop keeps the limbs while removing the head. Body smoothing
        // must activate even when Vision supplies no face landmarks.
        let offset = Int((Double(body.height)*0.20).rounded())
        guard let cut = body.original.cropping(to:CGRect(x:0,y:offset,width:body.width,height:body.height-offset)) else {
            throw CyanError.render
        }
        let torso = try CyanPhoto(image:cut)
        torso.detect()
        precondition(!torso.faces.isEmpty && torso.faceIndices.isEmpty)
        var skin = CyanEdit()
        skin.grade.levels[118] = 80
        let plainBody = try torso.render(CyanEdit())
        let smoothed = try torso.render(skin)
        precondition(hash(smoothed) != hash(plainBody))
        print("Body-only smoothing without face landmarks passed.")
        for key in [14,67,68,69,70,118] {
            var value = CyanEdit()
            value.grade.levels[key] = 50
            let result = try body.render(value)
            let plain = try body.render(CyanEdit())
            precondition(hash(result) != hash(plain), "No body effect for \(key)")
        }
    }
    print("Vision masks, face and portrait edits passed.")
    // A duplicate portrait at a different x-position must receive independent
    // edits. Vision does not need access to a personal photo library.
    let pair = CGContext(data: nil, width: 1280, height: 800, bitsPerComponent: 8,
                         bytesPerRow: 0, space: CGColorSpace(name:CGColorSpace.sRGB)!,
                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for i in 0...1 {
        pair.draw(photo.original, in:CGRect(x:640*i,y:0,width:640,height:800))
    }
    let group = try CyanPhoto(image: pair.makeImage()!)
    group.detect()
    precondition(group.faces.count == 2)
    var pairEdit = CyanEdit()
    let base = try group.render(pairEdit)
    pairEdit.people[1,default:CyanGrade()].levels[185] = 75
    let lit = try group.render(pairEdit)
    guard let before = base.dataProvider?.data, let after = lit.dataProvider?.data else {
        throw CyanError.render
    }
    var delta = [0,0]
    let a = CFDataGetBytePtr(before)!, b = CFDataGetBytePtr(after)!
    for row in 0..<800 {
        for col in 0..<1280 {
            let index = row * lit.bytesPerRow + col * 4
            if a[index] != b[index] { delta[col/640] += 1 }
        }
    }
    precondition(delta[0] == 0 && delta[1] > 100)
    print("Independent face edits, changed pixels:",delta)
    for path in CommandLine.arguments.dropFirst() {
        try autoreleasepool {
            let raw = try openPhoto(path, 512)
            let output = try raw.render(CyanEdit(),depth:16)
            print(path,output.width,output.height,hash(output))
        }
    }
}
do {
    try check()
} catch {
    print(error)
    exit(1)
}
