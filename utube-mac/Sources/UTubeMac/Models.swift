import Foundation

extension String: @retroactive Error {}

struct Track: Codable, Equatable, Hashable {
    var id: String
    var title: String
    var artist: String
    var secs: UInt32

    init(id: String, title: String, artist: String, secs: UInt32) {
        self.id = id
        self.title = title
        self.artist = artist
        self.secs = secs
    }
}

struct Playlist: Codable, Equatable {
    var url: String = ""
    var title: String = ""
    var channel: String? = nil
    var tracks: [Track] = []
    var synced: UInt64 = 0
    var hidden: [String] = []

    enum CodingKeys: String, CodingKey {
        case url, title, channel, tracks, synced, hidden
    }

    init(url: String = "", title: String = "", channel: String? = nil, tracks: [Track] = [], synced: UInt64 = 0, hidden: [String] = []) {
        self.url = url
        self.title = title
        self.channel = channel
        self.tracks = tracks
        self.synced = synced
        self.hidden = hidden
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        channel = try? c.decodeIfPresent(String.self, forKey: .channel)
        tracks = (try? c.decode([Track].self, forKey: .tracks)) ?? []
        synced = (try? c.decode(UInt64.self, forKey: .synced)) ?? 0
        hidden = (try? c.decode([String].self, forKey: .hidden)) ?? []
    }
}

/// Compatible with UTube Rust's library.json tuple format: [Track, UInt32]
struct PlayEntry: Codable, Equatable {
    var track: Track
    var count: UInt32

    init(track: Track, count: UInt32) {
        self.track = track
        self.count = count
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        track = try c.decode(Track.self)
        count = try c.decode(UInt32.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(track)
        try c.encode(count)
    }
}

struct Library: Codable {
    var playlists: [Playlist] = []
    var channels: [String] = []
    var plays: [String: PlayEntry] = [:]
    var volume: Float = 70.0
    var shuffle: Bool = false
    var mix: Float = 6.0
    var resume: [String: Float] = [:]
    var height: UInt32 = 1080
    var tone: [Int32] = [0, 0, 0]
    var level: Bool = false
    var wavy: Bool = true
    var unread: Bool = false

    enum CodingKeys: String, CodingKey {
        case playlists, channels, plays, volume, shuffle, mix, resume, height, tone, level, wavy
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        playlists = (try? c.decode([Playlist].self, forKey: .playlists)) ?? []
        channels = (try? c.decode([String].self, forKey: .channels)) ?? []
        plays = (try? c.decode([String: PlayEntry].self, forKey: .plays)) ?? [:]
        volume = (try? c.decode(Float.self, forKey: .volume)) ?? 70.0
        shuffle = (try? c.decode(Bool.self, forKey: .shuffle)) ?? false
        mix = (try? c.decode(Float.self, forKey: .mix)) ?? 6.0
        resume = (try? c.decode([String: Float].self, forKey: .resume)) ?? [:]
        height = (try? c.decode(UInt32.self, forKey: .height)) ?? 1080
        let decodedTone = (try? c.decode([Int32].self, forKey: .tone)) ?? [0, 0, 0]
        tone = decodedTone.count == 3 ? decodedTone : [0, 0, 0]
        level = (try? c.decode(Bool.self, forKey: .level)) ?? false
        wavy = (try? c.decode(Bool.self, forKey: .wavy)) ?? true
        unread = false
    }

    func mostPlayed() -> [Track] {
        plays.values
            .sorted { lhs, rhs in
                if lhs.count != rhs.count { return lhs.count > rhs.count }
                return lhs.track.title < rhs.track.title
            }
            .prefix(100)
            .map(\.track)
    }
}

enum UserInput: Equatable {
    case search(String)
    case video(String)
    case list(String)
    case channel(String)
}

enum AppView: Equatable {
    case home
    case top
    case settings
    case list(String)
    case search(String, [Track])
}

struct StreamMedia: Cloneable {
    let url: URL
    let headers: [String: String]
    let availableAt: UInt64
    let id: String
    let size: UInt32
    let usual: Bool

    func waitUntilAvailable() {
        let now = UInt64(Date().timeIntervalSince1970)
        if availableAt > now {
            let waitSec = min(availableAt - now, 15)
            Thread.sleep(forTimeInterval: TimeInterval(waitSec))
        }
    }
}

protocol Cloneable {}

func formatDuration(_ secs: UInt32) -> String {
    if secs >= 3600 {
        return String(format: "%d:%02d:%02d", secs / 3600, (secs / 60) % 60, secs % 60)
    } else {
        return String(format: "%d:%02d", secs / 60, secs % 60)
    }
}
