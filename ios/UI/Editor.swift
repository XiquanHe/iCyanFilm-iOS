import SwiftUI

enum Tab: String, CaseIterable {
    case tone = "调色", portrait = "人像", mask = "蒙版", film = "胶片", crop = "构图", presets = "预设", layout = "拼图", strips = "拆图"
    var icon: String {
        switch self {
        case .tone: return "slider.horizontal.3"
        case .portrait: return "face.smiling"
        case .mask: return "circle.dashed"
        case .film: return "film"
        case .crop: return "crop.rotate"
        case .presets: return "bookmark"
        case .layout: return "square.grid.2x2"
        case .strips: return "rectangle.split.3x1"
        }
    }
}
struct Selection {
    var tab = Tab.tone
    var panel = "光影"
    private(set) var skinTarget = 11
    var key = 1 {
        didSet { if key == 11 || key == 118 {skinTarget = key} }
    }
    var channel = 0
    var brush = -1
    var erasing = false
    var painting = false
    var radius = 0.055
    var amount = 0.5
    enum PortraitLevel { case modules, tools, head, context }
    private(set) var portraitLevel = PortraitLevel.modules
    private var portraitPanel: String?
    private var contextReturn: String?
    private var brushChoices = [String:Int]()
    private struct Position {
        var lastGroup: String?
        var children = [String:String]()
        var parameters = [String:Int]()
        var curve = 0
    }
    private var positions = [Tab:Position]()
    var groups: [ToolGroup] {
        if tab == .portrait {return ToolIndex.portrait}
        if tab == .mask {return ToolIndex.local}
        return ToolIndex.tone
    }
    var group: ToolGroup {groups.first{$0.panels.contains(where:{$0.name == panel})} ?? groups[0]}
    var active: ToolPanel {group.panels.first{$0.name == panel} ?? group.panels[0]}
    var drawing: Bool { (tab == .mask && painting) || (tab == .portrait && brush >= 0) }
    var portraitTitle: String {
        switch portraitLevel {
        case .modules: return "人像"
        case .tools: return group.name
        case .head: return "头部"
        case .context: return panel
        }
    }
    var canStepBack: Bool { tab == .portrait && portraitLevel != .modules }
    private mutating func remember() {
        guard [.tone,.portrait,.mask].contains(tab) else {return}
        if tab == .portrait && portraitLevel == .modules {return}
        let name = group.name
        positions[tab,default:Position()].lastGroup = name
        if !active.contextual {
            let parent = active.isHead ? "头部":name
            positions[tab,default:Position()].children[parent] = panel
        }
        positions[tab,default:Position()].parameters[panel] = key
        if brush >= 0 {brushChoices[panel] = brush}
        if panel == "曲线" {positions[tab,default:Position()].curve = channel}
        if tab == .portrait {portraitPanel = panel}
    }
    private mutating func show(_ item: ToolPanel, key preferred: Int? = nil) {
        panel = item.name
        let id = preferred ?? positions[tab]?.parameters[panel] ?? -1
        key = item.keys.contains(id) ? id : (item.keys.first ?? 1)
        brush = -1
        if tab == .portrait {
            portraitLevel = item.contextual ? .context : (item.isHead ? .head:.tools)
            if let first = item.brushes.first {brush = brushChoices[panel] ?? first}
        }
        channel = panel == "曲线" ? (positions[tab]?.curve ?? 0) : 0
        painting = false
    }
    private func child(_ section: ToolGroup) -> ToolPanel {
        let saved = positions[tab]?.children[section.name]
        // Entering 身型 must keep the six branches visible, even after a
        // search jump directly to 小头 or a previous visit to 头部.
        let fallback = section.name == "身型" ? "躯干":section.panels[0].name
        return section.panels.first { $0.name == (saved ?? fallback) } ?? section.panels[0]
    }
    mutating func select(_ item: ToolPanel, key id: Int? = nil) {
        guard let section = groups.first(where:{$0.panels.contains(where:{$0.name == item.name})}) else {return}
        remember()
        if tab == .portrait && item.contextual {
            if !active.contextual || section.name != group.name || portraitLevel == .modules {
                contextReturn = canStepBack && section.name == group.name ? panel:child(section).name
            }
        }
        show(item,key:id)
    }
    mutating func choose(_ section: ToolGroup) {
        if tab != .portrait && section.name == group.name && !painting {return}
        select(child(section))
    }
    mutating func enterHead() {
        guard tab == .portrait else {return}
        let saved = positions[tab]?.children["头部"]
        select(ToolIndex.head.first{$0.name == saved} ?? ToolIndex.head[0])
    }
    mutating func jump(to parameter:Int) {
        guard let item = groups.flatMap(\.panels).first(where:{$0.keys.contains(parameter)}) else {return}
        select(item,key:parameter)
    }
    mutating func stepBack() {
        guard canStepBack else {return}
        remember()
        switch portraitLevel {
        case .modules: break
        case .tools: portraitLevel = .modules; brush = -1
        case .head: show(child(group))
        case .context:
            show(group.panels.first{$0.name == contextReturn} ?? child(group))
            contextReturn = nil
        }
    }
    mutating func resume() {
        if tab == .portrait {
            if portraitLevel == .modules {
                brush = -1
                painting = false
                // Avoid carrying the previous tab's selection into portrait.
                panel = portraitPanel ?? "躯干"
                key = positions[tab]?.parameters[panel] ?? active.keys.first ?? 1
                return
            }
            if let item = groups.flatMap(\.panels).first(where:{$0.name == portraitPanel}) {
                show(item); return
            }
        }
        let item = groups.first {$0.name == positions[tab]?.lastGroup} ?? groups[0]
        show(child(item))
    }
    mutating func switchTab(_ value: Tab) {
        guard value != tab else {return}
        if tab == .portrait && drawing {stepBack()}
        remember()
        tab = value
        resume()
    }
    var visibleKeys: [Int] {
        if tab == .portrait && panel == "校准双眼" {
            let first = key < 74 ? 71:74
            return Array(first..<(first+3))
        }
        if panel == "HSL" {let k = 32+(key-32)/3*3; return [k,k+1,k+2]}
        if panel == "分色" {
            if key >= 96 {return [96,97]}
            let k = 23+(key-23)/3*3; return [k,k+1,k+2]
        }
        return active.keys
    }
}

