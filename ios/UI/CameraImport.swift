import SwiftUI
#if os(iOS)
import UIKit
#endif

struct CameraImport: View {
    let take: (URL)->Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var style
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @StateObject private var camera = CameraSession()
    private struct Selection {
        let item: CameraItem
        let revision: UUID
    }
    @State private var controlTurns = 0
    @State private var managing = false
    @State private var selection: Selection?
    @State private var confirming = false
    @State private var clip: CameraItem?
    @State private var brand = CameraBrand.ricoh
    @State private var host = CameraBrand.ricoh.host
    @State private var nikonHelp = false
    @FocusState private var typing: Bool
    private var theme: Theme { Theme(camera.live ? .dark:style) }

    var body: some View {
        GeometryReader { box in
            let wide = StudioLayout.isWide(box.size)
            VStack(spacing:0) {
                if camera.automatic {
                    Color.clear
                } else if camera.live {
                    CameraFinder(camera:camera,wide:wide,turns:$controlTurns)
                } else {
                    HStack(spacing:8) {
                        SymbolButton("xmark","关闭"){dismiss()}
                        Text(camera.model ?? "相机导入").font(.headline).lineLimit(1)
                        Spacer()
                        if camera.model != nil {
                            SymbolButton("arrow.clockwise","刷新相册"){camera.load([0])}
                            Button("切换设备"){camera.disconnect()}.font(.subheadline).foregroundStyle(theme.tint)
                        }
                    }.frame(height:50).padding(.horizontal,12)
                    Divider()
                    if camera.model == nil {
                        if let text = camera.notice {Text(text).font(.caption).foregroundStyle(.secondary).padding(.top,8)}
                        connect(wide)
                    }
                    else {album(wide)}
                }
            }
            .frame(width:box.size.width,height:box.size.height,alignment:.top)
            .disabled(camera.busy != nil)
            .overlay { if let busy = camera.busy { progress(busy) } }
        }
        .background(theme.paper.ignoresSafeArea())
        .buttonStyle(.plain)
        .tint(theme.tint)
        .alert("相机提示",isPresented:Binding(get:{camera.error != nil},set:{if !$0 {camera.error=nil}})) {
            if camera.model == nil {
                Button("重新连接"){camera.connect(brand,host:host)}
                #if os(iOS)
                Button("打开系统设置") {
                    if let url = URL(string:UIApplication.openSettingsURLString) { openURL(url) }
                }
                #endif
            }
            Button("好",role:.cancel) {}
        } message: {
            if camera.model == nil {
                Text((camera.error ?? "") + "\n请检查相机 Wi-Fi 和地址，并在系统设置中允许本地网络访问。")
            } else {Text(camera.error ?? "")}
        }
        .interactiveDismissDisabled(camera.deleting)
        .onChange(of:camera.revision) { _ in
            selecting(false)
            clip = nil
        }
        .onChange(of:camera.selectedBrand) { choice in
            if let choice, choice != brand {brand = choice; host = choice.host}
        }
        .onAppear {if phase == .active {camera.open()}}
        .onDisappear {camera.disconnect()}
        .onChange(of:phase) { value in
            if value == .background {camera.suspend()}
            else if value == .active {camera.open(nikonOnly:brand == .nikon && nikonHelp)}
        }
        #if os(macOS)
        .frame(minWidth:470,minHeight:560)
        #else
        .presentationDetents(camera.model == nil && !camera.automatic ? [.height(505),.large] : [.large])
        #endif
    }

    private var instructions:String {
        switch brand {
        case .ricoh: return "在 GR IIIx HDF 上开启无线 LAN。GR IV HDF 可能需要先用 GR WORLD 唤醒无线 LAN。"
        case .nikon: return "在 Z6III 中选择「连接至智能设备」，再选择「Wi-Fi 连接」的 AP 模式。"
        case .canon: return "适用于已启用 CCAPI 的机型。请按相机提供的 HTTP 地址填写 IP 和端口。"
        case .sony: return "适用于支持 Camera Remote API 的机型。请先启动相机的 Wi-Fi 智能遥控功能。"
        }
    }

