import SwiftUI
import UniformTypeIdentifiers
import PhotosUI
import CoreTransferable

#if !STUDIO_TEST
@main
struct ICyanApp: App {
    @StateObject private var session = Workspace()
    @AppStorage("scheme") private var scheme = 0
    @Environment(\.scenePhase) var phase
    var body: some Scene {
        WindowGroup {
            RootPage().environmentObject(session)
                #if os(iOS)
                .modifier(LaunchTransition())
                // Resolve the saved override before the first SwiftUI draw,
                // even while UIKit is still applying the window preference.
                .transformEnvironment(\.colorScheme) { style in
                    if let saved = Theme.preference(scheme) {style = saved}
                }
                #endif
                .preferredColorScheme(Theme.preference(scheme))
                .onChange(of:phase) { if $0 != .active {session.endComparison(); session.saveNow(flush:true)} }
            #if os(macOS)
                .frame(minWidth:390,minHeight:690)
            #endif
        }
        #if os(macOS)
        .defaultSize(width:450,height:850)
        #endif
    }
}

#if os(iOS)
private struct LaunchTransition:ViewModifier {
    @State private var opening = true
    @Environment(\.colorScheme) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content:Content) -> some View {
        content.overlay {
            if opening {
                ZStack {
                    Theme(style).paper
                    Image("LaunchWalker").renderingMode(.original)
                }
                .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                .transition(.opacity)
                .onAppear {
                    DispatchQueue.main.async {
                        withAnimation(reduceMotion ? nil:.easeOut(duration:0.18)) {opening = false}
                    }
                }
            }
        }
    }
}
#endif

#endif
enum StudioLayout {
    static func isWide(_ size:CGSize) -> Bool {
        size.width >= 540 && size.width > size.height
    }
}

struct Theme {
    let dark: Bool
    init(_ style: ColorScheme) {dark = style == .dark}
    static func preference(_ setting: Int) -> ColorScheme? {
        switch setting {
        case 1: return .light
        case 2: return .dark
        default: return nil
        }
    }
    var paper: Color {
        #if os(iOS)
        Color("LaunchPaper")
        #else
        dark ? Color(red:0.043,green:0.081,blue:0.089) : Color(red:1,green:0.987,blue:0.969)
        #endif
    }
    var panel: Color {dark ? Color(red:0.085,green:0.14,blue:0.15) : Color(red:0.962,green:0.941,blue:0.917)}
    var tint: Color {dark ? Color(red:0.59,green:0.92,blue:0.87) : Color(red:0.76,green:0.285,blue:0.015)}
    var ink: Color {dark ? Color(red:0.035,green:0.12,blue:0.13) : .white}
}
struct RootPage: View {
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) var style
    @State var settings = false
    var body: some View {
        ZStack {
            Theme(style).paper.ignoresSafeArea()
            if let p = s.current {
                Editor(p:p,settings:$settings).id(p.id)
            } else { Home(settings:$settings) }
            if let title = s.busy {
                Theme(style).paper.opacity(0.55).ignoresSafeArea()
                HStack(spacing:14) {ProgressView(); Text(title)}.padding(22)
                    .background(Theme(style).panel,in:RoundedRectangle(cornerRadius:23))
            }
        }
        .buttonStyle(.plain).tint(Theme(style).tint)
        .sheet(isPresented:$settings) { SettingsView() }
        .alert("青遇光影",isPresented:Binding(get:{s.message != nil},set:{if !$0 {s.message = nil}})) {
            Button("好",role:.cancel) {}
        } message: {Text(s.message ?? "")}
    }
}
struct SymbolButton: View {
    let name: String, label: String
    var action: () -> Void
    init(_ name: String,_ label: String, action: @escaping ()->Void) {
        self.name = name; self.label = label; self.action = action
    }
    var body: some View {
        Button(action:action) {Image(systemName:name).font(.system(size:17,weight:.medium)).frame(width:36,height:40).contentShape(Rectangle())}
            .accessibilityLabel(label)
    }
}
struct Ribbon: View {
    @Environment(\.colorScheme) var scheme
    let values: [String]
    let at: Int
    var act: (Int) -> Void
    init(_ values: [String],_ at: Int,_ act:@escaping (Int)->Void) {self.values=values;self.at=at;self.act=act}
    var body: some View {
        let theme = Theme(scheme)
        ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:5) {
                    ForEach(values.indices,id:\.self) { index in
                        Button {
                            act(index)
                        } label: {
                            Text(values[index]).font(.system(size:13,weight:index == at ? .semibold:.regular))
                                .lineLimit(1).fixedSize().padding(.horizontal,11).frame(minHeight:32)
                                .foregroundStyle(index == at ? theme.tint:Color.primary.opacity(0.74))
                                .background(index == at ? theme.tint.opacity(0.12) : .clear,in:Capsule())
                                .contentShape(Capsule())
                        }.id(index)
                    }
                }.padding(.horizontal,10)
            }.onChange(of:at) { i in withAnimation(.easeOut(duration:0.2)) { reader.scrollTo(i,anchor:.center) } }
            .onAppear { reader.scrollTo(at,anchor:.center) }
        }.frame(height:36)
    }
}
struct SettingsView: View {
    @Environment(\.dismiss) var dismiss
    @AppStorage("scheme") var scheme = 0
    @AppStorage("format") var format = FileStyle.jpg.rawValue
    @AppStorage("quality") var quality = 95.0
    @AppStorage("resolution") var edge = 0
    var body: some View {
        VStack(spacing:0) {
            HStack {Text("偏好设置").font(.headline);Spacer();Button("完成"){dismiss()}}.padding()
            Form {
                Section("外观") {
                    Picker("主题",selection:$scheme) {
                        Text("跟随系统").tag(0); Text("日间").tag(1); Text("夜间").tag(2)
                    }.pickerStyle(.segmented)
                }
                Section("导出") {
                    Picker("格式",selection:$format) {ForEach(FileStyle.allCases,id:\.rawValue) { Text($0.rawValue).tag($0.rawValue) }}
                    if format == "JPG" {
                        LabeledContent("画质",value:"\(Int(quality))")
                        Slider(value:$quality,in:60...100,step:1)
                    }
                    Picker("照片长边",selection:$edge) {
                        Text("原始尺寸").tag(0); Text("4096 px").tag(4096); Text("2560 px").tag(2560); Text("1600 px").tag(1600)
                    }
                    Text("拆图保留所选范围的原始像素。拼图默认长边 4096 px。").font(.caption).foregroundStyle(.secondary)
                }
                Section("青遇光影 · iCyan Film") {
                    Text("照片副本和编辑记录保存在本机。RAW 解码由系统支持，具体格式取决于相机和设备。")
                    DisclosureGroup("开源许可与致谢") {
                        ForEach((Bundle.main.urls(forResourcesWithExtension:"txt",subdirectory:nil) ?? []).sorted{$0.lastPathComponent < $1.lastPathComponent},id:\.self) { url in
                            DisclosureGroup(url.deletingPathExtension().lastPathComponent) {
                                Text((try? String(contentsOf:url)) ?? "").font(.caption).textSelection(.enabled)
                            }
                        }
                    }
                }
            }.formStyle(.grouped)
        }
        .preferredColorScheme(Theme.preference(scheme))
        #if os(macOS)
        .frame(width:440,height:570)
        #endif
    }
}

struct Picked: Transferable {
    var url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType:.image) { received in
            let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension)
            try FileManager.default.copyItem(at:received.file,to:out)
            return Picked(url:out)
        }
    }
}
