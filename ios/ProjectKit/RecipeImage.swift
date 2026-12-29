import Foundation
import CoreGraphics
import CoreText

/// Only the active preset category belongs on the print.
struct RecipeImage {
    struct Field: Equatable {
        let name: String
        let value: String
        init(_ name: String, _ value: String) {self.name=name; self.value=value}
    }
    enum Row {
        case section(String)
        case fields(Field, Field?)
        case wide(Field)
        case mask(String)
        var height: CGFloat {
            switch self {
            case .section: return 85
            case .fields,.wide: return 67
            case .mask: return 106
            }
        }
    }

    let title: String
    let portrait: Bool
    private(set) var rows: [Row] = []
    private static let defaults = CyanGrade()

    init(_ preset: LocalPreset) {
        let edit = preset.edit
        let name = preset.name.trimmingCharacters(in:.whitespacesAndNewlines)
        portrait = preset.portrait
        title = name.isEmpty ? (portrait ? "当前人像":"当前调色"):String(name.prefix(40))
        if portrait {
            append(edit.grade)
            return
        }
        if edit.filmID != 0, let strength = edit.grade.levels.first {
            let film = CyanCatalog.films.first{$0.id == edit.filmID}
            rows.append(.section("胶片模拟"))
            rows.append(.wide(Field(film?.name ?? "胶片 #\(edit.filmID)","\(strength)%")))
        }
        append(edit.grade)
        for (i,layer) in edit.layers.enumerated() {
            rows.append(.mask(String(format:"蒙版 %02d",i+1)+(layer.enabled ? "":"   已停用")))
            var areas = layer.kinds.compactMap{CyanCatalog.maskNames.indices.contains($0) ? CyanCatalog.maskNames[$0]:nil}
            // Consecutive brush marks with the same operation and width share
            // one entry. Never reorder add/erase operations.
            var strokes: [(label:String,count:Int)] = []
            for stroke in layer.strokes {
                let action = stroke.erase ? "擦除":"画笔"
                let label = action+String(format:" %.1f%%",stroke.radius*100)
                if strokes.last?.label==label {strokes[strokes.count-1].count+=1}
                else {strokes.append((label,1))}
            }
            if areas.isEmpty {areas.append(strokes.isEmpty ? "空选区":"手绘")}
            for (line,part) in Self.lines(areas,4).enumerated() {
                rows.append(.wide(Field(line==0 ? (layer.inverted ? "范围 · 反选":"范围"):"",part.joined(separator:" + "))))
            }
            for (index,mark) in strokes.enumerated() {
                let count = mark.count>1 ? " × \(mark.count)":""
                rows.append(.wide(Field("笔触 \(index+1)",mark.label+count)))
            }
            rows.append(.fields(Field("不透明度","\(layer.opacity)%"), Field("边缘羽化","\(layer.feather)")))
            append(layer.grade)
        }
    }
    private static func lines<T>(_ values: [T], _ count: Int) -> [ArraySlice<T>] {
        stride(from:0,to:values.count,by:count).map{values[$0..<min(values.count,$0+count)]}
    }
    private mutating func append(_ grade: CyanGrade) {
        for section in portrait ? ToolIndex.portrait : ToolIndex.tone {
            let fields: [Field] = section.panels.flatMap(\.keys).compactMap { key in
                guard key != 111, let spec = CyanCatalog.controls[key], grade.levels.indices.contains(key),
                      grade.levels[key] != Self.defaults.levels[key] else {return nil}
                let raw = grade.levels[key]
                var value = spec.choices.indices.contains(raw) ? spec.choices[raw] :
                    ((spec.min<0 && raw>0 ? "+":"")+String(raw))
                // Keep the iOS slider position and its exposure in stops.
                switch key {
                case 1: value += String(format:" (%+.2f EV)",Double(raw)*0.03)
                case 81: value += String(format:" (%+.2f EV)",Double(raw)*0.04)
                case 79: value += " (\(5500+35*raw)K)"
                case 85: value += String(format:" (%.1f px)",1+Double(raw)*0.03)
                case 23,26,29,102: value += " (\(raw*360/100)°)"
                case 103: value += " (\(Int((Double(raw)*1.8).rounded()))°)"
                default: break
                }
                if (32...55).contains(key) {
                    let component = ["色相","饱和度","明度"][(key-32)%3]
                    return Field(String(spec.name.dropLast(component.count))+" · "+component,value)
                }
                return Field(spec.name,value)
            }
            if !fields.isEmpty {
                rows.append(.section(section.name))
                for line in Self.lines(fields,2) {
                    rows.append(.fields(line[line.startIndex],line.count==2 ? line.last:nil))
                }
            }
            if section.name == "曲线" {
                let channels = ["RGB","红","绿","蓝","亮度"]
                var hasCurve = false
                for (index,curve) in grade.curves.enumerated() where channels.indices.contains(index) &&
                    !curve.isEmpty && curve != Self.defaults.curves[index] {
                    if !hasCurve {rows.append(.section("曲线 · 输入 → 输出"));hasCurve=true}
                    let pairs = curve.map{point in
                        let x = Int((min(1,max(0,point.x))*255).rounded())
                        let y = Int((min(1,max(0,point.y))*255).rounded())
                        return "\(x)→\(y)"
                    }
                    for (line,part) in Self.lines(pairs,4).enumerated() {
                        rows.append(.wide(Field(line==0 ? channels[index]:"",part.joined(separator:"    "))))
                    }
                }
            }
        }
    }

