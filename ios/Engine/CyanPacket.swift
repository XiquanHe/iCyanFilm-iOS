import Foundation
import CoreGraphics
import Accelerate

struct CyanPacket {
    private static let side = 512
    private static let planeSize = 512 * 512
    var values: [Float]
    var planes: [UInt8]

    init(_ edit: CyanEdit, _ info: CyanAnalysis?, _ matrix: [Double], _ film: CyanFilm,
         _ overlay: Int, _ width: Int, _ height: Int) throws {
        guard edit.grade.levels.count == 240, edit.people.values.allSatisfy({$0.levels.count == 240}) else {throw CyanError.state}
        var enabled = 0
        for (index, layer) in edit.layers.enumerated() where layer.enabled { enabled |= 1 << index }
        let people = info?.subjects ?? []
        let manual = edit.brushes.filter { ![4, 5].contains($0.kind) }
        let protect = edit.brushes.filter { [4, 5].contains($0.kind) }
        let hasBeauty = edit.people.count > 0 || edit.grade.levels.enumerated().contains {
            let i = $0.offset
            return $0.element != 0 && (11...14 ~= i || 56...59 ~= i || 62...76 ~= i || 117...118 ~= i || i >= 127)
        }
        let useSemantics = !people.isEmpty && hasBeauty
        // Packet tag 2 appends one optional, dedicated smoothing mask after
        // the eight semantic layers. Saved masks and skin-tone edits keep plane 6.
        let bodySkin = useSemantics && info?.smoothingMask.count == Self.planeSize &&
            (edit.grade.levels[118] > 0 || edit.people.values.contains {$0.levels[118] > 0})
        let counts = [edit.layers.count, enabled, overlay, useSemantics ? people.count : 0,
                      manual.count, bodySkin ? 2 : (useSemantics ? 1 : 0), protect.isEmpty ? 0 : 1]
        values = matrix.map(Float.init) + counts.map(Float.init)
        planes = []
        planes.reserveCapacity((edit.layers.count + (useSemantics ? 8 : 0) + (bodySkin ? 1 : 0) +
                                (protect.isEmpty ? 0 : 1)) * Self.planeSize)
        if useSemantics, let info { planes.append(contentsOf: info.planes.prefix(8 * Self.planeSize)) }
        if bodySkin, let info {planes.append(contentsOf:info.smoothingMask)}
        if !protect.isEmpty {
            var layer = CyanLayer(kind: -1)
            layer.feather = 0
            layer.strokes = protect.map {
                CyanStroke(points: [$0.start, $0.end], radius: $0.radius, erase: $0.kind == 5)
            }
            try append(layer, nil, width, height)
        }
        try appendGrade(edit.grade, film, 100)
        for layer in edit.layers {
            try appendGrade(layer.grade, nil, layer.opacity)
            try append(layer, info, width, height)
        }
        if useSemantics {
            for (i, person) in people.enumerated() {
                let grade = i == 0 ? edit.grade : (edit.people[i] ?? CyanGrade())
                try appendLevels(grade, nil)
                values.append(contentsOf: person.points)
            }
        }
        for b in manual {
            let data: [Float] = [Float(b.kind), Float(b.start.x), Float(b.start.y),
                                 Float(b.end.x), Float(b.end.y), Float(b.radius),
                                 Float(b.amount), Float(b.soft)]
            guard (0...7).contains(b.kind), data.dropFirst().allSatisfy({ (0...1).contains($0) }) else {
                throw CyanError.state
            }
            values.append(contentsOf: data)
        }
    }

    private mutating func appendLevels(_ grade: CyanGrade, _ film: CyanFilm?) throws {
        guard grade.levels.count == 240 else { throw CyanError.state }
        let strength = (film?.id ?? 0) == 0 ? 0 : Float(min(100, max(0, grade.levels[0]))) / 100
        for (i, raw) in grade.levels.enumerated() {
            let base = Float(min(100, max(-100, raw)))
            let value = base + Float(film?.offsets[i] ?? 0) * strength
            switch i {
            case 0: values.append(strength)
            case 1: values.append(value * 0.03)
            case 8...10, 15: values.append(min(1,max(0,value / 100)))
            case 56,58: values.append(base)
            case 101,111: values.append(base > 0 ? 1 : 0)
            default: values.append(value / 100)
            }
        }
    }

    private mutating func appendGrade(_ grade: CyanGrade, _ film: CyanFilm?, _ opacity: Int) throws {
        try appendLevels(grade, film)
        values.append(Float(min(100,max(0,opacity))) / 100)
        guard grade.curves.count == 5 else { throw CyanError.state }
        for curve in grade.curves {
            if curve.isEmpty || curve == [.zero, CGPoint(x: 1, y: 1)] {
                values.append(contentsOf: repeatElement(Float(0), count: 257))
            } else {
                values.append(1)
                values.append(contentsOf: try Self.table(curve))
            }
        }
    }

