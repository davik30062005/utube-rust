import Foundation
import CryptoKit

enum Deps {
    static let ytdlpDirName = "yt-dlp-dir"
    static let ytdlpBinName = "yt-dlp_macos"
    static let denoName = "deno"

    private static let ytdlpURL = "https://github.com/yt-dlp/yt-dlp/releases/latest/download"
    /// Use the official onedir zip instead of the onefile binary: on macOS 15,
    /// PyInstaller onefile re-extracts dylibs to a fresh temp folder on every run,
    /// triggering a 15-40s Gatekeeper/XProtect scan every single time.
    private static let ytdlpZip = "yt-dlp_macos.zip"
    private static let denoURL = "https://github.com/denoland/deno/releases/latest/download"
    #if arch(arm64)
    private static let denoZip = "deno-aarch64-apple-darwin.zip"
    #else
    private static let denoZip = "deno-x86_64-apple-darwin.zip"
    #endif

    static var ytdlpDir: URL { Store.dataDir.appendingPathComponent(ytdlpDirName, isDirectory: true) }
    static var ytdlpPath: URL { ytdlpDir.appendingPathComponent(ytdlpBinName) }
    static var denoPath: URL { Store.dataDir.appendingPathComponent(denoName) }

    static var isMissing: Bool {
        !FileManager.default.isExecutableFile(atPath: ytdlpPath.path) ||
        !FileManager.default.isExecutableFile(atPath: denoPath.path)
    }

    static func install(progress: @escaping (String) -> Void) throws {
        let dir = Store.dataDir
        if !FileManager.default.isExecutableFile(atPath: ytdlpPath.path) {
            let zip = try fetch(
                url: "\(ytdlpURL)/\(ytdlpZip)",
                sumsURL: "\(ytdlpURL)/SHA2-256SUMS",
                file: ytdlpZip,
                dir: dir,
                name: "yt-dlp",
                progress: progress
            )
            defer { try? FileManager.default.removeItem(at: zip) }
            try extractYtDlp(zip: zip, destDir: ytdlpDir, progress: progress)
            // Warm up once so macOS Gatekeeper caches verification of _internal dylibs
            progress("Đang tối ưu yt-dlp cho macOS (chỉ làm 1 lần)…")
            let warm = Process()
            warm.executableURL = ytdlpPath
            warm.arguments = ["--version"]
            warm.standardOutput = FileHandle.nullDevice
            warm.standardError = FileHandle.nullDevice
            try? warm.run()
            warm.waitUntilExit()
        }
        if !FileManager.default.isExecutableFile(atPath: denoPath.path) {
            let zip = try fetch(
                url: "\(denoURL)/\(denoZip)",
                sumsURL: "\(denoURL)/\(denoZip).sha256sum",
                file: denoZip,
                dir: dir,
                name: "deno",
                progress: progress
            )
            defer { try? FileManager.default.removeItem(at: zip) }
            try extractDeno(zip: zip, dir: dir, progress: progress)
        }
    }

