import SwiftUI

extension Selection {
    func target(_ p: Project, _ s: Workspace) -> GradeTarget {
        if tab == .mask && p.edit.layers.indices.contains(s.activeLayer) {return .layer(p.edit.layers[s.activeLayer].id)}
        if tab == .portrait && s.activePerson > 0 {return .person(s.activePerson)}
        return .main
    }
    func grade(_ p: Project, _ s: Workspace) -> CyanGrade {
        if tab == .mask && p.edit.layers.indices.contains(s.activeLayer) {return p.edit.layers[s.activeLayer].grade}
        if tab == .portrait && s.activePerson > 0 {return p.edit.people[s.activePerson] ?? CyanGrade()}
        return p.edit.grade
    }
    func edit(_ s: Workspace, fast: Bool = false, _ body:(inout CyanGrade)->Void) {
        s.mutate(fast:fast) { p in
            if tab == .mask {
                if p.edit.layers.indices.contains(s.activeLayer) {body(&p.edit.layers[s.activeLayer].grade)}
            } else if tab == .portrait && s.activePerson > 0 {
                body(&p.edit.people[s.activePerson,default:CyanGrade()])
            } else {body(&p.edit.grade)}
        }
    }
}

/// Occupies the trailing end of a tool row. GestureState also resets after a
/// cancelled drag, so a system interruption cannot leave the eye held down.
struct ParameterActions: View {
    let parameter: EditParameter
    let name: String
    let groupTitle: String
    let clearGroup: (() -> Void)?
    @EnvironmentObject private var s: Workspace
    @Environment(\.colorScheme) private var style
    @GestureState private var held = false

    init(parameter: EditParameter, name: String, groupTitle: String = "", clearGroup: (() -> Void)? = nil) {
        self.parameter = parameter
        self.name = name
        self.groupTitle = groupTitle
        self.clearGroup = clearGroup
    }

    private var comparing: Bool {s.comparison?.parameter == parameter}
    private var compare: some View {
        let available = s.canAdjust(parameter,comparing:true)
        return Image(systemName:comparing ? "eye.slash":"eye")
            .foregroundStyle(comparing ? Theme(style).tint:Color.primary)
            .frame(width:40,height:34).contentShape(Rectangle())
            .opacity(available ? 1:0.3)
            .gesture(DragGesture(minimumDistance:0).updating($held) { value, state, _ in
                state = CGRect(x:0,y:0,width:40,height:34).contains(value.location)
            })
            .onChange(of:held) {down in
                if down {s.beginComparison(parameter)}
                else {s.endComparison(parameter)}
            }
            .accessibilityLabel("按住对比" + name)
            .accessibilityValue(comparing ? "已暂时关闭":"")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                if comparing {s.endComparison(parameter)} else {s.beginComparison(parameter)}
            }
            .disabled(!available)
    }
    private var reset: some View {
        let available = s.canAdjust(parameter,comparing:false)
        return Button {s.reset(parameter)} label: {
            Image(systemName:"arrow.counterclockwise")
                .frame(width:40,height:34).contentShape(Rectangle())
        }.foregroundStyle(Theme(style).tint)
            .accessibilityLabel("重置" + name)
            .disabled(!available)
    }
    var body: some View {
        HStack(spacing:0) {
            Divider().frame(height:16)
            compare
            if let clearGroup {
                reset.contextMenu {
                    Button("重置整组 · " + groupTitle,action:clearGroup)
                }
            } else {reset}
        }
        .fixedSize()
        .font(.system(size:15,weight:.medium))
        .buttonStyle(.plain)
        .onChange(of:parameter) {_ in s.endComparison()}
        .onDisappear {s.endComparison(parameter)}
    }
}

struct ToolDrawer: View {
    @Binding var ui: Selection
    let p: Project
    @State var search = ""
    @EnvironmentObject var s: Workspace
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var style
    @FocusState private var searching: Bool

