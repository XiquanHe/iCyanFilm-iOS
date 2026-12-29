import Foundation

struct ToolGroup: Identifiable {
    let name: String
    let symbol: String
    let panels: [ToolPanel]
    var id: String { name }
    init(_ name: String, _ symbol: String, _ panels: [ToolPanel]) {
        self.name = name; self.symbol = symbol; self.panels = panels
    }
}
struct ToolPanel: Identifiable {
    let name: String
    let keys: [Int]
    var id: String { name }
    init(_ name: String, _ keys: [Int] = []) { self.name = name; self.keys = keys }
    init(_ name: String, _ keys: ClosedRange<Int>) { self.init(name, Array(keys)) }
    var isHead: Bool { ToolIndex.head.contains { $0.name == name } }
    var contextual: Bool { name == "校准双眼" || name == "身型辅助" }
    var brushes: [Int] {
        switch name {
        case "液化": return [0,1,2,3]
        case "点修": return [6,7]
        case "保护笔": return [4,5]
        default: return []
        }
    }
    func changed(in grade: CyanGrade, strokes: [CyanBrush]) -> Bool {
        if name == "曲线" {return grade.curves != CyanGrade().curves}
        if !brushes.isEmpty {return strokes.contains {brushes.contains($0.kind)}}
        return keys.contains {grade.levels[$0] != 0}
    }
}

enum ToolIndex {
    // The first row is also the entry point. Only sections with several
    // related panels need a second row, and they always open a usable tool.
    static let tone: [ToolGroup] = [
        .init("光影", "sun.max", [.init("光影",[1,16,17,2,3,4,60,61])]),
        .init("色彩", "paintpalette", [.init("色彩",[5,22,6,7])]),
        .init("质感", "camera.filters", [.init("质感",[18,19,20,10,15])]),
        .init("HSL", "swatchpalette", [.init("HSL",32...55)]),
        .init("分色", "circle.lefthalf.filled", [.init("分色",Array(23...31)+[96,97])]),
        .init("曲线", "chart.xyaxis.line", [.init("曲线")]),
        .init("选色", "eyedropper", [.init("选色",[108,109,110]+Array(102...107)+[111])]),
        .init("细节", "viewfinder", [.init("降噪",82...84), .init("锐化",[21,85,86])]),
        .init("颗粒", "circle.grid.3x3", [.init("颗粒",[8,87,88,89])]),
        .init("暗角", "circle.dashed", [.init("暗角",[9]+Array(90...95))]),
        .init("显影", "camera.aperture", [.init("显影",Array(77...81)+[112,113,114,101])]),
        .init("光学", "camera", [.init("光学",[98,99,100,115,116])])
    ]
    static let local = tone.filter { !["显影","光学"].contains($0.name) }
    // One canonical leaf per stored key. Head is a branch of 身型. The
    // contextual controls remain searchable but don't consume a sibling tab.
    static let head: [ToolPanel] = [
        .init("整体比例",[117,140,12,141,142,163]),
        .init("面部轮廓",[145,144,143,64,65,146,147]),
        .init("鼻部",[66]+Array(149...154)), .init("唇齿",155...162)
    ]
    static let portrait: [ToolGroup] = [
        .init("身型","figure.stand",head + [
            .init("肩颈",208...213), .init("躯干",[14,218,217,67,219,220,216,221,222]),
            .init("手臂",[68,214,215,227,228]), .init("腿部",[69,70,225,226,223]+Array(229...232)),
            .init("身高",[224,234,235]), .init("身型辅助",[233,238])]),
        .init("眼部精修","eye",[
            .init("眼型",[62,63]+Array(164...170)), .init("亮眼",[13,171,172,173,182,183]),
            .init("眼周",174...177), .init("美瞳",[58,59]), .init("眼神光",[56,57]+Array(178...181)),
            .init("校准双眼",71...76)]),
        .init("美肤","sparkles",[
            .init("磨皮",[11,118,127,135,139]), .init("祛瑕",[129,131]), .init("肤色",[128,132,133,134,136]),
            .init("抗老",[130,137,138])]),
        .init("发型","comb",[
            .init("发量",[192,194]), .init("发色",[195,197]), .init("发质",[196,193,198]), .init("发际线",[148])]),
        .init("妆容","paintbrush",[
            .init("唇妆",[199,200,201]), .init("眉妆",[203,236]), .init("眼妆",[204,239]),
            .init("腮红",[202,237]), .init("修容",[205,206,207])]),
        .init("布光","lightbulb",[.init("光型",[184]), .init("光源",185...188), .init("光影",189...191)]),
        .init("手动精修","hand.draw",[.init("液化"), .init("点修"), .init("保护笔")])
    ]
    static let quickPortrait = [117,12,11,13,67,129]
    static let brushNames = ["推拉","放大","收缩","还原","保护","解锁","融合","仿制"]
    static let aliases = [
        117:"缩头 头身比 头部大小", 12:"脸型 瘦面", 140:"脸型", 62:"大眼", 68:"瘦手臂",
        14:"身形 塑身", 224:"增高 长腿 拉腿", 11:"肤质 柔肤 脸部磨皮", 118:"身体皮肤 全身磨皮 手臂磨皮 腿部磨皮", 129:"去痘 消痘", 130:"去皱 抗衰",
        162:"美牙 牙齿美白", 58:"隐形眼镜", 56:"高光 反光", 171:"眼睛清晰",
        199:"口红", 195:"染发 美发", 233:"保护背景 自由形变", 71:"瞳孔校准 眼睛定位"
    ]
    static let portraitIDs = Set(portrait.flatMap { $0.panels.flatMap(\.keys) })
}

struct LocalPreset: Identifiable, Codable {
    // Eye calibration and height guides describe the original photo.
    static let portablePortrait = ToolIndex.portraitIDs.subtracting([71,72,73,74,75,76,234,235])
    var id = UUID()
    var name: String
    let portrait: Bool
    let edit: CyanEdit
    var category: String {portrait ? "人像预设":"调色预设"}

    init(_ name: String, from original: CyanEdit, portrait: Bool = false, person: Int = 0) {
        self.name = name
        self.portrait = portrait
        var saved = CyanEdit()
        if portrait {
            let source = person == 0 ? original.grade : original.people[person] ?? CyanGrade()
            for key in Self.portablePortrait {saved.grade.levels[key] = source.levels[key]}
        } else {
            saved.filmID = original.filmID
            saved.grade = original.grade
            saved.layers = original.layers
            for key in ToolIndex.portraitIDs {saved.grade.levels[key] = 0}
            saved.grade.levels[111] = 0
            for index in saved.layers.indices {
                saved.layers[index].grade.levels[111] = 0
            }
        }
        edit = saved
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy:CodingKeys.self)
        id = try c.decode(UUID.self,forKey:.id)
        name = try c.decode(String.self,forKey:.name)
        portrait = try c.decodeIfPresent(Bool.self,forKey:.portrait) ?? false
        edit = try c.decode(CyanEdit.self,forKey:.edit)
    }
    func apply(to original: CyanEdit, person: Int = 0) -> CyanEdit {
        var result = original
        if portrait {
            var target = person == 0 ? original.grade : original.people[person] ?? CyanGrade()
            for key in Self.portablePortrait {target.levels[key] = edit.grade.levels[key]}
            if person == 0 {result.grade = target} else {result.people[person] = target}
        } else {
            result.filmID = edit.filmID
            result.layers = edit.layers
            result.grade = edit.grade
            for key in ToolIndex.portraitIDs {result.grade.levels[key] = original.grade.levels[key]}
        }
        return result
    }
}
