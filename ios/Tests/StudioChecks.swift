import Foundation
import SwiftUI
import CoreGraphics
import ImageIO

@main
struct StudioChecks {
    static func checkCameraNetwork() {
        func wifi(_ ip:String, _ gateway:String? = nil, ssid:String? = nil) -> CameraWiFi {
            CameraWiFi(address:CameraWiFi.ip(ip)!,mask:0xffffff00,gateway:gateway.flatMap(CameraWiFi.ip),ssid:ssid,bssid:nil)
        }
        let gr = CameraConnection(brand:.ricoh,host:"192.168.0.1",model:"GR IIIx",wifi:wifi("192.168.0.8"))
        let nikon = CameraConnection(brand:.nikon,host:"192.168.1.1",model:"Z6III",wifi:wifi("192.168.1.12","192.168.1.1"))
        let canon = CameraConnection(brand:.canon,host:"192.168.1.2:8080",model:"Canon",wifi:wifi("192.168.1.12","192.168.1.1"))
        let other = CameraConnection(brand:.ricoh,host:gr.host,model:"GR IV",wifi:gr.wifi)
        let saved = [gr,nikon]
        precondition(CameraConnection.match(wifi("192.168.0.20"),among:saved)?.models == [gr.model])
        precondition(CameraConnection.match(wifi("192.168.1.23","192.168.1.1"),among:[nikon,gr])?.models == [nikon.model])
        precondition(CameraConnection.match(wifi("192.168.33.22"),among:saved) == nil)
        precondition(CameraConnection.match(wifi("192.168.0.20","192.168.0.1"),among:saved) == nil)
        let shared = CameraConnection.match(wifi("192.168.0.20"),among:[gr,other,nikon])
        precondition(shared?.models == [gr.model,other.model] && shared?.host == "192.168.0.1:80")
        precondition(shared?.models.contains("Unknown GR") == false)
        let alt = CameraConnection(brand:.ricoh,host:"192.168.0.1:9000",model:"GR IV",wifi:gr.wifi)
        precondition(CameraConnection.match(wifi("192.168.0.20"),among:[gr,alt]) == nil)
        precondition(CameraConnection.match(wifi("192.168.0.20"),among:[]) == nil)
        precondition(CameraConnection.match(wifi("192.168.1.34","192.168.1.1"),among:[canon]) == nil)
        let identified = CameraConnection(brand:.canon,host:canon.host,model:"Canon",wifi:wifi("192.168.1.12",ssid:"EOS"))
        precondition(CameraConnection.match(wifi("192.168.1.32",ssid:"EOS"),among:[identified])?.models == [identified.model])
        precondition(CameraConnection.match(wifi("192.168.1.32",ssid:"Home"),among:[identified]) == nil)
        precondition(nikon.permitsRetry(on:wifi("192.168.1.81","192.168.1.1"),among:saved))
        precondition(!nikon.permitsRetry(on:wifi("192.168.1.81","192.168.1.1",ssid:"Home"),among:saved))
        let sharedGateway = CameraConnection(brand:.canon,host:"192.168.1.1:8080",model:"EOS",wifi:nikon.wifi)
        precondition(!nikon.permitsRetry(on:wifi("192.168.1.81","192.168.1.1"),among:[nikon,sharedGateway]))
        precondition(!nikon.permitsRetry(on:gr.wifi,among:saved))
        precondition(!nikon.permitsRetry(on:nikon.wifi,among:[]))
        precondition(!gr.wifi.contains("192.168.1.1"))
        precondition(!gr.wifi.contains("192.168.0.8"))
        precondition(!gr.wifi.contains("example.com"))
        print("Current Wi-Fi beats last-used camera, DHCP drift and ambiguous routes passed")
    }

    static func checkPreviewPolicy() {
        precondition(NikonQuality.allCases.map(\.title) == ["自动","流畅","均衡","高清"])
        precondition(NikonQuality.allCases.map(\.target) == [2,1,2,3])
        var policy = NikonPreviewPolicy()
        precondition(policy.next(size:2,transfer:0.181,now:0) == nil)
        precondition(policy.next(size:2,transfer:0.180,now:1) == nil)
        precondition(policy.next(size:2,transfer:0.300,now:2) == nil)
        precondition(policy.next(size:2,transfer:0.250,now:3) == nil)
        precondition(policy.next(size:2,transfer:0.250,now:4) == 1)
        policy.changed(at:4)
        for i in 1...20 {
            precondition(policy.next(size:1,transfer:0.040,now:4+Double(i)*0.04) == nil)
        }
        precondition(policy.next(size:1,transfer:0.040,now:16) == 2)
        policy.changed(at:16)
        precondition(policy.next(size:2,transfer:0.700,now:17) == nil)
        precondition(policy.next(size:2,transfer:0.700,now:20) == 1)
        policy = NikonPreviewPolicy()
        precondition(policy.next(size:2,transfer:0.651,now:1) == 1)
        precondition(policy.next(size:0,transfer:3,now:5) == nil)
        for i in 1...17 {
            precondition(policy.next(size:1,transfer:0.05,now:20+Double(i)) == nil)
        }
        precondition(policy.next(size:1,transfer:0.075,now:38) == nil)
        precondition(policy.next(size:1,transfer:0.05,now:39) == nil)
        print("Nikon viewfinder modes, thresholds and anti-oscillation intervals passed")
    }

