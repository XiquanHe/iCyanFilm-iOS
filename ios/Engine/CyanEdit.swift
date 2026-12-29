import Foundation
import CoreGraphics

struct CyanEdit: Codable, Equatable {
    var filmID = 0
    var grade = CyanGrade()
    var layers: [CyanLayer] = []
    var geometry = CyanGeometry()
    var people: [Int: CyanGrade] = [:]
    var brushes: [CyanBrush] = []
}

struct CyanGrade: Codable, Equatable {
    var levels = [80] + Array(repeating: 0, count: 239)
    var curves = Array(repeating: [CGPoint.zero, CGPoint(x: 1, y: 1)], count: 5)
}

struct CyanStroke: Codable, Equatable {
    var points: [CGPoint]
    var radius: CGFloat
    var erase: Bool
}

struct CyanLayer: Codable, Equatable, Identifiable {
    var id = UUID()
    var enabled = true
    var grade = CyanGrade()
    var opacity = 100
    var feather = 20
    var inverted = false
    var kinds: [Int]
    var strokes: [CyanStroke] = []
    init(kind: Int) {
        kinds = kind < 0 ? [] : [kind]
    }
}

struct CyanBrush: Codable, Equatable {
    var kind: Int
    var start: CGPoint
    var end: CGPoint
    var radius: CGFloat
    var amount: CGFloat
    var soft: CGFloat
}

struct CyanGeometry: Codable, Equatable {
    var turns = 0
    var mirror = false
    var aspect: Double = 0
    var angle: Double = 0
    var vertical: Double = 0
    var horizontal: Double = 0
    var x: Double = 0
    var y: Double = 0
    var zoom: Double = 0

    // Same inverse homography as Android Geometry.transform. Fit all four
    // corners before panning so a keystone correction never adds a border.
    func matrix(_ width: Int, _ height: Int) -> [Double] {
        let w = Double(max(1, width)), h = Double(max(1, height))
        let ratio = aspect > 0 ? min(100, aspect) : (turns % 2 == 0 ? w / h : h / w)
        let rad = (Double(turns % 4) * 90 + angle) * .pi / 180
        let sign = mirror ? -1.0 : 1.0
        let a = cos(rad) * ratio * sign, b = sin(rad)
        let c = -sin(rad) * ratio * sign, d = cos(rad)
        let p = horizontal.bounded(-100,100) * 0.0026
        let q = vertical.bounded(-100,100) * 0.0026
        var boundX: Double = 0, boundY: Double = 0
        for u in [-1.0, 1.0] {
            for v in [-1.0, 1.0] {
                let z = 1 + p * u + q * v
                boundX = max(boundX, abs((a * u + b * v) / z))
                boundY = max(boundY, abs((c * u + d * v) / z))
            }
        }
        let scale = min(w / boundX, h / boundY) / (1 + zoom.bounded(0,100) * 0.025)
        let cx = 0.5 + x.bounded(-100,100) * 0.005 * max(0, 1 - scale * boundX / w)
        let cy = 0.5 + y.bounded(-100,100) * 0.005 * max(0, 1 - scale * boundY / h)
        return [max(1,(scale * ratio).rounded()), max(1,scale.rounded()), cx, cy,
                a * scale * 0.5 / w, b * scale * 0.5 / w,
                c * scale * 0.5 / h, d * scale * 0.5 / h, p, q]
    }

    func source(_ point: CGPoint, width: Int, height: Int) -> CGPoint {
        let m = matrix(width, height)
        let u = 2 * Double(point.x) - 1, v = 2 * Double(point.y) - 1
        let z = 1 + m[8] * u + m[9] * v
        let sx = m[2] + (m[4] * u + m[5] * v) / z
        let sy = m[3] + (m[6] * u + m[7] * v) / z
        return CGPoint(x: sx, y: sy)
    }

    func display(_ point: CGPoint, width: Int, height: Int) -> CGPoint {
        let m = matrix(width, height)
        let sx = Double(point.x) - m[2], sy = Double(point.y) - m[3]
        let a = m[4] - m[8] * sx, b = m[5] - m[9] * sx
        let c = m[6] - m[8] * sy, d = m[7] - m[9] * sy
        let det = a * d - b * c
        guard abs(det) > 1e-12 else { return CGPoint(x: -1, y: -1) }
        return CGPoint(x: 0.5 + 0.5 * (d * sx - b * sy) / det,
                       y: 0.5 + 0.5 * (a * sy - c * sx) / det)
    }
}

private extension Double {
    func bounded(_ lo: Double, _ hi: Double) -> Double { min(hi, max(lo, self)) }
}
