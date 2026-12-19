import Foundation
import os
import SwiftUI

private let logger = Logger(subsystem: "com.nami.app", category: "AppState")

@MainActor
@Observable
final class AppState {
    private let radioPlayer = RadioPlayer()
    private var sleepTimer: Timer?
    @ObservationIgnored
    nonisolated(unsafe) private var wakeObserver: Any?
    private(set) var sleepTimerEndDate: Date?

    init() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWake()
            }
        }
    }

    deinit {
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }

    private func handleWake() {
        checkSleepTimer()
        radioPlayer.handleWake()
    }

    private func checkSleepTimer() {
        guard let endDate = sleepTimerEndDate else { return }
        if Date() >= endDate {
            logger.info("Sleep timer expired during sleep, stopping playback")
            sleepTimerFired()
        }
    }

    var isPlaying: Bool {
        radioPlayer.isPlaying
    }

    var isSleepTimerActive: Bool {
        sleepTimerEndDate != nil
    }

    var volume: Float {
        get { radioPlayer.volume }
        set { radioPlayer.volume = newValue }
    }

    var errorMessage: String? {
        radioPlayer.errorMessage
    }

    var isLoading: Bool {
        radioPlayer.isLoading
    }

    var isReconnecting: Bool {
        radioPlayer.isReconnecting
    }

    var signalQuality: SignalQuality {
        radioPlayer.signalQuality
    }

    var streamBitrate: Double {
        radioPlayer.observedBitrate
    }

    var currentStation: Station {
        get { radioPlayer.currentStation }
        set { radioPlayer.setStation(newValue) }
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        radioPlayer.play()
    }

    func pause() {
        radioPlayer.pause()
    }

    func nextStation() {
        stepStation(by: 1)
    }

    func previousStation() {
        stepStation(by: -1)
    }

    private func stepStation(by offset: Int) {
        let stations = Station.allStations
        guard let currentIndex = stations.firstIndex(of: currentStation) else { return }
        let newIndex = (currentIndex + offset + stations.count) % stations.count
        currentStation = stations[newIndex]
    }

    // MARK: - Sleep Timer

    func setSleepTimer(at targetTime: Date) {
        let calendar = Calendar.current
        var components = calendar.dateComponents([.hour, .minute], from: targetTime)
        components.second = 0
        let fireDate = calendar.nextDate(
            after: Date(), matching: components, matchingPolicy: .nextTimePreservingSmallerComponents
        ) ?? targetTime
        scheduleSleepTimer(at: fireDate)
    }

    func setSleepTimer(after interval: TimeInterval) {
        scheduleSleepTimer(at: Date().addingTimeInterval(interval))
    }

    private func scheduleSleepTimer(at fireDate: Date) {
        cancelSleepTimer()

        sleepTimerEndDate = fireDate
        logger.info("Sleep timer set for \(fireDate, privacy: .public)")

        let interval = fireDate.timeIntervalSinceNow
        sleepTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sleepTimerFired()
            }
        }
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTimerEndDate = nil
    }

    private func sleepTimerFired() {
        cancelSleepTimer()
        pause()
        logger.info("Sleep timer fired, playback stopped")
    }
}