    static func checkCameraItems() {
        func file(_ name:String, _ kind:String, _ allowed:Bool) -> CameraItem {
            CameraItem(id:"1",name:name,size:100,kind:kind,deletable:allowed)
        }
        precondition(CameraFilter.allCases.map(\.rawValue) == ["all","raw","jpg","video"])
        precondition(file("IMG.DNG","raw",true).canDelete)
        precondition(file("IMG.JPG","jpg",true).canDelete)
        precondition(!file("IMG.JPG","jpg",false).canDelete)
        precondition(!file("IMG\0.JPG","jpg",true).canDelete)
        precondition(!file("IMG.MXF","video",true).canDelete)
        precondition(file("IMG.MTS","video",false).isVideo)
        precondition(!file("IMG.BIN","",true).canDelete)
        print("Camera filters and per-file permissions passed")
    }

    static func checkGrip() {
        var grip = FinderGrip()
        precondition(grip.turns(relativeTo:1) == 0)
        for (x,y,expected) in [(0.0,-1.0,0),(-1,0,1),(1,0,-1),(0,1,2)] {
            let before = grip.held
            grip.sample(x:x,y:y,z:0)
            precondition(grip.held == before)
            grip.sample(x:x,y:y,z:0)
            precondition(grip.held == expected)
            for interface in [0,1,-1,2] {
                let turns = grip.turns(relativeTo:interface)
                precondition(abs(turns) <= 2)
                precondition((turns + interface - expected) % 4 == 0)
            }
            // Flat, diagonal, freefall and shake readings leave the last
            // stable grip intact even if the system interface is locked.
            for _ in 0...3 {
                grip.sample(x:0.05,y:-0.08,z:0.99)
                grip.sample(x:0.15,y:-0.48,z:-0.86)
                grip.sample(x:0.71,y:0.70,z:0)
                grip.sample(x:0,y:0,z:0)
                grip.sample(x:-0.95,y:-1.92,z:-0.1)
                precondition(grip.held == expected)
            }
        }
        print("Grip, interface lock, flat posture and diagonal hysteresis passed")
    }

    static func checkFinderOrientation() {
        let tap = CGPoint(x:0.25,y:0.375)
        let cases: [(String?,CGPoint)] = [
            (nil,tap),("none",tap),("positive",tap),
            ("vertical_left",CGPoint(x:0.625,y:0.25)),
            ("vertical_right",CGPoint(x:0.375,y:0.75)),
            ("reverse",CGPoint(x:0.75,y:0.625))
        ]
        for (orientation,expected) in cases {
            let rotation = FinderRotation(width:900,height:600,orientation:orientation)
            precondition(rotation.sensorPoint(tap) == expected)
            precondition(rotation.displayPoint(expected) == tap)
            precondition(FinderRotation(width:600,height:900,orientation:orientation) == .none)
        }
        precondition(FinderRotation(width:600,height:600,orientation:"vertical_left") == .none)
        let tall = CGSize(width:390,height:536)
        let wide = CGSize(width:660,height:272)
        let raw = FinderRotation.none
        precondition(raw.fitted(width:900,height:600,inside:tall) == .right)
        precondition(raw.fitted(width:900,height:600,inside:wide) == .none)
        precondition(raw.fitted(width:600,height:900,inside:tall) == .none)
        precondition(raw.fitted(width:600,height:900,inside:wide) == .right)
        precondition(raw.fitted(width:600,height:600,inside:wide) == .none)
        precondition(raw.fitted(width:900,height:600,inside:CGSize(width:400,height:402)) == .none)
        for body in [FinderRotation.none,.left,.right,.reverse] {
            for turns in -2...2 {
                let natural = body.turned(by:turns)
                precondition(natural.turned(by:-turns) == body)
                for box in [tall,wide] {
                    let fitted = natural.fitted(width:900,height:600,inside:box)
                    precondition(fitted.swapsAxes == (box == tall))
                    precondition(fitted.displayPoint(fitted.sensorPoint(tap)) == tap)
                    if natural.swapsAxes == (box == tall) {precondition(fitted == natural)}
                }
            }
        }
        print("System window, preview-only fit, body/grip rotation and AF round trips passed")
    }

    static func checkSharing(_ original: Project, _ library: Library, _ renderer: Renderer) throws {
        let fm = FileManager.default
        var p = original
        p.kind = .split
        p.board.parts = 3
        p.frame.border = 6
        p.frame.stamp = "青遇光影"
        let create = {
            try PhotoExport {folder in
                try renderer.export(p,library,.png,0.95,820,folder)
            }
        }
        var request: PhotoShare? = try .output(create())
        let pages = request!.urls
        precondition(pages.map(\.lastPathComponent) == ["iCyan-01.png","iCyan-02.png","iCyan-03.png"])
        precondition(pages.allSatisfy {PhotoOutput.thumb($0) != nil})
        let first = try Data(contentsOf:pages[0])
        request = nil
        precondition(!fm.fileExists(atPath:pages[0].deletingLastPathComponent().path))
        request = try .output(create())
        precondition(request!.urls != pages)
        let retry = try Data(contentsOf:request!.urls[0])
        precondition(retry == first)
        request = nil
        var failedFolder: URL?
        let failure = try? PhotoExport {folder in
            failedFolder = folder
            try first.write(to:folder.appendingPathComponent("partial.png"))
            throw StudioFailure("模拟中止")
        }
        precondition(failure == nil && !fm.fileExists(atPath:failedFolder!.path))
        let card = LocalPreset("分享图",from:original.edit)
        request = try .recipe(renderer.recipe(card,project:original,library:library))
        let url = request!.urls[0]
        let restored = try PresetImageCode.recognize(url)
        precondition(restored.name == card.name)
        request = nil
        precondition(!fm.fileExists(atPath:url.path))
        precondition(fm.fileExists(atPath:library.input(original).path))
        print("Share files, split ordering, PNG metadata, release, interrupted export and retry passed")
    }

