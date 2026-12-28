import CryptoKit
import Darwin
import Foundation
import Security

/// Every Trout build shares the same on-disk home: `~/.task-agent`.
enum Paths {
    static let home: URL = FileManager.default.homeDirectoryForCurrentUser

    static var dataDir: URL {
        let env = ProcessInfo.processInfo.environment["TROUT_DATA_DIR"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let dir: URL
        if !env.isEmpty {
            dir = URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        } else {
            dir = home.appendingPathComponent(".task-agent", isDirectory: true)
        }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    static func dataPath(_ name: String) -> URL {
        dataDir.appendingPathComponent(name)
    }

    static var tasksFile: URL { dataPath("tasks.json") }
    static var tasksLockFile: URL { dataPath("tasks.lock") }
    static var configFile: URL { dataPath("config.json") }
    static var sandboxesDir: URL { dataPath("sandboxes") }
    static var skillsDir: URL { dataPath("skills") }
    static var voiceSocket: URL { dataPath("voice.sock") }
    static var defaultWorkspace: URL { dataPath("projects") }

    static func expandPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if trimmed == "~" { return home.path }
        if trimmed.hasPrefix("~/") {
            return home.appendingPathComponent(String(trimmed.dropFirst(2))).path
        }
        if trimmed.hasPrefix("/") { return trimmed }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(trimmed).standardizedFileURL.path
    }

    /// Writes atomically through a sibling temp file, preserving unix permissions.
    static func atomicWrite(_ data: Data, to url: URL, permissions: Int = 0o644) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        try data.write(to: tmp, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: tmp.path)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    static func withFileLock<T>(_ lockURL: URL, _ body: () throws -> T) rethrows -> T {
        try? FileManager.default.createDirectory(at: lockURL.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return try body() }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        flock(fd, LOCK_EX)
        return try body()
    }

    static func newID() -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func sha256(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func stringSHA256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Dates

enum TroutDate {
    private static let lock = NSLock()
    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func parse(_ string: String) -> Date {
        lock.lock()
        defer { lock.unlock() }
        if let d = isoFrac.date(from: string) { return d }
        if let d = iso.date(from: string) { return d }
        // Go can emit six fractional digits; ISO8601DateFormatter tolerates it on
        // modern macOS, but fall back to a simple formatter for older strings.
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX"
        if let d = f.date(from: string) { return d }
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
        if let d = f.date(from: string) { return d }
        return Date()
    }

    static func string(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        return isoFrac.string(from: date)
    }
}

// MARK: - Flexible JSON

/// A small helper so decoded models tolerate missing fields the same way Go's
/// zero-value structs do.
extension KeyedDecodingContainer {
    func decodeString(_ key: Key) -> String {
        (try? decodeIfPresent(String.self, forKey: key)) ?? ""
    }
    func decodeBool(_ key: Key) -> Bool {
        (try? decodeIfPresent(Bool.self, forKey: key)) ?? false
    }
    func decodeInt(_ key: Key) -> Int {
        (try? decodeIfPresent(Int.self, forKey: key)) ?? 0
    }
    func decodeDate(_ key: Key) -> Date {
        guard let s = try? decodeIfPresent(String.self, forKey: key) else { return Date() }
        return TroutDate.parse(s)
    }
    func decodeOptionalDate(_ key: Key) -> Date? {
        guard let s = try? decodeIfPresent(String.self, forKey: key), !s.isEmpty else { return nil }
        return TroutDate.parse(s)
    }
}

func makeJSONEncoder() -> JSONEncoder {
    let enc = JSONEncoder()
    enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    enc.dateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(TroutDate.string(date))
    }
    return enc
}

func makeJSONDecoder() -> JSONDecoder {
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .custom { decoder in
        let container = try decoder.singleValueContainer()
        let s = try container.decode(String.self)
        return TroutDate.parse(s)
    }
    return dec
}
