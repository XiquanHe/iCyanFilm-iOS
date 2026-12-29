import SwiftUI

struct Layers: View {
    let p: Project
    @Binding var ui: Selection
    @EnvironmentObject var s: Workspace
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var style
    @State var adding = false
    var layer: CyanLayer? {p.edit.layers.indices.contains(s.activeLayer) ? p.edit.layers[s.activeLayer] : nil}
    func set(_ f:(inout CyanLayer)->Void) {
        s.mutate { data in
            guard data.edit.layers.indices.contains(s.activeLayer) else {return}
            f(&data.edit.layers[s.activeLayer])
        }
    }
    func create(_ kind: Int) {
        if !adding && layer != nil {
            set {if kind >= 0 && !$0.kinds.contains(kind) {$0.kinds.append(kind)}}
        } else {
            guard p.edit.layers.count < 12 else {return}
            s.activeLayer = p.edit.layers.count
            s.mutate {$0.edit.layers.append(CyanLayer(kind:kind))}
        }
        ui.erasing = false; ui.painting = kind < 0
        s.showOverlay = true; s.request(); dismiss()
    }
    var body: some View {
        let theme = Theme(style)
        VStack {
            HStack {
                Text("局部蒙版").font(.headline); Spacer()
                Button("新建"){adding=true}.disabled(p.edit.layers.count>=12)
                SymbolButton("xmark","关闭"){dismiss()}
            }
            if !p.edit.layers.isEmpty {
                Ribbon(p.edit.layers.enumerated().map{($0.element.enabled ? "":"已关 ")+"蒙版 \($0.offset+1)"},adding ? -1:s.activeLayer) { index in
                    adding=false; s.activeLayer=index; s.request()
                }
            }
            ScrollView {
                if !adding, let l = layer {
                    let names = l.kinds.map{CyanCatalog.maskNames[$0]} + (l.strokes.isEmpty ? []:["画笔"])
                    HStack {
                        Text(names.isEmpty ? "手绘":names.joined(separator:" + ")).font(.subheadline.bold())
                        Spacer()
                        Button(l.enabled ? "停用":"启用"){set{$0.enabled.toggle()}}
                        Button(l.inverted ? "取消反选":"反选"){set{$0.inverted.toggle()}}
                        SymbolButton("trash","移除蒙版"){
                            let i = s.activeLayer; s.activeLayer = -1; s.showOverlay = false
                            s.mutate {$0.edit.layers.remove(at:i)}
                            adding = true
                        }
                    }
                    HStack(spacing:0) {
                        ValueSlider(name:"边缘羽化",value:Binding(get:{Double(l.feather)},set:{v in set{$0.feather=Int(v)}}),reset:20,compact:true)
                        ParameterActions(parameter:.feather(l.id),name:"当前蒙版的边缘羽化")
                    }
                    HStack(spacing:0) {
                        ValueSlider(name:"不透明度",value:Binding(get:{Double(l.opacity)},set:{v in set{$0.opacity=Int(v)}}),reset:100,compact:true)
                        ParameterActions(parameter:.opacity(l.id),name:"当前蒙版的不透明度")
                    }
                    Divider().padding(.vertical,7)
                }
                HStack { Text(adding || layer == nil ? "选择范围":"继续添加范围").font(.headline); Spacer() }
                LazyVGrid(columns:[GridItem(.adaptive(minimum:84),spacing:7)],spacing:8) {
                    ForEach(-1..<CyanCatalog.maskNames.count,id:\.self) { i in
                        let chosen = !adding && layer?.kinds.contains(i) == true
                        Button {create(i)} label: {
                            Text(i == -1 ? "手动涂抹":CyanCatalog.maskNames[i])
                                .font(.subheadline).frame(maxWidth:.infinity,minHeight:41)
                                .foregroundStyle(chosen ? theme.tint:Color.primary)
                                .background(chosen ? theme.tint.opacity(0.13):theme.panel,in:RoundedRectangle(cornerRadius:11))
                        }.disabled(chosen)
                    }
                }
                Text("自动范围按本机识别结果估算。打开红色叠层检查边界，可用画笔和橡皮修正。")
                    .font(.caption).foregroundStyle(.secondary).padding(.top)
            }
        }.padding(16).background(theme.paper).buttonStyle(.plain)
        #if os(macOS)
        .frame(width:440,height:570)
        #else
        .presentationDetents([.medium,.large])
        #endif
    }
}

