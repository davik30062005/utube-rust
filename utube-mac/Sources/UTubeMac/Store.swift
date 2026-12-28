import Foundation
import Darwin

enum Store {
    /// Shares ~/Library/Application Support/UTube Rust so existing library.json, yt-dlp, and deno work seamlessly.
    static let dataDir: URL = {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/UTube Rust", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static var libraryURL: URL { dataDir.appendingPathComponent("library.json") }
    private static var lockFD: Int32 = -1

    /// Prevents two instances from overwriting library.json concurrently.
    static func alreadyOpen() -> Bool {
        let lockPath = dataDir.appendingPathComponent("app.lock").path
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o644)
        if fd < 0 { return false }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return errno == EWOULDBLOCK
        }
        lockFD = fd
        return false
    }

    static func loadLibrary() -> Library {
        let url = libraryURL
        guard FileManager.default.fileExists(atPath: url.path) else {
            return Library()
        }
        do {
            let data = try Data(contentsOf: url)
            do {
                return try JSONDecoder().decode(Library.self, from: data)
            } catch {
                let backup = url.deletingPathExtension().appendingPathExtension("json.hong")
                try? FileManager.default.removeItem(at: backup)
                try? FileManager.default.moveItem(at: url, to: backup)
                return Library()
            }
        } catch {
            var lib = Library()
            lib.unread = true
            return lib
        }
    }

    static func saveLibrary(_ lib: Library) throws {
        if lib.unread {
            throw NSError(domain: "UTubeMac", code: 1, userInfo: [NSLocalizedDescriptionKey: "Lúc mở app không đọc được file cũ, hãy mở lại app"])
        }
        let encoder = JSONEncoder()
        let data = try encoder.encode(lib)
        let tmp = libraryURL.deletingPathExtension().appendingPathExtension("json.tmp")
        try data.write(to: tmp, options: [.atomic])
        _ = try FileManager.default.replaceItemAt(libraryURL, withItemAt: tmp)
    }

    /// Tells macOS libmalloc to release unused/reclaimable pages back to the OS immediately.
    static func trimMemory() {
        malloc_zone_pressure_relief(nil, 0)
    }

    static func currentHour() -> Int {
        Calendar.current.component(.hour, from: Date())
    }
}
