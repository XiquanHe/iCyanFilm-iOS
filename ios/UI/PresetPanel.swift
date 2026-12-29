import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct PresetPanel: View {
    @EnvironmentObject private var s: Workspace
    @Environment(\.colorScheme) private var style
    @Binding var portrait: Bool
    @State private var card: LocalPreset?
    @State private var saving: LocalPreset?
    @State private var picker = false
    @State private var files = false
    @State private var selection: PhotosPickerItem?
    @State private var reading = false
    private var theme: Theme { Theme(style) }
    private var items: [LocalPreset] {s.presets.filter {$0.portrait == portrait}}
    private var subject: String {s.faces.count > 1 ? "人物 \(s.activePerson+1)" : "当前人物"}
    private var available: Bool {!portrait || s.faces.indices.contains(s.activePerson)}

    private func capture(export: Bool) {
        guard let project = s.current else {return}
        let title = portrait ? "当前人像":"当前调色"
        let preset = LocalPreset(title,from:project.edit,portrait:portrait,person:s.activePerson)
        guard !RecipeImage(preset).rows.isEmpty else {
            s.message = portrait ? "请先调整\(subject)的人像参数。":"请先调整照片或选择胶片。"
            return
        }
        if export {card = preset}
        else {
            var draft = preset
            draft.name = preset.category+" \(items.count+1)"
            saving = draft
        }
    }

    // Work on the original file. Decoding to UIImage first discards PNG
    // metadata and can allocate a full-resolution bitmap for a very tall sheet.
    private func read(_ url: URL, temporary: Bool) {
        reading = true
        Task { @MainActor in
            defer {reading = false}
            do {
                saving = try await Task.detached(priority:.userInitiated) {
                    let scoped = !temporary && url.startAccessingSecurityScopedResource()
                    defer {
                        if scoped {url.stopAccessingSecurityScopedResource()}
                        if temporary {try? FileManager.default.removeItem(at:url)}
                    }
                    return try PresetImageCode.recognize(url)
                }.value
            } catch {s.message = error.localizedDescription}
        }
    }
    private func photo(_ item: PhotosPickerItem) {
        reading = true
        Task { @MainActor in
            do {
                guard let picked = try await item.loadTransferable(type:Picked.self) else {
                    throw StudioFailure("读取失败，请在文件中选择 PNG 原图。")
                }
                read(picked.url,temporary:true)
            } catch {
                reading = false
                s.message = error.localizedDescription
            }
        }
    }
    private func libraryItem(_ item: LocalPreset) -> some View {
        HStack(spacing:0) {
            Button {s.applyRecipe(item)} label: {
                Label(item.name,systemImage:item.portrait ? "person":"bookmark")
                    .font(.callout).padding(.leading,14).padding(.trailing,10).frame(height:44)
            }
            Divider().frame(height:17)
            SymbolButton("square.and.arrow.up","导出"+item.name+"的参数图"){card = item}.padding(.trailing,4)
        }
        .background(Color.secondary.opacity(0.09),in:Capsule())
        .contextMenu {
            Button("导出参数图"){card = item}
            Button("删除预设",role:.destructive){s.presets.removeAll{$0.id == item.id};s.storeRecipes()}
        }
    }
    private func action(_ name: String, _ symbol: String) -> some View {
        VStack(spacing:5) {
            Image(systemName:symbol).font(.system(size:17,weight:.medium))
            Text(name).font(.system(size:12,weight:.medium)).lineLimit(1).minimumScaleFactor(0.78)
        }
        .frame(maxWidth:.infinity,minHeight:54)
        .foregroundStyle(theme.tint)
        .background(theme.tint.opacity(0.09),in:RoundedRectangle(cornerRadius:13))
        .contentShape(Rectangle())
    }

    var body: some View {
        VStack(spacing:6) {
            HStack(spacing:2) {
                ForEach([false,true],id:\.self) { type in
                    Button {portrait = type} label: {
                        Text(type ? "人像预设":"调色预设")
                            .font(.system(size:14,weight:.semibold))
                            .foregroundStyle(type == portrait ? theme.tint:.primary)
                            .frame(maxWidth:.infinity,minHeight:34)
                            .background(type == portrait ? theme.tint.opacity(0.13):.clear,in:Capsule())
                            .contentShape(Capsule())
                    }.accessibilityAddTraits(type == portrait ? .isSelected:[])
                }
            }
            if items.isEmpty {
                Text(portrait ? "保存\(subject)的精修参数，不含定位和笔触":"保存胶片、调色、曲线和蒙版")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
                    .frame(height:44)
            } else {
                ScrollView(.horizontal,showsIndicators:false) {
                    LazyHStack(spacing:8) {ForEach(items) { item in libraryItem(item) }}
                }.frame(height:44).id(portrait)
            }
            HStack(spacing:8) {
                Button {capture(export:false)} label: {action("保存预设","bookmark")}.disabled(!available)
                Menu {
                    Button("从相册选择"){picker = true}
                    Button("从文件选择"){files = true}
                } label: {action(reading ? "正在识别…":"识别参数图","qrcode.viewfinder")}
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                Button {capture(export:true)} label: {action("导出参数图","square.and.arrow.up")}.disabled(!available)
            }
        }
        .buttonStyle(.plain).padding(.horizontal,14)
        .disabled(reading)
        .onAppear {if portrait {s.inspect()}}
        .onChange(of:portrait) {value in if value {s.inspect()}}
        .photosPicker(isPresented:$picker,selection:$selection,matching:.images,preferredItemEncoding:.current)
        .onChange(of:selection) {value in
            guard let item = value else {return}
            selection = nil
            photo(item)
        }
        .fileImporter(isPresented:$files,allowedContentTypes:[.image]) { result in
            do {read(try result.get(),temporary:false)}
            catch {if (error as NSError).code != NSUserCancelledError {s.message = error.localizedDescription}}
        }
        .sheet(item:$card) { preset in RecipeSheet(preset:preset) }
        .sheet(item:$saving) { item in
            PresetSave(item:item) {name in
                s.addRecipe(item,name:name)
                portrait = item.portrait
            }
        }
    }
}

