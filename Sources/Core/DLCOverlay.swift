import Foundation

/// Some writers append a new TOC after merging a DLC's RomFS into the base.
/// The stale TOC is evidence only. No path or offset from it is used for I/O.
enum DLCOverlay {
    // Keys are raw UTF-8 paths (no Unicode folding). Values are a whole file
    // record including codec, digest and physical range, or empty for a directory.
    private typealias Tree = [Data: Data]
    private static let romfs = Data("/romfs/".utf8)
    private static var invalid: String { L10n.text("Ungültiger TOC-Offset.") }

    static func validate(front: Data, active: Data, context: JobContext) throws {
        var old = try Table(front), new = try Table(active)
        try require(old.packages == new.packages && new.files > old.files &&
                    active[new.pool...].starts(with: front[old.pool...]), invalid)
        var base = Tree(), changes = Set<Data>()
        var matches = 0
        for index in 0..<old.packages {
            try context.check()
            let start = 48 + 64 * index
            // Only the three directory indices may move. Compare their paths below.
            try require(front[start..<(start + 8)] == active[start..<(start + 8)] &&
                        front[(start + 20)..<(start + 64)] == active[(start + 20)..<(start + 64)], invalid)
            let before = try old.tree(at: start, context: context)
            let after = try new.tree(at: start, context: context)
            if index == 0 {
                base = after
                for (path, record) in before {
                    try require(after[path]?.isEmpty == record.isEmpty, invalid)
                }
                for (path, record) in after where before[path] != record {
                    try require(path.starts(with: romfs), invalid)
                    changes.insert(path)
                }
                try require(!changes.isEmpty, invalid)
            } else {
                try require(before == after, invalid)
                guard active[start + 24] == 2 else { continue }
                // A single unchanged DLC must explain *all* additions and
                // replacements, and its entire RomFS must appear in the base.
                var covered = 0
                for (path, record) in after where path.starts(with: romfs) {
                    if base[path] != record { covered = 0; break }
                    if changes.contains(path) { covered += 1 }
                }
                if covered == changes.count { matches += 1 }
            }
        }
        try require(matches == 1 && old.complete && new.complete, invalid)
    }

    private struct Table {
        let data: Data
        let packages, dirs, files, pool: Int
        let dirStart, fileStart, children: Int
        private var visited: [Bool]
        private var pathBudget = 64 * 1024 * 1024
        // Visiting every node exactly once implies that the child slots are
        // disjoint and exhaustive: there is one slot per non-root node.
        var complete: Bool { !visited.contains(false) }

        init(_ data: Data) throws {
            self.data = data
            packages = try integer(data.uint(4, 4))
            dirs = try integer(data.uint(8, 8))
            files = try integer(data.uint(16, 8))
            pool = try integer(data.uint(24, 8))
            try require(packages > 1 && packages <= dirs && dirs <= 500_000 && files <= 500_000 - dirs, invalid)
            dirStart = 48 + 64 * packages
            fileStart = dirStart + 24 * dirs
            children = fileStart + 80 * files
            try require(try pool == children + 4 * (dirs + files - packages) && pool <= data.count &&
                        data.uint(32, 8) == UInt64(data.count - pool) && data.isZero(40, 8), invalid)
            visited = Array(repeating: false, count: dirs + files)
        }

        mutating func tree(at start: Int, context: JobContext) throws -> Tree {
            let root = try Int(data.uint(start + 8, 4))
            let exe = try Int(data.uint(start + 12, 4))
            let rom = try Int(data.uint(start + 16, 4))
            try require(root < dirs, invalid)
            var foundExe = Int(UInt32.max), foundRom = Int(UInt32.max)
            var result = Tree()
            var stack = [(root, Data(), 0)]
            while let (node, parent, depth) = stack.popLast() {
                if result.count % 1024 == 0 { try context.check() }
                try require(visited.indices.contains(node) && !visited[node] && depth <= 256, invalid)
                visited[node] = true
                let directory = node < dirs
                let pos = directory ? dirStart + node * 24 : fileStart + (node - dirs) * 80
                let name = try pool + Int(data.uint(pos, 4)), length = try Int(data.uint(pos + 4, 4))
                try require(length <= 4096 && name + length <= data.count && (length == 0) == (node == root), invalid)
                let bytes = data[name..<(name + length)]
                guard let text = String(data: bytes, encoding: .utf8) else { throw NUPError(invalid) }
                try safeName(text, allowEmpty: node == root)
                // Bound the expansion of shared names and deeply nested paths.
                pathBudget -= parent.count + 1 + length
                try require(pathBudget >= 0, invalid)
                var path = parent
                if node != root { path.append(47); path.append(bytes) }
                try require(result[path] == nil, invalid)
                if directory {
                    if depth == 1 && text == "romfs" { foundRom = node }
                    if depth == 1 && text == "exefs" { foundExe = node }
                    result[path] = Data()
                    let first = try Int(data.uint(pos + 8, 4)), count = try Int(data.uint(pos + 12, 4))
                    try require(try children + 4 * (first + count) <= pool && data.isZero(pos + 16, 8) &&
                                stack.count + count <= visited.count - result.count, invalid)
                    for slot in first..<(first + count) {
                        if slot % 1024 == 0 { try context.check() }
                        stack.append((try Int(data.uint(children + slot * 4, 4)), path, depth + 1))
                    }
                } else {
                    result[path] = data[pos..<(pos + 80)]
                }
            }
            try require(exe == foundExe && rom == foundRom, invalid)
            return result
        }
    }
}