    private var query: String {search.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var matches: [ToolMatch] {ui.search(query)}
    var body: some View {
        let grade = ui.grade(p,s), theme = Theme(style)
        VStack(spacing:10) {
            HStack(spacing:10) {
                HStack {
                    Image(systemName:"magnifyingglass")
                    TextField("搜索"+ui.tab.rawValue+"工具或参数",text:$search).textFieldStyle(.plain).focused($searching)
                    if !search.isEmpty {
                        Button {search=""} label:{ Image(systemName:"xmark.circle.fill") }.accessibilityLabel("清空")
                    }
                }.padding(12).background(theme.panel,in:RoundedRectangle(cornerRadius:12))
                Button("取消"){dismiss()}.foregroundStyle(theme.tint)
            }
            ScrollView {
                if query.isEmpty {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:80),spacing:8)],spacing:8) {
                        ForEach(ui.groups) {group in
                            Button {ui.choose(group);dismiss()} label:{
                                VStack(spacing:7) {
                                    Image(systemName:group.symbol).font(.system(size:16))
                                    Text(group.name).font(.subheadline).lineLimit(1)
                                }.frame(maxWidth:.infinity,minHeight:62)
                                    .foregroundStyle(isActive(group) ? theme.tint:.primary)
                                    .background(isActive(group) ? theme.tint.opacity(0.14):theme.panel,in:RoundedRectangle(cornerRadius:10))
                                    .overlay(alignment:.topTrailing) {
                                        if group.panels.contains(where:{$0.changed(in:grade,strokes:p.edit.brushes)}) {
                                            Circle().fill(theme.tint).frame(width:5,height:5).padding(7)
                                        }
                                    }
                            }
                        }
                    }.padding(.vertical,6)
                } else if matches.isEmpty {
                    Text("没有找到相关工具").foregroundStyle(.secondary).padding(.top,25)
                } else {
                    LazyVStack(spacing:0) {
                        ForEach(matches) { hit in
                            Button {
                                ui.select(hit)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(hit.title).font(.subheadline)
                                    if hit.changed(in:grade,strokes:p.edit.brushes) {
                                        Circle().fill(theme.tint).frame(width:5,height:5)
                                    }
                                    Spacer()
                                    Text(hit.context).font(.caption).foregroundStyle(.secondary)
                                    Image(systemName:"chevron.right").font(.caption2).foregroundStyle(.secondary)
                                }.frame(minHeight:44).contentShape(Rectangle())
                            }
                            Divider()
                        }
                    }
                }
            }.scrollDismissesKeyboard(.interactively)
        }.buttonStyle(.plain).padding(17).background(theme.paper)
        .onAppear {searching=true}
        #if os(macOS)
        .frame(width:430,height:560)
        #else
        .presentationDetents([.medium,.large])
        #endif
    }
    private func isActive(_ section:ToolGroup) -> Bool {
        (ui.tab != .portrait || ui.canStepBack) && ui.group.id == section.id
    }
}

struct ToolMatch: Identifiable {
    let item: ToolPanel
    let key: Int?
    let title: String
    let context: String
    var brush: Int?
    var id: String {item.name + String(key ?? -1) + "/" + String(brush ?? -1)}
    func changed(in grade:CyanGrade,strokes:[CyanBrush]) -> Bool {
        if let key {return grade.levels[key] != 0}
        if let brush {return strokes.contains {$0.kind == brush}}
        return item.changed(in:grade,strokes:strokes)
    }
}
extension Selection {
    mutating func select(_ hit:ToolMatch) {
        select(hit.item,key:hit.key)
        if let kind = hit.brush, hit.item.brushes.contains(kind) {brush=kind}
    }
    func search(_ text:String) -> [ToolMatch] {
        guard !text.isEmpty else { return [] }
        var exact: [ToolMatch] = [], hits: [ToolMatch] = []
        func add(_ hit:ToolMatch) {
            if hit.title == text {exact.append(hit)} else {hits.append(hit)}
        }
        for group in groups {
            for item in group.panels {
                let parent = group.name + (item.isHead ? " · 头部":"")
                let path = group.name == item.name ? item.name : parent+" · "+item.name
                let matchingPanel = path.localizedCaseInsensitiveContains(text)
                if matchingPanel && !item.keys.contains(where:{ CyanCatalog.controls[$0]?.name == item.name }) {
                    add(ToolMatch(item:item,key:nil,title:item.name,context:item.name == group.name ? "" : parent))
                }
                for key in item.keys {
                    guard let control = CyanCatalog.controls[key] else {continue}
                    let terms = [control.name,ToolIndex.aliases[key] ?? ""] + control.choices
                    guard matchingPanel || terms.contains(where:{$0.localizedCaseInsensitiveContains(text)}) else {continue}
                    add(ToolMatch(item:item,key:key,title:control.name,context:path))
                }
                for kind in item.brushes {
                    let title = ToolIndex.brushNames[kind]
                    if matchingPanel || title.localizedCaseInsensitiveContains(text) {
                        add(ToolMatch(item:item,key:nil,title:title,context:path,brush:kind))
                    }
                }
            }
        }
        return exact + hits
    }
}