private struct PresetSave: View {
    let item: LocalPreset
    let save: (String)->Void
    @State private var name = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var style
    private var title: String {name.trimmingCharacters(in:.whitespacesAndNewlines)}
    private var valid: Bool {!title.isEmpty && title.utf8.count <= 512 && title.rangeOfCharacter(from:.controlCharacters) == nil}
    private var summary: String {
        let groups = item.portrait ? ToolIndex.portrait : ToolIndex.tone
        var labels = groups.filter {group in
            group.panels.contains {$0.changed(in:item.edit.grade,strokes:[])}
        }.map(\.name)
        if item.edit.filmID != 0, let film = CyanCatalog.films.first(where:{$0.id == item.edit.filmID}) {
            labels.insert(film.name,at:0)
        }
        if !item.edit.layers.isEmpty {labels.append("\(item.edit.layers.count) 个蒙版")}
        return labels.joined(separator:" · ")
    }
    var body: some View {
        let theme = Theme(style)
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("保存"+item.category).font(.headline)
                Spacer()
                Button("取消"){dismiss()}.foregroundStyle(.secondary)
            }
            Text(summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
            TextField("预设名称",text:$name).textFieldStyle(.plain)
                .padding(13).background(theme.panel,in:RoundedRectangle(cornerRadius:12))
            Button {
                save(title)
                dismiss()
            } label: {
                Text("保存为新预设").font(.body.weight(.semibold))
                    .frame(maxWidth:.infinity,minHeight:46).foregroundStyle(theme.ink)
                    .background(theme.tint,in:Capsule())
            }.disabled(!valid).opacity(valid ? 1:0.45)
        }
        .padding(20).frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(theme.paper.ignoresSafeArea()).buttonStyle(.plain)
        .onAppear {name = item.name}
        #if os(iOS)
        .presentationDetents([.height(292),.medium]).presentationDragIndicator(.visible)
        #else
        .frame(width:396,height:292)
        #endif
    }
}
