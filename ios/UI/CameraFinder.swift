import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Live JPEGs are already upright after ImageIO applies their EXIF transform.
/// Only a landscape buffer can need an additional body-reported rotation.
enum FinderRotation: Int {
    case none = 0, right = 1, reverse = 2, left = 3

    init(width:Int,height:Int,orientation:String?) {
        guard width > height else {self = .none;return}
        switch orientation {
        case "vertical_left": self = .left
        case "vertical_right": self = .right
        case "reverse": self = .reverse
        default: self = .none
        }
    }
    var imageOrientation: Image.Orientation {
        switch self {
        case .none: return .up
        case .left: return .left
        case .right: return .right
        case .reverse: return .down
        }
    }
    var swapsAxes: Bool {self == .left || self == .right}

    func turned(by quarters:Int) -> Self {
        Self(rawValue:((rawValue + quarters) % 4 + 4) % 4) ?? self
    }

    /// Compare the areas available for two uncropped, undistorted previews.
    /// A small dead band avoids rotating on nearly square split-screen layouts.
    func fitted(width:Int,height:Int,inside box:CGSize) -> Self {
        guard width > 0, height > 0, box.width > 0, box.height > 0 else {return self}
        let w = CGFloat(swapsAxes ? height:width)
        let h = CGFloat(swapsAxes ? width:height)
        let scale = min(box.width/w,box.height/h)
        let otherScale = min(box.width/h,box.height/w)
        guard otherScale > scale * 1.02 else {return self}
        return turned(by:self == .right ? -1:1)
    }

    /// Both coordinate systems are normalized from the top-left corner.
    func sensorPoint(_ p:CGPoint) -> CGPoint {
        switch self {
        case .none: return p
        case .left: return CGPoint(x:1-p.y,y:p.x)
        case .right: return CGPoint(x:p.y,y:1-p.x)
        case .reverse: return CGPoint(x:1-p.x,y:1-p.y)
        }
    }
    func displayPoint(_ p:CGPoint) -> CGPoint {
        switch self {
        case .left: return Self.right.sensorPoint(p)
        case .right: return Self.left.sensorPoint(p)
        default: return sensorPoint(p)
        }
    }
}

/// Clockwise quarter turns measured against the top edge of a portrait phone.
/// Retain the previous grip when flat, diagonally poised or in sudden motion.
struct FinderGrip {
    var held: Int?
    private var pending: Int?

    mutating func sample(x:Double,y:Double,z:Double) {
        let magnitude = x*x + y*y + z*z
        guard (0.60...1.55).contains(magnitude), abs(z) < 0.82,
              max(abs(x),abs(y)) > 0.55, abs(abs(x)-abs(y)) > 0.17
        else {pending = nil;return}
        let direction = abs(x) > abs(y) ? (x < 0 ? 1 : -1) : (y < 0 ? 0 : 2)
        if direction == pending {held = direction}
        pending = direction
    }

    func turns(relativeTo interface:Int) -> Int {
        guard let held else {return 0}
        let difference = held - interface
        if difference > 2 {return difference - 4}
        if difference < -2 {return difference + 4}
        return difference
    }
}

/// The framing grid and AF point are display overlays, never written to a photo.
struct CameraFinder: View {
    @ObservedObject var camera: CameraSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirmation: String?
    let wide: Bool
    @Binding var turns: Int
    private var angle: Angle {.degrees(Double(turns)*90)}
    private var transverse: Bool {turns % 2 != 0}
    @AppStorage("liveGrid") private var grid = true
    @State private var fitPreview = true
    @State private var compact = false
    #if os(iOS)
    @State private var previousIdleSetting:Bool?
    #endif
    @State private var selected: String?
    private let mint = Color(red:0.58,green:0.92,blue:0.86)
    private let paper = Color(red:0.035,green:0.056,blue:0.064)
    private var settings: [CameraControl] {camera.controls?.controls ?? []}
    private var active: CameraControl? {settings.first{$0.key == selected && !$0.choices.isEmpty}}
    private var focusAvailable: Bool {camera.controls?.focus == true}