struct Brushes: View {
    @Binding var ui: Selection
    @EnvironmentObject var s: Workspace
    var body: some View {
        VStack(spacing:2) {
            if ui.tab == .mask {
                Ribbon(["画笔","橡皮","清除笔画"],ui.erasing ? 1:0) { i in
                    if i==2 {s.mutate{$0.edit.layers[s.activeLayer].strokes = []}} else {ui.erasing = i == 1}
                }
            } else {
                let brushes = ui.active.brushes
                HStack(spacing:0) {
                    Ribbon(brushes.map{ToolIndex.brushNames[$0]},brushes.firstIndex(of:ui.brush) ?? 0) {
                        ui.brush=brushes[$0]
                    }.id(ui.panel)
                    if brushes.contains(ui.brush) {
                        ParameterActions(parameter:.brush(ui.brush),name:ToolIndex.brushNames[ui.brush]+"笔画")
                    }
                }
            }
            ValueSlider(name:"笔刷大小",value:Binding(get:{ui.radius*1000},set:{ui.radius=$0/1000}),steps:4...200,reset:55,rowHeight:34)
            if ui.tab == .portrait && ui.panel == "保护笔" {
                Text("涂抹锁定区域，切到解锁可擦除保护。").font(.caption).foregroundStyle(.secondary).frame(height:34)
            }
            else if ui.tab == .portrait {ValueSlider(name:"力度",value:Binding(get:{ui.amount*100},set:{ui.amount=$0/100}),reset:50,rowHeight:34)}
            else {Text("在照片上涂抹选区，完成后可以局部调色。").font(.caption).foregroundStyle(.secondary)}
        }
    }
}
struct PhotoOverlay: View {
    let p: Project
    @Binding var ui: Selection
    @EnvironmentObject var s: Workspace
    @State private var trace: [CGPoint] = []
    @State private var base: Board?
    var width: Int {s.original?.width ?? 1}
    var height: Int {s.original?.height ?? 1}
    func source(_ pt: CGPoint) -> CGPoint {
        let a = p.edit.geometry.source(pt,width:width,height:height)
        return CGPoint(x:min(1,max(0,a.x)),y:min(1,max(0,a.y)))
    }
    func position(_ layer: CyanLayer, size: CGSize) -> CGPoint {
        let a: CGPoint
        if let stroke = layer.strokes.last, !stroke.points.isEmpty {
            a = stroke.points[stroke.points.count/2]
        } else if [0,1,4,6,7,8,9,10,11].contains(layer.kinds.first ?? -1), let face = s.faces.first {
            a = CGPoint(x:face.midX,y:face.midY)
        } else {
            a = CGPoint(x:0.5,y:layer.kinds.contains(2) ? 0.14:layer.kinds.contains(3) ? 0.82:0.5)
        }
        let mapped = p.edit.geometry.display(a,width:width,height:height)
        return CGPoint(x:max(13,min(size.width-13,mapped.x*size.width)),y:max(13,min(size.height-13,mapped.y*size.height)))
    }
    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            if ui.tab == .crop {grid(size)}
            if ui.tab == .strips {splits(size)}
            if ui.tab == .mask && !ui.drawing {
                ForEach(Array(p.edit.layers.enumerated()),id:\.element.id) { i,l in
                    Button("\(i+1)"){s.activeLayer=i;s.request()}
                        .font(.system(size:12,weight:.bold)).foregroundStyle(.white)
                        .frame(width:26,height:26).background(.black.opacity(0.57),in:Circle())
                        .overlay(Circle().stroke(i == s.activeLayer ? Color.white:Color.clear,lineWidth:2))
                        .position(position(l,size:size))
                }
            }
            if ui.drawing {drawing(size)}
        }
    }
    func grid(_ size:CGSize) -> some View {
        Path { p in
            for i in 1...2 {
                let x = size.width*CGFloat(i)/3, y = size.height*CGFloat(i)/3
                p.move(to:CGPoint(x:x,y:0));p.addLine(to:CGPoint(x:x,y:size.height))
                p.move(to:CGPoint(x:0,y:y));p.addLine(to:CGPoint(x:size.width,y:y))
            }
        }.stroke(.white.opacity(0.8),lineWidth:0.6)
    }
    func splits(_ size: CGSize) -> some View {
        let b = p.board.region(width:width,height:height)
        let k = size.width/CGFloat(width)
        let r = b.applying(CGAffineTransform(scaleX:k,y:k))
        return ZStack {
            Path { path in path.addRect(CGRect(origin:.zero,size:size));path.addRect(r) }.fill(.black.opacity(0.5),style:FillStyle(eoFill:true))
            Path { path in
                path.addRect(r)
                for index in 1..<p.board.parts {
                    let x = r.minX+r.width*CGFloat(index)/CGFloat(p.board.parts)
                    path.move(to:CGPoint(x:x,y:r.minY)); path.addLine(to:CGPoint(x:x,y:r.maxY))
                }
            }.stroke(.white,lineWidth:1.2)
        }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {v in
            let initial = base ?? p.board
            base = initial
            s.mutate(fast:true) { p in
                p.board.offsetX = min(1,max(0,initial.offsetX+v.translation.width/max(1,size.width-r.width)))
                p.board.offsetY = min(1,max(0,initial.offsetY+v.translation.height/max(1,size.height-r.height)))
            }
        }.onEnded{_ in base = nil})
    }
    func drawing(_ size:CGSize) -> some View {
        let radius = min(size.width,size.height)*ui.radius
        return Canvas { context,_ in
            var path = Path()
            for (index,pt) in trace.enumerated() {
                let point = CGPoint(x:pt.x*size.width,y:pt.y*size.height)
                if index == 0 {path.move(to:point)} else {path.addLine(to:point)}
            }
            context.stroke(path,with:.color((ui.erasing ? Color.white:Color.red).opacity(0.4)),style:StrokeStyle(lineWidth:radius*2,lineCap:.round,lineJoin:.round))
            if let point = trace.last {
                context.stroke(Path(ellipseIn:CGRect(x:point.x*size.width-radius,y:point.y*size.height-radius,width:radius*2,height:radius*2)),with:.color(.white),lineWidth:1)
            }
        }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged {v in
            trace.append(CGPoint(x:v.location.x/max(1,size.width),y:v.location.y/max(1,size.height)))
        }.onEnded {_ in
            let pts = trace.map(source)
            trace = []
            guard let first=pts.first,let last=pts.last else {return}
            let m = p.edit.geometry.matrix(width,height)
            let brushRadius = max(0.002,ui.radius*min(m[0],m[1])/Double(min(width,height)))
            s.mutate { project in
                if ui.tab == .mask && project.edit.layers.indices.contains(s.activeLayer) {
                    project.edit.layers[s.activeLayer].strokes.append(CyanStroke(points:pts,radius:brushRadius,erase:ui.erasing))
                } else if ui.tab == .portrait && ui.active.brushes.contains(ui.brush) {
                    if [4,5].contains(ui.brush) {
                        var prev = first
                        for next in pts.prefix(20000-project.edit.brushes.count) {
                            project.edit.brushes.append(CyanBrush(kind:ui.brush,start:prev,end:next,radius:brushRadius,amount:ui.amount,soft:0.6))
                            prev=next
                        }
                    } else if project.edit.brushes.count < 20000 {
                        project.edit.brushes.append(CyanBrush(kind:ui.brush,start:first,end:last,radius:brushRadius,amount:ui.amount,soft:0.6))
                    }
                }
            }
        })
    }
}
