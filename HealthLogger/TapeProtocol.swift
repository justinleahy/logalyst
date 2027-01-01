import Foundation

/// RENPHO RF-BMF01 (ES-Tape) notifications, as observed in
/// https://github.com/akunopaka/smart-e-tape-measure-web-bluetooth/blob/main/docs/protocol.md
enum TapePacket: Equatable {
    case live(Double), confirmed(Double)   // centimeters
    case zeroFrame, unsupportedUnit, unknown

    init(_ data: Data) {
        guard data.count == 20 else { self = .unknown; return }
        if data.allSatisfy({ $0 == 0 }) { self = .zeroFrame; return }
        guard let text = String(data: data, encoding: .ascii),
              let match = text.wholeMatch(of: /\*([0-9]{5});[0-9]{5};[0-9]{4}([PS])([A-Z])\n/),
              let raw = Int(match.1) else { self = .unknown; return }
        guard match.3 == "M" else { self = .unsupportedUnit; return }
        // The first five digits are tenths of a millimeter. The other two fields are unknown.
        let centimeters = Double(raw) / 100
        self = match.2 == "P" ? .live(centimeters) : .confirmed(centimeters)
    }
}

/// Holds a reading for review, even as the user retracts the tape or it falls asleep.
/// A button press never writes to storage.
struct TapeReading {
    private(set) var live: Double?
    private(set) var held: Double?
    private(set) var warning: String?
    private var lastConfirmation: (centimeters: Double, time: ContinuousClock.Instant)?

    mutating func receive(_ packet: TapePacket, at now: ContinuousClock.Instant = .now) {
        switch packet {
        case .live(let centimeters):
            lastConfirmation = nil
            live = centimeters
            warning = nil
        case .confirmed(let centimeters):
            // A press sends several S packets. Measure the gap from the last packet, including
            // repeats, so saving or switching body parts mid-burst can't reuse that press.
            let previous = lastConfirmation
            lastConfirmation = (centimeters, now)
            if let previous, previous.centimeters == centimeters, now - previous.time <= .seconds(1.5) { return }
            live = centimeters
            warning = nil
            hold()
        case .zeroFrame:
            live = nil
        case .unsupportedUnit:
            live = nil
            warning = "Switch the tape to centimeters and measure again."
        case .unknown:
            live = nil
            warning = "Unrecognized reading. Check that the tape is an ES-Tape set to centimeters."
        }
    }

    mutating func hold() {
        guard held == nil, let live, live > 0 else { return }
        held = live
    }

    mutating func clear() {
        held = nil
        live = nil
        warning = nil
    }

    mutating func disconnected() {
        live = nil
        warning = nil
        lastConfirmation = nil
    }
}
