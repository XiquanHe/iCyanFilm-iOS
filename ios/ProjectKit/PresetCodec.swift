import Foundation
import zlib

/// ICY1: Base64 of a single zlib stream (including its Adler-32 check).
/// Big-endian: flags (bit 0 portrait, bit 1 iOS precision), film, UTF-8 name,
/// sparse grade, then color-only masks. Keep in sync with PresetCodec.kt.
enum PresetCodec {
    struct Decoded {
        let name: String
        let portrait: Bool
        let edit: CyanEdit
    }

    private enum Failure: LocalizedError {
        case invalid, unsupportedMask, tooLarge
        var errorDescription: String? {
            switch self {
            case .invalid: return "预设码不完整或版本不支持，请选择原始参数图。"
            case .unsupportedMask: return "此预设含 iPhone 暂不支持的安卓蒙版。请在安卓端导入，或移除高级蒙版后重新分享。"
            case .tooLarge: return "蒙版数据过多，请减少画笔笔画后重试。"
            }
        }
    }

    private static let prefix = "ICY1:"
    private static let limit = 1 << 20
    private static let defaults = CyanGrade()
    private static let portraits = LocalPreset.portablePortrait
    private static let colors = Set(ToolIndex.tone.flatMap { $0.panels.flatMap(\.keys) }).union([0]).subtracting([111])

    private static func validName(_ s: String) -> Bool {
        !s.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty &&
        s.utf8.count <= 512 && s.rangeOfCharacter(from:.controlCharacters) == nil
    }

    private static func validCurve(_ c: [CGPoint]) -> Bool {
        guard (2...256).contains(c.count), c.first?.x == 0, c.last?.x == 1 else { return false }
        var previous = -1
        for p in c {
            guard (0...1).contains(p.x), (0...1).contains(p.y) else { return false }
            let x = Int((p.x*255).rounded())
            guard x > previous else { return false }
            previous = x
        }
        return true
    }

    private static func valid(_ key: Int, _ value: Int) -> Bool {
        // Android permits negative compensation for film grain, vignette and flash.
        if [8,9,15].contains(key) { return (-100...100).contains(value) }
        guard let control = CyanCatalog.controls[key] else { return false }
        return (control.min...control.max).contains(value)
    }

    static func encode(name: String, portrait: Bool, edit: CyanEdit) throws -> String {
        let film = portrait ? 0 : edit.filmID
        guard validName(name), CyanCatalog.films.contains(where: { $0.id == film }) else { throw Failure.invalid }
        var w = Writer()
        w.byte(portrait ? 3 : 2)
        w.byte(film)
        w.word(name.utf8.count)
        w.bytes.append(contentsOf:name.utf8)
        try w.grade(edit.grade, portrait:portrait)
        if !portrait {
            guard edit.layers.count <= 12 else { throw Failure.invalid }
            w.byte(edit.layers.count)
            for (id,layer) in edit.layers.enumerated() {
                w.byte(id)
                try w.layer(layer)
            }
        }
        guard w.bytes.count <= limit else { throw Failure.tooLarge }
        var size = compressBound(UInt(w.bytes.count))
        var output = [UInt8](repeating:0,count:Int(size))
        let status = compress2(&output,&size,w.bytes,UInt(w.bytes.count),Z_BEST_COMPRESSION)
        guard status == Z_OK else { throw Failure.invalid }
        return prefix + Data(output.prefix(Int(size))).base64EncodedString()
    }