    // Monotone cubic interpolation keeps flat highlights and shadow toes
    // stable. Clipped duplicates are collapsed to the last dragged point.
    private static func table(_ curve: [CGPoint]) throws -> [Float] {
        var knots: [Int: Double] = [0: 0, 255: 1]
        for point in curve {
            guard point.x.isFinite, point.y.isFinite else { throw CyanError.state }
            let x = Int((max(0,min(1,point.x)) * 255).rounded())
            knots[x] = max(0, min(1, Double(point.y)))
        }
        let x = knots.keys.sorted()
        let y = x.map { knots[$0]! }
        var slope = [Double]()
        for i in 1..<x.count {
            let delta: Double = y[i] - y[i-1]
            slope.append(delta / Double(x[i] - x[i-1]))
        }
        let tangent: [Double] = x.indices.map { i in
            let a = slope[max(0,i-1)], b = slope[min(i,slope.count-1)]
            return a*b <= 0 ? 0 : 2*a*b/(a+b)
        }
        var table = [Float](), k = 0
        for i in 0...255 {
            if i > x[k+1] { k += 1 }
            let dx = Double(x[k+1] - x[k])
            let t = Double(i - x[k]) / dx, j = 1 - t
            let a = y[k]*j*j*(1+2*t) + y[k+1]*t*t*(1+2*j)
            let b = dx*t*j*(tangent[k]*j - tangent[k+1]*t)
            table.append(Float(a+b))
        }
        return table
    }

    private mutating func append(_ layer: CyanLayer, _ info: CyanAnalysis?,
                                 _ width: Int, _ height: Int) throws {
        let n = Self.planeSize, side = Self.side
        var mask = [UInt8](repeating: 0, count: n)
        if let info {
            for k in Set(layer.kinds) where CyanCatalog.maskNames.indices.contains(k) {
                let start = k*n
                for i in 0..<n { mask[i] = max(mask[i], info.planes[start+i]) }
            }
        }
        if !layer.strokes.isEmpty {
            try mask.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side,
                                          bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
                    throw CyanError.render
                }
                let w = CGFloat(width), h = CGFloat(height)
                ctx.translateBy(x: 0, y: CGFloat(side))
                ctx.scaleBy(x: CGFloat(side)/w, y: -CGFloat(side)/h)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                for stroke in layer.strokes {
                    guard let p = stroke.points.first else { continue }
                    let radius = max(0.5, min(1, stroke.radius) * min(w,h))
                    let color: CGFloat = stroke.erase ? 0 : 1
                    ctx.setLineWidth(radius * 2)
                    ctx.setFillColor(gray: color, alpha: 1)
                    ctx.setStrokeColor(gray: color, alpha: 1)
                    ctx.fillEllipse(in: CGRect(x: p.x*w-radius, y: p.y*h-radius,
                                               width: 2*radius, height: 2*radius))
                    ctx.move(to: CGPoint(x: p.x*w, y: p.y*h))
                    for q in stroke.points.dropFirst() {
                        ctx.addLine(to: CGPoint(x: q.x*w, y: q.y*h))
                    }
                    ctx.strokePath()
                }
            }
        }
        if layer.feather > 0 {
            try Self.soften(&mask, feather: layer.feather, width: width, height: height)
        }
        if layer.inverted {
            for i in 0..<n { mask[i] = 255 - mask[i] }
        }
        planes.append(contentsOf: mask)
    }

    private static func soften(_ mask: inout [UInt8], feather: Int, width: Int, height: Int) throws {
        let radius = 1 + Double(min(feather,100) * min(feather,100)) * 0.003
        let edge = Double(min(width,height))
        let kw = UInt32((radius * edge / Double(width)).rounded()) * 2 + 1
        let kh = UInt32((radius * edge / Double(height)).rounded()) * 2 + 1
        var temporary = [UInt8](repeating: 0, count: planeSize)
        try mask.withUnsafeMutableBytes { first in
            try temporary.withUnsafeMutableBytes { second in
                var a = vImage_Buffer(data: first.baseAddress, height: 512, width: 512, rowBytes: 512)
                var b = vImage_Buffer(data: second.baseAddress, height: 512, width: 512, rowBytes: 512)
                let flags = vImage_Flags(kvImageEdgeExtend)
                guard vImageBoxConvolve_Planar8(&a,&b,nil,0,0,kh,kw,0,flags) == 0,
                      vImageBoxConvolve_Planar8(&b,&a,nil,0,0,kh,kw,0,flags) == 0 else {
                    throw CyanError.render
                }
            }
        }
    }
}
