import CoreGraphics
import Foundation

extension Board {
    static let ratios: [(String, Double)] = [("1:1",1),("4:5",0.8),("3:4",0.75),("2:3",2.0/3),("9:16",9.0/16),("4:3",4.0/3),("3:2",1.5),("16:9",16.0/9)]
    static let styles = ["均衡","横排","竖排","左主图","上主图","右主图","下主图","交错","画廊"]
    func region(width: Int, height: Int) -> CGRect {
        let gcd = Self.ratios.map { (Int(($0.1*1440).rounded()),1440) }
        let pair = gcd.min { abs(Double($0.0)/1440-ratio) < abs(Double($1.0)/1440-ratio) }!
        var x = pair.0, y = pair.1
        while y != 0 { let r = x%y; x = y; y = r }
        let pw = pair.0/x*parts, ph = pair.1/x
        let scale = max(0,min(width/pw,height/ph)), w = pw*scale, h = ph*scale
        return CGRect(x:Int(Double(width-w)*offsetX),y:Int(Double(height-h)*offsetY),width:w,height:h)
    }
    func split(_ img: CGImage) throws -> [CGImage] {
        let box = region(width:img.width,height:img.height)
        let width = Int(box.width)/parts
        guard width > 0 else { throw StudioFailure("图片过小，请减少张数或更换比例。") }
        return try (0..<parts).map { index in
            guard let part = img.cropping(to:CGRect(x:box.minX+CGFloat(index*width),y:box.minY,width:CGFloat(width),height:box.height))
            else { throw StudioFailure("无法按指定区域拆分。") }
            return part
        }
    }
    func slots(_ count: Int) -> [CGRect] {
        let unit = CGRect(x:0,y:0,width:1,height:1)
        var out: [CGRect] = []
        var area = unit
        if (3...6).contains(style) && count > 1 {
            let side: CGRectEdge = [.minXEdge,.maxYEdge,.maxXEdge,.minYEdge][style-3]
            let split = unit.divided(atDistance:count < 5 ? 0.6:0.48,from:side)
            out.append(split.slice); area = split.remainder
        }
        let n = count-out.count
        var rows = max(1,min(n,Int((Double(n)*area.height/(area.width*ratio)).squareRoot().rounded())))
        if style == 1 { rows = 1 }
        if style == 2 { rows = n }
        if style == 7 { rows = max(1,n/2) }
        if style == 8 { rows = max(1,(n+1)/2) }
        var left = n
        for r in 0..<rows {
            let cols = (left+rows-r-1)/(rows-r)
            let h = area.height/CGFloat(rows)
            var x = area.minX
            for col in 0..<cols {
                var width = area.width/CGFloat(cols)
                if style == 7 && cols > 1 {
                    let highlight = r%2==0 ? 0 : cols-1
                    width = area.width*(col == highlight ? 0.63 : 0.37/CGFloat(cols-1))
                }
                out.append(CGRect(x:x,y:area.maxY-h*CGFloat(r+1),width:width,height:h)); x += width
            }
            left -= cols
        }
        return out
    }
    func collage(_ images: [CGImage], edge: Int, depth: Int = 8) throws -> CGImage {
        guard !images.isEmpty else {throw StudioFailure("拼图没有原片。")}
        let w = Int(Double(edge)*min(1,ratio)), h = Int(Double(edge)/max(1,ratio))
        let c = try PhotoOutput.canvas(w,h,depth:depth)
        c.setFillColor(CGColor(gray:dark ? 0.07 : 0.985,alpha:1)); c.fill(CGRect(x:0,y:0,width:w,height:h))
        let spacing = CGFloat(gap*min(w,h))/1000
        let inset = style == 8 ? CGFloat(min(w,h))*0.052:spacing/2
        for (idx,slot) in slots(images.count).enumerated() {
            let img = images[order.indices.contains(idx) ? order[idx]:idx]
            let rect = CGRect(x:inset+slot.minX*(CGFloat(w)-2*inset), y:inset+slot.minY*(CGFloat(h)-2*inset),
                              width:slot.width*(CGFloat(w)-2*inset),height:slot.height*(CGFloat(h)-2*inset))
            let pad = min(spacing/2,min(rect.width,rect.height)/4)
            let box = rect.insetBy(dx:pad,dy:pad)
            let scale = max(box.width/CGFloat(img.width),box.height/CGFloat(img.height))
            let iw = CGFloat(img.width)*scale, ih = CGFloat(img.height)*scale
            c.saveGState(); c.clip(to:box)
            c.draw(img,in:CGRect(x:box.midX-iw/2,y:box.midY-ih/2,width:iw,height:ih)); c.restoreGState()
        }
        guard let result = c.makeImage() else {throw StudioFailure("无法生成拼图。")}
        return result
    }
}