    private func connect(_ wide:Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment:.top,spacing:22)) : AnyLayout(VStackLayout(spacing:22))
        return ScrollView {
            VStack(alignment:.leading,spacing:21) {
                Picker("相机品牌",selection:$brand) {
                    ForEach(CameraBrand.allCases,id:\.self) {Text($0.rawValue).tag($0)}
                }.pickerStyle(.segmented)
                    .onChange(of:brand) { choice in
                        host=choice.host;typing=false
                        if choice != .nikon {nikonHelp=false}
                    }
                layout {
                    VStack(alignment:.leading,spacing:12) {
                        Label("连接相机的 Wi-Fi",systemImage:"wifi").font(.headline)
                        Text(instructions)
                        Text("在系统 Wi-Fi 设置中加入相机热点，再回到这里连接。首次连接请允许访问本地网络。")
                            .foregroundStyle(.secondary)
                        #if os(iOS)
                        if brand == .nikon {nikonAssist}
                        #endif
                    }
                    .font(.subheadline).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    VStack(alignment:.leading,spacing:10) {
                        Text("相机地址").font(.subheadline.weight(.medium))
                        HStack(spacing:8) {
                            TextField(brand.host,text:$host)
                                .textFieldStyle(.plain).focused($typing)
                                .autocorrectionDisabled()
                                .accessibilityLabel("相机地址")
                                #if os(iOS)
                                .keyboardType(.numbersAndPunctuation)
                                .textInputAutocapitalization(.never)
                                #endif
                                .onSubmit {typing=false}
                            Button("默认"){host=brand.host;typing=false}
                                .font(.caption.bold()).foregroundStyle(theme.tint)
                        }.padding(13).background(theme.panel,in:RoundedRectangle(cornerRadius:12))
                        Button {
                            typing=false
                            camera.connect(brand,host:host)
                        } label: {
                            Label("连接相机",systemImage:"camera").font(.body.weight(.semibold))
                                .frame(maxWidth:.infinity,minHeight:46)
                                .foregroundStyle(theme.ink).background(theme.tint,in:Capsule())
                        }
                        Text("仅连接本地设备。可用功能取决于相机型号和固件。")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal:false,vertical:true)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }
            }.padding(wide ? 16:21).frame(maxWidth:860)
        }.scrollDismissesKeyboard(.interactively)
    }

    #if os(iOS)
    private var nikonAssist: some View {
        DisclosureGroup(isExpanded:$nikonHelp) {
            VStack(alignment:.leading,spacing:10) {
                Text("在 SnapBridge 中用蓝牙配对尼康，再点「遥控拍摄」，按提示切换到 Wi-Fi。")
                Text("返回青遇光影后检查热点。若另一款应用仍占用相机，或热点已关闭，请退出遥控拍摄，在机身重新开启 AP 模式。")
                    .foregroundStyle(.secondary)
                Button("重新识别尼康 Wi-Fi") {
                    typing = false
                    camera.recognizeWiFi(nikonOnly:true)
                }.font(.subheadline.weight(.semibold)).foregroundStyle(theme.tint)
                if let url = URL(string:"https://apps.apple.com/app/id1121563450") {
                    Link("在 App Store 查看 SnapBridge",destination:url)
                        .font(.caption).foregroundStyle(theme.tint)
                }
            }.padding(.vertical,9)
        } label: {
            Label("用 SnapBridge 辅助蓝牙配对",systemImage:"antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.medium)).foregroundStyle(theme.tint)
        }
    }
    #endif

    private func selecting(_ enabled:Bool) {
        managing = enabled
        selection = nil
        confirming = false
    }

    private var albumHeader: some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                Picker("文件类型",selection:Binding(get:{camera.filter},set:{camera.selectFilter($0)})) {
                    ForEach(CameraFilter.allCases,id:\.self) {Text($0.title).tag($0)}
                }.pickerStyle(.segmented)
                if managing || camera.items.contains(where:\.canDelete) {
                    Button {selecting(!managing)} label: {
                        Text(managing ? "取消":"管理").font(.subheadline.weight(.medium))
                            .frame(minWidth:44,minHeight:44).foregroundStyle(theme.tint)
                    }
                }
            }.frame(minHeight:44)
            HStack(spacing:4) {
                Text(managing ? "请选择一张机身照片" :
                     camera.filter == .video ? "视频仅支持查看缩略图" : "点选原片，下载后编辑")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength:0)
                SymbolButton("chevron.left","上一页"){camera.load(Array(camera.pages.dropLast()))}
                    .disabled(camera.pages.count <= 1)
                Text("第 \(camera.pages.count) 页").font(.caption).monospacedDigit()
                SymbolButton("chevron.right","下一页"){camera.load(camera.pages+[camera.next])}
                    .disabled(camera.next < 0)
            }
        }.padding(.horizontal,12)
    }

    private func album(_ wide:Bool) -> some View {
        VStack(spacing:0) {
            if camera.full {
                Label("相机存储空间已满，仍可导入原片",systemImage:"exclamationmark.triangle")
                    .font(.caption.weight(.medium)).foregroundStyle(theme.tint).padding(.top,9)
            }
            if let text = camera.notice {
                Text(text).font(.caption).foregroundStyle(theme.tint).padding(8)
            }
            albumHeader
            ScrollView {
                if camera.items.isEmpty && camera.busy == nil {
                    VStack(spacing:14) {
                        Image(systemName:"photo.on.rectangle.angled").font(.title2).foregroundStyle(.secondary)
                        Text(camera.filter == .all ? "相册中没有文件" : "没有匹配的文件").font(.subheadline)
                        Button("重新读取"){camera.load([0])}.foregroundStyle(theme.tint)
                    }.padding(.top,32)
                } else {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:wide ? 108:96),spacing:4)],spacing:10) {
                        ForEach(camera.items) {item in cell(item)}
                    }.padding(.horizontal,6).padding(.bottom,12)
                }
            }.id(camera.revision)
            Divider()
            if managing {
                HStack {
                    Text(selection?.item.name ?? "尚未选择照片").font(.subheadline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(role:.destructive) {confirming = true} label: {
                        Label("删除",systemImage:"trash").font(.subheadline.weight(.semibold))
                            .foregroundStyle(.red).frame(minHeight:48)
                    }.disabled(selection == nil).opacity(selection == nil ? 0.4:1)
                }.padding(.horizontal,16)
            } else {
                HStack(spacing:0) {
                    Button {camera.startLive()} label: {
                        Label("实时取景",systemImage:"viewfinder").frame(maxWidth:.infinity,minHeight:48)
                    }
                    Divider().frame(height:19)
                    Button {camera.capture()} label: {
                        Label("遥控拍照",systemImage:"camera.circle").frame(maxWidth:.infinity,minHeight:48)
                    }.disabled(!camera.canShoot).opacity(camera.canShoot ? 1:0.38)
                }.font(.subheadline.weight(.semibold)).foregroundStyle(theme.tint)
            }
        }
        .alert("从相机删除这张照片？",isPresented:$confirming,presenting:selection) { request in
            Button("从机身删除",role:.destructive) {
                camera.remove(request.item,from:request.revision)
            }
            Button("取消",role:.cancel) {}
        } message: { request in
            Text("将永久删除相机中的「\(request.item.name)」。仅删除此文件，同名的其他格式会保留。")
        }
        .sheet(item:$clip) { item in
            VStack(spacing:12) {
                HStack {
                    Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    SymbolButton("xmark","关闭缩略图"){clip=nil}
                }
                if let image = camera.thumbnails[item.id] {
                    Image(decorative:image,scale:1).resizable().scaledToFit()
                } else {
                    Image(systemName:"film").font(.largeTitle).foregroundStyle(.secondary)
                }
                Text("视频仅支持查看缩略图").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength:0)
            }.padding()
            #if os(iOS)
            .presentationDetents([.medium,.large])
            #else
            .frame(minWidth:400,minHeight:400)
            #endif
        }
    }

    private func cell(_ item:CameraItem) -> some View {
        let checked = selection?.item == item
        let enabled = !managing || item.canDelete
        return Button {
            if managing {
                selection = checked ? nil:Selection(item:item,revision:camera.revision)
            } else if item.isVideo {
                clip = item
            } else {
                camera.importPhoto(item,deliver:take)
            }
        } label: {
            thumbnail(item,checked:checked)
        }
        .disabled(!enabled).opacity(enabled ? 1:0.45)
        .accessibilityLabel((managing ? "选择 " : item.isVideo ? "视频缩略图 " : "导入 ")+item.name)
        .accessibilityAddTraits(checked ? .isSelected:[])
    }

    private func thumbnail(_ item:CameraItem,checked:Bool) -> some View {
        let suffix = (item.name as NSString).pathExtension.uppercased()
        return VStack(spacing:5) {
            Rectangle().fill(theme.panel).aspectRatio(1,contentMode:.fit)
                .overlay {
                    if let image = camera.thumbnails[item.id] {
                        Image(decorative:image,scale:1).resizable().scaledToFill()
                    } else {
                        Image(systemName:item.isVideo ? "film":"photo").foregroundStyle(.secondary)
                    }
                }
                .clipped()
                .overlay(alignment:.bottomLeading) {
                    HStack(spacing:3) {
                        if item.isVideo {Image(systemName:"video.fill")}
                        if !suffix.isEmpty {Text(suffix)}
                    }.font(.system(size:10,weight:.semibold))
                        .foregroundStyle(.white).padding(.horizontal,5).padding(.vertical,3)
                        .background(.black.opacity(0.55),in:RoundedRectangle(cornerRadius:5)).padding(5)
                }
                .clipShape(RoundedRectangle(cornerRadius:8))
                .overlay(alignment:.topTrailing) {
                    if managing && item.canDelete {
                        Image(systemName:checked ? "checkmark.circle.fill":"circle")
                            .font(.title3).foregroundStyle(checked ? theme.tint:.white)
                            .background(.black.opacity(0.45),in:Circle()).padding(7)
                    }
                }
                .overlay {
                    if checked {RoundedRectangle(cornerRadius:8).strokeBorder(theme.tint,lineWidth:3)}
                }
            Text(item.name).font(.caption2).lineLimit(1).truncationMode(.middle)
        }.contentShape(Rectangle())
    }

    private func progress(_ title:String) -> some View {
        ZStack {
            theme.paper.opacity(camera.live ? 0.40:0.78).ignoresSafeArea()
            VStack(spacing:12) {
                Text(title).font(.headline)
                if let item = camera.download {
                    Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                    TimelineView(.periodic(from:.now,by:0.25)) { _ in
                        let bytes = max(0,camera.received)
                        VStack(spacing:6) {
                            if item.size > 0 {ProgressView(value:min(1,Double(bytes)/Double(item.size)))}
                            else {ProgressView()}
                            Text(ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file))
                                .font(.caption.monospacedDigit())
                        }
                    }
                } else {ProgressView()}
                if !camera.deleting {
                    Button(camera.automatic ? "取消，手动连接":"取消并断开"){camera.disconnect()}.font(.subheadline).foregroundStyle(theme.tint)
                }
            }.foregroundStyle(camera.live ? Color.white:Color.primary).padding(19).frame(width:245).background(theme.panel,in:RoundedRectangle(cornerRadius:18))
                .rotationEffect(.degrees(camera.live ? Double(controlTurns)*90:0))
        }
    }
}
