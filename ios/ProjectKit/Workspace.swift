import Foundation
import Combine
import CoreGraphics
import ImageIO

/// The first person shares the main grade. Subsequent people and individual
/// masks must keep independent values even when switching tools mid-gesture.
enum GradeTarget: Equatable {
    case main, person(Int), layer(UUID)

    func change(_ edit: inout CyanEdit, _ apply: (inout CyanGrade) -> Void) {
        switch self {
        case .main: apply(&edit.grade)
        case .person(let index):
            guard var grade = edit.people[index] else {return}
            apply(&grade)
            edit.people[index] = grade
        case .layer(let id):
            guard let index = edit.layers.firstIndex(where: {$0.id == id}) else {return}
            apply(&edit.layers[index].grade)
        }
    }
}

/// Both commands resolve the same single property. Bypassing a stock means
/// zero strength, whereas resetting its slider restores the original 80%.
enum EditParameter: Equatable {
    case level(GradeTarget, Int)
    case curve(GradeTarget, Int)
    case geometry(WritableKeyPath<CyanGeometry,Double>)
    case feather(UUID), opacity(UUID), brush(Int)
    case rangePreview

    func restored(_ source: CyanEdit, comparing: Bool = false) -> CyanEdit {
        var edit = source
        switch self {
        case .level(let target, let key):
            target.change(&edit) {grade in
                grade.levels[key] = key == 0 && comparing ? 0 : CyanGrade().levels[key]
            }
        case .curve(let target, let channel):
            target.change(&edit) {$0.curves[channel] = CyanGrade().curves[channel]}
        case .geometry(let path):
            edit.geometry[keyPath:path] = CyanGeometry()[keyPath:path]
        case .feather(let id):
            if let i = edit.layers.firstIndex(where: {$0.id == id}) {
                edit.layers[i].feather = CyanLayer(kind:-1).feather
            }
        case .opacity(let id):
            if let i = edit.layers.firstIndex(where: {$0.id == id}) {
                edit.layers[i].opacity = CyanLayer(kind:-1).opacity
            }
        case .brush(let kind): edit.brushes.removeAll { $0.kind == kind }
        case .rangePreview: break // Transient UI state, never part of a saved edit.
        }
        return edit
    }
}

struct ParameterComparison {
    let parameter: EditParameter
    let id = UUID()
    var image: CGImage?
}

/// Only this private, newly allocated temporary folder may be removed. The
/// consumer retains this owner until Photos or the activity finishes reading.
final class PhotoExport {
    let urls: [URL]
    private let folder: URL
    init(_ render: (URL) throws -> [URL]) throws {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent("iCyan-\(UUID().uuidString)",isDirectory:true)
        try FileManager.default.createDirectory(at:destination,withIntermediateDirectories:false)
        do {
            let files = try render(destination)
            guard !files.isEmpty, files.allSatisfy({$0.deletingLastPathComponent().standardizedFileURL == destination.standardizedFileURL &&
                FileManager.default.isReadableFile(atPath:$0.path)}) else {throw StudioFailure("导出失败，请重试。")}
            folder = destination
            urls = files
        } catch {
            try? FileManager.default.removeItem(at:destination)
            throw error
        }
    }
    deinit {try? FileManager.default.removeItem(at:folder)}
}

