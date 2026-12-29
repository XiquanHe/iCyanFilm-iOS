import SwiftUI
import UniformTypeIdentifiers
import PhotosUI


struct HomeSelection {
    static let pageSize = 12
    var page = 0
    var choosing = false
    var ids = Set<UUID>()
    var expanded = false

    func pageCount(_ count:Int) -> Int {max(1,(count + Self.pageSize - 1) / Self.pageSize)}
    func visible(_ records:[Project]) -> ArraySlice<Project> {
        let start = min(max(0,page),pageCount(records.count)-1) * Self.pageSize
        return records.dropFirst(start).prefix(Self.pageSize)
    }
    mutating func toggle(_ id:UUID) {
        if !ids.insert(id).inserted {ids.remove(id)}
    }
    mutating func togglePage(_ visible:Set<UUID>) {
        if visible.isSubset(of:ids) {ids.subtract(visible)}
        else {ids.formUnion(visible)}
    }
    mutating func finish(_ failed:Set<UUID> = [],count:Int) {
        ids = failed
        choosing = !failed.isEmpty
        page = max(0,min(page,pageCount(count)-1))
    }
}

private enum HomeTool:Int, CaseIterable {
    case camera, collage, split
    var title:String {
        switch self {
        case .camera: return "相机导入"
        case .collage: return WorkKind.collage.rawValue
        case .split: return WorkKind.split.rawValue
        }
    }
    var icon:String {
        switch self {
        case .camera: return "camera"
        case .collage: return WorkKind.collage.icon
        case .split: return WorkKind.split.icon
        }
    }
}

struct Home: View {
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Binding var settings: Bool
    @State var home = HomeSelection()
    @State private var deletion:Set<UUID> = []
    @State var kind = WorkKind.photo
    @State var showFiles = false
    @State var showPicker = false
    @State var showSource = false
    @State private var camera = false
    @State private var showAbout = false
    @State private var showHistory = false
    @State private var transfer: URL?
    @State var selection: [PhotosPickerItem] = []
    var theme: Theme {Theme(style)}
    var pages:Int {home.pageCount(s.records.count)}
    private var visible:ArraySlice<Project> {home.visible(s.records)}

