import CoreBluetooth
import Foundation
import Testing
@testable import HealthLogger

@MainActor
struct TapeProtocolTests {
    @Test func decodesDocumentedPacketsInCentimeters() {
        #expect(TapePacket(Data("*00530;00000;0000PM\n".utf8)) == .live(5.3))
        #expect(TapePacket(Data("*08123;99999;1234SM\n".utf8)) == .confirmed(81.23))
        #expect(TapePacket(Data("*00000;00000;0000PM\n".utf8)) == .live(0))
        #expect(TapePacket(Data(repeating: 0, count: 20)) == .zeroFrame)
        #expect(TapePacket(Data("*00530;00000;0000SI\n".utf8)) == .unsupportedUnit)
    }

    @Test(arguments: ["", "*00530;00000;0000PM", "*00530;00000;0000PM\n\n",
                      "-00530;00000;0000PM\n", "*00.30;00000;0000PM\n", "*00530;00x00;0000SM\n",
                      "*00530;00000;000!SM\n", "*00530;00000;0000XM\n", "*00530:00000;0000PM\n"])
    func rejectsMalformedPackets(_ text: String) {
        #expect(TapePacket(Data(text.utf8)) == .unknown)
    }

    @Test func onePressDoesNotFillTwoBodyParts() {
        let start = ContinuousClock.now
        var reading = TapeReading()
        reading.receive(.live(83.4), at: start)
        #expect(reading.held == nil)
        reading.receive(.confirmed(83.4), at: start)
        #expect(reading.held == 83.4)
        reading.clear()
        reading.receive(.confirmed(83.4), at: start + .milliseconds(1100))
        reading.receive(.confirmed(83.4), at: start + .milliseconds(2600))
        #expect(reading.held == nil)
        #expect(reading.live == nil)
        reading.receive(.confirmed(83.4), at: start + .milliseconds(4101))
        #expect(reading.held == 83.4)
    }

    @Test func motionOrChangedValueStartsAnotherConfirmation() {
        var reading = TapeReading()
        reading.receive(.confirmed(38))
        reading.clear()
        reading.receive(.confirmed(39))
        #expect(reading.held == 39)
        reading.clear()
        reading.receive(.live(39))
        reading.receive(.confirmed(39))
        #expect(reading.held == 39)
    }

    @Test func holdsThroughRetractionAndDisconnectUntilReview() {
        var reading = TapeReading()
        reading.receive(.live(92.45))
        reading.hold()
        reading.receive(.live(5))
        reading.receive(.confirmed(5))
        reading.disconnected()
        #expect(reading.held == 92.45)
        #expect(reading.live == nil)
        reading.clear()
        reading.receive(.confirmed(5))
        #expect(reading.held == 5)
    }

    @Test func invalidReadingCannotLeaveAStaleValueToHold() {
        var reading = TapeReading()
        for packet in [TapePacket.zeroFrame, .unknown, .unsupportedUnit, .confirmed(0)] {
            reading.receive(.live(72.6))
            reading.receive(packet)
            reading.hold()
            #expect(reading.held == nil)
        }
    }

    @Test func onlyOffersMatchingAdvertisements() {
        #expect(SmartTape.matches(name: "ES-Tape", services: []))
        #expect(SmartTape.matches(name: nil, services: [CBUUID(string: "0783b03e-8535-b5a0-7140-a304d2495cb7")]))
        #expect(!SmartTape.matches(name: "Other", services: [SmartTape.notifications]))
        #expect(!SmartTape.matches(name: nil, services: []))
    }

    @Test func reconnectsWithBoundedBackoff() {
        let delays = (1...13).compactMap { SmartTape.reconnectDelay(attempt: $0) }
        #expect(delays == [.milliseconds(500), .seconds(1), .seconds(2)] + Array(repeating: .seconds(5), count: 9))
        #expect(SmartTape.reconnectDelay(attempt: 13) == nil)
    }
}