final class Renderer {
    private var loaded: UUID?
    private var board: Board?
    private var full: CyanPhoto?
    private var quick: CyanPhoto?
    private var frames: [CGImage] = []
    private var inspected = false
    private var quickInspected = false
    static func needsAnalysis(_ edit: CyanEdit) -> Bool {
        !edit.people.isEmpty || edit.layers.contains(where: { !$0.kinds.isEmpty }) ||
        ToolIndex.portraitIDs.contains { edit.grade.levels[$0] != 0 }
    }
    func clear() {
        frames = []; full = nil; quick = nil; inspected = false; quickInspected = false
        loaded = nil; board = nil
    }
    func source(_ p: Project, _ library: Library, fast: Bool, analyze: Bool) throws -> CyanPhoto {
        if loaded != p.id {clear()}
        if p.kind == .collage && board != p.board {
            if frames.isEmpty {
                frames = try p.sources.indices.map { index in
                    let url = library.input(p,index)
                    if let small = PhotoOutput.thumb(url,size:1050) { return small }
                    return try CyanPhoto(url:url,maxEdge:1050).original
                }
            }
            full = try CyanPhoto(image:p.board.collage(frames,edge:1536))
            quick = nil; board = p.board; inspected = false; quickInspected = false
        }
        if full == nil {full = try CyanPhoto(url:library.input(p),maxEdge:1680)}
        guard let original = full else {throw StudioFailure("无法读取原片。")}
        loaded = p.id
        if analyze && !inspected { original.detect(); inspected = true }
        if fast && max(original.width,original.height) > 850 {
            if quick == nil {quick = try CyanPhoto(image:PhotoOutput.scaled(original.original,maxEdge:800))}
            if let quick {
                if analyze && !quickInspected {quick.reuseAnalysis(from:original); quickInspected = true}
                return quick
            }
        }
        return original
    }
    func recipe(_ preset: LocalPreset, project: Project, library: Library, person: Int = 0) throws -> RecipeFile {
        // Compare just the preset on the current composition and subject.
        let sheet = RecipeImage(preset)
        var before = CyanEdit()
        before.geometry = project.edit.geometry
        let after = preset.apply(to:before,person:person)
        let photo = try source(project,library,fast:false,analyze:preset.portrait || Self.needsAnalysis(after))
        if preset.portrait && !photo.faces.indices.contains(person) {
            throw StudioFailure("请在已识别人物的照片中导出人像参数图。")
        }
        if preset.portrait && preset.edit.grade.levels[11] > 0 && preset.edit.grade.levels[118] == 0 && !photo.faceIndices.contains(person) {
            throw StudioFailure("未识别到所选人物的面部，请选择一张面部清晰的照片。")
        }
        let code = try PresetCodec.encode(name:preset.name,portrait:preset.portrait,edit:preset.edit)
        let image = try sheet.render(before:photo.render(before),after:photo.render(after),code:code)
        return try RecipeFile(image,code:code,portrait:preset.portrait)
    }
    func export(_ p: Project, _ library: Library, _ format: FileStyle, _ quality: Double, _ edge: Int, _ output: URL) throws -> [URL] {
        let photo: CyanPhoto
        switch p.kind {
        case .collage:
            let photos = try p.board.slots(p.sources.count).enumerated().map { index, rect -> CGImage in
                let url = library.input(p,index)
                let resolution = min(4096, max(1152, Int(CGFloat(edge > 0 ? edge : 4096)*max(rect.width,rect.height))))
                return try CyanPhoto(url:url,maxEdge:resolution).original
            }
            photo = try CyanPhoto(image:p.board.collage(photos,edge:edge > 0 ? edge:4096,depth:format.depth))
        default: photo = try CyanPhoto(url:library.input(p),maxEdge:p.kind == .split ? 0:edge)
        }
        if Self.needsAnalysis(p.edit) {
            if loaded == p.id, let preview = full, inspected {photo.reuseAnalysis(from:preview)}
            photo.detect()
        }
        let result = try photo.render(p.edit,depth:format.depth)
        let slices = try p.kind == .split ? p.board.split(result) : [result]
        try FileManager.default.createDirectory(at:output,withIntermediateDirectories:true)
        let camera = p.kind == .collage ? "" : PhotoOutput.cameraInfo(library.input(p))
        return try slices.enumerated().map { (i,img) in
            let name = String(format:"iCyan-%02d.",i+1)+format.suffix
            let url = output.appendingPathComponent(name)
            let decorated = try PhotoOutput.decorate(img,p.frame,camera:camera)
            try PhotoOutput.write(decorated,at:url,format,quality:quality)
            return url
        }
    }
}
final class Workspace: ObservableObject {
    let library: Library
    private let worker = DispatchQueue(label:"studio.preview",qos:.userInitiated)
    private let files = DispatchQueue(label:"studio.projects",qos:.utility)
    private let renderer = Renderer()
    @Published var records: [Project]
    @Published var presets: [LocalPreset]
    @Published var current: Project?
    @Published var original: CGImage?
    @Published var preview: CGImage?
    @Published private(set) var comparison: ParameterComparison?
    @Published var faces: [CGRect] = []
    @Published private(set) var faceIndices: IndexSet = []
    @Published var message: String?
    @Published var busy: String?
    @Published var duplicate: Project?
    @Published var isFinishing = false
    @Published var showOverlay = false
    @Published var previewSelection = false
    @Published var activeLayer = -1
    @Published var activePerson = 0
    @Published var analyzing = false
    @Published var history: [Project] = []
    @Published var redo: [Project] = []
    private var pendingPreview: DispatchWorkItem?
    private var pendingComparison: DispatchWorkItem?
    private var pendingSave: DispatchWorkItem?
    private var deferredOpen: Project?
    private var cycle = 0
    private var working = false
    private var scheduled = false
    private var quick = false
    private var wantFaces = false
    private var previousMove = Date.distantPast
    init(library: Library = Library()) {
        self.library = library; records = library.list(); presets = library.presets()
    }
    func removeProjects(_ selection:Set<UUID>,completion:@escaping (Set<UUID>)->Void) {
        guard current == nil, busy == nil, duplicate == nil else {return}
        let confirmed = selection.intersection(records.map(\.id))
        guard !confirmed.isEmpty else {completion([]);return}
        busy = "正在删除 \(confirmed.count) 个项目"
        // Serialize removal behind the last queued edit and thumbnail write.
        files.async { [self] in
            let removed = library.removeProjects(confirmed)
            let failed = confirmed.subtracting(removed)
            DispatchQueue.main.async {
                self.records.removeAll {removed.contains($0.id)}
                self.busy = nil
                completion(failed)
                if !failed.isEmpty {self.message = "有 \(failed.count) 个项目未能删除，已保留选中状态。"}
            }
        }
    }
    func take(_ urls: [URL], kind: WorkKind, temporary: Bool = false) {
        guard busy == nil else {return}
        busy = "正在导入"
        files.async { [self] in
            let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
            defer {
                scoped.forEach { $0.stopAccessingSecurityScopedResource() }
                if temporary { for url in urls {try? FileManager.default.removeItem(at:url)} }
            }
            do {
                guard let first = urls.first else {throw StudioFailure("没有选中照片。")}
                let existing = library.duplicate(of:first,kind:kind)
                let p = try library.make(urls,kind)
                DispatchQueue.main.async {
                    self.busy = nil
                    if let existing {
                        self.deferredOpen = p
                        self.duplicate = existing
                    } else { self.open(p) }
                }
            } catch { failure(error) }
        }
    }
    func chooseExisting(_ reuse: Bool) {
        let project = reuse ? duplicate : deferredOpen
        if reuse, let p = deferredOpen {
            files.async { try? FileManager.default.removeItem(at:self.library.folder(p.id)) }
        }
        duplicate = nil; deferredOpen = nil
        if let project { open(project) }
    }
    func open(_ project: Project) {
        endComparison()
        current = project; history = []; redo = []
        preview = nil; original = nil; faces = []; faceIndices = []; wantFaces = false
        activeLayer = -1; showOverlay = false; activePerson = 0
        isFinishing = false; previewSelection = false
        request()
    }
    func close() {
        endComparison()
        if let latest = current {
            records.removeAll { $0.id == latest.id }
            records.append(latest)
            records.sort { $0.modified > $1.modified }
            saveNow()
        }
        current = nil; preview = nil; original = nil; isFinishing = false
        cycle += 1; scheduled = false; pendingPreview?.cancel(); analyzing = false
        worker.async { self.renderer.clear() }
    }
    func failure(_ error: Error) {
        DispatchQueue.main.async { self.busy = nil; self.message = error.localizedDescription }
    }
    func inspect() { if !wantFaces {wantFaces = true; request()} }
    func canAdjust(_ parameter: EditParameter, comparing: Bool) -> Bool {
        guard let edit = current?.edit, !isFinishing else {return false}
        if parameter == .rangePreview {return previewSelection}
        if case .brush(let kind) = parameter {return edit.brushes.contains {$0.kind == kind}}
        if comparing && parameter == .level(.main,0) && edit.filmID == 0 {return false}
        return parameter.restored(edit,comparing:comparing) != edit
    }
    func reset(_ parameter: EditParameter) {
        endComparison()
        guard canAdjust(parameter,comparing:false) else {return}
        if parameter == .rangePreview {
            previewSelection = false
            request()
        } else {
            mutate {$0.edit = parameter.restored($0.edit)}
        }
    }
    // Keep the original rendered preview on hand for an immediate release.
    // This branch never writes current, undo, redo, the project cover or export.
    func beginComparison(_ parameter: EditParameter) {
        guard let p = current, canAdjust(parameter,comparing:true) else {return}
        endComparison()
        let pending = ParameterComparison(parameter:parameter)
        comparison = pending
        let overlay = showOverlay && p.edit.layers.indices.contains(activeLayer) ? activeLayer : -1
        let layer = activeLayer
        let range = previewSelection && parameter != .rangePreview
        let analyze = wantFaces || Renderer.needsAnalysis(p.edit)
        let work = DispatchWorkItem { [weak self] in
            guard let self else {return}
            do {
                let photo = try self.renderer.source(p,self.library,fast:false,analyze:analyze)
                var edit = parameter.restored(p.edit,comparing:true)
                if range {
                    if edit.layers.indices.contains(layer) {edit.layers[layer].grade.levels[111] = 1}
                    else {edit.grade.levels[111] = 1}
                }
                let image = try photo.render(edit,overlay:overlay)
                DispatchQueue.main.async {
                    guard self.comparison?.id == pending.id, self.current?.id == p.id else {return}
                    self.comparison?.image = image
                    self.pendingComparison = nil
                }
            } catch {
                DispatchQueue.main.async {
                    guard self.comparison?.id == pending.id else {return}
                    self.endComparison()
                    self.message = error.localizedDescription
                }
            }
        }
        pendingComparison = work
        worker.async(execute:work)
    }
    func endComparison(_ parameter: EditParameter? = nil) {
        guard let active = comparison, parameter == nil || parameter == active.parameter else {return}
        pendingComparison?.cancel()
        pendingComparison = nil
        comparison = nil
    }
    func request(fast: Bool = false) {
        guard current != nil else {return}
        cycle += 1; quick = fast; scheduled = true
        if !working {runPreview()}
        pendingPreview?.cancel()
        if fast {
            let task = DispatchWorkItem { [weak self] in self?.request() }
            pendingPreview = task
            DispatchQueue.main.asyncAfter(deadline:.now()+0.14,execute:task)
        }
    }
    private func runPreview() {
        guard let p = current, scheduled else {return}
        let ver = cycle, fast = quick, finish = isFinishing
        let overlay = showOverlay && !finish ? activeLayer : -1
        let rangePreview = previewSelection && !finish
        let maskIndex = activeLayer
        let detection = wantFaces || Renderer.needsAnalysis(p.edit)
        if detection && faces.isEmpty && !fast {analyzing = true}
        working = true; scheduled = false
        worker.async { [self] in
            do {
                let photo = try renderer.source(p,library,fast:fast,analyze:detection)
                let original = photo.original, faces = photo.faces, faceIndices = photo.faceIndices
                var edit = p.edit
                if rangePreview {
                    if edit.layers.indices.contains(maskIndex) {edit.layers[maskIndex].grade.levels[111] = 1}
                    else {edit.grade.levels[111] = 1}
                }
                var img = try photo.render(edit, overlay:edit.layers.indices.contains(overlay) ? overlay : -1)
                if finish {
                    if p.kind == .split {img = try p.board.split(img)[0]}
                    let camera = p.kind == .collage ? "" : PhotoOutput.cameraInfo(library.input(p))
                    img = try PhotoOutput.decorate(img,p.frame,camera:camera)
                }
                let image = img
                DispatchQueue.main.async {
                    if self.current?.id == p.id && self.isFinishing == finish && (ver == self.cycle || self.scheduled) {
                        if !fast || self.original == nil {self.original = original; self.faces = faces; self.faceIndices = faceIndices}
                        self.preview = image
                        if !finish && !fast && overlay < 0 && !rangePreview {
                            self.files.async {
                                if let cover = try? PhotoOutput.scaled(image,maxEdge:460) {
                                    try? PhotoOutput.write(cover,at:self.library.cover(p),quality:0.87)
                                }
                            }
                        }
                    }
                    self.working = false; self.analyzing = false; self.runPreview()
                }
            } catch {
                DispatchQueue.main.async {
                    self.analyzing = false
                    if self.current?.id == p.id && self.cycle == ver {self.message = error.localizedDescription}
                    self.working = false; self.runPreview()
                }
            }
        }
    }
    func mutate(fast: Bool = false, _ change: (inout Project) -> Void) {
        guard var p = current else {return}
        endComparison()
        let old = p; change(&p)
        guard old != p else {return}
        let now = Date()
        if !fast || now.timeIntervalSince(previousMove) > 0.4 {
            history.append(old); if history.count > 42 {history.removeFirst()}
        }
        previousMove = fast ? now:.distantPast; redo = []; p.modified = now
        current = p; saveSoon()
        if p.kind == .split && old.board != p.board && !isFinishing {return}
        request(fast:fast)
    }
    func undo(_ forward: Bool = false) {
        guard let p = current else {return}
        endComparison()
        if forward {
            guard let next = redo.popLast() else {return}
            history.append(p); current = next
        } else {
            guard let prev = history.popLast() else {return}
            redo.append(p); current = prev
        }
        current?.modified = Date()
        if current?.edit.layers.indices.contains(activeLayer) != true {activeLayer = -1; showOverlay = false}
        previousMove = .distantPast; saveSoon(); request()
    }
    private func saveSoon() {
        pendingSave?.cancel()
        let task = DispatchWorkItem { [weak self] in self?.saveNow() }
        pendingSave = task; DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:task)
    }
    func saveNow(flush: Bool = false) {
        pendingSave?.cancel()
        guard let p = current else {return}
        let save = DispatchWorkItem { do { try self.library.persist(p) } catch { self.failure(error) } }
        if flush {files.sync(execute:save)} else {files.async(execute:save)}
    }
    func addRecipe(_ item: LocalPreset, name: String) {
        let title = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty else {return}
        var saved = item
        saved.name = title
        presets.insert(saved,at:0)
        storeRecipes()
    }
    func applyRecipe(_ item: LocalPreset) {
        if item.portrait {
            guard current?.kind == .photo, faces.indices.contains(activePerson) else {
                message = "请在已识别人物的照片中应用人像预设。"
                return
            }
            if item.edit.grade.levels[11] > 0 && !faceIndices.contains(activePerson) {
                message = "未识别到所选人物的脸，面部磨皮暂不生效。"
            }
        } else {activeLayer = -1; showOverlay = false}
        mutate {$0.edit = item.apply(to:$0.edit,person:activePerson)}
    }
    func recipeFile(_ preset: LocalPreset) async throws -> RecipeFile {
        guard let p = current else {throw StudioFailure("请先打开照片。")}
        let person = activePerson
        return try await withCheckedThrowingContinuation { continuation in
            worker.async { [self] in
                let result = autoreleasepool {Result {try renderer.recipe(preset,project:p,library:library,person:person)}}
                continuation.resume(with:result)
            }
        }
    }
    func storeRecipes() {
        let values = presets
        files.async { do {try self.library.savePresets(values)} catch {self.failure(error)} }
    }
    func finish(_ value: Bool) {
        endComparison()
        isFinishing = value; showOverlay = false; previewSelection = false; request()
    }
    func export(_ format: FileStyle, _ quality: Double, _ edge: Int, deliver: @escaping (PhotoExport) -> Void) {
        guard let p = current, busy == nil else {return}
        endComparison()
        busy = "正在生成成片"; saveNow()
        worker.async {
            do {
                let result = try PhotoExport {folder in
                    try self.renderer.export(p,self.library,format,quality,edge,folder)
                }
                DispatchQueue.main.async {
                    self.busy = nil
                    if self.current?.id == p.id && self.isFinishing {deliver(result)}
                }
            } catch {self.failure(error)}
        }
    }
}
