import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Keep the file owner alive through the activity's completion. Passing file
/// URLs preserves the PNG recipe chunk, bit depth and split-image ordering.
enum PhotoShare: Identifiable {
    case output(PhotoExport)
    case recipe(RecipeFile)

    var urls: [URL] {
        switch self {
        case .output(let files): return files.urls
        case .recipe(let file): return [file.url]
        }
    }
    var id: URL {urls[0]}
}

struct PhotoShareButton: View {
    let title: String
    let prepare: (@escaping (PhotoShare)->Void)->Void
    let failure: (String)->Void
    @Environment(\.colorScheme) private var style
    @State private var request: PhotoShare?

    var body: some View {
        Button {
            prepare {item in
                guard item.urls.allSatisfy({FileManager.default.isReadableFile(atPath:$0.path)}) else {
                    failure("分享文件已失效，请重新导出。")
                    return
                }
                request = item
            }
        } label: {
            Label("分享",systemImage:"square.and.arrow.up").font(.system(size:15,weight:.medium))
                .frame(minWidth:80,minHeight:44)
                .foregroundStyle(Theme(style).tint)
                .background(Theme(style).tint.opacity(0.11),in:Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("打开系统分享面板，可选择微信等已安装的应用")
        // Anchor to this button on iPad. Compact presentations use a sheet.
        .popover(item:$request,attachmentAnchor:.rect(.bounds),arrowEdge:.bottom) { item in
            #if os(iOS)
            SystemShare(item:item) {error in
                request = nil
                if let error, (error as NSError).code != NSUserCancelledError {
                    failure("分享未完成，请重试。\n"+error.localizedDescription)
                }
            }
            #else
            ShareLink(items:item.urls) {Label("系统分享",systemImage:"square.and.arrow.up")}.padding()
            #endif
        }
    }
}

#if os(iOS)
private struct SystemShare: UIViewControllerRepresentable {
    let item: PhotoShare
    let completion: (Error?)->Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let sheet = UIActivityViewController(activityItems:item.urls,applicationActivities:nil)
        sheet.completionWithItemsHandler = { [item] _,_,_,error in
            DispatchQueue.main.async {
                withExtendedLifetime(item) {completion(error)}
            }
        }
        return sheet
    }
    func updateUIViewController(_ controller:UIActivityViewController,context:Context) {}
}
#endif
