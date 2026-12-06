import AVFoundation
import SwiftUI
#if canImport(PhotoCore)
import PhotoCore
#endif

enum ViewerDefaults {
    static let autoplay = "viewer.autoplay"
    static let resumeVideo = "viewer.resumeVideo"
    static let clickToMark = "viewer.clickToMark"
}

@MainActor final class MoviePlayback: ObservableObject {
    @Published private(set) var player: AVPlayer?
    private var observer: Any?
    private var positionKey: String?
    private var prepared = false
    private var visible = false
    private var shouldAutoplay = false

    func open(_ movie: AVAsset, item: Asset, library: UUID, autoplay: Bool, remember: Bool) async {
        close()
        let current = AVPlayer(playerItem: AVPlayerItem(asset: movie))
        let key = "movie.\(library.uuidString).\(item.id).\(item.size).\(item.modified)"
        player = current
        positionKey = remember ? key : nil
        shouldAutoplay = autoplay
        let position = remember ? UserDefaults.standard.double(forKey: key) : 0
        if position >= 1 {
            await current.seek(to: CMTime(seconds: position, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        guard !Task.isCancelled, player === current else { return }
        prepared = true
        if remember {
            observer = current.addPeriodicTimeObserver(forInterval: CMTime(seconds: 15, preferredTimescale: 600), queue: .main) {
                [weak self, weak current] _ in
                MainActor.assumeIsolated { if let self, self.player === current { self.save() } }
            }
        }
        startIfReady(current)
    }

    func displayed(_ current: AVPlayer) {
        guard player === current else { return }
        visible = true
        startIfReady(current)
    }

    func startIfReady(_ current: AVPlayer) {
        guard player === current, prepared, visible, shouldAutoplay, current.currentItem?.status == .readyToPlay else { return }
        shouldAutoplay = false
        current.play()
    }

    func suspend() {
        shouldAutoplay = false
        player?.pause()
        save()
    }

    func save() {
        guard prepared, let key = positionKey, let player else { return }
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return }
        let duration = player.currentItem?.duration.seconds ?? .nan
        if seconds < 1 || (duration.isFinite && duration - seconds < 0.75) {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(seconds, forKey: key)
        }
    }

    func close() {
        guard let player else { return }
        save()
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        self.player = nil
        positionKey = nil
        prepared = false
        visible = false
        shouldAutoplay = false
    }
}
