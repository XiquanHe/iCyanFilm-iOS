import SwiftUI

struct CropPanel: View {
    @EnvironmentObject var s: Workspace
    let p: Project
    @State private var key = 0
    let paths: [WritableKeyPath<CyanGeometry,Double>] = [\.angle,\.vertical,\.horizontal,\.zoom,\.x,\.y]
    let names = ["旋转","垂直校正","水平校正","缩放","左右","上下"]
    var body: some View {
        let g = p.edit.geometry
        let ratios = [("原始",0.0)] + Board.ratios + [("2.39:1",2.39)]
        VStack(spacing:3) {
            HStack {
                SymbolButton("rotate.right","顺时针旋转"){s.mutate{$0.edit.geometry.turns = (g.turns+1)%4}}
                SymbolButton("arrow.left.and.right.righttriangle.left.righttriangle.right","水平翻转"){s.mutate{$0.edit.geometry.mirror.toggle()}}
                Spacer()
                Button("重置构图"){s.mutate{$0.edit.geometry = CyanGeometry()}}.font(.caption)
            }.padding(.horizontal,17)
            HStack(spacing:0) {
                Ribbon(ratios.map{$0.0},ratios.firstIndex(where:{$0.1==g.aspect}) ?? 0) {i in s.mutate{$0.edit.geometry.aspect = ratios[i].1}}
                ParameterActions(parameter:.geometry(\.aspect),name:"画幅比例")
            }
            HStack(spacing:0) {
                Ribbon(names,key){key=$0}
                ParameterActions(parameter:.geometry(paths[key]),name:names[key])
            }
            ValueSlider(name:names[key],value:Binding(get:{g[keyPath:paths[key]]},set:{v in
                s.mutate(fast:true){$0.edit.geometry[keyPath:paths[key]]=v}
            }),steps:key == 0 ? -45...45:key == 3 ? 0...100:-100...100)
        }
    }
}
enum CollagePanel {
    case regular, design, canvas
    static func templates(for style:Int) -> Self {
        style < 3 ? .regular : .design
    }
}