extension CyanGrade {
    // Both sliders use the same mode. A tap can initialize one slider only
    // while neither has a value, including when selecting Natural (index 0).
    mutating func smoothingMode(_ mode: Int, target: Int) {
        levels[127] = mode
        if levels[11] == 0 && levels[118] == 0 {levels[target] = 50}
    }
}

struct GradePanel: View {
    @Binding var ui: Selection
    let p: Project
    var open: ()->Void
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) var style
    var grade: CyanGrade { ui.grade(p,s) }
    func set(_ key: Int,_ value: Int,fast:Bool = false) {
        if key == 111 {s.previewSelection = value>0; s.request(); return}
        if key == 127 {
            guard hasPerson else {return}
            let target = hasFace ? ui.skinTarget : 118
            ui.edit(s) {$0.smoothingMode(value,target:target)}
            ui.key = target
            return
        }
        ui.edit(s,fast:fast) { g in
            g.levels[key] = value
            if value != 0 {
                if let match = [56:57,58:59,184:185][key], g.levels[match] == 0 {g.levels[match] = 50}
                if (112...114).contains(key) {g.levels[77] = 5}
            }
        }
    }
    private var hasFace: Bool {s.faceIndices.contains(s.activePerson)}
    private var hasPerson: Bool {s.faces.indices.contains(s.activePerson)}
    private var bodyOnly: Bool {hasPerson && !hasFace}
    private func open(_ item:ToolPanel) {
        ui.select(item,key:item.name == "磨皮" && bodyOnly ? 118:nil)
    }
    private var theme: Theme { Theme(style) }
    private var specialPair: Bool { ui.panel == "光型" || ui.panel == "美瞳" }
    private var extraRow: Bool {
        ui.drawing || ui.group.panels.count > 1 || ["HSL","分色","曲线"].contains(ui.panel)
    }
    private func changed(_ item:ToolPanel) -> Bool {
        item.changed(in:grade,strokes:p.edit.brushes)
    }
    private func actions(_ key:Int) -> some View {
        let item = ui.active
        let target = ui.target(p,s)
        let parameter:EditParameter = key == 111 ? .rangePreview : .level(target,key)
        let name = CyanCatalog.controls[key]?.name ?? item.name
        return ParameterActions(parameter:parameter,name:name,groupTitle:item.name) {
            s.endComparison()
            s.previewSelection = false
            ui.edit(s) { g in for key in item.keys {g.levels[key] = 0} }
            s.request()
        }
    }
    private var searchButton: some View {
        Button(action:open) {
            Image(systemName:"magnifyingglass").font(.system(size:15,weight:.medium))
                .frame(width:41,height:36).contentShape(Rectangle())
        }.accessibilityLabel("搜索工具")
    }
    private var sections: some View {
        let sections = ui.groups
        return HStack(spacing:0) {
            ToolStrip(labels:sections.map(\.name), selected:sections.firstIndex{$0.id == ui.group.id} ?? 0,
                      level:.section, marked:sections.map{$0.panels.contains(where:changed)}) {
                ui.choose(sections[$0])
            }.id(ui.tab)
            Divider().frame(height:16)
            searchButton
        }.frame(height:extraRow ? 36:40)
    }

    private var portraitModules: some View {
        let shortcuts = ToolIndex.quickPortrait
        let names = shortcuts.map { key in
            key == 11 ? "磨皮" : key == 129 ? "祛痘" : (CyanCatalog.controls[key]?.name ?? "")
        }
        return VStack(spacing:1) {
            HStack(spacing:0) {
                Text("人像").font(.subheadline.bold()).padding(.leading,15)
                Spacer()
                searchButton
            }.frame(height:36)
            GeometryReader {box in
                let unit = max(47,min(70,floor((box.size.width-52)/CGFloat(ui.groups.count))))
                ScrollView(.horizontal,showsIndicators:false) {
                    HStack(spacing:2) {
                        ForEach(ui.groups) {section in
                            let edited = section.panels.contains(where:changed)
                            Button {
                                ui.choose(section)
                                if ui.panel == "磨皮" && bodyOnly {ui.key = 118}
                            } label: {
                                VStack(spacing:7) {
                                    Image(systemName:section.symbol).font(.system(size:20,weight:.medium))
                                        .foregroundStyle(theme.tint).frame(height:23)
                                    Text(section.name).font(.system(size:13,weight:.medium)).fixedSize()
                                }.frame(width:unit + (section.name.count > 2 ? 14:0),height:64)
                                    .overlay(alignment:.topTrailing) {
                                        if edited {Circle().fill(theme.tint).frame(width:5,height:5).padding(4)}
                                    }.contentShape(Rectangle())
                            }.accessibilityValue(edited ? "已调整":"")
                        }
                    }.padding(.horizontal,6).frame(minWidth:box.size.width)
                }
            }.frame(height:66)
            HStack(spacing:0) {
                Text("常用").font(.caption).foregroundStyle(.secondary).padding(.leading,15).padding(.trailing,6)
                ToolStrip(labels:names,selected:-1,level:.parameter,marked:shortcuts.map{
                    grade.levels[$0] != 0 || ($0 == 11 && grade.levels[118] != 0)
                }) {
                    let shortcut = shortcuts[$0]
                    ui.jump(to:shortcut == 11 && bodyOnly ? 118:shortcut)
                }
            }.frame(height:36)
        }
    }
    private var portraitHeader: some View {
        HStack(spacing:0) {
            Button {s.endComparison();ui.stepBack()} label: {
                HStack(spacing:4) {
                    Image(systemName:"chevron.left").font(.system(size:14,weight:.semibold))
                    Text(ui.portraitTitle).font(.system(size:14,weight:.semibold)).fixedSize()
                }.padding(.horizontal,12).frame(height:36).contentShape(Rectangle())
            }.accessibilityLabel(ui.portraitLevel == .tools ? "返回人像":"返回"+ui.group.name)
            if ui.drawing {
                portraitSiblings
            } else {
                Spacer(minLength:0)
                if ui.portraitLevel == .tools, let helper = ui.group.panels.first(where:{$0.contextual}) {
                    Button {ui.select(helper)} label: {
                        HStack(spacing:4) {
                            Image(systemName:helper.name == "校准双眼" ? "scope":"slider.horizontal.3")
                            Text(helper.name)
                            if changed(helper) {Circle().fill(theme.tint).frame(width:4,height:4)}
                        }.font(.system(size:12,weight:.medium)).fixedSize().foregroundStyle(theme.tint)
                            .padding(.horizontal,9).frame(height:29).background(theme.tint.opacity(0.11),in:Capsule())
                            .frame(height:36)
                    }
                }
            }
            searchButton
        }.frame(height:36)
    }
    private var portraitSiblings: some View {
        let head = ui.portraitLevel == .head
        let showLink = !head && ui.group.name == "身型"
        let siblings = head ? ToolIndex.head : ui.group.panels.filter{!$0.contextual && !$0.isHead}
        let labels = (showLink ? ["头部 ›"] : []) + siblings.map(\.name)
        let marked = (showLink ? [ToolIndex.head.contains(where:changed)] : []) + siblings.map(changed)
        let selected = (siblings.firstIndex{$0.name == ui.panel} ?? 0) + (showLink ? 1:0)
        return ToolStrip(labels:labels,selected:selected,level:.child,marked:marked) { index in
            if showLink && index == 0 {ui.enterHead()}
            else {open(siblings[index - (showLink ? 1:0)])}
        }.id(ui.portraitTitle)
    }
    @ViewBuilder private var portraitControls: some View {
        if ui.portraitLevel == .modules {
            portraitModules
        } else {
            portraitHeader
            if ui.drawing {
                Brushes(ui:$ui)
            } else {
                if ui.panel == "校准双眼" {
                    ToolStrip(labels:["左眼","右眼"],selected:(ui.key-71)/3,level:.child,
                              marked:[71,74].map{start in (start..<(start+3)).contains {grade.levels[$0] != 0}}) {
                        ui.key = 71 + 3*$0 + (ui.key-71)%3
                    }
                } else if ui.panel == "身型辅助" {
                    Text("背景保护限制边缘变形，影响宽度调整肢体周围的范围。")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(height:34).padding(.horizontal,12)
                } else {
                    portraitSiblings
                }
                if ui.panel == "磨皮" && [11,118,127].contains(ui.key) && (!hasPerson || (ui.key == 11 && !hasFace)) {
                    parameters
                    Text(s.analyzing ? "正在识别人像…" : (bodyOnly ? "未识别到脸，请选择身体磨皮":"未识别到可调整的人物"))
                        .font(.caption).foregroundStyle(.secondary).frame(height:35)
                } else if specialPair {
                    let mode = ui.panel == "光型" ? 184:58
                    HStack(spacing:0) {choices(mode); actions(mode)}
                    HStack(spacing:0) {control(mode+1); actions(mode+1)}
                } else {
                    parameters
                    control(ui.key)
                }
            }
        }
    }

    @ViewBuilder private var childRow: some View {
        let children = ui.group.panels
        if children.count > 1 {
            ToolStrip(labels:children.map(\.name), selected:children.firstIndex{$0.name == ui.panel} ?? 0,
                      level:.child, marked:children.map(changed)) {
                ui.select(children[$0])
            }.id(ui.group.name)
        } else if ui.panel == "HSL" {
            let hues: [Color] = [.red,.orange,.yellow,.green,.cyan,.blue,.purple,.pink]
            let names = ["红","橙","黄","绿","青","蓝","紫","洋红"]
            let selected = (ui.key-32)/3
            GeometryReader { box in
                ScrollViewReader { reader in
                    ScrollView(.horizontal,showsIndicators:false) {
                        HStack(spacing:0) {
                            ForEach(hues.indices,id:\.self) { n in
                                Button {ui.key = 32+n*3+(ui.key-32)%3} label: {
                                    Circle().fill(hues[n]).frame(width:18,height:18).padding(3)
                                        .overlay(Circle().stroke(Color.primary,lineWidth:selected == n ? 1.5:0))
                                        .frame(width:max(39,(box.size.width-20)/8),height:34).contentShape(Rectangle())
                                }.id(n).accessibilityLabel(names[n]).accessibilityAddTraits(selected == n ? .isSelected:[])
                            }
                        }.padding(.horizontal,10)
                    }.onAppear {reader.scrollTo(selected,anchor:.center)}
                    .onChange(of:selected) {n in reader.scrollTo(n,anchor:.center)}
                }
            }.frame(height:34)
        } else if ui.panel == "分色" {
            ToolStrip(labels:["阴影","中间灰","高光","混合"], selected:ui.key>=96 ? 3:(ui.key-23)/3, level:.child) { index in
                if index == 3 {ui.key = 96}
                else {ui.key = 23+index*3+(ui.key < 96 ? (ui.key-23)%3 : 0)}
            }
        }
    }
    private var curve: some View {
        VStack(spacing:0) {
            HStack(spacing:0) {
                ToolStrip(labels:["RGB","红","绿","蓝","亮度"], selected:ui.channel, level:.parameter) { ui.channel=$0 }
                ParameterActions(parameter:.curve(ui.target(p,s),ui.channel),
                                 name:["RGB","红","绿","蓝","亮度"][ui.channel]+"曲线")
            }
            ToneCurve(points:Binding(get:{grade.curves[ui.channel]},set:{ value in
                let channel = ui.channel
                ui.edit(s,fast:true){$0.curves[channel] = value}
            }), channel:ui.channel).padding(.horizontal,23).padding(.vertical,5).id(ui.channel)
        }
    }
    private func choices(_ key: Int) -> some View {
        let values = CyanCatalog.controls[key]?.choices ?? []
        let at = key == 111 ? (s.previewSelection ? 1:0) : grade.levels[key]
        return ToolStrip(labels:values, selected:at, level:.child) {set(key,$0)}.id(key)
    }
    @ViewBuilder private func control(_ key:Int) -> some View {
        if let tool = CyanCatalog.controls[key] {
            if tool.choices.isEmpty {
                let offset = [8,9,15].contains(key) && ((p.edit.filmID != 0 && ui.tab == .tone) || grade.levels[key] < 0)
                ValueSlider(name:tool.name,value:Binding(get:{Double(grade.levels[key])},set:{set(key,Int($0),fast:true)}),
                            steps:Double(offset ? -100:tool.min)...Double(tool.max),compact:specialPair).id(key)
            } else { choices(key) }
        }
    }
    private var parameters: some View {
        let keys = ui.visibleKeys
        let labels = keys.map { key in
            if ui.panel == "HSL" {return ["色相","饱和度","明度"][(key-32)%3]}
            if ui.panel == "分色" && key < 96 {return ["色相","强度","明度"][(key-23)%3]}
            return CyanCatalog.controls[key]?.name ?? ""
        }
        return HStack(spacing:0) {
            ToolStrip(labels:labels, selected:keys.firstIndex(of:ui.key) ?? 0,
                      level:.parameter, marked:keys.map{grade.levels[$0] != 0}) {
                ui.key=keys[$0]
            }.id(keys.first)
            actions(ui.key)
        }
    }
    var body: some View {
        VStack(spacing:0) {
            if ui.tab == .portrait {portraitControls}
            else {
                sections
                if ui.drawing { Brushes(ui:$ui) }
                else if ui.panel == "曲线" {curve}
                else {
                    if !extraRow { Spacer(minLength:0) }
                    childRow
                    parameters
                    Spacer(minLength:0)
                    control(ui.key)
                    if !extraRow { Spacer(minLength:0) }
                }
            }
        }.buttonStyle(.plain)
        .onChange(of:bodyOnly) {onlyBody in
            if onlyBody && ui.panel == "磨皮" && ui.key == 11 {ui.key = 118}
        }
    }
}