struct Editor: View {
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) var style
    let p: Project
    @Binding var settings: Bool
    @State var ui = Selection()
    @State private var collagePanel = CollagePanel.regular
    @State private var compare = false
    @State private var directory = false
    @State private var masks = false
    @State private var portraitPreset = false
    @State private var zoom = 1.0
    @State private var lastZoom = 1.0
    @State private var nudge = CGSize.zero
    @State private var origin = CGSize.zero
    @State private var floatAt = CGPoint(x:0.82,y:0.085)
    @State private var peopleAt = CGPoint(x:0.5,y:0.07)
    var theme: Theme {Theme(style)}
    var tabs: [Tab] {
        switch p.kind {
        case .photo: return [.tone,.portrait,.mask,.film,.crop,.presets]
        case .collage: return [.layout,.tone,.film,.presets]
        case .split: return [.strips,.tone,.film,.presets]
        }
    }
    func change(_ tab: Tab) {
        guard tab != ui.tab else {return}
        s.endComparison()
        s.previewSelection = false
        if tab == .presets {portraitPreset = ui.tab == .portrait}
        ui.switchTab(tab); zoom = 1; lastZoom = 1; nudge = .zero; origin = .zero
        s.showOverlay = false
        if tab != .mask {s.activeLayer = -1}
        if tab == .portrait { s.inspect() }
        if tab == .mask && s.activeLayer < 0, p.edit.layers.count > 0 {s.activeLayer = 0}
        s.request()
    }
    var backLabel: String {
        if s.isFinishing {return "返回"}
        if ui.tab == .layout && collagePanel == .canvas {return "返回设计"}
        return ui.canStepBack ? "返回上一级":"返回"
    }
    var bar: some View {
        HStack(spacing:1) {
            SymbolButton("chevron.left",backLabel){
                if s.isFinishing {s.finish(false)}
                else if ui.tab == .layout && collagePanel == .canvas {collagePanel = .design}
                else if ui.canStepBack {s.endComparison();ui.stepBack()}
                else {s.close()}
            }
            if s.isFinishing {
                Text("成片预览").font(.headline)
            } else {
                SymbolButton("arrow.uturn.backward","撤销"){s.undo()}.disabled(s.history.isEmpty)
                SymbolButton("arrow.uturn.forward","重做"){s.undo(true)}.disabled(s.redo.isEmpty)
            }
            Spacer()
            if !s.isFinishing {
                Image(systemName:"rectangle.lefthalf.inset.filled").font(.system(size:18)).frame(width:39,height:40)
                    .contentShape(Rectangle()).accessibilityLabel("按住查看原片")
                    .gesture(DragGesture(minimumDistance:0).onChanged{_ in compare=true}.onEnded{_ in compare=false})
            }
            SymbolButton("gearshape","设置"){settings=true}
            if !s.isFinishing {
                Button {s.finish(true)} label:{
                    Label("导出",systemImage:"square.and.arrow.up").font(.system(size:14,weight:.semibold))
                        .padding(.horizontal,14).frame(height:35)
                        .background(theme.tint,in:Capsule()).foregroundStyle(theme.ink)
                }.disabled(s.preview == nil)
            }
        }.padding(.horizontal,10).frame(height:49)
    }
    private var preview: some View {
        GeometryReader { box in
            ZStack {
                theme.panel
                if let img = compare ? s.original : (s.comparison?.image ?? s.preview) {
                    let scale = min(box.size.width/CGFloat(img.width),box.size.height/CGFloat(img.height))
                    let size = CGSize(width:CGFloat(img.width)*scale,height:CGFloat(img.height)*scale)
                    ZStack {
                        Image(decorative:img,scale:1).resizable().interpolation(.high)
                        if !compare && !s.isFinishing {
                            PhotoOverlay(p:p,ui:$ui)
                        } else if s.isFinishing && !p.frame.stamp.isEmpty {
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { v in
                                s.mutate(fast:true) {
                                    $0.frame.x = max(0,min(1,v.location.x/size.width))
                                    $0.frame.y = max(0,min(1,v.location.y/size.height))
                                }
                            })
                        }
                    }.frame(width:size.width,height:size.height)
                        .scaleEffect(activeZoom ? zoom:1).offset(activeZoom ? nudge:.zero)
                        .simultaneousGesture(MagnificationGesture().onChanged { v in
                            if activeZoom {zoom = min(6,max(1,v*lastZoom))}
                        }.onEnded { _ in lastZoom = zoom; if zoom <= 1 {nudge = .zero;origin = .zero} })
                        .simultaneousGesture(DragGesture().onChanged { v in
                            guard activeZoom && zoom > 1 else {return}
                            let maxX = size.width*(zoom-1)/2, maxY = size.height*(zoom-1)/2
                            nudge = CGSize(width:min(maxX,max(-maxX,origin.width+v.translation.width)),
                                           height:min(maxY,max(-maxY,origin.height+v.translation.height)))
                        }.onEnded {_ in origin = nudge})
                        .onTapGesture(count:2) {if activeZoom {zoom = zoom > 1 ? 1:2;lastZoom = zoom;nudge = .zero;origin = .zero}}
                } else { ProgressView() }
                if !s.isFinishing && !compare { floating(box.size) }
            }.frame(width:box.size.width,height:box.size.height).coordinateSpace(name:"photoArea").clipped()
        }
    }
    private var tabBar: some View {
        HStack(spacing:1) {
            ForEach(tabs,id:\.self) { tab in
                Button {change(tab)} label: {
                    VStack(spacing:5) {
                        Image(systemName:tab.icon).font(.system(size:18)).frame(height:21)
                        Text(tab.rawValue).font(.system(size:11,weight:.medium))
                    }.frame(maxWidth:.infinity,minHeight:54).contentShape(Rectangle())
                        .foregroundStyle(tab == ui.tab ? theme.tint:Color.secondary)
                }
            }
        }.padding(.horizontal,4)
    }
    var body: some View {
        GeometryReader { box in
            let wide = StudioLayout.isWide(box.size)
            let layout = wide ? AnyLayout(HStackLayout(spacing:0)) : AnyLayout(VStackLayout(spacing:0))
            let toolsWidth = wide ? max(280,min(420,box.size.width * 0.43)) : box.size.width
            let grading = [Tab.tone,.portrait,.mask].contains(ui.tab)
            let height:CGFloat = grading ? 144 : 187
            let panelHeight = wide && grading && ui.panel == "曲线" ? max(height,min(340,box.size.height - 118)) : height
            let portraitHeight:CGFloat = s.isFinishing ? 219 : panelHeight + 59
            VStack(spacing:0) {
                if !wide {bar}
                layout {
                    preview
                    VStack(spacing:0) {
                        if wide {
                            bar
                            Divider()
                        }
                        let available = wide ? max(1,box.size.height-50) : portraitHeight
                        let scroll = available < portraitHeight
                        ScrollView(scroll ? .vertical : [],showsIndicators:scroll) {
                            VStack(spacing:0) {
                                if s.isFinishing {FinishPanel(p:p)}
                                else {
                                    panel.frame(height:panelHeight).padding(.vertical,2)
                                    Divider()
                                    tabBar
                                }
                            }.frame(minHeight:available,alignment:.center)
                        }
                        .scrollDismissesKeyboard(.interactively)
                        .frame(height:available)
                    }
                    .frame(width:toolsWidth)
                    .overlay(alignment:.leading) {if wide {Divider()}}
                }
            }
        }
        .onAppear {
            if p.kind != .photo {ui.switchTab(tabs[0])}
            if p.kind == .collage {collagePanel = .templates(for:p.board.style)}
        }
        .onChange(of:p.board.style) {style in
            if p.kind == .collage && collagePanel != .canvas {collagePanel = .templates(for:style)}
        }
        .onChange(of:ui.panel) { _ in
            s.endComparison()
            if s.previewSelection {s.previewSelection=false; s.request()}
        }
        .onChange(of:s.activePerson) {_ in s.endComparison()}
        .onChange(of:ui.portraitLevel) {_ in s.endComparison()}
        .onChange(of:s.activeLayer) {_ in s.endComparison()}
        .onChange(of:s.showOverlay) {_ in s.endComparison()}
        .onChange(of:s.previewSelection) {_ in s.endComparison()}
        .onChange(of:directory || masks || settings) {opened in if opened {s.endComparison()}}
        .sheet(isPresented:$directory){ ToolDrawer(ui:$ui,p:p) }
        .sheet(isPresented:$masks){ Layers(p:p,ui:$ui) }
    }
    var activeZoom: Bool { !s.isFinishing && !ui.drawing && ui.tab != .strips }
    @ViewBuilder func floating(_ size: CGSize) -> some View {
        if ui.tab == .mask {
            HStack(spacing:12) {
                Button {masks = true} label: {
                    Label(s.activeLayer < 0 ? "新建蒙版":"蒙版 \(s.activeLayer+1)",systemImage:s.activeLayer < 0 ? "plus":"square.3.layers.3d")
                }
                if p.edit.layers.indices.contains(s.activeLayer) {
                    Button {s.mutate {$0.edit.layers[s.activeLayer].enabled.toggle()}} label: {
                        Image(systemName:p.edit.layers[s.activeLayer].enabled ? "eye":"eye.slash")
                    }
                    Button {s.showOverlay.toggle();s.request()} label: {Image(systemName:s.showOverlay ? "circle.fill":"circle.dotted")}
                        .foregroundStyle(s.showOverlay ? Color.red:Color.primary)
                }
            }.font(.system(size:13,weight:.medium)).padding(.horizontal,13).frame(height:38).background(.thinMaterial,in:Capsule())
                .position(x:max(83,min(size.width-83,size.width*floatAt.x)),y:max(22,min(size.height-22,size.height*floatAt.y)))
                .simultaneousGesture(DragGesture(minimumDistance:6,coordinateSpace:.named("photoArea")).onChanged {v in
                    floatAt = CGPoint(x:v.location.x/size.width,y:v.location.y/size.height)
                })
        }
        if (ui.tab == .portrait && ui.brush < 0) || (ui.tab == .presets && portraitPreset) {
            if s.faces.isEmpty {
                VStack {
                    Text(s.analyzing ? "正在识别人像" : "未识别到人像，可用手动精修")
                        .font(.caption).padding(10).background(.thinMaterial,in:Capsule()).padding(.top,9)
                    Spacer()
                }.allowsHitTesting(false)
            } else if s.faces.count > 1 {
                peopleSwitch(size)
            }
        }
        if ui.drawing {
            VStack {Spacer()
                Button("完成涂抹"){
                    ui.painting=false;s.showOverlay=false
                    if ui.tab == .portrait {ui.stepBack()}
                    s.request()
                }.padding(9).font(.caption.bold()).background(.regularMaterial,in:Capsule()).padding(8)
            }
        }
    }
    private func peopleSwitch(_ size:CGSize) -> some View {
        let halfWidth = min(size.width/2,CGFloat(s.faces.count*42+57)/2)
        return HStack(spacing:1) {
            Image(systemName:"person.2").font(.caption).frame(width:30)
            ForEach(s.faces.indices,id:\.self) { index in
                let selected = index == s.activePerson
                let grade = index == 0 ? p.edit.grade : p.edit.people[index] ?? CyanGrade()
                let edited = ToolIndex.portraitIDs.contains {grade.levels[$0] != 0}
                Button {
                    s.endComparison()
                    s.activePerson = index
                } label: {
                    Text(String(index+1)).font(.subheadline.bold()).frame(width:38,height:34)
                        .foregroundStyle(selected ? theme.ink : Color.primary)
                        .background(selected ? theme.tint:.clear,in:Capsule())
                        .overlay(alignment:.topTrailing) {
                            if edited {Circle().fill(selected ? theme.ink:theme.tint).frame(width:4,height:4).padding(5)}
                        }.contentShape(Rectangle())
                }.accessibilityLabel("人物 \(index+1)").accessibilityAddTraits(selected ? .isSelected:[])
                    .accessibilityValue(edited ? "已调整":"")
            }
        }.padding(4).background(.thinMaterial,in:Capsule())
            .position(x:max(halfWidth,min(size.width-halfWidth,size.width*peopleAt.x)),
                      y:max(24,min(size.height-24,size.height*peopleAt.y)))
            .simultaneousGesture(DragGesture(minimumDistance:6,coordinateSpace:.named("photoArea")).onChanged {v in
                peopleAt = CGPoint(x:v.location.x/max(1,size.width),y:v.location.y/max(1,size.height))
            })
    }
    @ViewBuilder var panel: some View {
        switch ui.tab {
        case .tone,.portrait,.mask:
            if ui.tab == .mask && !p.edit.layers.indices.contains(s.activeLayer) {
                Button {masks=true} label: {
                    Label("选择局部范围",systemImage:"plus.circle").padding(16).background(theme.panel,in:Capsule())
                }
            } else {GradePanel(ui:$ui,p:p,open:{directory=true})}
        case .crop: CropPanel(p:p)
        case .presets: PresetPanel(portrait:$portraitPreset)
        case .film: FilmPanel(p:p)
        case .layout,.strips: LayoutPanel(p:p,section:$collagePanel)
        }
    }
}
