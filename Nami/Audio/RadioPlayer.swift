import AVFoundation
import Network
import os
import SwiftUI

private let logger = Logger(subsystem: "com.nami.app", category: "RadioPlayer")

enum SignalQuality: String {
    case excellent
    case good
    case poor
    case none
}

@MainActor
@Observable
final class RadioPlayer {
    private var player: AVPlayer?
    private var playerItem: AVPlayerItem?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObservers: [NSObjectProtocol] = []
    private var qualityTimer: Timer?
    @ObservationIgnored
    nonisolated(unsafe) private var pathMonitor: NWPathMonitor?
    @ObservationIgnored
    private let monitorQueue = DispatchQueue(label: "com.nami.network-monitor")

    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    private(set) var signalQuality: SignalQuality = .none
    private(set) var isReconnecting = false
    private(set) var observedBitrate: Double = 0
    @ObservationIgnored
    private var stallCount: Int = 0
    var currentStation: Station

    private var retryCount = 0
    @ObservationIgnored
    nonisolated(unsafe) private var retryTask: Task<Void, Never>?
    private static let maxRetries = 5
    private static let baseRetryDelay: TimeInterval = 2.0
    private static let qualityMonitoringInterval: TimeInterval = 2.0
    private static let highBitrateThreshold: Double = 128_000
    private static let mediumBitrateThreshold: Double = 64_000
    private static let excellentScoreThreshold = 5
    private static let goodScoreThreshold = 3
    private static let maxStallPenalty = 2

    @ObservationIgnored
    @AppStorage("volume") private var storedVolume: Double = 0.5

    private static let stationIdKey = "stationId"

    init() {
        let savedId = UserDefaults.standard.string(forKey: Self.stationIdKey)
        self.currentStation = Station.allStations.first { $0.id == savedId } ?? .shonanBeachFM
        startNetworkMonitoring()
    }

    func setStation(_ station: Station) {
        let wasPlaying = isPlaying
        if wasPlaying {
            pause()
        }
        currentStation = station
        UserDefaults.standard.set(station.id, forKey: Self.stationIdKey)
        logger.info("Station changed to \(station.name)")
        if wasPlaying {
            play()
        }
    }

    var volume: Float {
        get { Float(storedVolume) }
        set {
            storedVolume = Double(newValue)
            player?.volume = newValue
        }
    }

    // MARK: - Playback

    func play() {
        cancelReconnect()
        errorMessage = nil
        isLoading = true
        startPlayback()
        logger.info("Playing \(self.currentStation.name)")
    }

    func pause() {
        cancelReconnect()
        stopPlayer()
        logger.info("Paused")
    }

    private func stopPlayer(error: String? = nil) {
        cleanupPlayer()
        isPlaying = false
        isLoading = false
        if let error {
            errorMessage = error
        }
    }

    private func startPlayback() {
        cleanupPlayer()

        let assetOptions = currentStation.streamHTTPHeaders.map { ["AVURLAssetHTTPHeaderFieldsKey": $0] }
        let asset = AVURLAsset(url: currentStation.streamURL, options: assetOptions)
        let item = AVPlayerItem(asset: asset)
        playerItem = item
        player = AVPlayer(playerItem: item)
        player?.volume = volume

        observe(item)
        startQualityMonitoring()

        player?.play()
        isPlaying = true
    }

    // MARK: - Auto-Reconnect