    static func decode(code: String) throws -> Decoded {
        guard code.hasPrefix(prefix), code.utf8.count <= 2*limit else { throw Failure.invalid }
        let text = String(code.dropFirst(prefix.count))
        guard let packed = Data(base64Encoded:text), !packed.isEmpty,
              packed.base64EncodedString() == text else { throw Failure.invalid }
        var raw = [UInt8](repeating:0,count:limit)
        var size = UInt(raw.count), consumed = UInt(packed.count)
        // uncompress2 validates the checksum and reports trailing data.
        let status = uncompress2(&raw,&size,Array(packed),&consumed)
        guard status == Z_OK, consumed == packed.count else { throw Failure.invalid }
        var r = Reader(bytes:raw.prefix(Int(size)))
        let flags = try r.byte(3)
        r.apple = flags & 2 != 0
        let portrait = flags & 1 != 0
        var edit = CyanEdit()
        edit.filmID = try r.byte()
        guard CyanCatalog.films.contains(where: { $0.id == edit.filmID }),
              !portrait || edit.filmID == 0 else { throw Failure.invalid }
        let length = try r.word(512)
        guard length <= r.bytes.count,
              let name = String(bytes:r.bytes.prefix(length),encoding:.utf8), validName(name) else { throw Failure.invalid }
        r.bytes.removeFirst(length)
        edit.grade = try r.grade(portrait:portrait)
        if !portrait {
            var previous = -1
            for _ in 0..<(try r.byte(12)) {
                let id = try r.byte(11)
                guard id > previous else { throw Failure.invalid }
                previous = id
                edit.layers.append(try r.layer(id))
            }
        }
        guard r.bytes.isEmpty else { throw Failure.invalid }
        return Decoded(name:name,portrait:portrait,edit:edit)
    }

    private struct Writer {
        var bytes = [UInt8]()
        mutating func byte(_ v:Int) { bytes.append(UInt8(truncatingIfNeeded:v)) }
        mutating func word(_ v:Int) { byte(v >> 8); byte(v) }
        mutating func scalar(_ v:CGFloat) {
            withUnsafeBytes(of:Double(v).bitPattern.bigEndian) { bytes.append(contentsOf:$0) }
        }

        mutating func grade(_ g:CyanGrade, portrait:Bool) throws {
            guard g.levels.count == defaults.levels.count else { throw Failure.invalid }
            let keys = (portrait ? portraits:colors).filter { g.levels[$0] != defaults.levels[$0] }.sorted()
            byte(keys.count)
            for k in keys {
                guard valid(k,g.levels[k]) else { throw Failure.invalid }
                byte(k)
                byte(g.levels[k])
            }
            if portrait { return }
            guard g.curves.count == 5 else { throw Failure.invalid }
            let channels = g.curves.indices.filter { g.curves[$0] != defaults.curves[$0] }
            byte(channels.reduce(0) { $0 | (1 << $1) })
            for c in channels {
                let curve = g.curves[c]
                guard validCurve(curve) else { throw Failure.invalid }
                word(curve.count)
                for p in curve { scalar(p.x); scalar(p.y) }
            }
        }

        mutating func layer(_ l:CyanLayer) throws {
            guard (0...100).contains(l.opacity), (0...100).contains(l.feather),
                  Set(l.kinds).count == l.kinds.count, l.kinds.allSatisfy(CyanCatalog.maskNames.indices.contains)
            else { throw Failure.invalid }
            byte(l.enabled ? 1:0)
            byte(l.opacity)
            try grade(l.grade,portrait:false)
            byte(l.feather)
            byte(l.inverted ? 1:0)
            byte(l.kinds.count)
            for k in l.kinds { byte(k) }
            guard l.strokes.count <= 4096 else { throw Failure.tooLarge }
            word(l.strokes.count)
            for stroke in l.strokes {
                let n = stroke.points.count
                guard n <= (limit - bytes.count) / 16 else { throw Failure.tooLarge }
                guard n > 0, stroke.radius > 0, stroke.radius <= 1 else { throw Failure.invalid }
                scalar(stroke.radius)
                byte(stroke.erase ? 1:0)
                word(n >> 16); word(n)
                for p in stroke.points {
                    guard abs(p.x) <= 8, abs(p.y) <= 8 else { throw Failure.invalid }
                    scalar(p.x); scalar(p.y)
                }
            }
        }
    }

    private struct Reader {
        var bytes:ArraySlice<UInt8>
        var apple = false

