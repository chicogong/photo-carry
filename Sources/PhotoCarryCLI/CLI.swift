import Foundation
import PhotoCore

@main enum CLI {
    static let usage = """
        PhotoCarry · 随身硬盘相册
        photocarry albums list --library <图库根目录>
        photocarry pending list --library <图库根目录>
        photocarry manifest export --library <图库根目录>
        photocarry photos import --library <图库根目录> [--source <图库内目录>] --target <相册路径> --dry-run
        photocarry check --library <图库根目录>

        list、check 和预演使用只读连接。清单导出到图库的 .photocarry/exports/manifest.json。
        """
    static func json<T: Encodable>(_ value: T) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        print(String(decoding: try e.encode(value), as: UTF8.self))
    }
    static func main() {
        do { try run() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(2)
        }
    }
    static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args == ["--help"] || args == ["-h"] {
            print(usage)
            return
        }
        var opts = [String: String]()
        var verbs = [String]()
        var dry = false
        var i = 0
        while i < args.count {
            let a = args[i]
            if ["--library", "--source", "--target"].contains(a), i + 1 < args.count {
                guard opts[a] == nil else { throw CarryError("选项重复：\(a)") }
                opts[a] = args[i + 1]
                i += 2
            } else if a == "--dry-run" {
                dry = true
                i += 1
            } else if a.hasPrefix("-") {
                throw CarryError(usage)
            } else {
                verbs.append(a)
                i += 1
            }
        }
        var base: URL?
        if let p = opts["--library"] {
            base = URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL
        } else if let p = opts["--source"] {
            var dir = URL(fileURLWithPath: p, isDirectory: true).standardizedFileURL
            while dir.path != "/" {
                if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".photocarry/library.json").path) {
                    base = dir
                    break
                }
                dir.deleteLastPathComponent()
            }
        }
        guard let root = base else { throw CarryError("请用 --library 指定已建立索引的图库。\n" + usage) }
        let cat = try Catalog(root: root, access: .existingReadOnly)
        switch verbs {
        case ["albums", "list"]:
            var stack = [""]
            print("[")
            var first = true
            let enc = JSONEncoder()
            while let parent = stack.popLast() {
                var offset = 0
                while true {
                    let batch = try cat.childFolders(of: parent, offset: offset, limit: 256)
                    for item in batch {
                        print((first ? "" : ",") + String(decoding: try enc.encode(item), as: UTF8.self))
                        first = false
                    }
                    stack.append(contentsOf: batch)
                    offset += batch.count
                    if batch.count < 256 { break }
                }
            }
            print("]")
        case ["pending", "list"]:
            var s = Selection()
            s.shelf = .pending
            var offset = 0
            print("[")
            let e = JSONEncoder()
            e.dateEncodingStrategy = .iso8601
            while true {
                let rows = try cat.page(s, offset: offset, limit: 256)
                for a in rows {
                    print((offset == 0 ? "" : ",") + String(decoding: try e.encode(a), as: UTF8.self))
                    offset += 1
                }
                if rows.count < 256 { break }
            }
            print("]")
        case ["manifest", "export"]: print(try Catalog(root: root).exportManifest().path)
        case ["photos", "import"] where dry:
            guard let target = opts["--target"] else { throw CarryError("请指定 --target。") }
            var folder = opts["--source"] ?? ""
            if folder.hasPrefix("/") {
                let path = URL(fileURLWithPath: folder).standardizedFileURL.path
                guard path == root.path || path.hasPrefix(root.path + "/") else { throw CarryError("来源不在图库内。") }
                folder = path == root.path ? "" : String(path.dropFirst(root.path.count + 1))
            }
            try json(cat.previewImport(folder: folder, target: target, examples: 24))
        case ["check"]:
            let result = try cat.integrity()
            print(result)
            if result != "ok" { exit(1) }
        default: throw CarryError(usage)
        }
    }
}