    private func attemptReconnect() {
        retryTask?.cancel()
        retryTask = nil

        guard retryCount < Self.maxRetries else {
            logger.warning("Max retries (\(Self.maxRetries)) reached, giving up")
            isReconnecting = false
            errorMessage = "Stream unavailable. Tap play to try again."
            return
        }

        retryCount += 1
        isReconnecting = true
        let delay = Self.baseRetryDelay * pow(2.0, Double(retryCount - 1))
        logger.info("Reconnect attempt \(self.retryCount)/\(Self.maxRetries) in \(delay, format: .fixed(precision: 1))s")

        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.performReconnect()
        }
    }

    private func performReconnect() {
        guard isReconnecting else { return }
        startPlayback()
        logger.info("Reconnecting to \(self.currentStation.name)")
    }

    private func cancelReconnect() {
        retryTask?.cancel()
        retryTask = nil
        retryCount = 0
        isReconnecting = false
    }

    func handleWake() {
        if isPlaying {
            logger.info("Wake detected while playing, reconnecting")
            retryCount = 0
            isReconnecting = true
            startPlayback()
        }
    }

    // MARK: - Network Monitoring

    private func startNetworkMonitoring() {
        pathMonitor = NWPathMonitor()
        pathMonitor?.pathUpdateHandler = { [weak self] path in
            let isSatisfied = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.handleNetworkChange(isSatisfied: isSatisfied)
            }
        }
        pathMonitor?.start(queue: monitorQueue)
    }

    func handleNetworkChange(isSatisfied: Bool) {
        if isSatisfied {
            logger.info("Network available")
            if isReconnecting {
                retryCount = 0
                attemptReconnect()
            }
        } else {
            logger.warning("Network lost")
            if isPlaying && !isReconnecting {
                stopPlayer(error: "No network connection")
                isReconnecting = true
            }
        }
    }

    // MARK: - Quality Monitoring

    private func startQualityMonitoring() {
        let timer = Timer(timeInterval: Self.qualityMonitoringInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkAccessLog()
                self?.updateSignalQuality()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        qualityTimer = timer
    }

    private func checkAccessLog() {
        guard let log = playerItem?.accessLog(),
              let event = log.events.last else { return }

        if observedBitrate != event.observedBitrate { observedBitrate = event.observedBitrate }
        stallCount = event.numberOfStalls
    }

    // MARK: - Item Observers

    private func observe(_ item: AVPlayerItem) {
        itemObservers = [\AVPlayerItem.isPlaybackLikelyToKeepUp, \.isPlaybackBufferEmpty].map { keyPath in
            item.observe(keyPath, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.updateSignalQuality()
                }
            }
        }
        itemObservers.append(item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            Task { @MainActor [weak self] in
                self?.handleStatusChange(status, of: item)
            }
        })

        // A live stream that drops after readyToPlay never reports .failed;
        // AVPlayer posts one of these instead.
        endObservers = [AVPlayerItem.failedToPlayToEndTimeNotification, AVPlayerItem.didPlayToEndTimeNotification]
            .map { name in
                NotificationCenter.default.addObserver(forName: name, object: item, queue: .main) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handleStreamEnded(of: item)
                    }
                }
            }
    }

    func handleStreamEnded(of item: AVPlayerItem) {
        guard item === playerItem else { return }
        logger.warning("Stream ended unexpectedly")
        stopPlayer(error: "Stream interrupted")
        attemptReconnect()
    }

    private func updateSignalQuality() {
        guard let item = playerItem else { return }

        let bufferScore: Int
        if item.isPlaybackBufferEmpty {
            bufferScore = 0
        } else if item.isPlaybackLikelyToKeepUp {
            bufferScore = item.isPlaybackBufferFull ? 3 : 2
        } else {
            bufferScore = 1
        }

        let bitrateScore: Int
        if observedBitrate >= Self.highBitrateThreshold {
            bitrateScore = 3
        } else if observedBitrate >= Self.mediumBitrateThreshold {
            bitrateScore = 2
        } else {
            bitrateScore = 1
        }

        let stallPenalty = min(stallCount, Self.maxStallPenalty)
        let totalScore = bufferScore + bitrateScore - stallPenalty

        let newQuality: SignalQuality
        if totalScore >= Self.excellentScoreThreshold {
            newQuality = .excellent
        } else if totalScore >= Self.goodScoreThreshold {
            newQuality = .good
        } else {
            newQuality = .poor
        }

        if newQuality != signalQuality {
            signalQuality = newQuality
        }
    }

    func handleStatusChange(_ status: AVPlayerItem.Status, of item: AVPlayerItem) {
        guard item === playerItem else { return }
        switch status {
        case .readyToPlay:
            isLoading = false
            isReconnecting = false
            retryCount = 0
            errorMessage = nil
            logger.info("Stream ready")
        case .failed:
            let error = item.error?.localizedDescription ?? "Failed to load stream"
            stopPlayer(error: error)
            logger.error("Stream failed: \(error)")
            attemptReconnect()
        case .unknown:
            break
        @unknown default:
            break
        }
    }

    private func cleanupPlayer() {
        qualityTimer?.invalidate()
        qualityTimer = nil
        itemObservers.forEach { $0.invalidate() }
        itemObservers = []
        endObservers.forEach(NotificationCenter.default.removeObserver)
        endObservers = []
        player?.pause()
        player = nil
        playerItem = nil
        if signalQuality != .none { signalQuality = .none }
        observedBitrate = 0
        stallCount = 0
    }

    /// Whether a player, its item, KVO or end observers, or the quality timer
    /// are alive. Read by tests to check that cleanupPlayer() ran.
    var holdsPlayerResources: Bool {
        player != nil || playerItem != nil || !itemObservers.isEmpty
            || !endObservers.isEmpty || qualityTimer != nil
    }

    deinit {
        pathMonitor?.cancel()
        retryTask?.cancel()
    }
}
