//
//  VoicePlayer.swift
//  Moect
//
//  Plays a .aud voice message: SILK -> WAV (cached) -> AVAudioPlayer.
//

import Foundation
import AVFAudio
import Combine

final class VoicePlayer: NSObject, ObservableObject {
    static let shared = VoicePlayer()

    @Published private(set) var playingPath: String?
    @Published private(set) var loadingPath: String?
    @Published var playbackError: String?

    private var player: AVAudioPlayer?
    private var decodeTask: Task<Void, Never>?

    private var cacheDir: URL {
        AppSettings.cacheURL.appendingPathComponent("VoiceCache", isDirectory: true)
    }

    func toggle(path: String) {
        if playingPath == path {
            stop()
        } else {
            play(path: path)
        }
    }

    func stop() {
        decodeTask?.cancel()
        decodeTask = nil
        player?.stop()
        player = nil
        playingPath = nil
        loadingPath = nil
    }

    private func play(path: String) {
        stop()
        let url = cacheDir.appendingPathComponent(md5Hex(path) + ".wav")
        if let data = try? Data(contentsOf: url), data.count > 44 {
            start(data: data, path: path)
            return
        }
        loadingPath = path
        let directory = cacheDir
        decodeTask = Task.detached(priority: .userInitiated) { [weak self] in
            let wav = SilkAudio.decodeToWAV(path: path)
            if let wav {
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? wav.write(to: url, options: .atomic)
            }
            await MainActor.run { [weak self] in
                guard let self, self.loadingPath == path else { return }
                self.loadingPath = nil
                guard let wav else {
                    self.playbackError = "无法解码这条语音"
                    return
                }
                self.start(data: wav, path: path)
            }
        }
    }

    private func start(data: Data, path: String) {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
            let p = try AVAudioPlayer(data: data)
            p.delegate = self
            p.prepareToPlay()
            player = p
            playingPath = path
            p.play()
        } catch {
            playbackError = "播放失败：\(error.localizedDescription)"
        }
    }
}

extension VoicePlayer: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            self?.playingPath = nil
            self?.player = nil
        }
    }
}