        mutating func byte(_ maximum:Int = 255) throws -> Int {
            guard let b = bytes.popFirst(), Int(b) <= maximum else { throw Failure.invalid }
            return Int(b)
        }
        mutating func word(_ maximum:Int = 65535) throws -> Int {
            let v = try (byte() << 8) | byte()
            guard v <= maximum else { throw Failure.invalid }
            return v
        }
        mutating func bool() throws -> Bool { try byte(1) == 1 }
        mutating func scalar() throws -> CGFloat {
            let n = apple ? 8 : 4
            guard bytes.count >= n else { throw Failure.invalid }
            let bits = bytes.prefix(n).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
            bytes.removeFirst(n)
            let x = apple ? CGFloat(Double(bitPattern:bits)) : CGFloat(Float(bitPattern:UInt32(bits)))
            guard abs(x) <= 8 else { throw Failure.invalid }
            return x
        }

        mutating func grade(portrait:Bool) throws -> CyanGrade {
            var g = CyanGrade()
            let allowed = portrait ? portraits : colors
            var previous = -1
            for _ in 0..<(try byte(allowed.count)) {
                let k = try byte()
                let v = Int(Int8(bitPattern:UInt8(try byte())))
                guard k > previous, allowed.contains(k), valid(k,v) else { throw Failure.invalid }
                g.levels[k] = v
                previous = k
            }
            if portrait { return g }
            let channels = try byte(31)
            for i in 0..<5 where channels & (1 << i) != 0 {
                var curve = [CGPoint]()
                for _ in 0..<(try word(256)) {
                    if apple {
                        curve.append(try CGPoint(x:scalar(),y:scalar()))
                    } else {
                        curve.append(try CGPoint(x:CGFloat(byte())/255,y:CGFloat(byte())/255))
                    }
                }
                guard validCurve(curve) else { throw Failure.invalid }
                g.curves[i] = curve
            }
            return g
        }

        mutating func points() throws -> [CGPoint] {
            let count = try (word() << 16) | word()
            guard count <= bytes.count / (apple ? 16:8) else { throw Failure.invalid }
            return try (0..<count).map { _ in try CGPoint(x:scalar(),y:scalar()) }
        }

        mutating func layer(_ id:Int) throws -> CyanLayer {
            var l = CyanLayer(kind:-1)
            l.enabled = try bool()
            l.opacity = try byte(100)
            l.grade = try grade(portrait:false)
            if !apple, try !bool() {
                // Legacy Android layers selected an automatic region solely by slot.
                l.kinds = [id]
                l.feather = 0
                return l
            }
            l.feather = try byte(100)
            if apple { l.inverted = try bool() }
            else if try byte(100) != 0 { throw Failure.unsupportedMask }
            for _ in 0..<(try byte(15)) {
                let k = try byte(14)
                guard !l.kinds.contains(k) else { throw Failure.invalid }
                l.kinds.append(k)
            }
            for _ in 0..<(try word(4096)) {
                let radius = try scalar() / (apple ? 1:2)
                let erase = try bool()
                let path = try points()
                guard radius > 0, radius <= 1, !path.isEmpty else { throw Failure.invalid }
                l.strokes.append(CyanStroke(points:path,radius:radius,erase:erase))
            }
            if !apple { try androidSteps(&l) }
            return l
        }

        // Preserve operation order. Never drop a gradient, subtractive range or
        // other selection that the current iOS mask renderer cannot reproduce.
        mutating func androidSteps(_ layer:inout CyanLayer) throws {
            for _ in 0..<(try word(256)) {
                let tool = try byte(11), op = try byte(2), category = try byte(14)
                _ = try word(); _ = try word() // sampled color
                _ = try byte(100); _ = try byte(100) // low/high
                let width = try scalar()
                _ = try byte(100); _ = try byte(100); _ = try byte(100) // aspect, tolerance, softness
                let flow = try byte(100), skin = try bool(), path = try points()
                guard !layer.inverted, width > 0, width <= 2 else { throw Failure.unsupportedMask }
                switch tool {
                case 0 where op == 0 && layer.strokes.isEmpty && path.isEmpty:
                    if !layer.kinds.contains(category) { layer.kinds.append(category) }
                case 1 where op < 2 && !skin && flow == 100 && !path.isEmpty:
                    layer.strokes.append(CyanStroke(points:path,radius:width/2,erase:op == 1))
                case 11 where path.isEmpty:
                    layer.inverted = true
                default: throw Failure.unsupportedMask
                }
            }
        }
    }
}
