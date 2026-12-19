import AVFoundation
import XCTest
@testable import Nami

@MainActor
final class RadioPlayerTests: XCTestCase {

    func testInitialState() {
        let player = RadioPlayer()

        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isReconnecting)
        XCTAssertEqual(player.signalQuality, .none)
        XCTAssertNil(player.errorMessage)
    }

    func testVolumeGetterSetter() {
        let player = RadioPlayer()

        player.volume = 0.0
        XCTAssertEqual(player.volume, 0.0, accuracy: 0.01)

        player.volume = 1.0
        XCTAssertEqual(player.volume, 1.0, accuracy: 0.01)

        player.volume = 0.75
        XCTAssertEqual(player.volume, 0.75, accuracy: 0.01)
    }

    func testPlaySetsLoadingState() {
        let player = RadioPlayer()

        player.play()

        XCTAssertTrue(player.isLoading)
        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isReconnecting)
        XCTAssertNil(player.errorMessage)

        player.pause()
    }

    func testPauseResetsState() {
        let player = RadioPlayer()

        player.play()
        player.pause()

        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isReconnecting)
        XCTAssertEqual(player.signalQuality, .none)
    }

    func testSetStationWhilePlaying() {
        let player = RadioPlayer()

        player.play()
        XCTAssertTrue(player.isPlaying)

        let newStation = Station.chofuFM
        player.setStation(newStation)

        XCTAssertEqual(player.currentStation, newStation)
        XCTAssertTrue(player.isPlaying)

        player.pause()
    }

    func testSetStationWhilePaused() {
        let player = RadioPlayer()

        let newStation = Station.fmSalus
        player.setStation(newStation)

        XCTAssertEqual(player.currentStation, newStation)
        XCTAssertFalse(player.isPlaying)
    }

    func testMultiplePlayPauseCycles() {
        let player = RadioPlayer()

        for _ in 0..<3 {
            player.play()
            XCTAssertTrue(player.isPlaying)

            player.pause()
            XCTAssertFalse(player.isPlaying)
        }
    }

    func testStationPersistence() {
        let player1 = RadioPlayer()
        let testStation = Station.fmSalus
        player1.setStation(testStation)

        let player2 = RadioPlayer()
        XCTAssertEqual(player2.currentStation, testStation)
    }

    func testInitializationUsesSavedStationOrDefaults() {
        let testStation = Station.fmSalus
        UserDefaults.standard.set(testStation.id, forKey: "stationId")

        let player = RadioPlayer()
        XCTAssertEqual(player.currentStation, testStation)

        UserDefaults.standard.removeObject(forKey: "stationId")
    }

    func testInitializationDefaultsToShonanBeachFMWhenNoSavedStation() {
        UserDefaults.standard.removeObject(forKey: "stationId")

        let player = RadioPlayer()
        XCTAssertEqual(player.currentStation, .shonanBeachFM)
    }

    // MARK: - Reconnection Tests

    func testHandleWakeWhileNotPlaying() {
        let player = RadioPlayer()

        // Should not crash or start playing
        player.handleWake()

        XCTAssertFalse(player.isPlaying)
        XCTAssertFalse(player.isReconnecting)
    }

    func testHandleWakeWhilePlaying() {
        let player = RadioPlayer()

        player.play()
        XCTAssertTrue(player.isPlaying)

        player.handleWake()

        // Should be attempting to reconnect
        XCTAssertTrue(player.isPlaying)

        player.pause()
    }

    // MARK: - Failure Handling Tests

    func testNetworkLossWhileConnectingClearsLoading() {
        let player = RadioPlayer()

        player.play()
        XCTAssertTrue(player.isLoading)

        player.handleNetworkChange(isSatisfied: false)

        XCTAssertFalse(player.isLoading)
        XCTAssertFalse(player.isPlaying)
        XCTAssertTrue(player.isReconnecting)

        player.pause()
    }

    func testStaleItemFailureIsIgnored() {
        let player = RadioPlayer()
        let staleItem = AVPlayerItem(url: Station.kamakuraFM.streamURL)

        player.play()
        player.handleStatusChange(.failed, of: staleItem)

        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isReconnecting)
        XCTAssertNil(player.errorMessage)

        player.pause()
    }

    func testStaleItemEndIsIgnored() {
        let player = RadioPlayer()
        let staleItem = AVPlayerItem(url: Station.kamakuraFM.streamURL)

        player.play()
        player.handleStreamEnded(of: staleItem)

        XCTAssertTrue(player.isPlaying)
        XCTAssertFalse(player.isReconnecting)

        player.pause()
    }
}
