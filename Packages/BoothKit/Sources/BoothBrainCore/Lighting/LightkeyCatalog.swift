// Lightkey scene catalog import for the Host's Devices tab: a .lightkeyproj project or .lkshow show file, quick paste ("Page: Cue Name" or one
// cue per line), CSV or JSON. Produces a preview (entries grouped by page, rejected rows with a reason) that the
// operator applies to the draft config; each entry becomes a preset cue sent as /live/{page}/cue/{cue}/activate.
// Parsing never fires anything and never touches the network.
import Foundation
import SQLite3

public struct LightkeyCatalog: Equatable, Sendable {
    public struct Entry: Equatable, Hashable, Sendable, Identifiable {
        public var page: String?
        public var cue: String
        public var id: String { (page ?? "") + "\u{1F}" + cue }
        public init(page: String?, cue: String) { self.page = page; self.cue = cue }
    }

    public struct Rejected: Equatable, Sendable, Identifiable {
        public var id: Int
        public var text: String
        public var reason: String
    }

    public var entries: [Entry] = []
    public var rejected: [Rejected] = []
    /// Rejected rows past maxRejected are counted here, not listed.
    public var moreRejected = 0
    private var seen: Set<Entry> = []

    /// At most this many scenes per import; later rows are rejected. Keeps config.json and every phone's
    /// lighting state small.
    public static let maxEntries = 1000
    static let maxRejected = 500
    /// Largest scene list (CSV / JSON / text) and largest single show-file member read, in bytes.
    public static let maxListBytes = 4 * 1024 * 1024
    static let maxShowFileBytes = 64 * 1024 * 1024
    /// Where the catalog came from, for the preview title (file name or "Pasted text"). Never a full path.
    public var source: String = ""

    public init(source: String = "") { self.source = source }

    /// Entries grouped by page in first-seen order; cues without a page come last under nil.
    public var groups: [(page: String?, entries: [Entry])] {
        var order: [String?] = []
        var map: [String: [Entry]] = [:]
        for e in entries {
            let k = e.page ?? "\u{0}"
            if map[k] == nil { order.append(e.page) }
            map[k, default: []].append(e)
        }
        let paged = order.compactMap { $0 }.map { (page: Optional($0), entries: map[$0] ?? []) }
        let loose = map["\u{0}"].map { [(page: String?.none, entries: $0)] } ?? []
        return paged + loose
    }

    // MARK: Validation

    /// OSC address-pattern characters: inside a page or cue name they would match other cues on the console.
    static let oscSpecial: Set<Character> = ["*", "?", "[", "]", "{", "}", "#", ","]

    /// Adds one row, or records why it was rejected. `raw` is the row as shown in the preview.
    mutating func add(page rawPage: String?, cue rawCue: String, raw: String) {
        let page = rawPage?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cue = rawCue.trimmingCharacters(in: .whitespacesAndNewlines)
        func reject(_ why: String) { addRejected(String(raw.prefix(80)), why) }
        if cue.isEmpty { return reject("no cue name") }
        if cue.contains("/") || page?.contains("/") == true { return reject("names cannot contain \"/\"") }
        if cue.contains(where: { Self.oscSpecial.contains($0) }) || page?.contains(where: { Self.oscSpecial.contains($0) }) == true {
            return reject("names cannot contain * ? [ ] { } # ,")
        }
        // Control, line / paragraph separator characters (NUL would cut the OSC address short).
        if Self.hasControl(cue) || page.map(Self.hasControl) == true { return reject("control characters") }
        if cue.count > 64 || (page?.count ?? 0) > 64 { return reject("longer than 64 characters") }
        let e = Entry(page: (page?.isEmpty ?? true) ? nil : page, cue: cue)
        if seen.contains(e) { return reject("duplicate") }
        if entries.count >= Self.maxEntries { return reject("over the \(Self.maxEntries)-scene limit") }
        seen.insert(e)
        entries.append(e)
    }

    mutating func addRejected(_ text: String, _ why: String) {
        if rejected.count < Self.maxRejected { rejected.append(Rejected(id: rejected.count, text: text, reason: why)) }
        else { moreRejected += 1 }
    }

    static func hasControl(_ s: String) -> Bool {
        s.unicodeScalars.contains { [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) }
    }

    /// Blackout-style cues ask for a confirm on the phone.
    public static func looksDestructive(_ name: String) -> Bool {
        let n = name.lowercased()
        return ["blackout", "black out", "all off", "lights off", "kill", "panic", "dbo"].contains { n.contains($0) }
    }

