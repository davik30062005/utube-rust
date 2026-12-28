import Foundation
import Carbon
import MediaPlayer

enum MediaKey {
    case toggle, play, pause, next, prev, volUp, volDown
}

/// System-wide hotkeys (⌃⌥P, ⌃⌥←/→, ⌃⌥↑/↓) via Carbon RegisterEventHotKey (no Accessibility permissions needed)
/// plus macOS Now Playing / Media Keys / Control Center integration.
final class HotkeysManager {
    static let shared = HotkeysManager()

    private var handler: ((MediaKey) -> Void)?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var eventHandlerRef: EventHandlerRef?

    func install(onKey: @escaping (MediaKey) -> Void) {
        self.handler = onKey
        registerCarbonHotkeys()
        registerRemoteCommands()
    }

    private func registerCarbonHotkeys() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData -> OSStatus in
            guard let event = event, let userData = userData else { return noErr }
            var hkID = EventHotKeyID()
            let err = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard err == noErr else { return err }
            let mgr = Unmanaged<HotkeysManager>.fromOpaque(userData).takeUnretainedValue()
            let key: MediaKey?
            switch hkID.id {
            case 1: key = .toggle
            case 2: key = .next
            case 3: key = .prev
            case 4: key = .volUp
            case 5: key = .volDown
            default: key = nil
            }
            if let k = key {
                DispatchQueue.main.async { mgr.handler?(k) }
            }
            return noErr
        }, 1, &eventType, selfPtr, &eventHandlerRef)

        let sig = OSType(0x5554_4D43) // 'UTMC'
        let mods = UInt32(controlKey | optionKey)
        let bindings: [(UInt32, UInt32)] = [
            (UInt32(kVK_ANSI_P), 1),
            (UInt32(kVK_RightArrow), 2),
            (UInt32(kVK_LeftArrow), 3),
            (UInt32(kVK_UpArrow), 4),
            (UInt32(kVK_DownArrow), 5),
        ]
        for (vk, id) in bindings {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: sig, id: id)
            let status = RegisterEventHotKey(vk, mods, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr { hotKeyRefs.append(ref) }
        }
    }

    private func registerRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        let pairs: [(MPRemoteCommand, MediaKey)] = [
            (center.togglePlayPauseCommand, .toggle),
            (center.playCommand, .play),
            (center.pauseCommand, .pause),
            (center.nextTrackCommand, .next),
            (center.previousTrackCommand, .prev),
        ]
        for (cmd, key) in pairs {
            cmd.isEnabled = true
            cmd.addTarget { [weak self] _ in
                DispatchQueue.main.async { self?.handler?(key) }
                return .success
            }
        }
    }

    func updateNowPlaying(title: String, artist: String, duration: Double, elapsed: Double, playing: Bool) {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0,
        ]
        center.playbackState = playing ? .playing : .paused
    }
}