    private var rotation:FinderRotation {
        guard let frame = camera.frame else {return .none}
        return FinderRotation(width:frame.width,height:frame.height,orientation:camera.controls?.orientation)
    }

    var body: some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing:0)) : AnyLayout(VStackLayout(spacing:0))
        layout {
            VStack(spacing:0) {
                if !compact {header}
                image
                if !compact && !settings.isEmpty {deck}
            }
            controls
        }
        #if os(iOS)
        .background(FinderOrientation(turns:$turns).allowsHitTesting(false))
        .onAppear {
            guard previousIdleSetting == nil else {return}
            previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        }
        .onDisappear {
            if let previousIdleSetting {UIApplication.shared.isIdleTimerDisabled = previousIdleSetting}
            previousIdleSetting = nil
        }
        #endif
        .foregroundStyle(.white).tint(mint)
        .background(paper.ignoresSafeArea())
        .environment(\.colorScheme,.dark)
        .task(id:camera.notice) {
            confirmation = camera.notice
            guard confirmation != nil else {return}
            try? await Task.sleep(nanoseconds:4_000_000_000)
            if !Task.isCancelled {confirmation = nil}
        }
    }

    private var header: some View {
        HStack(spacing:transverse ? 7:10) {
            Button {dismiss()} label: {
                Image(systemName:"xmark").font(.system(size:15,weight:.medium)).rotationEffect(angle).frame(width:32,height:40)
                    .contentShape(Rectangle())
            }.accessibilityLabel("退出取景")
            Text(camera.model ?? "实时取景")
                .font(.system(size:transverse ? 10:13,weight:.semibold)).lineLimit(transverse ? 3:1)
                .multilineTextAlignment(.center).minimumScaleFactor(0.72)
                .frame(width:transverse ? (wide ? 40:48):nil,height:transverse ? 42:nil)
                .rotationEffect(angle).frame(width:transverse ? 48:nil)
            if let mode = camera.controls?.mode,!mode.isEmpty {
                Text(mode).font(.system(size:12,weight:.bold,design:.monospaced))
                    .lineLimit(1).padding(.horizontal,6).padding(.vertical,3)
                    .background(mint.opacity(0.14),in:RoundedRectangle(cornerRadius:5)).foregroundStyle(mint)
                    .rotationEffect(angle)
            }
            Spacer(minLength:0)
            if let info = camera.controls {
                if info.remaining >= 0 {
                    status(String(info.remaining),"sdcard")
                        .foregroundStyle(camera.full ? Color.orange:Color.white)
                        .accessibilityLabel("剩余 \(info.remaining) 张")
                }
                if !info.battery.isEmpty {
                    status(info.battery,"bolt.fill")
                        .accessibilityLabel("电量 "+info.battery)
                }
            }
            Button {grid.toggle()} label: {
                Image(systemName:"grid").font(.system(size:17)).rotationEffect(angle)
                    .frame(width:36,height:42).foregroundStyle(grid ? mint:Color.white)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("三分线").accessibilityValue(grid ? "开启":"关闭")
        }
        .font(.system(size:12,weight:.medium,design:.monospaced)).lineLimit(1)
        .padding(.leading,16).padding(.trailing,6).frame(height:wide ? 42:50)
    }

    private func status(_ text:String,_ symbol:String) -> some View {
        let layout = transverse ? AnyLayout(VStackLayout(spacing:2)):AnyLayout(HStackLayout(spacing:4))
        return layout {
            Image(systemName:symbol)
            Text(text).minimumScaleFactor(0.65)
        }.frame(width:transverse ? (wide ? 40:46):nil)
            .rotationEffect(angle).frame(width:transverse ? 37:nil)
    }

    private var image: some View {
        GeometryReader { box in
            ZStack {
                Color.black
                if let frame = camera.frame {
                    let natural = rotation.turned(by:turns)
                    #if os(iOS)
                    let fitted = natural.fitted(width:frame.width,height:frame.height,inside:box.size)
                    #else
                    let fitted = natural
                    #endif
                    let transform = fitPreview ? fitted:natural
                    let w = CGFloat(transform.swapsAxes ? frame.height:frame.width)
                    let h = CGFloat(transform.swapsAxes ? frame.width:frame.height)
                    let scale = min(box.size.width/w,box.size.height/h)
                    let size = CGSize(width:scale*w,height:scale*h)
                    Image(decorative:frame,scale:1,orientation:transform.imageOrientation)
                        .resizable().interpolation(.high).frame(width:size.width,height:size.height)
                        .overlay {
                            if grid {
                                Thirds().stroke(.black.opacity(0.23),lineWidth:1)
                                Thirds().stroke(.white.opacity(0.48),lineWidth:0.5)
                            }
                            if let raw = camera.focusPoint {
                                let point = transform.displayPoint(raw)
                                focusTarget.position(x:point.x*size.width,y:point.y*size.height)
                            }
                        }
                        .clipped().contentShape(Rectangle())
                        .gesture(SpatialTapGesture().onEnded { value in
                            if selected != nil {selected=nil;return}
                            guard focusAvailable,CGRect(origin:.zero,size:size).contains(value.location) else {return}
                            let point = CGPoint(x:value.location.x/size.width,y:value.location.y/size.height)
                            camera.focus(at:transform.sensorPoint(point))
                        })
                        .accessibilityElement(children:.ignore)
                        .accessibilityLabel("取景画面").accessibilityIdentifier("camera.preview")
                    if fitted != natural && !compact {
                        previewMode.position(x:max(28,box.size.width-30),y:30)
                    }
                } else {ProgressView().tint(.white)}
            }
            .overlay {
                // The grid and AF point use the final JPEG transform above.
                // The hint follows the phone independently.
                VStack(spacing:0) {
                    if let text = confirmation {
                        Text(text).font(.caption.weight(.medium)).multilineTextAlignment(.center)
                            .padding(9).background(.black.opacity(0.74),in:Capsule()).padding(8)
                    } else if camera.full {
                        Label("存储空间已满",systemImage:"exclamationmark.triangle.fill")
                            .font(.caption.bold()).foregroundStyle(.orange).padding(9)
                            .background(.black.opacity(0.78),in:Capsule()).padding(8)
                    }
                    Spacer(minLength:0)
                    if active == nil && focusAvailable && !compact && camera.focusPoint == nil {
                        Label("轻点画面对焦",systemImage:"scope")
                            .font(.system(size:11,weight:.medium))
                            .padding(.horizontal,10).padding(.vertical,6)
                            .background(.black.opacity(0.56),in:Capsule()).padding(.bottom,8)
                    }
                }
                .frame(width:transverse ? box.size.height:box.size.width,height:transverse ? box.size.width:box.size.height)
                .rotationEffect(angle).allowsHitTesting(false)
            }
            .overlay(alignment:.bottom) {
                if let active,!compact {values(active)}
            }
            .overlay(alignment:.topLeading) {
                if camera.nikonPreview && !compact {
                    previewQuality.padding(6)
                }
            }
        }
    }

    private var previewQuality: some View {
        let size = NikonQuality(rawValue:camera.currentSize)
        let actual = camera.currentSize == 0 ? "机身":size?.title ?? "机身"
        let label = camera.currentSize > 0 && camera.quality == .auto ? "自动·"+actual:actual
        return Menu {
            ForEach(NikonQuality.allCases,id:\.rawValue) { choice in
                Button {
                    camera.setQuality(choice)
                } label: {
                    if camera.quality == choice {
                        Label(choice.title,systemImage:"checkmark")
                    } else {Text(choice.title)}
                }.disabled(camera.unavailableSizes.contains(choice.rawValue))
            }
            Divider()
            Text("仅影响取景，不改变拍摄原片")
        } label: {
            HStack(spacing:4) {
                Text(label).font(.system(size:11,weight:.semibold)).lineLimit(1)
                Image(systemName:camera.currentSize == 0 ? "lock.fill":"chevron.down")
                    .font(.system(size:9,weight:.bold)).foregroundStyle(mint)
            }
            .padding(.horizontal,9).frame(height:29)
            .background(.black.opacity(0.62),in:Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.24),lineWidth:0.5))
            .fixedSize().rotationEffect(angle)
            .frame(width:transverse ? 44:nil,height:transverse ? 94:44)
            .contentShape(Rectangle())
        }
        .disabled(camera.adjusting || camera.currentSize == 0)
        .accessibilityLabel("取景画质").accessibilityValue(label)
        .accessibilityHint(camera.currentSize == 0 ? "机身未提供可用的预览尺寸":"只改变实时取景的分辨率")
        .accessibilityIdentifier("camera.preview.quality")
    }

    private var previewMode: some View {
        Button {fitPreview.toggle()} label: {
            Text(fitPreview ? "原向":"适配").font(.system(size:12,weight:.semibold))
                .foregroundStyle(.white)
                .frame(width:44,height:30)
                .background(.black.opacity(0.62),in:Capsule())
                .overlay(Capsule().stroke(.white.opacity(0.24),lineWidth:0.5))
                .rotationEffect(angle)
                .frame(width:48,height:48)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(fitPreview ? "按原方向预览":"适配取景区域")
        .accessibilityHint("只改变取景预览，不改变拍摄照片")
    }

    private var focusTarget: some View {
        RoundedRectangle(cornerRadius:4)
            .stroke(camera.focusReady ? mint:Color.white,lineWidth:1.5)
            .frame(width:54,height:54)
            .overlay { Circle().fill(camera.focusReady ? mint:Color.white).frame(width:3,height:3) }
            .scaleEffect(camera.focusReady ? 0.83:1.0)
            .animation(.easeOut(duration:0.16),value:camera.focusReady)
            .shadow(color:.black.opacity(0.6),radius:1)
            .allowsHitTesting(false)
    }

    private var deck: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:2) {
                ForEach(settings,id:\.key) { item in
                    let isActive = selected == item.key
                    let locked = item.choices.isEmpty
                    Button {selected = isActive ? nil:item.key} label: {
                        VStack(spacing:4) {
                            HStack(spacing:3) {
                                Text(item.label)
                                if locked {Image(systemName:"lock.fill").font(.system(size:8))}
                            }.font(.system(size:11,weight:.medium)).foregroundStyle(isActive ? mint:Color.white.opacity(0.66))
                            Text(item.title.isEmpty ? item.value:item.title)
                                .font(.system(size:14,weight:.semibold,design:.rounded)).monospacedDigit()
                                .foregroundStyle(locked ? Color.white.opacity(0.72):mint)
                        }
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(width:transverse ? (wide ? 50:58):nil,height:transverse ? 48:nil)
                        .rotationEffect(angle)
                        .padding(.horizontal,transverse ? 2:9).frame(minWidth:58,minHeight:50)
                        .background(isActive ? mint.opacity(0.12):Color.clear,in:RoundedRectangle(cornerRadius:11))
                        .contentShape(Rectangle())
                    }
                    .disabled(locked || camera.adjusting)
                    .accessibilityIdentifier("camera.control."+item.key)
                    .accessibilityLabel(item.label)
                    .accessibilityValue(item.title.isEmpty ? item.value:item.title)
                    .accessibilityAddTraits(isActive ? .isSelected:[])
                }
            }.padding(.horizontal,8)
        }.frame(height:wide ? 55:64)
    }

    private func values(_ tool:CameraControl) -> some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal,showsIndicators:false) {
                HStack(spacing:6) {
                    ForEach(tool.choices,id:\.id) { option in
                        let current = option.id == tool.value
                        Button {camera.set(tool,to:option)} label: {
                            Text(option.title.isEmpty ? option.id:option.title)
                                .font(.system(size:14,weight:.semibold)).monospacedDigit()
                                .lineLimit(transverse ? 2:1).multilineTextAlignment(.center).minimumScaleFactor(0.72)
                                .frame(width:transverse ? 78:nil,height:transverse ? 38:nil)
                                .rotationEffect(angle)
                                .frame(width:transverse ? 46:nil,height:transverse ? 84:nil)
                                .padding(.horizontal,transverse ? 0:13).frame(minHeight:36)
                                .foregroundStyle(current ? paper:Color.white)
                                .background(current ? mint:Color.white.opacity(0.10),in:RoundedRectangle(cornerRadius:transverse ? 12:18))
                                .contentShape(Rectangle())
                        }
                        .id(option.id).disabled(camera.adjusting)
                        .accessibilityIdentifier("camera.choice."+tool.key+"."+option.id)
                        .accessibilityAddTraits(current ? .isSelected:[])
                    }
                }.padding(.horizontal,12)
            }
            .onAppear {reader.scrollTo(tool.value,anchor:.center)}
            .onChange(of:tool.value) { value in
                withAnimation(.easeOut(duration:0.18)) {reader.scrollTo(value,anchor:.center)}
            }
        }
        .frame(height:transverse ? 96:52).background(.black.opacity(0.80)).id(tool.key + (transverse ? ".cross":".normal"))
    }

    private var controls: some View {
        let layout = wide ? AnyLayout(VStackLayout(spacing:0)) : AnyLayout(HStackLayout(spacing:0))
        return layout {
            Spacer(minLength:4)
            Button {camera.load([0])} label: {
                ZStack {
                    if let thumb = camera.latestImage {
                        Image(decorative:thumb,scale:1).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.09)
                        Image(systemName:"photo.on.rectangle")
                    }
                }
                .frame(width:44,height:44).rotationEffect(angle).clipShape(RoundedRectangle(cornerRadius:11))
                .overlay(RoundedRectangle(cornerRadius:11).stroke(.white.opacity(0.55),lineWidth:1))
            }.accessibilityLabel("相册").accessibilityValue(camera.latestName ?? "相机相册")
            Spacer(minLength:4)
            Button {camera.capture()} label: {
                Circle().fill(.white).frame(width:61,height:61).padding(5)
                    .overlay(Circle().stroke(.white,lineWidth:3))
                    .overlay {if camera.adjusting { ProgressView().tint(paper) }}
            }.accessibilityLabel("拍照").disabled(!camera.canShoot).opacity(camera.full ? 0.33:1)
            Spacer(minLength:4)
            Button {
                selected = nil
                compact.toggle()
            } label: {
                Image(systemName:compact ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right")
                    .font(.system(size:19,weight:.medium)).rotationEffect(angle).frame(width:44,height:44)
                    .background(.white.opacity(0.08),in:Circle())
            }.accessibilityLabel(compact ? "展开控件":"收起控件")
            Spacer(minLength:4)
        }.frame(width:wide ? 97:nil,height:wide ? nil:103)
    }
}

private struct Thirds: Shape {
    func path(in rect:CGRect) -> Path {
        var lines = Path()
        for i:CGFloat in [1,2] {
            let x=rect.width*i/3, y=rect.height*i/3
            lines.move(to:CGPoint(x:x,y:0));lines.addLine(to:CGPoint(x:x,y:rect.height))
            lines.move(to:CGPoint(x:0,y:y));lines.addLine(to:CGPoint(x:rect.width,y:y))
        }
        return lines
    }
}