    static func checkIndependentSkin() {
        var ui = Selection()
        ui.switchTab(.portrait)
        let body = ui.search("身体磨皮").first!
        precondition(body.key==118 && ui.search("面部磨皮").first?.key==11)
        ui.select(body)
        ui.key = 127
        precondition(ui.skinTarget == 118)
        var grade = CyanGrade()
        grade.smoothingMode(0,target:ui.skinTarget)
        precondition(grade.levels[11] == 0 && grade.levels[118] == 50)
        ui.key = 11
        ui.key = 127
        grade.smoothingMode(2,target:ui.skinTarget)
        precondition(grade.levels[11] == 0 && grade.levels[118] == 50 && grade.levels[127] == 2)
        grade.levels[118] = 0
        grade.smoothingMode(1,target:ui.skinTarget)
        precondition(grade.levels[11] == 50 && grade.levels[118] == 0)
        grade.levels[118] = 71
        grade.smoothingMode(0,target:ui.skinTarget)
        precondition(grade.levels[11] == 50 && grade.levels[118] == 71 && grade.levels[127] == 0)
        var edit = CyanEdit()
        edit.grade = grade
        edit.people[1] = grade
        let preview = EditParameter.level(.person(1),118).restored(edit,comparing:true)
        precondition(preview.grade == grade && preview.people[1]?.levels[11] == 50 && preview.people[1]?.levels[118] == 0)
        let reset = EditParameter.level(.main,11).restored(edit)
        precondition(reset.grade.levels[11] == 0 && reset.grade.levels[118] == 71 && reset.people[1] == grade)
        let color = LocalPreset("调色",from:edit)
        precondition(color.edit.grade.levels[118]==0 && color.apply(to:edit) == edit)
        print("Skin targets, shared mode, quick actions, scoped comparison and reset passed")
    }

    static func checkSkin(_ photo: CyanPhoto) throws {
        precondition(photo.faceIndices.contains(0))
        func rgb(_ strength:Int, _ mode:Int) throws -> Data {
            var edit = CyanEdit()
            edit.grade.levels[11] = strength
            edit.grade.levels[127] = mode
            guard let data = try photo.render(edit).dataProvider?.data else {throw StudioFailure("Missing pixels")}
            return data as Data
        }
        let original = try rgb(0,0)
        let off = try rgb(0,1)
        precondition(off == original)
        var modes = Set<Data>()
        var changed = [Int]()
        for i in 0...2 {
            let image = try rgb(65,i)
            modes.insert(image)
            let count = stride(from:0,to:image.count,by:4).reduce(0) {result,k in
                let delta = abs(Int(image[k+1])-Int(original[k+1]))
                return result + (delta > 0 ? 1:0)
            }
            precondition(count > 100 && count < photo.width*photo.height/2)
            changed.append(count)
        }
        precondition(modes.count == 3)
        print("Skin smoothing, unchanged at zero, distinct modes, changed green pixels",photo.width,photo.height,changed)
    }