    private var identity: some View {
        HStack(spacing:8) {
            #if os(iOS)
            Image("LaunchWalker").renderingMode(.original).resizable().scaledToFit()
                .frame(width:44,height:44).accessibilityHidden(true)
            #else
            if let url = Bundle.main.url(forResource:theme.dark ? "wanderer_night":"wanderer_day",withExtension:"png"),
               let icon = PhotoOutput.thumb(url,size:130) {
                Image(decorative:icon,scale:2).resizable().scaledToFit().frame(width:44,height:44)
                    .clipShape(RoundedRectangle(cornerRadius:12))
            }
            #endif
            VStack(alignment:.leading,spacing:2) {
                HStack(spacing:5) {
                    Text("iCyan").font(.system(size:25,weight:.bold)).tracking(-1)
                    Text("Film").font(.system(size:27,design:.serif)).italic()
                }.lineLimit(1).minimumScaleFactor(0.72)
                Text("青遇光影").font(.system(size:10,weight:.medium)).tracking(4).foregroundStyle(theme.tint)
            }
        }.contentShape(Rectangle())
    }
    private func openDemo() {
        if let url = Bundle.main.url(forResource:"demo",withExtension:"jpg"){s.take([url],kind:.photo)}
    }
    private var brand: some View {
        HStack(spacing:8) {
            Button {showAbout=true} label: {identity}
                .disabled(home.choosing)
                .accessibilityLabel("关于青遇光影")
                .accessibilityIdentifier("home.about")
                .confirmationDialog("青遇光影 · "+ReleaseNote.current,isPresented:$showAbout,titleVisibility:.visible) {
                    Button("版本更新记录"){showHistory=true}
                    Button("体验样片",action:openDemo)
                    Button("取消",role:.cancel){}
                }
            Spacer(minLength:0)
            if home.choosing {
                Button {home.finish(count:s.records.count)} label: {
                    Text("取消").font(.body.weight(.medium)).foregroundStyle(theme.tint)
                        .frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }
            } else {
                Button {settings = true} label: {
                    Image(systemName:"gearshape").font(.system(size:19,weight:.medium))
                        .frame(width:44,height:44).contentShape(Rectangle())
                }.accessibilityLabel("设置")
            }
        }
    }
    private func turn(_ delta:Int) {
        withAnimation(reduceMotion ? nil:.easeOut(duration:0.18)) {
            home.page = max(0,min(pages-1,home.page+delta))
        }
    }
    private func arrow(_ step:Int) -> some View {
        Button {turn(step)} label: {
            Image(systemName:step == 1 ? "chevron.right":"chevron.left")
                .font(.system(size:14,weight:.semibold)).frame(width:44,height:44).contentShape(Rectangle())
        }.disabled(home.page+step < 0 || home.page+step >= pages)
            .accessibilityLabel(step == 1 ? "下一页":"上一页")
    }
    private var heading: some View {
        let local = Set(visible.map(\.id))
        let selected = local.isSubset(of:home.ids)
        return HStack(spacing:6) {
            Text(home.choosing ? "已选 \(home.ids.count) 项":"最近项目")
                .font(.headline).lineLimit(1).minimumScaleFactor(0.72)
            Spacer(minLength:0)
            if pages > 1 {
                HStack(spacing:0) {
                    arrow(-1)
                    Text("\(home.page+1) / \(pages)").monospacedDigit().font(.footnote)
                        .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.secondary)
                    arrow(1)
                }
                .accessibilityElement(children:.contain)
            } else if !home.choosing {
                Text("\(s.records.count) 项").foregroundStyle(.secondary).font(.caption).lineLimit(1)
            }
            if !local.isEmpty {
                Button {
                    if home.choosing {home.togglePage(local)} else {home.choosing = true}
                } label: {
                    Text(home.choosing ? (selected ? "取消本页":"全选本页"):"选择")
                        .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.76)
                        .foregroundStyle(theme.tint).frame(minWidth:44,minHeight:44).contentShape(Rectangle())
                }.layoutPriority(1).accessibilityIdentifier("home.select")
            }
        }
    }
    private func choose(_ item:Project) {
        if home.choosing {home.toggle(item.id)}
        else {s.open(item)}
    }
    private func manage(_ item:Project) {
        home.choosing = true
        home.ids.insert(item.id)
    }
    private func tile(_ item:Project,side:CGFloat) -> some View {
        let selected = home.ids.contains(item.id)
        return Thumbnail(project:item,side:side)
            .overlay(alignment:.topTrailing) {
                if home.choosing {
                    Image(systemName:selected ? "checkmark.circle.fill":"circle")
                        .font(.system(size:min(23,side*0.38),weight:.semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(selected ? theme.ink:Color.white,theme.tint)
                        .background(.black.opacity(0.23),in:Circle()).padding(5)
                }
            }
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(selected ? theme.tint:.clear,lineWidth:3))
            .contentShape(Rectangle())
            .gesture(LongPressGesture(minimumDuration:0.4,maximumDistance:12)
                .exclusively(before:TapGesture()).onEnded { gesture in
                    switch gesture {
                    case .first: manage(item)
                    case .second: choose(item)
                    }
                })
            .accessibilityElement(children:.ignore)
            .accessibilityLabel(item.title + "，" + item.kind.rawValue)
            .accessibilityAddTraits(selected ? [.isButton,.isSelected]:.isButton)
            .accessibilityAction {choose(item)}
            .accessibilityAction(named:"选择项目") {manage(item)}
    }
    private func gallery(_ wide:Bool) -> some View {
        VStack(spacing:wide ? 4:6) {
            heading
            GeometryReader { g in
                let columns = wide ? (g.size.width > g.size.height * 1.45 ? 6 : 4) : 3
                let rows = HomeSelection.pageSize / columns
                let side = max(1,min((g.size.width+5)/CGFloat(columns),(g.size.height+5)/CGFloat(rows))-5)
                ZStack {
                    if s.records.isEmpty {
                        welcome(g.size)
                    } else {
                        LazyVGrid(columns:Array(repeating:GridItem(.fixed(side),spacing:5),count:columns),spacing:5) {
                            ForEach(visible) { p in tile(p,side:side) }
                        }
                    }
                }
                .frame(width:g.size.width,height:g.size.height,alignment:.top)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance:29).onEnded { value in
                    guard abs(value.translation.width)>abs(value.translation.height) else {return}
                    turn(value.translation.width < 0 ? 1:-1)
                })
                .accessibilityScrollAction { direction in
                    if direction == .leading {turn(1)}
                    if direction == .trailing {turn(-1)}
                }
            }
        }
    }
    private func launch(_ mode:WorkKind) {
        home.expanded = false
        kind = mode
        showSource = true
    }
    private func actions(height:CGFloat) -> some View {
        HStack(spacing:12) {
            if home.choosing {
                Button(role:.destructive) {deletion = home.ids} label: {
                    HStack(spacing:8) {
                        Image(systemName:"trash")
                        Text(home.ids.isEmpty ? "删除项目":"删除 \(home.ids.count) 个项目")
                    }.font(.headline).lineLimit(1).minimumScaleFactor(0.72)
                        .foregroundStyle(.red).frame(maxWidth:.infinity,minHeight:height)
                        .background(Color.red.opacity(0.12),in:Capsule()).contentShape(Capsule())
                }.disabled(home.ids.isEmpty).opacity(home.ids.isEmpty ? 0.5:1)
                    .accessibilityIdentifier("home.delete")
            } else {
                Button {launch(.photo)} label: {
                    HStack(spacing:9) {
                        Image(systemName:WorkKind.photo.icon)
                        Text(WorkKind.photo.rawValue)
                    }
                    .font(.headline).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth:.infinity,minHeight:height)
                    .foregroundStyle(theme.ink).background(theme.tint,in:Capsule()).contentShape(Capsule())
                }.accessibilityIdentifier("home.beautify")
                Button {home.expanded.toggle()} label: {
                    ZStack {
                        Image(systemName:"ellipsis").opacity(home.expanded ? 0:1)
                        Image(systemName:"plus").opacity(home.expanded ? 1:0)
                    }.font(.system(size:21,weight:.medium))
                        .rotationEffect(.degrees(home.expanded ? 45:0))
                        .animation(reduceMotion ? nil:.easeOut(duration:0.2),value:home.expanded)
                        .foregroundStyle(theme.tint).frame(width:height,height:height)
                        .background(theme.panel,in:Circle()).contentShape(Circle())
                }
                .accessibilityLabel(home.expanded ? "收起更多":"更多")
                .accessibilityIdentifier("home.more")
            }
        }
    }
    private func tool(_ item:HomeTool,height:CGFloat,space:CGFloat) -> some View {
        let index = CGFloat(item.rawValue)
        let step = max(52,min(69,(space-height-46)/3))
        let size:CGFloat = step < 58 ? 44:49
        let shift = (height-size)/2
        let delay = 0.055 * Double(home.expanded ? index:2-index)
        return Button {
            home.expanded = false
            switch item {
            case .camera: camera = true
            case .collage: launch(.collage)
            case .split: launch(.split)
            }
        } label: {
            HStack(spacing:9) {
                Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .padding(.horizontal,13).padding(.vertical,7)
                    .background(theme.dark ? theme.panel:theme.paper,in:Capsule())
                    .overlay(Capsule().strokeBorder(theme.tint.opacity(0.18),lineWidth:0.7))
                Image(systemName:item.icon).font(.system(size:19,weight:.medium))
                    .foregroundStyle(theme.ink).frame(width:size,height:size)
                    .background(theme.tint,in:Circle())
            }
            .contentShape(Rectangle())
            .shadow(color:Color.black.opacity(theme.dark ? 0.24:0.13),radius:6,y:3)
        }
        .scaleEffect(home.expanded ? 1:0.34,anchor:.trailing)
        .opacity(home.expanded ? 1:0)
        .offset(x:-shift-(home.expanded ? 4*index*index:0),y:-shift-(home.expanded ? (index+1)*step:0))
        .animation(reduceMotion ? nil:.spring(response:0.32,dampingFraction:0.82).delay(delay),value:home.expanded)
        .allowsHitTesting(home.expanded)
        .accessibilityHidden(!home.expanded)
        .accessibilityIdentifier("home.tool.\(item.rawValue)")
    }

    var body: some View {
        GeometryReader { box in
            // The reader sits inside the horizontal insets. Include them
            // in the decision so a 568 pt phone still gets a side rail.
            let wide = StudioLayout.isWide(CGSize(width:box.size.width+32,height:box.size.height))
            let inset:CGFloat = wide ? 8:12
            let height:CGFloat = wide ? 50:54
            let rail = wide ? min(318,max(212,box.size.width*0.34)):box.size.width
            ZStack(alignment:.bottomTrailing) {
                Group {
                    if wide {
                        HStack(alignment:.top,spacing:18) {
                            gallery(true)
                            brand.frame(width:rail)
                        }
                    } else {
                        VStack(spacing:8) {
                            brand
                            gallery(false)
                        }.padding(.bottom,height+12)
                    }
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
                .allowsHitTesting(!home.expanded).accessibilityHidden(home.expanded)
                if home.expanded {
                    Color.clear.padding(-16).ignoresSafeArea().contentShape(Rectangle())
                        .onTapGesture {home.expanded = false}
                        .accessibilityHidden(true)
                }
                actions(height:height).frame(width:rail)
                ForEach(HomeTool.allCases,id:\.self) { item in
                    tool(item,height:height,space:box.size.height-inset*2)
                }
            }
            .padding(.vertical,inset)
        }
        .padding(.horizontal,16)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .disabled(s.busy != nil)
        .onChange(of:phase) {if $0 != .active {home.expanded = false}}
        .accessibilityAction(.escape) {if home.expanded {home.expanded = false} else {home.finish(count:s.records.count)}}
        .alert("删除 \(deletion.count) 个项目？",isPresented:Binding(get:{!deletion.isEmpty},set:{if !$0 {deletion = []}}),presenting:deletion) { ids in
            Button("删除 \(ids.count) 个项目",role:.destructive) {
                s.removeProjects(ids) {failed in home.finish(failed,count:s.records.count)}
            }
            Button("取消",role:.cancel) {}
        } message: { _ in
            Text("将永久删除所选项目的编辑记录和应用内照片副本。相册、文件和相机里的原片以及已导出的照片都会保留。")
        }
        .sheet(isPresented:$showHistory) {ReleaseHistory()}
        .sheet(isPresented:$camera,onDismiss:{
            if let url = transfer {
                transfer = nil
                s.take([url],kind:.photo,temporary:true)
            }
        }) {
            CameraImport { url in
                transfer = url
                camera = false
            }
        }
        .confirmationDialog("选择照片来源",isPresented:$showSource,titleVisibility:.visible) {
            Button("从相册选择"){showPicker = true}
            Button("从文件导入 · 支持 RAW"){showFiles = true}
            Button("取消",role:.cancel){}
        }
        .alert("这张照片已有项目",isPresented:Binding(get:{s.duplicate != nil},set:{_ in})) {
            Button("打开历史项目"){s.chooseExisting(true)}
            Button("开启新项目"){s.chooseExisting(false)}
        } message:{Text("开启新项目会保留之前的编辑。")}
        .fileImporter(isPresented:$showFiles,allowedContentTypes:[.image,.rawImage],allowsMultipleSelection:kind == .collage) {
            do {s.take(try $0.get(),kind:kind)} catch {if (error as NSError).code != NSUserCancelledError {s.failure(error)}}
        }
        .photosPicker(isPresented:$showPicker,selection:$selection,maxSelectionCount:kind == .collage ? 12:1,selectionBehavior:.ordered,matching:.images,preferredItemEncoding:.current)
        .onChange(of:selection) { items in
            guard !items.isEmpty else {return}
            selection = []
            Task { @MainActor in
                s.busy = "读取照片"
                var files = [URL]()
                do {
                    for item in items {
                        guard let photo = try await item.loadTransferable(type:Picked.self) else {throw StudioFailure("请从文件导入这张照片。")}
                        files.append(photo.url)
                    }
                    s.busy = nil; s.take(files,kind:kind,temporary:true)
                } catch {
                    for url in files {try? FileManager.default.removeItem(at:url)}
                    s.failure(error)
                }
            }
        }
    }
    func welcome(_ size: CGSize) -> some View {
        let compact = size.height < 355
        return ZStack(alignment:.bottomLeading) {
            if let url = Bundle.main.url(forResource:"demo",withExtension:"jpg"), let cg = PhotoOutput.thumb(url,size:1200) {
                Image(decorative:cg,scale:1).resizable().scaledToFill().frame(width:size.width,height:size.height).clipped()
            }
            LinearGradient(stops:[.init(color:theme.paper.opacity(0),location:0),
                                  .init(color:theme.paper.opacity(0.94),location:0.6),
                                  .init(color:theme.paper,location:1)],
                           startPoint:.top,endPoint:.bottom)
                .frame(height:min(size.height,compact ? 144:245))
            VStack(alignment:.leading,spacing:12) {
                Text("从一张照片开始").font(.system(size:compact ? 19:25,weight:.semibold))
                Button(action:openDemo) {
                    HStack {Text("体验样片"); Image(systemName:"arrow.up.right")}
                        .font(.subheadline.weight(.medium)).padding(.horizontal,17).padding(.vertical,10)
                        .foregroundStyle(theme.ink).background(theme.tint,in:Capsule())
                }
            }.padding(compact ? 15:24).foregroundStyle(.primary)
        }.frame(width:size.width,height:size.height).compositingGroup().clipShape(RoundedRectangle(cornerRadius:22))
    }
}
private struct Thumbnail: View {
    @EnvironmentObject var s: Workspace
    let project: Project
    let side: CGFloat
    @State private var thumb: CGImage?
    var body: some View {
        ZStack(alignment:.bottomLeading) {
            Color.secondary.opacity(0.15)
            if let thumb { Image(decorative:thumb,scale:1).resizable().scaledToFill().frame(width:side,height:side).clipped() }
            Text(project.kind == .photo ? (project.sources[0] as NSString).pathExtension.uppercased():project.kind.rawValue)
                .font(.system(size:9,weight:.medium)).padding(.horizontal,5).padding(.vertical,3)
                .foregroundStyle(.white).background(.black.opacity(0.45),in:RoundedRectangle(cornerRadius:5)).padding(5)
        }.frame(width:side,height:side).clipShape(RoundedRectangle(cornerRadius:7))
        .task(id:project.modified) {
            let root = s.library, p = project
            thumb = await Task.detached(priority:.utility) {PhotoOutput.thumb(root.cover(p)) ?? PhotoOutput.thumb(root.input(p))}.value
        }
    }
}
