import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

enum WorkKind: String, Codable, CaseIterable {
    case photo = "照片美化", collage = "拼图", split = "拆图"
    var icon: String {
        switch self {
        case .photo: return "wand.and.stars"
        case .collage: return "square.grid.2x2"
        case .split: return "rectangle.split.3x1"
        }
    }
}
struct Board: Codable, Equatable {
    var parts = 3, style = 0
    var ratio: Double = 1
    var offsetX: Double = 0.5, offsetY: Double = 0.5
    var gap = 9
    var dark = false
    var order: [Int] = []
}
struct Decoration: Equatable, Codable {
    var border = 0
    var stamp = ""
    var signature = 0
    var x = 0.5, y = 0.91, size = 45.0, alpha = 90.0
    var black = false
    var font = 0
    var tracking = 0.0
}
struct Project: Identifiable, Codable, Equatable {
    var id = UUID()
    var title: String
    var kind: WorkKind
    var sources = [String]()
    var modified = Date()
    var edit = CyanEdit()
    var frame = Decoration()
    var board = Board()
}
struct StudioFailure: LocalizedError {
    var reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}
struct Library {
    let root: URL
    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("iCyanFilm", isDirectory: true)
    }
    func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func input(_ p: Project, _ index: Int = 0) -> URL { folder(p.id).appendingPathComponent(p.sources[index]) }
    func cover(_ p: Project) -> URL { folder(p.id).appendingPathComponent("preview.jpg") }
    private func project(in dir:URL) -> Project? {
        guard UUID(uuidString:dir.lastPathComponent) != nil,
              let properties = try? dir.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]),
              properties.isDirectory == true, properties.isSymbolicLink != true,
              let data = try? Data(contentsOf: dir.appendingPathComponent("edit.json")),
              let p = try? JSONDecoder().decode(Project.self, from: data),
              p.id.uuidString == dir.lastPathComponent,
              !p.sources.isEmpty, p.sources.allSatisfy({ $0.range(of: "^[0-9]+[.][a-zA-Z0-9]+$", options: .regularExpression) != nil }),
              p.edit.grade.levels.count == 240 else { return nil }
        return p
    }
    func list() -> [Project] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.isDirectoryKey,.isSymbolicLinkKey])) ?? []
        return dirs.compactMap(project(in:)).sorted { $0.modified > $1.modified }
    }
    /// Remove only app-owned project directories. Imported URLs, exported
    /// images and presets are never targets, even when filenames coincide.
    func removeProjects(_ ids:Set<UUID>) -> Set<UUID> {
        var removed = Set<UUID>()
        for id in ids {
            let dir = folder(id)
            guard project(in:dir)?.id == id else {continue}
            do {
                try FileManager.default.removeItem(at:dir)
                removed.insert(id)
            } catch {continue}
        }
        return removed
    }
    func persist(_ p: Project) throws {
        try JSONEncoder().encode(p).write(to: folder(p.id).appendingPathComponent("edit.json"), options: .atomic)
    }
    func make(_ sources: [URL], _ kind: WorkKind) throws -> Project {
        guard let first = sources.first, (kind == .collage ? (2...12).contains(sources.count) : sources.count == 1)
        else { throw StudioFailure("单图请选择一张，拼图请选择 2 至 12 张照片。") }
        var p = Project(title: first.deletingPathExtension().lastPathComponent, kind: kind)
        if kind == .collage { p.title = "拼图 · \(sources.count) 张" }
        let fm = FileManager.default
        try fm.createDirectory(at: folder(p.id), withIntermediateDirectories: true)
        do {
            for (i, url) in sources.enumerated() {
                let ext = String(url.pathExtension.lowercased().filter(\.isLetterOrNumber).prefix(12))
                let name = "\(i)." + (ext.isEmpty ? "jpg" : ext)
                try fm.copyItem(at: url, to: folder(p.id).appendingPathComponent(name))
                p.sources.append(name)
            }
            p.board.order = Array(sources.indices)
            try persist(p)
            return p
        } catch {
            try? fm.removeItem(at: folder(p.id))
            throw error
        }
    }
    func duplicate(of url: URL, kind: WorkKind) -> Project? {
        guard kind != .collage else {return nil}
        return list().first { p in p.kind == kind && FileManager.default.contentsEqual(atPath: url.path, andPath: input(p).path) }
    }
    var recipes: URL { root.appendingPathComponent("presets.json") }
    func presets() -> [LocalPreset] {
        guard let d = try? Data(contentsOf: recipes) else { return [] }
        return (try? JSONDecoder().decode([LocalPreset].self, from: d)) ?? []
    }
    func savePresets(_ recipes: [LocalPreset]) throws {
        try JSONEncoder().encode(recipes).write(to: self.recipes, options: .atomic)
    }
}
private extension Character {
    var isLetterOrNumber: Bool { isASCII && (isLetter || isNumber) }
}