struct LayoutPanel: View {
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) private var scheme
    let p: Project
    @Binding var section: CollagePanel
    private var ratios: some View {
        Ribbon(Board.ratios.map{$0.0},Board.ratios.firstIndex(where:{$0.1 == p.board.ratio}) ?? 0) {i in
            s.mutate{$0.board.ratio = Board.ratios[i].1}
        }
    }
    private var templates: some View {
        let b = p.board
        let indices = Board.styles.indices.filter {CollagePanel.templates(for:$0) == section}
        let tint = Theme(scheme).tint
        return VStack(spacing:4) {
            Ribbon(["常规","设计"],section == .regular ? 0:1) {i in section = i == 0 ? .regular:.design}
            Ribbon(indices.map{Board.styles[$0]},indices.firstIndex(of:b.style) ?? -1) {i in
                s.mutate{$0.board.style=indices[i]}
            }.id(section)
            HStack(spacing:0) {
                if section == .design {
                    Button { section = .canvas } label: {
                        HStack(spacing:4) {
                            Image(systemName:"slider.horizontal.3")
                            Text("调整画布")
                            Image(systemName:"chevron.right").font(.caption2)
                        }.font(.system(size:13,weight:.medium)).foregroundStyle(tint)
                            .fixedSize().padding(.horizontal,10).frame(height:34)
                            .background(tint.opacity(0.12),in:Capsule())
                    }.padding(.leading,10)
                }
                ratios
            }
            HStack(spacing:34) {
                Button("轮换顺序"){s.mutate{$0.board.order=Array(b.order.dropFirst())+Array(b.order.prefix(1))}}
                Button("倒序"){s.mutate{$0.board.order.reverse()}}
            }.font(.caption.bold()).frame(height:34)
        }
    }
    private var canvas: some View {
        let b = p.board
        return VStack(spacing:5) {
            HStack {
                Button { section = .design } label: {
                    HStack(spacing:3){Image(systemName:"chevron.left");Text("设计")}
                }.accessibilityLabel("返回设计模板")
                Spacer()
                Button("完成"){section = .design}
            }.font(.subheadline.bold()).padding(.horizontal,16).frame(height:36)
                .overlay(Text("调整画布").font(.subheadline.bold()))
            Ribbon(["浅色底","深色底"],b.dark ? 1:0) { i in s.mutate{$0.board.dark = i == 1} }
            ValueSlider(name:"间距",value:Binding(get:{Double(b.gap)},set:{v in s.mutate(fast:true){$0.board.gap=Int(v)}}),steps:0...45,reset:Double(Board().gap))
            ratios
        }
    }
    var body: some View {
        let b = p.board
        VStack(spacing:3) {
            if p.kind == .split {
                ratios
                Ribbon((2...9).map{"\($0) 张"},b.parts-2) {n in s.mutate{$0.board.parts = n+2}}
                Text("拖动取景框调整范围，按从左到右顺序导出。").font(.caption).foregroundStyle(.secondary)
                Button("取景框居中"){s.mutate{$0.board.offsetX=0.5;$0.board.offsetY=0.5}}.padding(8).font(.caption.bold())
            } else if section == .canvas { canvas }
            else { templates }
        }
    }
}
struct FilmPanel: View {
    @EnvironmentObject var s: Workspace
    let p: Project
    @State var section = 0
    @State var mini: [Int:CGImage] = [:]
    @Environment(\.colorScheme) var style
    var groups: [String] {["全部"]+Set(CyanCatalog.films.dropFirst().map(\.group)).sorted()}
    var visible: [CyanFilm] { CyanCatalog.films.filter{section == 0 || $0.id==0 || $0.group==groups[section]} }
    var body: some View {
        VStack(spacing:2) {
            HStack(spacing:0) {
                Ribbon(groups,section){section=$0}
                ParameterActions(parameter:.level(.main,0),name:"胶片强度")
            }
            ScrollViewReader { reader in
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(spacing:8) {
                        ForEach(visible) { film in
                            let active = p.edit.filmID == film.id
                            Button {s.mutate{$0.edit.filmID=film.id}} label: {
                                VStack(spacing:6) {
                                    ZStack {
                                        if let pic = mini[film.id] ?? s.original {
                                            Image(decorative:pic,scale:1).resizable().scaledToFill()
                                        } else {Color.secondary.opacity(0.15)}
                                    }.frame(width:72,height:72).clipShape(RoundedRectangle(cornerRadius:10))
                                        .overlay(RoundedRectangle(cornerRadius:10).stroke(Theme(style).tint,lineWidth:active ? 2.5:0))
                                    Text(film.name).font(.system(size:10,weight:active ? .bold:.regular))
                                        .lineLimit(2).multilineTextAlignment(.center).frame(width:82,height:24)
                                }
                            }.id(film.id)
                        }
                    }.padding(.horizontal,10)
                }.onAppear {reader.scrollTo(p.edit.filmID,anchor:.center)}
            }
            ValueSlider(name:"胶片强度",value:Binding(get:{Double(p.edit.grade.levels[0])},set:{ v in s.mutate(fast:true){$0.edit.grade.levels[0] = Int(v)} }),reset:80)
        }.task(id:s.original != nil) {
            guard let img = s.original else {return}
            let job = Task.detached(priority:.utility) {
                guard let small = try? PhotoOutput.scaled(img,maxEdge:190), let photo = try? CyanPhoto(image:small) else {return}
                for film in CyanCatalog.films {
                    if Task.isCancelled {return}
                    var e = CyanEdit(); e.filmID = film.id
                    if let result = try? photo.render(e) {await MainActor.run {mini[film.id]=result}}
                }
            }
            await withTaskCancellationHandler(operation:{await job.value},onCancel:{job.cancel()})
        }
    }
}
