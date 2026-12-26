import SwiftUI
import Combine
import AVFoundation
import MediaPlayer
import UIKit

/// 听书会话控制器：统一封装「系统语音朗读」与「音频直链播放」两种模式。
///
/// 文本书源使用语音合成，音频书源（bookSourceType = 1）使用播放器，
/// 界面只需关心 isPlaying / progress / error 三个状态。
final class AudioSessionController: NSObject, ObservableObject {

    enum Mode {
        /// 系统语音朗读（文本书源）
        case speech
        /// 播放音频直链（音频书源）
        case player
    }

    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var error: String?
    /// 暂停中，点播放应继续而不是从头开始
    @Published private(set) var isPaused = false
    /// 当前模式，界面据此决定是显示语速还是跳转按钮
    @Published private(set) var mode: Mode = .speech

    /// 一章读完
    var onChapterFinish: (() -> Void)?
    /// 连播开关。由界面在设置变化时同步进来，
    /// 读完一章时按当前值决定是否继续（不直接用闭包读设置，避免线程隔离问题）。
    var continuousEnabled = true

    /// 锁屏 / 控制中心的上一章、下一章动作。
    var onRemoteNext: (() -> Void)?
    var onRemotePrevious: (() -> Void)?

    private let autoReader = AutoReader()
    private let playback = AudioPlaybackController()
    private var wasPlayingBeforeInterruption = false
    private var estimatedSpeechDuration: Double = 0
    private var lastText: String?
    private var lastWordsPerMinute: Double = 300
    private var lastURL: String?
    private var artworkTask: URLSessionDataTask?
    private var artworkURLString = ""
    private var hasNowPlayingMetadata = false

