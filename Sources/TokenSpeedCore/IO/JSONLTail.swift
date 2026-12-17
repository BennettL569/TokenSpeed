import Foundation

/// Reads a growing JSONL file, handing out only the lines added since the last call.
struct JSONLTail {
    let path: String
    private var offset: UInt64 = 0
    private var inode: UInt64 = 0
    private var partial = Data()
    private var started = false

    /// How much of an existing file the first read looks at: enough to find the current turn.
    static let initialBytes: UInt64 = 1 << 20
    /// Lines longer than this are pasted images or huge tool output, never what is looked for.
    static let longestLine = 4 << 20

    init(path: String) { self.path = path }

    /// Whether the file's size differs from what was read. Costs one `stat`.
    ///
    /// File notifications aren't enough: macOS sends none while a program keeps its log open and
    /// appends to it, which is what CodeX does.
    var hasNews: Bool {
        var info = stat()
        return stat(path, &info) == 0 && UInt64(info.st_size) != offset
    }

    /// New complete lines, oldest first. A truncated or replaced file is read again from its tail.
    mutating func newLines() -> [Data] {
        guard let handle = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return [] }
        let size = UInt64(info.st_size)
        var skipsFirstLine = false
        if !started || info.st_ino != inode || size < offset {
            started = true
            inode = info.st_ino
            partial = Data()
            offset = size > Self.initialBytes ? size - Self.initialBytes : 0
            skipsFirstLine = offset > 0
        }
        guard size > offset else { return [] }
        guard (try? handle.seek(toOffset: offset)) != nil,
              let added = try? handle.read(upToCount: Int(size - offset)), !added.isEmpty else { return [] }
        offset += UInt64(added.count)

        var buffer = partial
        buffer.append(added)
        guard let lastNewline = buffer.lastIndex(of: 0x0A) else {
            partial = buffer.count > Self.longestLine ? Data() : buffer
            return []
        }
        partial = Data(buffer[buffer.index(after: lastNewline)...])
        var lines = buffer[..<lastNewline].split(separator: 0x0A, omittingEmptySubsequences: true).map { Data($0) }
        if skipsFirstLine, !lines.isEmpty { lines.removeFirst() }
        return lines
    }

    /// The first line of a file, where logs keep what doesn't change (who started the session).
    static func firstLine(of path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var data = Data()
        while data.count < longestLine, let chunk = try? handle.read(upToCount: 1 << 16), !chunk.isEmpty {
            data.append(chunk)
            if let end = data.firstIndex(of: 0x0A) { return Data(data[..<end]) }
        }
        return nil
    }
}

/// Loose access to parsed JSON: every format read here belongs to another program and may change.
struct JSONObject {
    let raw: [String: Any]

    init(_ raw: [String: Any]) { self.raw = raw }

    init?(_ data: Data) {
        guard let raw = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        self.raw = raw
    }

    init?(contentsOf path: String) {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        self.init(data)
    }

    func string(_ key: String) -> String? { raw[key] as? String }
    func int(_ key: String) -> Int? { (raw[key] as? NSNumber)?.intValue }
    func double(_ key: String) -> Double? { (raw[key] as? NSNumber)?.doubleValue }
    func object(_ key: String) -> JSONObject? { (raw[key] as? [String: Any]).map(JSONObject.init) }
    func array(_ key: String) -> [JSONObject] { (raw[key] as? [[String: Any]] ?? []).map(JSONObject.init) }

    /// An ISO 8601 timestamp such as `2026-12-15T21:30:44.042Z`, in seconds since 1970.
    func time(_ key: String) -> TimeInterval? {
        string(key).flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) }?.timeIntervalSince1970
    }

    /// A millisecond timestamp, in seconds.
    func milliseconds(_ key: String) -> TimeInterval? { double(key).map { $0 / 1000 } }
}

extension Data {
    func contains(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { needle in
            withUnsafeBytes { hay in
                guard let base = hay.baseAddress, let start = needle.baseAddress else { return false }
                return memmem(base, hay.count, start, needle.count) != nil
            }
        }
    }
}
