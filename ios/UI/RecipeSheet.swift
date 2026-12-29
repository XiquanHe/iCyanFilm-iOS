import SwiftUI

struct RecipeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var style
    @EnvironmentObject private var s: Workspace
    let preset: LocalPreset
    @State private var file: RecipeFile?
    @State private var failure: String?
    @State private var message: String?
    @State private var writing = false

    var body: some View {
        let theme = Theme(style)
        VStack(spacing:0) {
            HStack {
                SymbolButton("xmark","关闭"){ dismiss() }.disabled(writing)
                Spacer()
            }.frame(height:52).padding(.horizontal,9)
            .overlay(Text("导出参数图").font(.headline))
            if let file {
                ScrollView {
                    Image(decorative:file.preview,scale:1)
                        .resizable().scaledToFit()
                        .accessibilityLabel(preset.name+" "+preset.category+"前后对比与参数")
                        .padding(12)
                }.background(theme.panel)
                HStack(spacing:10) {
                    PhotoShareButton(title:"分享参数图",prepare:{$0(.recipe(file))},failure:{message = $0})
                    Button {
                        writing = true
                        PhotoOutput.addToLibrary(.recipe(file)) {result in
                            writing = false; message = result
                        }
                    } label: {
                        Text(writing ? "正在保存…" : "保存到相册 · PNG")
                            .font(.system(size:16,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                            .frame(maxWidth:.infinity,minHeight:46)
                            .foregroundStyle(theme.ink).background(theme.tint,in:Capsule())
                    }
                }.disabled(writing).padding(.horizontal,18).padding(.vertical,12)
            } else {
                Spacer()
                if let failure {
                    Text(failure).multilineTextAlignment(.center).padding(20)
                } else { ProgressView("正在生成参数图") }
                Spacer()
            }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
        .background(theme.paper).buttonStyle(.plain)
        .interactiveDismissDisabled(writing)
        .task {
            do {
                let ready = try await s.recipeFile(preset)
                if !Task.isCancelled {file = ready}
            } catch {
                if !Task.isCancelled {failure = error.localizedDescription}
            }
        }
        .alert("青遇光影",isPresented:Binding(get:{message != nil},set:{if !$0 {message=nil}})) {
            Button("好",role:.cancel) {}
        } message: {Text(message ?? "")}
        #if os(macOS)
        .frame(width:430,height:710)
        #endif
    }
}
