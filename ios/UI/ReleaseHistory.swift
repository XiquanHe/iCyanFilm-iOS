import SwiftUI

struct ReleaseNote: Decodable, Identifiable {
    let version: String
    let title: String
    let summary: String
    let changes: [String]
    var id: String {version}

    static let all: [ReleaseNote] = {
        let bundle = Bundle.main
        guard let url = bundle.url(forResource:"releases",withExtension:"json")
                ?? bundle.url(forResource:"releases",withExtension:"json",subdirectory:"assets"),
              let data = try? Data(contentsOf:url),
              let notes = try? JSONDecoder().decode([ReleaseNote].self,from:data)
        else {return []}
        return notes
    }()
    static let current = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String
        ?? all.first?.version ?? ""
}

struct ReleaseHistory: View {
    @Environment(\.colorScheme) private var style
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open:Set<String> = [ReleaseNote.current]
    private var theme: Theme {Theme(style)}

    private func card(_ note: ReleaseNote) -> some View {
        let expanded = open.contains(note.id)
        return VStack(alignment:.leading,spacing:12) {
            Button {
                withAnimation(reduceMotion ? nil:.easeInOut(duration:0.18)) {
                    if !open.insert(note.id).inserted {open.remove(note.id)}
                }
            } label: {
                VStack(alignment:.leading,spacing:8) {
                    HStack(spacing:8) {
                        Text(note.version).font(.headline.monospacedDigit()).foregroundStyle(theme.tint)
                        if note.version == ReleaseNote.current {
                            Text("当前版本").font(.caption.bold()).foregroundStyle(theme.tint)
                                .padding(.horizontal,8).padding(.vertical,4)
                                .background(theme.tint.opacity(0.11),in:Capsule())
                        }
                        Spacer()
                        Image(systemName:expanded ? "chevron.up":"chevron.down")
                            .font(.caption.bold()).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(note.title).font(.headline)
                    Text(note.summary).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal:false,vertical:true)
                .contentShape(Rectangle())
            }
            .accessibilityValue(expanded ? "已展开":"已收起")
            .accessibilityIdentifier("release."+note.id)
            if expanded {
                Divider()
                ForEach(note.changes.indices,id:\.self) { index in
                    HStack(alignment:.firstTextBaseline,spacing:10) {
                        Text("•").foregroundStyle(theme.tint).accessibilityHidden(true)
                        Text(note.changes[index]).fixedSize(horizontal:false,vertical:true).font(.subheadline)
                    }
                }
            }
        }.padding(16).background(theme.panel,in:RoundedRectangle(cornerRadius:18))
    }

    var body: some View {
        VStack(spacing:0) {
            HStack {
                Text("版本更新记录").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("完成"){dismiss()}.foregroundStyle(theme.tint).frame(minWidth:44,minHeight:44)
            }.padding(.horizontal,18).padding(.vertical,7)
            ScrollView {
                LazyVStack(spacing:12) {
                    if ReleaseNote.all.isEmpty {
                        Text("无法读取版本记录。").foregroundStyle(.secondary).padding()
                    }
                    ForEach(ReleaseNote.all) {note in card(note)}
                }.padding(.horizontal,15).padding(.bottom,24)
            }
        }.background(theme.paper).buttonStyle(.plain)
        #if os(macOS)
        .frame(width:420,height:660)
        #endif
    }
}