    override init() {
        super.init()
        configureRemoteCommands()
        observeAudioSession()
        autoReader.onProgress = { [weak self] value, _ in
            Task { @MainActor in self?.progress = value }
        }
        autoReader.onFinish = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                self.progress = 1
                self.finishChapter()
            }
        }
        autoReader.onError = { [weak self] message in
            Task { @MainActor in
                self?.handlePlaybackError(message)
            }
        }

        playback.onFinish = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.isPlaying = false
                self.progress = 1
                self.finishChapter()
            }
        }
        playback.onError = { [weak self] message in
            Task { @MainActor in
                self?.handlePlaybackError(message)
            }
        }
        playback.onLoadingChanged = { [weak self] loading in
            Task { @MainActor in self?.isLoading = loading }
        }
    }

    deinit {
        artworkTask?.cancel()
        NotificationCenter.default.removeObserver(self)
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(self)
        center.pauseCommand.removeTarget(self)
        center.togglePlayPauseCommand.removeTarget(self)
        center.nextTrackCommand.removeTarget(self)
        center.previousTrackCommand.removeTarget(self)
    }

    // MARK: 播放

    /// 朗读一段文字
    func speak(_ text: String, wordsPerMinute: Double) {
        // 两种模式共用一套会话，切换前必须停掉另一音源，避免 TTS 与 AVPlayer 同时出声。
        playback.stop()
        mode = .speech
        error = nil
        progress = 0
        isLoading = false
        isPaused = false
        autoReader.speak(text, wordsPerMinute: wordsPerMinute)
        isPlaying = true
        lastText = text
        lastWordsPerMinute = wordsPerMinute
        lastURL = nil
        estimatedSpeechDuration = wordsPerMinute > 0
            ? Double(text.count) / wordsPerMinute * 60
            : 0
        syncNowPlayingState()
    }

    /// 播放一个音频地址
    func play(url: String) {
        autoReader.stop()
        mode = .player
        error = nil
        progress = 0
        isPaused = false
        let started = playback.play(urlString: url)
        isPlaying = started
        isLoading = started
        estimatedSpeechDuration = 0
        lastURL = started ? url : nil
        lastText = nil
        syncNowPlayingState()
    }

    func pause() {
        switch mode {
        case .speech: autoReader.pause()
        case .player: playback.pause()
        }
        isPlaying = false
        isPaused = true
        refreshPlayerProgress()
        syncNowPlayingState()
    }

    func resume() {
        switch mode {
        case .speech: autoReader.resume()
        case .player: playback.resume()
        }
        isPlaying = true
        isPaused = false
        syncNowPlayingState()
    }

    func stop() {
        autoReader.stop()
        playback.stop()
        isPlaying = false
        isPaused = false
        isLoading = false
        progress = 0
        error = nil
        estimatedSpeechDuration = 0
        lastText = nil
        lastURL = nil
        clearNowPlaying()
    }

    /// 一章结束：只有开启连播才通知界面切下一章
    private func finishChapter() {
        syncNowPlayingState()
        guard continuousEnabled else { return }
        onChapterFinish?()
    }

    /// 播放中刷新进度（界面用定时器调用）
    func refreshPlayerProgress() {
        guard mode == .player, let value = playback.progress else { return }
        progress = value
    }

    // MARK: 系统媒体会话

    /// 更新锁屏 / 控制中心显示的书籍与章节信息。
    func updateNowPlaying(title: String, artist: String, album: String, artworkURL: String?) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
        var info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = cleanTitle.isEmpty ? "得闲听书" : cleanTitle
        info[MPMediaItemPropertyArtist] = cleanArtist.isEmpty ? "未知作者" : cleanArtist
        info[MPMediaItemPropertyAlbumTitle] = cleanAlbum
        hasNowPlayingMetadata = true

        let artwork = artworkURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if artwork != artworkURLString {
            artworkURLString = artwork
            artworkTask?.cancel()
            artworkTask = nil
            info.removeValue(forKey: MPMediaItemPropertyArtwork)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            if let url = URL(string: artwork), !artwork.isEmpty {
                loadArtwork(url, expectedURL: artwork)
            }
        } else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        }
        syncNowPlayingState()
    }

    private func syncNowPlayingState() {
        guard hasNowPlayingMetadata,
              var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
        let duration = mode == .player
            ? (playback.durationSeconds ?? 0)
            : estimatedSpeechDuration
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        } else {
            info.removeValue(forKey: MPMediaItemPropertyPlaybackDuration)
        }
        let elapsed: Double
        if mode == .player {
            elapsed = playback.elapsedSeconds ?? 0
        } else {
            elapsed = progress * max(0, estimatedSpeechDuration)
        }
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = max(0, elapsed)
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func clearNowPlaying() {
        artworkTask?.cancel()
        artworkTask = nil
        artworkURLString = ""
        hasNowPlayingMetadata = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    private func loadArtwork(_ url: URL, expectedURL: String) {
        artworkTask = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = UIImage(data: data) else { return }
            DispatchQueue.main.async {
                guard let self,
                      self.hasNowPlayingMetadata,
                      self.artworkURLString == expectedURL,
                      var info = MPNowPlayingInfoCenter.default().nowPlayingInfo else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                info[MPMediaItemPropertyArtwork] = artwork
                MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            }
        }
        artworkTask?.resume()
    }

    private func handlePlaybackError(_ message: String) {
        error = message
        isPlaying = false
        isPaused = false
        isLoading = false
        syncNowPlayingState()
    }

    private func restartLastSource() {
        switch mode {
        case .speech:
            guard let text = lastText else { return }
            speak(text, wordsPerMinute: lastWordsPerMinute)
        case .player:
            guard let url = lastURL else { return }
            play(url: url)
        }
    }

    // MARK: 远程控制

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = true
        center.pauseCommand.isEnabled = true
        center.togglePlayPauseCommand.isEnabled = true
        center.nextTrackCommand.isEnabled = true
        center.previousTrackCommand.isEnabled = true
        center.changePlaybackPositionCommand.isEnabled = false
        center.playCommand.addTarget(self, action: #selector(handleRemotePlay))
        center.pauseCommand.addTarget(self, action: #selector(handleRemotePause))
        center.togglePlayPauseCommand.addTarget(self, action: #selector(handleRemoteToggle))
        center.nextTrackCommand.addTarget(self, action: #selector(handleRemoteNext))
        center.previousTrackCommand.addTarget(self, action: #selector(handleRemotePrevious))
    }

    @objc private func handleRemotePlay() -> MPRemoteCommandHandlerStatus {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isPlaying else { return }
            if self.isPaused {
                self.resume()
            } else {
                self.restartLastSource()
            }
        }
        return .success
    }

    @objc private func handleRemotePause() -> MPRemoteCommandHandlerStatus {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPlaying else { return }
            self.pause()
        }
        return .success
    }

    @objc private func handleRemoteToggle() -> MPRemoteCommandHandlerStatus {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isPlaying {
                self.pause()
            } else if self.isPaused {
                self.resume()
            } else {
                self.restartLastSource()
            }
        }
        return .success
    }

    @objc private func handleRemoteNext() -> MPRemoteCommandHandlerStatus {
        guard let onRemoteNext else { return .noActionableNowPlayingItem }
        DispatchQueue.main.async { onRemoteNext() }
        return .success
    }

    @objc private func handleRemotePrevious() -> MPRemoteCommandHandlerStatus {
        guard let onRemotePrevious else { return .noActionableNowPlayingItem }
        DispatchQueue.main.async { onRemotePrevious() }
        return .success
    }

    // MARK: 音频中断与路由变化

    private func observeAudioSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        center.addObserver(self, selector: #selector(handleInterruption(_:)),
                           name: AVAudioSession.interruptionNotification, object: session)
        center.addObserver(self, selector: #selector(handleRouteChange(_:)),
                           name: AVAudioSession.routeChangeNotification, object: session)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
        let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let shouldResume = AVAudioSession.InterruptionOptions(rawValue: rawOptions).contains(.shouldResume)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch type {
            case .began:
                self.wasPlayingBeforeInterruption = self.isPlaying
                if self.isPlaying { self.pause() }
            case .ended:
                let resume = self.wasPlayingBeforeInterruption && shouldResume
                self.wasPlayingBeforeInterruption = false
                if resume, self.isPaused { self.resume() }
            @unknown default:
                break
            }
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason),
              reason == .oldDeviceUnavailable else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isPlaying else { return }
            self.pause()
        }
    }
}