// Each row owns its own horizontal scroll view. Its identity changes only when
// the parent changes, so dragging a slider never rewinds the tool list.
private struct ToolStrip: View {
    enum Level { case section, child, parameter }
    let labels: [String]
    let selected: Int
    let level: Level
    var marked: [Bool] = []
    let choose: (Int)->Void
    @Environment(\.colorScheme) private var style
    private var theme: Theme {Theme(style)}
    private func item(_ index:Int) -> some View {
        let active = index == selected
        let edited = marked.indices.contains(index) && marked[index]
        return Button {choose(index)} label: {
            Text(labels[index])
                .font(.system(size:level == .section ? 14:13,weight:active ? .semibold:.regular))
                .lineLimit(1).fixedSize().foregroundStyle(active ? theme.tint : Color.primary.opacity(level == .section ? 0.89:0.73))
                .padding(.horizontal,10).frame(minWidth:44,minHeight:27)
                .background(active && level == .parameter ? theme.tint.opacity(0.13):.clear,in:Capsule())
                .overlay(alignment:.topTrailing) {
                    if edited {Circle().fill(theme.tint).frame(width:4,height:4).padding(.top,4).padding(.trailing,4)}
                }
                .frame(height:level == .section ? 36:34)
                .overlay(alignment:.bottom) {
                    if active && level == .section { Capsule().fill(theme.tint).frame(width:17,height:2.5).padding(.bottom,1) }
                }.contentShape(Rectangle())
        }.accessibilityAddTraits(active ? .isSelected:[])
            .accessibilityValue(edited ? "已调整":"")
    }
    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:2) {
                    ForEach(labels.indices,id:\.self){ index in item(index).id(index) }
                }.padding(.horizontal,7)
            }
            .onAppear {if labels.indices.contains(selected) {reader.scrollTo(selected,anchor:.center)}}
            .onChange(of:selected) {i in
                guard labels.indices.contains(i) else {return}
                withAnimation(.easeOut(duration:0.18)) {reader.scrollTo(i,anchor:.center)}
            }
        }
        .frame(height:level == .section ? 36:34)
        .background(level == .child ? theme.panel.opacity(0.72):.clear)
    }
}
struct ValueSlider: View {
    let name: String
    @Binding var value: Double
    var steps: ClosedRange<Double> = 0...100
    var reset = 0.0
    var rowHeight: CGFloat = 39
    var compact = false
    var body: some View {
        HStack(spacing:compact ? 5:12) {
            Text(name).font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.82)
                .frame(minWidth:compact ? 48:56,alignment:.leading)
            Slider(value:$value,in:steps,step:1)
            Button("\(Int(value.rounded()))"){value=min(steps.upperBound,max(reset,steps.lowerBound))}
                .font(.system(size:13,weight:.medium,design:.monospaced)).frame(minWidth:36,minHeight:33)
        }.frame(height:rowHeight).padding(.horizontal,compact ? 7:17)
    }
}
struct ToneCurve: View {
    @Binding var points: [CGPoint]
    let channel: Int
    @State var touched: Int?
    var body: some View {
        GeometryReader { box in
            let w = max(1,box.size.width), h = max(1,box.size.height)
            let tint: Color = [Color.primary,.red,.green,.blue,.gray][channel]
            Canvas { ctx, _ in
                var grid = Path()
                for i in 0...4 {
                    let v = CGFloat(i)/4
                    grid.move(to:CGPoint(x:w*v,y:0)); grid.addLine(to:CGPoint(x:w*v,y:h))
                    grid.move(to:CGPoint(x:0,y:h*v)); grid.addLine(to:CGPoint(x:w,y:h*v))
                }
                grid.move(to:CGPoint(x:0,y:h)); grid.addLine(to:CGPoint(x:w,y:0))
                ctx.stroke(grid,with:.color(.secondary.opacity(0.28)),lineWidth:0.7)
                var line = Path()
                for (i,k) in points.enumerated() {
                    let q = CGPoint(x:k.x*w,y:(1-k.y)*h)
                    if i==0 {line.move(to:q)} else {line.addLine(to:q)}
                    ctx.fill(Path(ellipseIn:CGRect(x:q.x-4,y:q.y-4,width:8,height:8)),with:.color(tint))
                }
                ctx.stroke(line,with:.color(tint),lineWidth:1.7)
            }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { d in
                var knots = points
                let x = max(0,min(1,d.location.x/w)), y = max(0,min(1,1-d.location.y/h))
                if touched == nil {
                    if let i = knots.firstIndex(where:{abs($0.x-x)<0.04}) {touched=i}
                    else if knots.count < 19 {
                        let i = knots.firstIndex(where:{$0.x>x}) ?? knots.count-1
                        knots.insert(CGPoint(x:x,y:y),at:i); touched = i
                    }
                }
                guard let i = touched, knots.indices.contains(i) else {return}
                let nx = i == 0 || i == knots.count-1 ? knots[i].x : max(knots[i-1].x+0.01,min(knots[i+1].x-0.01,x))
                knots[i] = CGPoint(x:nx,y:y); points=knots
            }.onEnded{_ in touched=nil})
        }
    }
}