    static func checkPresetTransfer(_ p: Project, _ library: Library, _ renderer: Renderer, _ color: LocalPreset, _ png: RecipeFile) throws {
        let oldData = try JSONEncoder().encode([color])
        var legacy = try JSONSerialization.jsonObject(with:oldData) as! [[String:Any]]
        legacy[0].removeValue(forKey:"portrait")
        let old = try JSONDecoder().decode([LocalPreset].self,from:JSONSerialization.data(withJSONObject:legacy))
        precondition(!old[0].portrait && old[0].id == color.id && old[0].edit == color.edit)
        var edit = p.edit
        edit.people[1] = CyanGrade()
        edit.people[1]?.levels[11] = 73
        edit.people[1]?.levels[118] = 64
        edit.people[1]?.levels[127] = 1
        edit.people[1]?.levels[71] = 7
        edit.people[1]?.levels[234] = 30
        edit.people[1]?.levels[117] = 15
        edit.brushes = [CyanBrush(kind:0,start:.zero,end:.zero,radius:0.1,amount:0.4,soft:0.4)]
        let beauty = LocalPreset("人像测试",from:edit,portrait:true,person:1)
        var desired = CyanEdit()
        desired.grade.levels[11] = 73
        desired.grade.levels[118] = 64
        desired.grade.levels[127] = 1
        desired.grade.levels[117] = 15
        precondition(beauty.edit == desired)
        var destination = edit
        destination.people[1]?.levels[11] = 21
        destination.people[1]?.levels[71] = 15
        destination.people[1]?.levels[234] = 43
        let restored = beauty.apply(to:destination,person:1)
        destination.people[1]?.levels[11] = 73
        precondition(restored == destination)
        let both = color.apply(to:restored)
        precondition(both.people == restored.people && both.brushes == restored.brushes)
        precondition(beauty.apply(to:color.apply(to:edit),person:1) == color.apply(to:beauty.apply(to:edit,person:1)))
        let mixed = try JSONDecoder().decode([LocalPreset].self,from:JSONEncoder().encode([color,beauty]))
        precondition(mixed.count == 2 && mixed[1].portrait && mixed[1].edit == desired)
        for (preset,file) in [(color,png),(beauty,try renderer.recipe(beauty,project:p,library:library))] {
            let url = library.root.appendingPathComponent("compressed.jpg")
            try PhotoOutput.write(file.preview,at:url,.jpg,quality:0.75)
            for input in [file.url,url] {
                let read = try PresetImageCode.recognize(input)
                precondition(read.name == preset.name && read.portrait == preset.portrait)
                var comparable = read.edit
                for i in comparable.layers.indices {comparable.layers[i].id = preset.edit.layers[i].id}
                precondition(comparable == preset.edit)
            }
            var damaged = try Data(contentsOf:file.url)
            damaged[61] ^= 1
            precondition((try? PresetImageCode.embedded(in:damaged)) == nil)
        }
        var dense = color.edit
        let path = (0..<1200).map {i in CGPoint(x:Double(i)/1200.0,y:Double(i%107)/107.0)}
        dense.layers[0].strokes.append(CyanStroke(points:path,radius:0.018,erase:true))
        let heavy = LocalPreset("长编码",from:dense)
        let large = try renderer.recipe(heavy,project:p,library:library)
        let code = try PresetImageCode.embedded(in:Data(contentsOf:large.url))
        precondition((code?.count ?? 0)>1200 && code.flatMap(PresetImageCode.qr)==nil)
        let importHeavy = try PresetImageCode.recognize(large.url)
        precondition(importHeavy.edit.layers.first?.strokes.last?.points == path)
        precondition((try? PresetImageCode.recognize(library.input(p))) == nil)
        print("Legacy preset, selected subject, isolated categories, PNG, JPEG QR, CRC failure, large mask and non-recipe checks passed")
    }

    static func checkRecipe(_ p: Project, _ library: Library, _ renderer: Renderer) throws {
        var source = p.edit
        source.grade.levels[47] = -8
        source.grade.levels[23] = 25
        source.grade.levels[77] = 4
        source.grade.levels[111] = 1
        source.grade.levels[117] = 35
        source.grade.curves[2] = [.zero,CGPoint(x:0.25,y:0.5),CGPoint(x:1,y:1)]
        source.layers[0].enabled = false
        source.layers[0].inverted = true
        let preset = LocalPreset("色调对比",from:source)
        let card = RecipeImage(preset)
        var fields = [RecipeImage.Field]()
        for row in card.rows {
            switch row {
            case .fields(let first,let second):
                fields.append(first)
                if let second {fields.append(second)}
            case .wide(let item): fields.append(item)
            default: break
            }
        }
        precondition(!fields.contains{["范围预览","面部磨皮","身体磨皮","小头"].contains($0.name)})
        precondition(fields.contains{$0.name.contains("蓝") && $0.value=="-8"})
        precondition(fields.contains{$0.value.contains("64→128")})
        precondition(fields.contains{$0.value.contains("天空")})
        precondition(fields.contains{$0.value=="风景"})
        precondition(fields.contains{$0.name=="边缘羽化" && $0.value=="34"})
        precondition(fields.contains{$0.value.contains("80%")})
        precondition(fields.contains{$0.name=="饱和度" && $0.value=="+30"})
        precondition(RecipeImage(LocalPreset("",from:CyanEdit())).rows.isEmpty)
        let file = try renderer.recipe(preset,project:p,library:library)
        guard let png = CGImageSourceCreateWithURL(file.url as CFURL,nil),
              let decoded = CGImageSourceCreateImageAtIndex(png,0,nil) else {throw StudioFailure("Recipe PNG")}
        precondition(CGImageSourceGetCount(png)==1 && decoded.width==1080 && decoded.height>1080)
        precondition(file.preview.height==decoded.height && library.list().first==p)
        try checkPresetTransfer(p,library,renderer,preset,file)
        print("Preset comparison PNG, layer values and project isolation passed",decoded.width,decoded.height)
        var heavy = CyanGrade()
        for section in ToolIndex.tone {
            for key in section.panels.flatMap(\.keys) where key != 111 {heavy.levels[key] = 1}
        }
        var points: [CGPoint] = []
        for i in 0...18 {
            let x = CGFloat(i)/18
            points.append(CGPoint(x:x,y:x*x))
        }
        heavy.curves = Array(repeating:points,count:5)
        source.grade = heavy
        source.layers = (0..<12).map { index in
            var mask = CyanLayer(kind:index)
            mask.grade = heavy
            return mask
        }
        let longest = RecipeImage(LocalPreset("长图测量",from:source))
        let pointRows = longest.rows.filter {
            if case .wide(let item) = $0 {return item.value.contains("→")}
            return false
        }
        precondition(pointRows.count == 13*5*5)
        let longImage = try longest.render(before:file.preview,after:file.preview)
        precondition(longImage.height<=32000 && longImage.height>24000)
        print("12 masks, 65 curves, 1235 points passed",longImage.width,longImage.height)
    }