    func render(before: CGImage, after: CGImage, code: String? = nil) throws -> CGImage {
        guard !rows.isEmpty else {throw StudioFailure(portrait ? "请先调整所选人物的人像参数。":"请先调整照片或选一个已保存的调色预设。")}
        let qr = code.flatMap(PresetImageCode.qr)
        let footer: CGFloat = code == nil ? 65 : (qr == nil ? 196:534)
        let margin:CGFloat = 54, width:CGFloat = 1080
        let area = width-2*margin
        let column = (area-18)/2
        let aspect = CGFloat(before.width)/CGFloat(before.height)
        let photoHeight = min(910,column/aspect)
        let photoWidth = min(column,aspect*photoHeight)
        let top:CGFloat = 207
        let tableY = top + photoHeight + 72
        let length = ceil(tableY + rows.reduce(0){$0+$1.height} + footer)
        // Reserve the whole document before drawing, including every mask.
        // Even a maximal 12-mask preset fits in one bounded-size PNG.
        let scale = min(1,32000/length)
        let canvas = try PhotoOutput.canvas(Int(ceil(width*scale)),Int(ceil(length*scale)))
        let ink = CGColor(srgbRed:0.10,green:0.17,blue:0.18,alpha:1)
        let muted = CGColor(srgbRed:0.31,green:0.35,blue:0.35,alpha:1)
        let orange = CGColor(srgbRed:0.74,green:0.29,blue:0.075,alpha:1)
        let hairline = CGColor(srgbRed:0.88,green:0.855,blue:0.81,alpha:1)
        let paper = CGColor(srgbRed:1,green:0.985,blue:0.96,alpha:1)
        canvas.setFillColor(paper)
        canvas.fill(CGRect(x:0,y:0,width:canvas.width,height:canvas.height))
        canvas.scaleBy(x:scale,y:scale)
        func rule(_ x:CGFloat, _ y:CGFloat, _ w:CGFloat, _ h:CGFloat, _ color:CGColor) {
            canvas.setFillColor(color)
            canvas.fill(CGRect(x:x,y:length-y-h,width:w,height:h))
        }
        func text(_ string:String, x:CGFloat, y:CGFloat, maxWidth:CGFloat, size:CGFloat,
                  color:CGColor, font:String="PingFangSC-Medium", right:Bool=false) {
            if string.isEmpty {return}
            let attrs = [kCTFontAttributeName:CTFontCreateWithName(font as CFString,size,nil),
                         kCTForegroundColorAttributeName:color] as CFDictionary
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil,string as CFString,attrs)!)
            let bounds = CTLineGetBoundsWithOptions(line,[.useGlyphPathBounds])
            let k = min(1,maxWidth/max(1,bounds.width))
            canvas.saveGState()
            canvas.translateBy(x:x,y:length-y)
            canvas.scaleBy(x:k,y:k)
            canvas.textPosition = CGPoint(x:right ? -bounds.maxX:-bounds.minX,y:-bounds.midY)
            CTLineDraw(line,canvas)
            canvas.restoreGState()
        }
        text("iCyan Film",x:margin,y:64,maxWidth:450,size:62,color:ink,font:"Caveat-Regular")
        text(portrait ? "人像参数":"调色参数",x:width-margin,y:64,maxWidth:320,size:32,color:orange,right:true)
        rule(margin,111,area,2,hairline)
        text(title,x:margin,y:157,maxWidth:area,size:48,color:ink,font:"PingFangSC-Semibold")
        for (i,photo) in [before,after].enumerated() {
            let start = margin+CGFloat(i)*(column+18)
            let x = start+(column-photoWidth)/2
            canvas.draw(photo,in:CGRect(x:x,y:length-top-photoHeight,width:photoWidth,height:photoHeight))
            let center = top+photoHeight+35
            rule(start,center-3,31,6,i==0 ? muted:orange)
            text(i==0 ? "原图":"效果图",x:start+48,y:center,maxWidth:column-48,size:31,color:i==0 ? muted:orange)
        }
        var y = tableY
        func field(_ item: Field, _ x:CGFloat, _ w:CGFloat, _ wide:Bool) {
            let film = item.value.hasSuffix("%") && wide
            let labelWidth:CGFloat = wide ? (film ? w-165:185) : (item.value.contains("(") ? 156:250)
            text(item.name,x:x,y:y+33,maxWidth:labelWidth,size:34,color:muted,font:"PingFangSC-Regular")
            text(item.value,x:x+w,y:y+33,maxWidth:w-labelWidth-12,size:wide ? 32:35,color:ink,right:true)
            rule(x,y+65,w,1.5,hairline)
        }
        for row in rows {
            switch row {
            case .section(let name):
                text(name,x:margin,y:y+46,maxWidth:area,size:36,color:orange,font:"PingFangSC-Semibold")
            case .fields(let left,let right):
                field(left,margin,right==nil ? area:column-22,false)
                if let right {field(right,width-margin-column+22,column-22,false)}
            case .wide(let item):
                field(item,margin,area,true)
            case .mask(let name):
                rule(margin,y+27,area,2,ink)
                text(name,x:margin,y:y+70,maxWidth:area,size:40,color:ink,font:"PingFangSC-Semibold")
            }
            y += row.height
        }
        if code != nil {
            rule(margin,y+22,area,2,ink)
            if let qr {
                // An integral module size and four quiet modules on each edge
                // keep the code legible after typical social-app resizing.
                let pixels = max(1,floor(448*scale/CGFloat(qr.width+8)))
                let unit = pixels/scale
                let side = unit * CGFloat(qr.width)
                let x = floor((width-margin-side-4*unit)*scale)/scale
                let bottom = floor((250-side/2)*scale)/scale
                canvas.saveGState()
                canvas.setFillColor(CGColor(gray:1,alpha:1))
                canvas.fill(CGRect(x:x-4*unit,y:bottom-4*unit,width:side+8*unit,height:side+8*unit))
                canvas.interpolationQuality = .none
                canvas.draw(qr,in:CGRect(x:x,y:bottom,width:side,height:side))
                canvas.restoreGState()
                text(portrait ? "人像预设":"调色预设",x:margin,y:y+193,maxWidth:480,size:42,color:ink,font:"PingFangSC-Semibold")
                text("在青遇光影打开「预设」",x:margin,y:y+270,maxWidth:480,size:33,color:muted)
                text("点「识别参数图」导入",x:margin,y:y+326,maxWidth:480,size:33,color:orange)
            } else {
                text("参数已嵌入 PNG，请发送原图",x:margin,y:y+80,maxWidth:area,size:36,color:ink)
                text("在青遇光影打开「预设」，点「识别参数图」导入",x:margin,y:y+139,maxWidth:area,size:31,color:muted)
            }
        }
        guard let image = canvas.makeImage() else {throw StudioFailure("参数图生成失败。")}
        return image
    }
}

/// The sheet owns only its temporary file. Sharing or saving it never replaces
/// a project cover, the current edit, its undo stack, or the full-size export.
final class RecipeFile {
    let url: URL
    let preview: CGImage
    init(_ image:CGImage, code:String, portrait:Bool) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("iCyan-\(UUID().uuidString)")
        url = folder.appendingPathComponent(portrait ? "iCyan Film · 人像参数.png":"iCyan Film · 调色参数.png")
        preview = try PhotoOutput.scaled(image,maxEdge:8192)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        do {
            try PhotoOutput.write(image,at:url,.png)
            try PresetImageCode.embed(code,in:url)
        }
        catch {
            try? FileManager.default.removeItem(at:folder)
            throw error
        }
    }
    deinit {try? FileManager.default.removeItem(at:url.deletingLastPathComponent())}
}
