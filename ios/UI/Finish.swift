import SwiftUI
import Photos

struct FinishPanel: View {
    @EnvironmentObject var s: Workspace
    @Environment(\.colorScheme) var style
    let p: Project
    @State var tab = 0
    @AppStorage("format") var format = FileStyle.jpg.rawValue
    @AppStorage("quality") var quality = 95.0
    @AppStorage("resolution") var edge = 0
    func field<T>(_ key: WritableKeyPath<Decoration,T>) -> Binding<T> {
        Binding(get:{p.frame[keyPath:key]},set:{x in s.mutate(fast:true){$0.frame[keyPath:key]=x}})
    }
    var body: some View {
        VStack(spacing:4) {
            Ribbon(["相框","水印","字体","导出设置"],tab){tab=$0}
            Group {
                if tab == 0 {
                    VStack(spacing:12) {
                        Ribbon(PhotoOutput.borders,p.frame.border){i in
                            s.mutate {
                                $0.frame.border = i
                                if [3,6].contains(i) {$0.frame.black=true}
                            }
                        }
                        if p.kind == .split {
                            Text("预览第 1 张，共 \(p.board.parts) 张。无框导出可无缝拼接。").font(.caption)
                        } else {
                            Text("选择相机铭牌可显示原片携带的拍摄参数。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } else if tab == 1 {
                    VStack(spacing:0) {
                        Ribbon(["无","签名","日期","青遇光影","自定义"],p.frame.signature) {i in
                            s.mutate {
                                $0.frame.signature=i
                                $0.frame.stamp=["","iCyan Film",DateFormatter.localizedString(from:Date(),dateStyle:.short,timeStyle:.none),"青遇光影","我的照片"][i]
                                $0.frame.font=[0,1,5,3,0][i]
                            }
                        }
                        HStack {
                            TextField("输入水印，拖动照片调整位置",text:field(\.stamp)).textFieldStyle(.roundedBorder)
                            Button(p.frame.black ? "黑字":"白字"){s.mutate{$0.frame.black.toggle()}}
                        }.padding(.horizontal,17)
                        ValueSlider(name:"透明度",value:field(\.alpha),reset:90)
                    }
                } else if tab == 2 {
                    VStack(spacing:0) {
                        Ribbon(["无衬线","手写","花体","毛笔","行书","等宽"],p.frame.font){i in s.mutate{$0.frame.font=i}}
                        ValueSlider(name:"字号",value:field(\.size),reset:45)
                        ValueSlider(name:"字距",value:field(\.tracking),steps:-5...35)
                    }
                } else {
                    VStack {
                        Ribbon(FileStyle.allCases.map(\.rawValue),FileStyle.allCases.firstIndex(where:{$0.rawValue==format}) ?? 0){format=FileStyle.allCases[$0].rawValue}
                        if format == "JPG" {ValueSlider(name:"画质",value:$quality,steps:60...100,reset:95)}
                        else {Text("无损编码").font(.caption)}
                    }
                }
            }.frame(height:123)
            HStack(spacing:10) {
                PhotoShareButton(title:"分享成片",prepare:{present in
                    s.export(FileStyle(rawValue:format) ?? .jpg,quality/100,edge) {present(.output($0))}
                },failure:{s.message = $0})
                Button {
                    s.export(FileStyle(rawValue:format) ?? .jpg,quality/100,edge,deliver:save)
                } label: {
                    Text("保存到相册 · "+format).font(.system(size:15,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                        .frame(maxWidth:.infinity,minHeight:43).foregroundStyle(Theme(style).ink)
                        .background(Theme(style).tint,in:Capsule())
                }
            }.padding(.horizontal,17).padding(.bottom,9)
        }
    }
    func save(_ files: PhotoExport) {
        s.busy = "正在写入相册"
        PhotoOutput.addToLibrary(.output(files)) {message in
            s.busy = nil
            s.message = message
        }
    }
}

extension PhotoOutput {
    static func addToLibrary(_ source:PhotoShare, completion:@escaping(String)->Void) {
        let urls = source.urls
        PHPhotoLibrary.requestAuthorization(for:.addOnly) { result in
            guard result == .authorized || result == .limited else {
                DispatchQueue.main.async {completion("无法写入相册，可点分享存到文件。")}
                return
            }
            PHPhotoLibrary.shared().performChanges {
                for url in urls {
                    let op = PHAssetCreationRequest.forAsset()
                    op.addResource(with:.photo,fileURL:url,options:nil)
                }
            } completionHandler: { ok,error in
                // Photos imports the resources asynchronously, after the save button returns.
                withExtendedLifetime(source) {}
                DispatchQueue.main.async {
                    completion(ok ? "已保存 \(urls.count) 张照片。":"相册未能保存该格式，可点分享存到文件。")
                }
            }
        }
    }
}