    @MainActor
    static func main() throws {
        let target = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let docs = target.appendingPathComponent("run-\(UUID())")
        let fm = FileManager.default
        let library = Library(root:docs)
        defer {try? fm.removeItem(at:docs)}
        let photo = Bundle.main.url(forResource:"demo",withExtension:"jpg")!
        var p = try library.make([photo],.photo)
        precondition(library.duplicate(of:photo,kind:.photo)?.id == p.id)
        p.edit.filmID=101; p.edit.grade.levels[1]=14
        p.edit.grade.levels[11]=22; p.edit.geometry.turns=1
        var mask = CyanLayer(kind:2)
        mask.grade.levels[5] = 30; mask.feather = 34
        mask.strokes.append(CyanStroke(points:[CGPoint(x:0.3,y:0.4)],radius:0.04,erase:false))
        p.edit.layers=[mask]
        let recipe = LocalPreset("测试",from:p.edit)
        precondition(recipe.edit.grade.levels[11] == 0 && recipe.edit.geometry.turns == 0)
        var changed = CyanEdit()
        changed.grade.levels[12]=23; changed.geometry.turns=3
        let merged = recipe.apply(to:changed)
        precondition(merged.grade.levels[12]==23 && merged.geometry.turns==3 && merged.layers==p.edit.layers)
        try library.savePresets([recipe]); precondition(library.presets().first?.edit == recipe.edit)
        try library.persist(p)
        precondition(library.list().first == p)
        let all = (ToolIndex.tone + ToolIndex.portrait).flatMap{$0.panels.flatMap(\.keys)}
        precondition(Set(CyanCatalog.controls.keys).subtracting(all) == [0]) // Film intensity has a dedicated slider.
        print("Tool keys",all.count, "+ film intensity,",ToolIndex.tone.count, "color categories,",ToolIndex.portrait.count,"portrait categories")
        precondition(Set(all).count == all.count)
        precondition(all.allSatisfy {CyanCatalog.controls[$0] != nil})
        try checkParameterScopes()
        checkStrips()
        checkFinderOrientation()
        checkGrip()
        checkCameraItems()
        checkCameraNetwork()
        checkPreviewPolicy()
        let render = Renderer()
        let initial = try render.source(p,library,fast:false,analyze:true)
        let preview = try initial.render(p.edit)
        let reduced = try render.source(p,library,fast:true,analyze:true)
        precondition(reduced.faces==initial.faces && reduced.width<=800)
        checkIndependentSkin()
        try checkSkin(initial)
        try checkSkin(reduced)
        try checkRecipe(p,library,render)
        try checkSharing(p,library,render)
        print("Project, preset, analysis passed")
        p.frame.border = 6; p.frame.stamp = "青遇光影"; p.frame.black = true
        for format in FileStyle.allCases {
            let urls = try render.export(p,library,format,0.94,1160,docs)
            let src = CGImageSourceCreateWithURL(urls[0] as CFURL,nil)!
            let cg = CGImageSourceCreateImageAtIndex(src,0,nil)!
            print(format.rawValue,cg.width,cg.height,cg.bitsPerComponent)
            precondition(cg.width > cg.height && cg.bitsPerComponent == format.depth)
        }
        for i in 0..<PhotoOutput.borders.count {
            p.frame.border=i
            _ = try PhotoOutput.decorate(preview,p.frame,camera:"Camera")
        }
        var b = Board()
        for count in 2...12 {
            for style in Board.styles.indices {
                b.style = style; let slots=b.slots(count)
                let sum=slots.reduce(CGFloat(0)){$0+$1.width*$1.height}
                precondition(slots.count==count && abs(sum-1)<0.0001)
                _ = try b.collage(Array(repeating:preview,count:count),edge:160)
            }
        }
        for (_,ratio) in Board.ratios {
            for count in 2...9 {
                b.parts=count; b.ratio=ratio
                let out = try b.split(preview)
                precondition(out.count == count && out.allSatisfy{abs(Double($0.width)/Double($0.height)-ratio)<0.00001})
            }
        }
        print("Collage 99, split 64 and frames passed")
        #if os(macOS)
        _ = NSApplication.shared
        #endif
        let session=Workspace(library:library)
        p.edit.geometry = CyanGeometry()
        p.frame = Decoration()
        session.current=p; session.preview=try initial.render(p.edit); session.original=initial.original
        session.faces=initial.faces
        let exposure = EditParameter.level(.main,1)
        session.beginComparison(exposure)
        precondition(session.comparison?.parameter == exposure && session.current == p && session.history.isEmpty)
        session.endComparison(exposure)
        precondition(session.comparison == nil && session.current == p && session.redo.isEmpty)
        session.reset(exposure)
        precondition(session.history.count == 1 && session.current?.edit == exposure.restored(p.edit))
        session.undo()
        precondition(session.current?.edit == p.edit)
        session.mutate{$0.edit.grade.levels[1]=35};session.undo()
        precondition(session.current?.edit.grade.levels[1]==14)
        session.undo(true); session.saveNow(flush:true);precondition(library.list()[0].edit.grade.levels[1]==35)
        try appearanceChecks(session, target)
        print("Undo, redo, flush, preview appearance checks passed")
        try checkHome(library,photo:photo,outputs:target)
    }

