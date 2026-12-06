import Foundation

#if canImport(PhotoCore)
    import PhotoCore
#endif

enum DemoLibrary {
    static func prepare() throws -> URL {
        let fm = FileManager.default
        guard let samples = Bundle.main.resourceURL?.appendingPathComponent("Samples"),
            fm.fileExists(atPath: samples.path)
        else { throw CarryError("请从打包的 PhotoCarry 应用打开示例图库。") }
        let base = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("PhotoCarry", isDirectory: true)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let dest = base.appendingPathComponent("沿途 · 示例图库", isDirectory: true)
        if !fm.fileExists(atPath: dest.path) {
            try fm.copyItem(at: samples, to: dest)
            let catalog = try Catalog(root: dest)
            var prefs = LocationPrefs()
            prefs.density = 235
            try catalog.save(prefs, scope: Selection().key)
        }
        return dest
    }
}
