import Foundation
import Vision
import CoreGraphics
import Accelerate
#if targetEnvironment(simulator)
import CoreML
#endif

/// Coordinates in this file are upright, top-left and normalized unless otherwise noted.
struct CyanPerson {
    var points = [Float](repeating: 0, count: 224)
    var bounds: CGRect
    var isFace = false
    mutating func set(_ slot: Int, _ point: CGPoint) {
        points[2 * slot] = Float(point.x)
        points[2 * slot + 1] = Float(point.y)
    }
    func point(_ slot: Int) -> CGPoint {
        CGPoint(x: CGFloat(points[2 * slot]), y: CGFloat(points[2 * slot + 1]))
    }
    func contour(_ base: Int, _ n: Int) -> [CGPoint] {
        (base..<(base+n)).map { point($0) }.filter { $0 != .zero }
    }
}

struct CyanAnalysis {
    private static let side = 512
    private static let size = 512 * 512
    private(set) var subjects = [CyanPerson]()
    private(set) var smoothingMask = [UInt8]()
    private(set) var planes = [UInt8](repeating: 0, count: 15 * 512 * 512)

    init(image: CGImage) {
        let w = image.width, h = image.height
        let ratio = CGFloat(w) / CGFloat(h)
        let scale = min(1, 1536 / CGFloat(max(w,h)))
        let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let flags = CGImageAlphaInfo.premultipliedLast.rawValue
        let context = CGContext(data: nil, width: max(1,Int(CGFloat(w)*scale)),
                                height: max(1,Int(CGFloat(h)*scale)), bitsPerComponent: 8,
                                bytesPerRow: 0, space: rgb, bitmapInfo: flags)
        if let context {
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0,y: 0,width: context.width,height: context.height))
        }
        let thumbnail = context?.makeImage() ?? image
        let handler = VNImageRequestHandler(cgImage: thumbnail)
        let face = VNDetectFaceLandmarksRequest()
        face.constellation = .constellation76Points
        let pose = VNDetectHumanBodyPoseRequest()
        let person = VNGeneratePersonSegmentationRequest()
        person.outputPixelFormat = kCVPixelFormatType_OneComponent8
        person.qualityLevel = .balanced
        #if targetEnvironment(simulator)
        // Some simulator runtimes cannot initialize Vision's default backend.
        // Leave physical devices on Vision's automatically selected hardware.
        if #available(iOS 17, *) {
            if let cpu = MLComputeDevice.allComputeDevices.first(where: {
                if case .cpu = $0 { return true }
                return false
            }) {
                face.setComputeDevice(cpu, for: .main)
                person.setComputeDevice(cpu, for: .main)
            }
        } else {
            face.usesCPUOnly = true
            person.usesCPUOnly = true
        }
        #endif
        // Separating requests preserves face controls when segmentation is unavailable.
        try? handler.perform([face])
        try? handler.perform([pose])
        try? handler.perform([person])
        let heads = (face.results ?? []).compactMap { Self.head($0, ratio) }
        let bodies = (pose.results ?? []).compactMap { Self.skeleton($0) }
        subjects = Self.associate(heads, bodies)
        let hasMatte = person.results?.first.map { resample($0.pixelBuffer) } ?? false
        outlines(ratio: ratio, matte: hasMatte)
        let size = Self.side
        if let rgba = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                bytesPerRow: 4*size, space: rgb, bitmapInfo: flags) {
            rgba.draw(thumbnail, in: CGRect(x: 0,y: 0,width: size,height: size))
            let bytes = rgba.data?.assumingMemoryBound(to: UInt8.self)
            cyanClassify(bytes, &planes)
            if !subjects.isEmpty {
                smoothingMask = [UInt8](repeating:0,count:Self.size)
                cyanSmoothingMask(bytes,planes,&smoothingMask)
            }
        }
    }

    private static func skeleton(_ observation: VNHumanBodyPoseObservation) -> CyanPerson? {
        guard let pose = try? observation.recognizedPoints(.all) else { return nil }
        let joints: [(Int,VNHumanBodyPoseObservation.JointName)] = [
            (6,.leftShoulder), (7,.rightShoulder), (8,.leftHip), (9,.rightHip),
            (52,.leftElbow), (53,.rightElbow), (54,.leftWrist), (55,.rightWrist),
            (56,.leftKnee), (57,.rightKnee), (58,.leftAnkle), (59,.rightAnkle), (60,.nose)
        ]
        var character = CyanPerson(bounds: .null)
        var score = 0
        for (k, tag) in joints {
            guard let landmark = pose[tag], landmark.confidence >= 0.30 else { continue }
            let p = CGPoint(x: landmark.location.x, y: 1-landmark.location.y)
            guard (0...1).contains(p.x), (0...1).contains(p.y) else { continue }
            character.set(k, p)
            character.bounds = character.bounds.union(CGRect(origin: p, size: .zero))
            if k != 60 { score += 1 }
        }
        if score < 2 { return nil }
        return character
    }

    private static func associate(_ heads: [CyanPerson], _ bodies: [CyanPerson]) -> [CyanPerson] {
        var people = heads
        var assigned = Set<Int>()
        for body in bodies {
            let nose = body.point(60)
            let ref = nose != .zero ? nose : CGPoint(x: body.bounds.midX,y: body.bounds.minY)
            var match: Int?, best: CGFloat = 1.12
            for i in heads.indices where !assigned.contains(i) {
                let box = heads[i].bounds
                let d = hypot((ref.x-box.midX)/box.width, (ref.y-box.midY)/box.height)
                if d < best { match = i; best = d }
            }
            if let i = match {
                assigned.insert(i)
                for k in [6,7,8,9,52,53,54,55,56,57,58,59] {
                    people[i].set(k, body.point(k))
                }
            } else { people.append(body) }
        }
        people.sort { a,b in
            if a.isFace != b.isFace { return a.isFace }
            return a.bounds.midX < b.bounds.midX
        }
        return Array(people.prefix(5))
    }

    private static func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
        CGPoint(x: (a.x+b.x)/2, y: (a.y+b.y)/2)
    }

    // Resample the existing Vision contour on both sides of its width axis.
    // Output begins at the left corner and walks across the upper lid first.
    private static func ring(_ pts: [CGPoint], half: Int,
                             along: (CGPoint) -> CGFloat, down: (CGPoint) -> CGFloat) -> [CGPoint] {
        guard pts.count >= 4 else { return [] }
        let lo = pts.indices.min { along(pts[$0]) < along(pts[$1]) }!
        let hi = pts.indices.max { along(pts[$0]) < along(pts[$1]) }!
        guard lo != hi else { return [] }
        func path(_ step: Int) -> [CGPoint] {
            var list = [pts[lo]], i = lo
            while i != hi {
                i = (i + step + pts.count) % pts.count
                list.append(pts[i])
            }
            return (0...half).map { n in
                let f = CGFloat(n * (list.count-1)) / CGFloat(half)
                let l = Int(f), r = min(list.count-1, l+1), u = f-CGFloat(l)
                return CGPoint(x: list[l].x*(1-u)+list[r].x*u, y: list[l].y*(1-u)+list[r].y*u)
            }
        }
        var a = path(1), b = path(-1)
        if down(a[half/2]) > down(b[half/2]) { swap(&a,&b) }
        return a + b.dropFirst().dropLast().reversed()
    }

    private static func head(_ observation: VNFaceObservation, _ ratio: CGFloat) -> CyanPerson? {
        let box = observation.boundingBox
        guard let face = observation.landmarks, box.width > 0, box.height > 0 else { return nil }
        var subject = CyanPerson(bounds: CGRect(x: box.minX, y: 1-box.maxY,
                                                width: box.width, height: box.height), isFace: true)
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            (region?.normalizedPoints ?? []).map { p in
                CGPoint(x: box.minX+p.x*box.width,y: 1-box.minY-p.y*box.height)
            }
        }
        func mean(_ pts: [CGPoint]) -> CGPoint {
            let count = CGFloat(max(1,pts.count))
            return CGPoint(x: pts.reduce(0) { $0 + $1.x } / count, y: pts.reduce(0) { $0 + $1.y } / count)
        }
        let eyes = [points(face.leftEye), points(face.rightEye)]
        let pupils = [points(face.leftPupil),points(face.rightPupil)]
        let jaw = points(face.faceContour)
        guard eyes[0].count>=4, eyes[1].count>=4, jaw.count>=3 else { return nil }
        let left = mean(eyes[0]), right = mean(eyes[1]), mid = midpoint(left, right)
        let dx = (right.x-left.x)*ratio, dy = right.y-left.y
        let gap = hypot(dx,dy)
        guard gap > 0.005 else { return nil }
        let ux = dx/gap, uy = dy/gap
        func along(_ p: CGPoint) -> CGFloat { (p.x-mid.x)*ratio*ux + (p.y-mid.y)*uy }
        func down(_ p: CGPoint) -> CGFloat { -(p.x-mid.x)*ratio*uy + (p.y-mid.y)*ux }
        func offset(_ p: CGPoint,_ x: CGFloat,_ y: CGFloat) -> CGPoint {
            CGPoint(x:p.x + (x*ux-y*uy)/ratio, y:p.y + x*uy + y*ux)
        }
        subject.set(2, jaw.min { along($0) < along($1) }!)
        subject.set(3, jaw.max { along($0) < along($1) }!)
        let chin = jaw.max { down($0) < down($1) }!
        subject.set(4, chin)
        subject.set(111, offset(mid,0,-0.68*down(chin)))
        subject.set(60, mean(points(face.nose).suffix(5).map { $0 }))
        if subject.point(60) == .zero { subject.set(60,offset(mid,0,down(chin)*0.33)) }
        let lips = ring(points(face.outerLips), half: 10, along: along, down: down)
        subject.set(5, lips.isEmpty ? offset(mid,0,0.61*down(chin)) : mean(lips))
        for (i,p) in lips.enumerated() { subject.set(61+i, p) }
        let inner = ring(points(face.innerLips), half: 10, along: along, down: down)
        for (i,p) in inner.enumerated() { subject.set(81+i,p) }
        for k in 0...1 {
            subject.set(k, mean(eyes[k]))
            let eye = ring(eyes[k], half: 8, along: along, down: down)
            guard eye.count == 16 else { continue }
            let origin = 10+21*k
            for (i,p) in eye.enumerated() { subject.set(origin+5+i,p) }
            let brow = points(k == 0 ? face.leftEyebrow : face.rightEyebrow)
                .sorted { along($0) < along($1) }
            if !brow.isEmpty {
                for i in 0..<5 { subject.set(101+5*k+i, brow[i*(brow.count-1)/4]) }
            }
            let span = along(eye[8])-along(eye[0])
            let aperture = down(eye[12])-down(eye[4])
            guard span > gap * 0.15, aperture >= 0.14 * span else { continue }
            let p = pupils[k].first ?? mean(eye)
            let radius = 0.185 * span
            subject.set(origin,p)
            for (i,v) in [(radius,0.0),(0.0,radius),(-radius,0.0),(0.0,-radius)].enumerated() {
                subject.set(origin+i+1, offset(p,v.0,v.1))
            }
        }
        return subject
    }

    private mutating func resample(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8 else { return false }
        var src = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(buffer)),
                                width: vImagePixelCount(CVPixelBufferGetWidth(buffer)),
                                rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        return planes.withUnsafeMutableBytes { bytes in
            var dest = vImage_Buffer(data: bytes.baseAddress!.advanced(by: 4 * Self.size),
                                     height: 512, width: 512, rowBytes: Self.side)
            return vImageScale_Planar8(&src, &dest, nil, 0) == 0
        }
    }

    private mutating func outlines(ratio: CGFloat, matte: Bool) {
        let people = subjects
        planes.withUnsafeMutableBytes { data in
            func paint(_ k: Int, _ draw: (CGContext) -> Void) {
                let start = data.baseAddress!.advanced(by: k*Self.size)
                guard let c = CGContext(data: start, width: 512, height: 512, bitsPerComponent: 8,
                                        bytesPerRow: 512, space: CGColorSpaceCreateDeviceGray(),
                                        bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                c.translateBy(x:0,y:512)
                c.scaleBy(x:512/ratio,y:-512)
                c.setFillColor(gray: 1,alpha: 1)
                c.setStrokeColor(gray: 1,alpha: 1)
                c.setLineCap(.round)
                draw(c)
            }
            for p in people {
                func point(_ i: Int) -> CGPoint { CGPoint(x: p.point(i).x*ratio, y: p.point(i).y) }
                if !matte {
                    paint(4) { c in
                        let span = max(0.04,abs(point(6).x-point(7).x))
                        if p.contour(6,4).count == 4 {
                            c.addLines(between: [6,7,9,8].map(point))
                            c.closePath(); c.fillPath()
                        }
                        for (a,b) in [(6,7),(6,52),(7,53),(52,54),(53,55),(6,8),(7,9),(8,56),(9,57),(56,58),(57,59)] {
                            guard point(a) != .zero, point(b) != .zero else { continue }
                            c.setLineWidth(span * ((a == 8 || a == 9) ? 0.43 : 0.27))
                            c.move(to:point(a)); c.addLine(to:point(b)); c.strokePath()
                        }
                    }
                }
                guard p.isFace else { continue }
                let mid = Self.midpoint(point(0),point(1))
                let chin = point(4)
                let w = hypot(point(3).x-point(2).x, point(3).y-point(2).y)
                let h = hypot(chin.x-mid.x,chin.y-mid.y)
                let angle = atan2(chin.y-mid.y,chin.x-mid.x) - .pi/2
                for k in [0,7] {
                    paint(k) { c in
                        c.translateBy(x:mid.x, y:mid.y)
                        c.rotate(by:angle)
                        let frame = k == 0 ? CGRect(x:-0.50*w,y:-0.64*h,width:w,height:1.66*h)
                                           : CGRect(x:-0.72*w,y:-1.18*h,width:1.44*w,height:1.93*h)
                        c.fillEllipse(in: frame)
                    }
                }
                for (k,base,count) in [(9,15,16),(9,36,16),(10,61,20),(11,81,20)] {
                    guard p.point(base) != .zero else { continue }
                    paint(k) { c in
                        c.addLines(between:(base..<(base+count)).map(point))
                        c.closePath(); c.fillPath()
                    }
                }
            }
        }
    }
}