    @MainActor
    static func checkHome(_ library:Library,photo:URL,outputs:URL) throws {
        let notes = ReleaseNote.all
        precondition(notes.first?.version == ReleaseNote.current)
        precondition(Set(notes.map(\.id)).count == notes.count && notes.count > 1)
        precondition(notes.allSatisfy{!$0.title.isEmpty && !$0.summary.isEmpty && !$0.changes.isEmpty})
        print("Bundled release history passed",notes.count,ReleaseNote.current)
        let source = try Data(contentsOf:photo)
        let presets = library.presets()
        let fm = FileManager.default
        for _ in 1...11 {_ = try library.make([photo],.photo)}
        _ = try library.make([photo],.split)
        _ = try library.make([photo,photo],.collage)
        let session = Workspace(library:library)
        let records = session.records
        var home = HomeSelection()
        precondition(records.count == 14 && home.pageCount(records.count) == 2)
        let first = Set(home.visible(records).map(\.id))
        precondition(first.count == 12)
        home.choosing = true
        home.togglePage(first)
        home.page = 1
        let last = Set(home.visible(records).map(\.id))
        precondition(last.count == 2 && last.isDisjoint(with:first))
        home.toggle(records[12].id)
        home.togglePage(last)
        precondition(home.ids.count == 14)
        home.togglePage(last)
        precondition(home.ids == first)
        home.toggle(records[12].id)
        let confirmed = home.ids
        home.finish(count:records.count)
        precondition(!home.choosing && home.ids.isEmpty && library.list().count == 14)

        func capture(_ name:String,_ width:CGFloat,_ height:CGFloat,_ state:HomeSelection,_ style:ColorScheme,_ type:DynamicTypeSize = .large) throws {
            let rect = NSRect(x:0,y:0,width:width,height:height)
            let view = Home(settings:.constant(false),home:state)
                .environmentObject(session).environment(\.colorScheme,style)
                .environment(\.locale,Locale(identifier:"zh_Hans")).dynamicTypeSize(type)
                .buttonStyle(.plain).frame(width:width,height:height).background(Theme(style).paper)
            let window = NSWindow(contentRect:rect,styleMask:[.borderless],backing:.buffered,defer:false)
            window.appearance = NSAppearance(named:style == .dark ? .darkAqua:.aqua)
            let host = NSHostingView(rootView:view)
            window.contentView=host;host.frame=rect
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.25))
            host.layoutSubtreeIfNeeded()
            guard let bmp = host.bitmapImageRepForCachingDisplay(in:rect) else {throw StudioFailure("Home capture")}
            host.cacheDisplay(in:rect,to:bmp)
            guard let image = bmp.cgImage else {throw StudioFailure("Home appearance")}
            try PhotoOutput.write(image,at:outputs.appendingPathComponent(name+".jpg"))
        }
        try capture("home-main",393,770,HomeSelection(),.light)
        try capture("home-more",375,640,HomeSelection(expanded:true),.dark)
        try capture("home-wide",690,310,HomeSelection(expanded:true),.light)
        try capture("home-selection",320,530,HomeSelection(choosing:true,ids:confirmed),.dark,.xxxLarge)
        try capture("home-selection-wide",568,282,HomeSelection(page:1,choosing:true,ids:confirmed),.light,.xxxLarge)

        // A UUID alone is insufficient authorization to remove an unrelated directory.
        let unrelated = UUID()
        try fm.createDirectory(at:library.folder(unrelated),withIntermediateDirectories:true)
        precondition(library.removeProjects([unrelated]).isEmpty && fm.fileExists(atPath:library.folder(unrelated).path))
        var result:Set<UUID>?
        session.removeProjects(confirmed) {result = $0}
        let timeout = Date(timeIntervalSinceNow:5)
        while result == nil && Date() < timeout {RunLoop.main.run(until:Date(timeIntervalSinceNow:0.02))}
        precondition(result == [] && session.busy == nil)
        precondition(session.records == [records[13]] && library.list() == session.records)
        home.finish(count:session.records.count)
        precondition(home.page == 0 && home.visible(session.records).count == 1)
        let retained = try Data(contentsOf:photo)
        precondition(source == retained && presets.map(\.name) == library.presets().map(\.name))
        precondition(confirmed.allSatisfy {!fm.fileExists(atPath:library.folder($0).path)})
        precondition(library.removeProjects([records[13].id]) == [records[13].id])
        precondition(library.list().isEmpty && home.pageCount(0) == 1)
        print("Home day/night, compact, wide, selection across pages and project-only deletion passed")
    }

    static func checkParameterScopes() throws {
        var portrait = CyanEdit()
        portrait.grade.levels[117] = 64
        precondition(Renderer.needsAnalysis(portrait))
        precondition(ToolIndex.portraitIDs.contains(117) && CyanCatalog.controls[117]?.name == "小头")
        portrait.grade.levels[140] = 31
        portrait.people[1] = portrait.grade
        let saved = try JSONEncoder().encode(portrait)
        let decoded = try JSONDecoder().decode(CyanEdit.self,from:saved)
        precondition(decoded == portrait)
        let without = EditParameter.level(.person(1),117).restored(portrait)
        precondition(without.people[1]?.levels[117] == 0 && without.people[1]?.levels[140] == 31)
        precondition(without.grade == portrait.grade && portrait.people[1]?.levels[117] == 64)
        let recipe = LocalPreset("无人物",from:portrait)
        precondition(recipe.edit.grade.levels[117] == 0 && recipe.edit.people.isEmpty)
        precondition(recipe.apply(to:portrait).grade.levels[117] == 64)

        var edit = CyanEdit()
        edit.grade.levels[0] = 43
        edit.grade.levels[32] = 12
        edit.grade.levels[33] = 15
        edit.grade.curves[1] = [.zero, CGPoint(x:0.5,y:0.65), CGPoint(x:1,y:1)]
        edit.grade.curves[2] = edit.grade.curves[1]
        edit.layers = [CyanLayer(kind:0), CyanLayer(kind:2)]
        edit.layers[0].grade = edit.grade
        edit.layers[1].grade = edit.grade
        edit.layers[1].feather = 6
        edit.layers[1].opacity = 45
        let target = edit.layers[1].id
        let local = EditParameter.level(.layer(target),32).restored(edit,comparing:true)
        precondition(local.layers[1].grade.levels[32] == 0 && local.layers[1].grade.levels[33] == 15)
        precondition(local.layers[0] == edit.layers[0] && local.grade == edit.grade)
        let curve = EditParameter.curve(.layer(target),1).restored(edit)
        precondition(curve.layers[1].grade.curves[1] == CyanGrade().curves[1])
        precondition(curve.layers[1].grade.curves[2] == edit.grade.curves[2] && curve.grade == edit.grade)
        let feather = EditParameter.feather(target).restored(edit)
        precondition(feather.layers[1].feather == 20 && feather.layers[1].opacity == 45)
        let opacity = EditParameter.opacity(target).restored(edit)
        precondition(opacity.layers[1].opacity == 100 && opacity.layers[1].feather == 6)
        edit.geometry.vertical = 4
        edit.geometry.angle = -8
        let straight = EditParameter.geometry(\.angle).restored(edit)
        precondition(straight.geometry.angle == 0 && straight.geometry.vertical == 4)
        let film = EditParameter.level(.main,0)
        precondition(film.restored(edit,comparing:true).grade.levels[0] == 0)
        precondition(film.restored(edit).grade.levels[0] == 80 && edit.grade.levels[0] == 43)
    }

    static func checkStrips() {
        var ui = Selection()
        precondition(ui.groups.map(\.name) == ["光影","色彩","质感","HSL","分色","曲线","选色","细节","颗粒","暗角","显影","光学"])
        func pick(_ name:String) { ui.choose(ui.groups.first{$0.name == name}!) }
        func sub(_ name:String) {ui.select(ui.group.panels.first{$0.name == name}!)}
        pick("HSL"); ui.key = 54
        precondition(ui.visibleKeys == [53,54,55])
        ui.switchTab(.portrait)
        precondition(ui.groups.map(\.name) == ["身型","眼部精修","美肤","发型","妆容","布光","手动精修"])
        precondition(ui.portraitLevel == .modules && !ui.drawing && !ui.canStepBack)
        let head = ui.search("小头").first!
        precondition(head.key == 117 && head.context == "身型 · 头部 · 整体比例")
        pick("身型")
        precondition(ui.panel=="躯干" && ui.key==14 && ui.portraitLevel == .tools)
        precondition(ui.group.panels.filter{!$0.contextual && !$0.isHead}.map(\.name) == ["肩颈","躯干","手臂","腿部","身高"])
        sub("手臂");ui.key=214
        ui.enterHead()
        precondition(ui.panel=="整体比例" && ui.portraitLevel == .head && ui.key==117)
        sub("鼻部");ui.key=151
        ui.stepBack()
        precondition(ui.panel=="手臂" && ui.key==214 && ui.portraitLevel == .tools)
        ui.enterHead()
        precondition(ui.panel=="鼻部" && ui.key==151)
        ui.stepBack(); ui.stepBack()
        precondition(ui.portraitLevel == .modules)
        ui.select(head)
        precondition(ui.portraitLevel == .head && ui.key==117)
        ui.stepBack(); ui.stepBack();pick("身型")
        precondition(ui.portraitLevel == .tools && ui.panel=="手臂")
        sub("身型辅助");ui.key=238
        ui.stepBack()
        precondition(ui.panel=="手臂" && ui.key==214)
        pick("眼部精修");sub("眼神光");ui.key=180
        sub("校准双眼");ui.key=76
        precondition(ui.portraitLevel == .context && ui.visibleKeys==[74,75,76])
        ui.stepBack()
        precondition(ui.panel=="眼神光" && ui.key==180)
        ui.select(ui.search("左眼强度").first!)
        precondition(ui.panel=="亮眼" && ui.key==182)
        ui.select(ui.search("反光柔和").first!)
        precondition(ui.panel=="眼神光" && ui.key==181)
        ui.select(ui.search("缩头").first!)
        precondition(ui.panel=="整体比例" && ui.key==117)
        for id in ToolIndex.quickPortrait {
            ui.jump(to:id)
            precondition(ui.key==id && ui.visibleKeys.contains(id))
        }
        ui.select(ui.search("仿制").first!)
        precondition(ui.panel=="点修" && ui.brush==7 && ui.drawing)
        sub("保护笔")
        precondition(ui.drawing && ui.brush==4)
        ui.stepBack()
        precondition(ui.portraitLevel == .modules && !ui.drawing)
        pick("手动精修");sub("点修")
        precondition(ui.brush==7)
        ui.stepBack();pick("身型");sub("身高");ui.key=224
        let old = Set(11...14).union(56...59).union(62...76).union([117,118]).union(127...239)
        precondition(old == ToolIndex.portraitIDs)
        var strokeEdit=CyanEdit()
        for kind in [0,4,6,0] {
            strokeEdit.brushes.append(CyanBrush(kind:kind,start:.zero,end:.zero,radius:0.10,amount:0.5,soft:0.6))
        }
        let noPush = EditParameter.brush(0).restored(strokeEdit)
        precondition(noPush.brushes.map(\.kind)==[4,6] && strokeEdit.brushes.count==4)
        ui.switchTab(.tone); precondition(!ui.drawing && ui.key==54)
        pick("曲线"); ui.channel=4
        ui.switchTab(.mask)
        precondition(ui.key==1 && ui.groups.count==10 && ui.search("显影").isEmpty)
        pick("分色"); ui.key=97
        precondition(ui.visibleKeys==[96,97])
        ui.switchTab(.portrait); precondition(ui.key==224 && !ui.drawing)
        ui.switchTab(.tone); precondition(ui.panel=="曲线" && ui.channel==4)
        ui.switchTab(.mask); precondition(ui.key==97)
        ui.switchTab(.tone); pick("HSL"); precondition(ui.key==54)
        for tab in [Tab.tone,.portrait,.mask] {
            ui.switchTab(tab)
            for group in ui.groups {
                ui.choose(group)
                precondition(ui.group.id==group.id)
                for panel in group.panels {
                    ui.select(panel)
                    precondition(ui.active.name==panel.name)
                    for key in panel.keys {
                        let name = CyanCatalog.controls[key]!.name
                        guard let hit = ui.search(name).first(where:{$0.key == key}) else {preconditionFailure(name)}
                        ui.select(hit.item,key:hit.key)
                        precondition(ui.key==key && ui.visibleKeys.contains(key))
                    }
                }
            }
        }
        print("Multi-level strips, search and per-tab selection passed")
    }

    @MainActor
    static func appearanceChecks(_ session: Workspace, _ target: URL) throws {
        let bounds = NSRect(x:0,y:0,width:393,height:784)
        let window = NSWindow(contentRect:bounds,styleMask:[.borderless],backing:.buffered,defer:false)
        // Compare the rendered sRGB components directly. AppKit reports
        // colorAt as calibrated RGB, even for a cache already in sRGB.
        window.colorSpace = .sRGB
        func view(_ mode: ColorScheme) -> some View {
            RootPage().environmentObject(session).environment(\.colorScheme,mode)
                .environment(\.locale,Locale(identifier:"zh_Hans")).frame(width:bounds.width,height:bounds.height)
        }
        let host = NSHostingView(rootView:view(.light))
        window.contentView=host; host.frame=bounds
        precondition(Theme.preference(0) == nil && Theme.preference(99) == nil)
        precondition(Theme.preference(1) == .light && Theme.preference(2) == .dark)
        func capture(_ name: String, system: ColorScheme, choice: Int = 0) throws {
            let mode = Theme.preference(choice) ?? system
            window.appearance = NSAppearance(named:mode == .dark ? .darkAqua:.aqua)
            host.rootView = view(mode)
            RunLoop.main.run(until:Date(timeIntervalSinceNow:0.07))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            guard let bmp=host.bitmapImageRepForCachingDisplay(in:bounds) else {throw StudioFailure("Preview raster failed")}
            host.cacheDisplay(in:bounds,to:bmp)
            guard let image = bmp.cgImage, let bg = bmp.colorAt(x:2,y:2) else {
                throw StudioFailure("Preview render failed")
            }
            try PhotoOutput.write(image,at:target.appendingPathComponent(name+".jpg"))
            let ref = mode == .dark ? [0.043,0.081,0.089] : [1.0,0.987,0.969]
            let actual = [bg.redComponent,bg.greenComponent,bg.blueComponent]
            guard bg.alphaComponent > 0.99, zip(actual,ref).allSatisfy({abs(Double($0)-$1)<0.025}) else {
                throw StudioFailure("Unexpected background for \(name) \(actual)")
            }
        }
        func pair(_ prefix: String) throws {
            try capture(prefix+"day",system:.light)
            try capture(prefix+"night",system:.dark)
        }
        try pair("")
        session.isFinishing = true
        try pair("finish-")
        session.isFinishing = false; session.current = nil
        try pair("gallery-")
        session.records = []
        try pair("welcome-")
        try capture("force-day",system:.dark,choice:1)
        try capture("force-night",system:.light,choice:2)
        session.busy = "正在导入"
        try pair("loading-")
    }
}