    // MARK: Text: JSON, CSV or quick paste

    /// Auto-detects JSON ([...] or {...}), CSV (comma or tab in the first row) or quick paste.
    public static func parse(text: String, source: String = "Pasted text") -> LightkeyCatalog {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.hasPrefix("[") || t.hasPrefix("{") {
            if let c = parseJSON(Data(t.utf8), source: source) { return c }
            Log("Lightkey").debug("import json parse failed bytes=\(t.utf8.count); trying lines")
        }
        let first = t.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        if first.contains(",") || first.contains("\t") { return parseCSV(t, source: source) }
        return parseLines(t, source: source)
    }

    /// "Page: Cue Name" or "Cue Name" per line. Blank lines and lines starting with # are skipped.
    public static func parseLines(_ text: String, source: String = "Pasted text") -> LightkeyCatalog {
        var c = LightkeyCatalog(source: source)
        for line in text.split(whereSeparator: \.isNewline).map(String.init) {
            let l = line.trimmingCharacters(in: .whitespaces)
            if l.isEmpty || l.hasPrefix("#") { continue }
            if let i = l.firstIndex(of: ":") {
                c.add(page: String(l[..<i]), cue: String(l[l.index(after: i)...]), raw: l)
            } else {
                c.add(page: nil, cue: l, raw: l)
            }
        }
        return c
    }

    /// Columns "page,cue" or a single "cue" column. A first row naming the columns (page / cue / name / scene) is a header.
    public static func parseCSV(_ text: String, source: String = "CSV") -> LightkeyCatalog {
        var c = LightkeyCatalog(source: source)
        let rows = text.split(whereSeparator: \.isNewline).map(String.init).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let head = rows.first else { return c }
        let sep: Character = head.contains("\t") && !head.contains(",") ? "\t" : ","
        let headCells = splitCSV(head, sep).map { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let names = ["cue", "name", "scene", "cue name", "scene name"]
        let isHeader = headCells.contains { names.contains($0) || $0 == "page" }
        let pageCol = isHeader ? headCells.firstIndex(of: "page") : (headCells.count >= 2 ? 0 : nil)
        let cueCol = isHeader ? (headCells.firstIndex { names.contains($0) } ?? (pageCol == 0 ? 1 : 0)) : (headCells.count >= 2 ? 1 : 0)
        for row in rows.dropFirst(isHeader ? 1 : 0) {
            let cells = splitCSV(row, sep)
            let cue = cells.indices.contains(cueCol) ? cells[cueCol] : ""
            let page = pageCol.flatMap { cells.indices.contains($0) ? cells[$0] : nil }
            c.add(page: page, cue: cue, raw: row)
        }
        return c
    }

    /// One CSV row with "quoted, fields" and "" escapes. Multi-line quoted fields are not supported.
    static func splitCSV(_ line: String, _ sep: Character) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        var it = Array(line)[...]
        while let ch = it.popFirst() {
            if quoted {
                if ch == "\"" {
                    if it.first == "\"" { cur.append("\""); it = it.dropFirst() } else { quoted = false }
                } else { cur.append(ch) }
            } else if ch == "\"" { quoted = true }
            else if ch == sep { out.append(cur); cur = "" }
            else { cur.append(ch) }
        }
        out.append(cur)
        return out
    }