    static func sumFor(text: String, file: String) -> String? {
        var found = Set<String>()
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            let hash: String
            if let colon = line.firstIndex(of: ":") {
                let key = line[..<colon].trimmingCharacters(in: .whitespaces)
                guard key == "Hash" else { continue }
                hash = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            } else {
                let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
                guard parts.count == 2 else { continue }
                let fname = parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*"))
                guard fname == file else { continue }
                hash = String(parts[0])
            }
            let lower = hash.lowercased()
            if lower.count == 64 && lower.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
                found.insert(lower)
            }
        }
        return found.count == 1 ? found.first : nil
    }

    private static func fetch(
        url: String,
        sumsURL: String,
        file: String,
        dir: URL,
        name: String,
        progress: @escaping (String) -> Void
    ) throws -> URL {
        progress("Đang kiểm tra mã SHA-256 của \(name)…")
        guard let sURL = URL(string: sumsURL), let fURL = URL(string: url) else {
            throw makeError("URL không hợp lệ cho \(name)")
        }
        let sumsText: String
        do {
            let data = try syncDownloadData(from: sURL)
            guard let text = String(data: data, encoding: .utf8) else {
                throw makeError("Mã kiểm tra không phải UTF-8")
            }
            sumsText = text
        } catch {
            throw makeError("Không tải được mã kiểm tra của \(name): \(error.localizedDescription)")
        }
        guard let want = sumFor(text: sumsText, file: file) else {
            throw makeError("Không tìm thấy mã SHA-256 của \(name)")
        }
        let part = dir.appendingPathComponent("\(file).part")
        let got = try downloadAndHash(from: fURL, to: part, name: name, progress: progress)
        if got.lowercased() != want.lowercased() {
            try? FileManager.default.removeItem(at: part)
            throw makeError("Sai mã SHA-256 của \(name), đã hủy tệp tải về.")
        }
        return part
    }

    private static func syncDownloadData(from url: URL) throws -> Data {
        let sem = DispatchSemaphore(value: 0)
        var resultData: Data?
        var resultError: Error?
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: url) { data, resp, err in
            defer { sem.signal() }
            if let err = err { resultError = err; return }
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                resultError = makeError("HTTP \(http.statusCode)")
                return
            }
            resultData = data
        }.resume()
        sem.wait()
        if let err = resultError { throw err }
        guard let data = resultData else { throw makeError("Không có dữ liệu") }
        return data
    }

    private static func downloadAndHash(
        from url: URL,
        to part: URL,
        name: String,
        progress: @escaping (String) -> Void
    ) throws -> String {
        final class Delegate: NSObject, URLSessionDataDelegate {
            let fileHandle: FileHandle
            var hasher = SHA256()
            var total: Int64 = 0
            var done: Int64 = 0
            var lastPct: Int64 = -1
            let name: String
            let progress: (String) -> Void
            var error: Error?
            let sem = DispatchSemaphore(value: 0)

            init(fileHandle: FileHandle, name: String, progress: @escaping (String) -> Void) {
                self.fileHandle = fileHandle
                self.name = name
                self.progress = progress
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    error = Deps.makeError("Không tải được \(name): HTTP \(http.statusCode)")
                    completionHandler(.cancel)
                    return
                }
                total = response.expectedContentLength
                completionHandler(.allow)
            }

            func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
                hasher.update(data: data)
                do {
                    try fileHandle.write(contentsOf: data)
                } catch {
                    self.error = Deps.makeError("Ghi \(name) thất bại: \(error.localizedDescription)")
                    dataTask.cancel()
                    return
                }
                done += Int64(data.count)
                if total > 0 {
                    let pct = done * 100 / total
                    if pct != lastPct {
                        lastPct = pct
                        progress("Đang tải \(name)… \(pct)%")
                    }
                }
            }

            func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError err: Error?) {
                if error == nil, let err = err {
                    error = Deps.makeError("Tải \(name) bị gián đoạn: \(err.localizedDescription)")
                }
                sem.signal()
            }
        }

        FileManager.default.createFile(atPath: part.path, contents: nil)
        let fh = try FileHandle(forWritingTo: part)
        let delegate = Delegate(fileHandle: fh, name: name, progress: progress)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 300
        let session = URLSession(configuration: cfg, delegate: delegate, delegateQueue: nil)
        session.dataTask(with: url).resume()
        delegate.sem.wait()
        try? fh.close()
        session.invalidateAndCancel()

        if let err = delegate.error {
            try? FileManager.default.removeItem(at: part)
            throw err
        }
        return delegate.hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func place(part: URL, dest: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: part.path)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: part, to: dest)
    }

    private static func extractYtDlp(zip: URL, destDir: URL, progress: @escaping (String) -> Void) throws {
        progress("Đang giải nén yt-dlp…")
        let tmpDir = Store.dataDir.appendingPathComponent("ytdlp-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-o", "-q", zip.path, "-d", tmpDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw makeError("Giải nén yt-dlp thất bại (mã \(proc.terminationStatus))")
        }
        let bin = tmpDir.appendingPathComponent(ytdlpBinName)
        guard FileManager.default.fileExists(atPath: bin.path) else {
            throw makeError("Không thấy \(ytdlpBinName) trong gói")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        if FileManager.default.fileExists(atPath: destDir.path) {
            try FileManager.default.removeItem(at: destDir)
        }
        try FileManager.default.moveItem(at: tmpDir, to: destDir)
    }

    private static func extractDeno(zip: URL, dir: URL, progress: @escaping (String) -> Void) throws {
        progress("Đang giải nén deno…")
        let tmpDir = dir.appendingPathComponent("deno-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        proc.arguments = ["-o", "-q", zip.path, denoName, "-d", tmpDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw makeError("Giải nén deno thất bại (mã \(proc.terminationStatus))")
        }
        let extracted = tmpDir.appendingPathComponent(denoName)
        guard FileManager.default.fileExists(atPath: extracted.path) else {
            throw makeError("Không thấy \(denoName) trong gói")
        }
        try place(part: extracted, dest: denoPath)
    }

    private static func makeError(_ msg: String) -> NSError {
        NSError(domain: "UTubeMac.Deps", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
    }
}