    /// [{"page": "...", "cue"|"name": "..."}], ["Cue", ...], {"Page": ["Cue", ...]} or {"pages": [{"name", "cues"}]}.
    public static func parseJSON(_ data: Data, source: String = "JSON") -> LightkeyCatalog? {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: data) } catch {
            Log("Lightkey").debug("json import failed error=\(errorCode(error))")
            return nil
        }
        var c = LightkeyCatalog(source: source)
        func addAny(_ v: Any, page: String?) {
            if let s = v as? String { c.add(page: page, cue: s, raw: page.map { "\($0): \(s)" } ?? s); return }
            if let d = v as? [String: Any] {
                let name = (d["cue"] ?? d["name"] ?? d["title"] ?? d["scene"]) as? String
                let p = (d["page"] as? String) ?? page
                if let name { c.add(page: p, cue: name, raw: p.map { "\($0): \(name)" } ?? name) }
                else { c.addRejected("{…}", "no cue name") }
            }
        }
        if let arr = obj as? [Any] {
            for v in arr { addAny(v, page: nil) }
        } else if let d = obj as? [String: Any] {
            if let pages = d["pages"] as? [[String: Any]] {
                for p in pages {
                    let name = (p["name"] ?? p["title"]) as? String
                    for v in (p["cues"] ?? p["scenes"] ?? []) as? [Any] ?? [] { addAny(v, page: name) }
                }
            } else {
                for k in d.keys.sorted() { for v in d[k] as? [Any] ?? [] { addAny(v, page: k) } }
            }
        }
        return c
    }

    // MARK: .lkshow show file

    public enum ShowError: Error, Equatable, Sendable {
        case unreadable
        case compressed
        case noCues
    }

    /// A .lightkeyproj project is an NSKeyedArchiver plist: its Live pages are read from `livePanels` (see
    /// readLivePanels). Otherwise (UNVERIFIED: the .lkshow layout is not documented) this reads, in order, a
    /// package's plist / JSON documents, a plist or JSON file, or a Core Data style SQLite store, and takes anything
    /// shaped like pages with named cues. When nothing matches it fails with noCues; the operator then uses Paste
    /// or CSV / JSON.
    public static func parseShow(at url: URL) -> Result<LightkeyCatalog, ShowError> {
        let log = Log("Lightkey")
        let source = url.lastPathComponent
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
            log.info("lkshow import refused reason=missing")
            return .failure(.unreadable)
        }
        var c = LightkeyCatalog(source: source)
        if isDir.boolValue {
            let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
            guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else {
                log.info("lkshow import refused reason=unreadable_package")
                return .failure(.unreadable)
            }
            let files = walker.compactMap { $0 as? URL }
            for f in files.prefix(200) {
                let values: URLResourceValues
                do { values = try f.resourceValues(forKeys: Set(keys)) } catch {
                    log.debug("lkshow skip file=\(f.pathExtension) error=\(errorCode(error))")
                    continue
                }
                // Regular files only: a symlink inside the package never pulls in a file from elsewhere.
                guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxShowFileBytes else {
                    log.debug("lkshow skip file=\(f.pathExtension) reason=not_regular_or_size")
                    continue
                }
                readFile(f, into: &c)
            }
        } else {
            let head: Data
            do {
                let h = try FileHandle(forReadingFrom: url)
                head = try h.read(upToCount: 4) ?? Data()
                do { try h.close() } catch { log.debug("lkshow close failed error=\(errorCode(error))") }
            } catch {
                log.info("lkshow import refused reason=unreadable error=\(errorCode(error))")
                return .failure(.unreadable)
            }
            if head.starts(with: [0x50, 0x4B]) {
                log.info("lkshow import refused reason=compressed")
                return .failure(.compressed)
            }
            let size: Int
            do { size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 } catch {
                log.info("lkshow import refused reason=unreadable error=\(errorCode(error))")
                return .failure(.unreadable)
            }
            guard size <= maxShowFileBytes else {
                log.info("lkshow import refused reason=too_large bytes=\(size)")
                return .failure(.unreadable)
            }
            readFile(url, into: &c)
        }
        log.info("lkshow import entries=\(c.entries.count) rejected=\(c.rejected.count + c.moreRejected)")
        return c.entries.isEmpty ? .failure(.noCues) : .success(c)
    }

    private static func readFile(_ url: URL, into c: inout LightkeyCatalog) {
        guard let data = FileManager.default.contents(atPath: url.path) else {
            Log("Lightkey").debug("lkshow read failed file=\(url.lastPathComponent)")
            return
        }
        if data.starts(with: Array("SQLite format 3".utf8)) { readSQLite(url, into: &c); return }
        let tree: Any
        if data.first == UInt8(ascii: "{") || data.first == UInt8(ascii: "["), let j = jsonTree(data) { tree = j }
        else {
            do { tree = try PropertyListSerialization.propertyList(from: data, format: nil) } catch {
                Log("Lightkey").debug("lkshow skip file=\(url.pathExtension) reason=not_plist_or_json error=\(errorCode(error))")
                return
            }
        }
        // Lightkey project (.lightkeyproj): Live pages and their cue lists, read straight from the archive graph.
        if let archive = KeyedArchive(tree), archive.readLivePanels(into: &c) { return }
        walk(keyedArchive(tree) ?? tree, into: &c, depth: 0)
    }

    private static func jsonTree(_ data: Data) -> Any? {
        do { return try JSONSerialization.jsonObject(with: data) } catch {
            Log("Lightkey").debug("lkshow json parse failed error=\(errorCode(error))")
            return nil
        }
    }

    /// Looks for {name|title, cues|scenes|presets: [...]} pages anywhere in the tree.
    private static func walk(_ node: Any, into c: inout LightkeyCatalog, depth: Int) {
        guard depth < 24 else { return }
        if let d = node as? [String: Any] {
            let lower = Dictionary(d.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
            let pageName = (lower["name"] ?? lower["title"]) as? String
            let list = (lower["cues"] ?? lower["scenes"] ?? lower["presets"]) as? [Any]
            if let list {
                for v in list {
                    if let s = v as? String { c.add(page: pageName, cue: s, raw: s) }
                    else if let cd = v as? [String: Any] {
                        let l = Dictionary(cd.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
                        if let n = (l["name"] ?? l["title"]) as? String { c.add(page: pageName, cue: n, raw: n) }
                    }
                }
                return
            }
            for v in d.values { walk(v, into: &c, depth: depth + 1) }
        } else if let a = node as? [Any] {
            for v in a { walk(v, into: &c, depth: depth + 1) }
        }
    }

    /// CFKeyedArchiverUID prints as <CFKeyedArchiverUID ...>{value = N}; read N without private API. Containers are
    /// never UIDs (their description merely contains them), so only a value whose description starts with it counts.
    static func archiveUID(_ v: Any) -> Int? {
        if v is String || v is [Any] || v is [String: Any] || v is NSNumber || v is Data { return nil }
        let s = String(describing: v)
        guard s.hasPrefix("<CFKeyedArchiverUID"), let r = s.range(of: "value = ") else { return nil }
        return Int(s[r.upperBound...].prefix { $0.isNumber })
    }

    /// Flattens an NSKeyedArchiver plist ($objects + UID references) into plain dictionaries / arrays / strings.
    private static func keyedArchive(_ tree: Any) -> Any? {
        guard let root = tree as? [String: Any], root["$archiver"] != nil, let objects = root["$objects"] as? [Any],
              let top = root["$top"] as? [String: Any] else { return nil }
        func uid(_ v: Any) -> Int? { archiveUID(v) }
        // Bounded: an object already on the current path is a cycle, and the whole flatten has a total node budget,
        // so shared or back-referenced objects can never expand exponentially.
        let maxNodes = 50_000
        var nodes = 0, onPath = Set<Int>(), tripped = false
        func trip(_ reason: String) -> Any {
            if !tripped { tripped = true; Log("Lightkey").debug("lkshow archive flatten stopped reason=\(reason)") }
            return NSNull()
        }
        func resolve(_ v: Any, _ depth: Int) -> Any {
            guard depth < 32 else { return NSNull() }
            nodes += 1
            guard nodes <= maxNodes else { return trip("node_limit") }
            if let i = uid(v), objects.indices.contains(i) {
                guard onPath.insert(i).inserted else { return trip("cycle") }
                defer { onPath.remove(i) }
                return resolve(objects[i], depth + 1)
            }
            if let d = v as? [String: Any] {
                if let keys = d["NS.keys"] as? [Any], let vals = d["NS.objects"] as? [Any] {
                    var out: [String: Any] = [:]
                    for (k, val) in zip(keys, vals) { if let ks = resolve(k, depth + 1) as? String { out[ks] = resolve(val, depth + 1) } }
                    return out
                }
                if let vals = d["NS.objects"] as? [Any] { return vals.map { resolve($0, depth + 1) } }
                if let s = d["NS.string"] as? String { return s }
                var out: [String: Any] = [:]
                for (k, val) in d where k != "$class" { out[k] = resolve(val, depth + 1) }
                return out
            }
            if let s = v as? String, s == "$null" { return NSNull() }
            return v
        }
        return top.mapValues { resolve($0, 0) }
    }

    /// Read-only view of an NSKeyedArchiver plist that follows UID references on demand, so a graph with shared
    /// objects or parent back-references is never expanded in full.
    struct KeyedArchive {
        let objects: [Any]
        let top: [String: Any]
        static let maxPanels = 200
        static let maxItemsPerPanel = 500
        static let maxChildren = 5000
        static let maxGroupDepth = 24
        static let maxNodes = 20_000

        init?(_ tree: Any) {
            guard let root = tree as? [String: Any], root["$archiver"] != nil, let objects = root["$objects"] as? [Any]
            else { return nil }
            self.objects = objects
            self.top = root["$top"] as? [String: Any] ?? [:]
        }

        /// Follows a UID chain (bounded) to the stored object. "$null" and dangling UIDs are nil.
        func deref(_ v: Any?) -> Any? {
            guard var cur = v else { return nil }
            for _ in 0..<8 {
                guard let i = LightkeyCatalog.archiveUID(cur) else { break }
                guard objects.indices.contains(i) else { return nil }
                cur = objects[i]
            }
            if let s = cur as? String, s == "$null" { return nil }
            return cur
        }

        func string(_ v: Any?) -> String? {
            let o = deref(v)
            if let s = o as? String { return s }
            if let d = o as? [String: Any] { return deref(d["NS.string"]) as? String }
            return nil
        }

        /// NSArray / NSSet elements, still as references.
        func array(_ v: Any?) -> [Any]? {
            let o = deref(v)
            if let a = o as? [Any] { return a }
            if let d = o as? [String: Any], d["NS.keys"] == nil { return d["NS.objects"] as? [Any] }
            return nil
        }

        /// A keyed-coded object (or an NSDictionary with string keys). Values stay references.
        func dict(_ v: Any?) -> [String: Any]? {
            guard let d = deref(v) as? [String: Any] else { return nil }
            if let keys = d["NS.keys"] as? [Any], let vals = d["NS.objects"] as? [Any] {
                var out: [String: Any] = [:]
                for (k, val) in zip(keys, vals) { if let ks = string(k) { out[ks] = val } }
                return out
            }
            return d
        }

        /// Lightkey's Live pages: an object with "livePanels" (LXControlPanel: "name" = page, "items"); each cue list
        /// item (LXCpanCuelist) has "rootCueGroup" whose "childNodes" holds LXCueNode leaves ("name") and nested
        /// LXCueGroup nodes ("childNodes"). Every leaf becomes a cue on its panel's page. Returns false when the
        /// archive has no livePanels (the generic readers then run); true when it does, even with no cues.
        func readLivePanels(into c: inout LightkeyCatalog) -> Bool {
            let log = Log("Lightkey")
            // Real projects keep "livePanels" in $top; older or nested layouts keep it on an archived object.
            var owners: [[String: Any]] = top["livePanels"] != nil ? [top] : []
            owners += objects.compactMap { dict($0) }.filter { $0["livePanels"] != nil }
            guard !owners.isEmpty else { return false }
            var panels = 0, cueLists = 0, nodes = 0
            for owner in owners {
                guard let list = array(owner["livePanels"]) else {
                    log.debug("lightkey livePanels unreadable")
                    continue
                }
                for ref in list.prefix(Self.maxPanels) {
                    guard let panel = dict(ref) else { continue }
                    panels += 1
                    let page = string(panel["name"])
                    for itemRef in (array(panel["items"]) ?? []).prefix(Self.maxItemsPerPanel) {
                        guard let item = dict(itemRef), item["rootCueGroup"] != nil else { continue }
                        cueLists += 1
                        var visited = Set<Int>()
                        walkGroup(item["rootCueGroup"], page: page, depth: 0, visited: &visited, nodes: &nodes, into: &c)
                    }
                }
            }
            log.info("lightkey livePanels panels=\(panels) cueLists=\(cueLists) nodes=\(nodes) entries=\(c.entries.count)")
            return true
        }

        private func walkGroup(_ ref: Any?, page: String?, depth: Int, visited: inout Set<Int>, nodes: inout Int,
                               into c: inout LightkeyCatalog) {
            guard depth < Self.maxGroupDepth else {
                Log("Lightkey").debug("lightkey cue group skipped reason=depth")
                return
            }
            if let r = ref, let i = LightkeyCatalog.archiveUID(r) { guard visited.insert(i).inserted else { return } }
            guard let group = dict(ref), let children = array(group["childNodes"]) else { return }
            for child in children.prefix(Self.maxChildren) {
                guard nodes < Self.maxNodes else {
                    Log("Lightkey").debug("lightkey cue walk stopped reason=node_limit")
                    return
                }
                nodes += 1
                if let i = LightkeyCatalog.archiveUID(child), visited.contains(i) { continue }   // cycle
                guard let node = dict(child) else { continue }
                if array(node["childNodes"]) != nil {
                    walkGroup(child, page: page, depth: depth + 1, visited: &visited, nodes: &nodes, into: &c)
                } else if let name = string(node["name"]) {
                    if let i = LightkeyCatalog.archiveUID(child) { visited.insert(i) }
                    c.add(page: page, cue: name, raw: page.map { "\($0): \(name)" } ?? name)
                }
            }
        }
    }

    /// Core Data style store: a table whose name contains CUE (or SCENE) with a name column, optionally joined to a
    /// PAGE table through a column whose name contains PAGE. Read-only.
    private static func readSQLite(_ url: URL, into c: inout LightkeyCatalog) {
        let log = Log("Lightkey")
        var db: OpaquePointer?
        let rc = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil)
        defer { sqlite3_close(db) }
        guard rc == SQLITE_OK, let db else { log.debug("lkshow sqlite open failed rc=\(rc)"); return }
        func rows(_ sql: String) -> [[String?]] {
            var stmt: OpaquePointer?
            let prc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            guard prc == SQLITE_OK else { log.debug("lkshow sqlite prepare failed rc=\(prc)"); return [] }
            defer { sqlite3_finalize(stmt) }
            var out: [[String?]] = []
            while sqlite3_step(stmt) == SQLITE_ROW, out.count < 5000 {
                out.append((0..<sqlite3_column_count(stmt)).map { i in sqlite3_column_text(stmt, i).map { String(cString: $0) } })
            }
            return out
        }
        func quoted(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let tables = rows("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0.first ?? nil }
        func columns(_ t: String) -> [String] { rows("PRAGMA table_info(\(quoted(t)))").compactMap { $0.count > 1 ? $0[1] : nil } }
        func nameColumn(_ cols: [String]) -> String? {
            cols.first { ["zname", "name", "ztitle", "title"].contains($0.lowercased()) }
        }
        guard let cueTable = tables.first(where: { let u = $0.uppercased(); return (u.contains("CUE") || u.contains("SCENE")) && !u.hasPrefix("Z_") }),
              let cueName = nameColumn(columns(cueTable)) else { log.debug("lkshow sqlite no cue table tables=\(tables.count)"); return }
        let cueCols = columns(cueTable)
        if let pageTable = tables.first(where: { $0.uppercased().contains("PAGE") && !$0.uppercased().hasPrefix("Z_") }),
           let pageName = nameColumn(columns(pageTable)),
           let link = cueCols.first(where: { $0.uppercased().contains("PAGE") }),
           columns(pageTable).contains("Z_PK") {
            let sql = "SELECT p.\(quoted(pageName)), c.\(quoted(cueName)) FROM \(quoted(cueTable)) c LEFT JOIN \(quoted(pageTable)) p ON c.\(quoted(link)) = p.Z_PK"
            for r in rows(sql) { if let cue = r[1] { c.add(page: r[0], cue: cue, raw: (r[0].map { "\($0): " } ?? "") + cue) } }
        } else {
            for r in rows("SELECT \(quoted(cueName)) FROM \(quoted(cueTable))") { if let cue = r[0] { c.add(page: nil, cue: cue, raw: cue) } }
        }
    }

    // MARK: To config

    /// Preset cues (address empty, page + cue set) with stable ids. Pins and confirm flags of cues already in
    /// `existing` with the same page and cue name are kept.
    public func cueConfigs(existing: [BrainConfig.LightCueConfig], defaultPage: String) -> [BrainConfig.LightCueConfig] {
        var used = Set(existing.map(\.id))
        var out: [BrainConfig.LightCueConfig] = []
        for e in entries {
            let page = e.page ?? defaultPage
            if let old = existing.first(where: { ($0.page ?? defaultPage) == page && ($0.cue ?? $0.name) == e.cue && $0.address.isEmpty }) {
                out.append(old)
                continue
            }
            var id = "lk-" + Self.slug(page) + "-" + Self.slug(e.cue)
            if used.contains(id) {
                var n = 2
                while used.contains("\(id)-\(n)") { n += 1 }
                id = "\(id)-\(n)"
            }
            used.insert(id)
            out.append(BrainConfig.LightCueConfig(id: id, name: e.cue, address: "", page: e.page, cue: e.cue,
                                                  confirmBeforeFire: Self.looksDestructive(e.cue) ? true : nil))
        }
        return out
    }

    static func slug(_ s: String) -> String {
        let mapped = s.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        let collapsed = String(mapped).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "cue" : String(collapsed.prefix(40))
    }
}
