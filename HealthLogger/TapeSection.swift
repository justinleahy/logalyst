import SwiftUI

extension View {
    /// Bind the connection to the whole form. Scrolling the tape controls offscreen mustn't stop it.
    func tapeSession(_ tape: SmartTape) -> some View {
        modifier(TapeSession(tape: tape))
    }
}

private struct TapeSession: ViewModifier {
    let tape: SmartTape
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { tape.suspend() }
                if phase == .active { tape.resume() }
            }
            .onDisappear { tape.stop() }
    }
}

/// Shared by the multi-part tape screen and the individual Health entry forms.
struct TapeSection: View {
    let tape: SmartTape
    let unit: UnitOption
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            if tape.reading.held != nil || tape.state == .connected {
                reading
            }
            connection
        } footer: {
            Text(instructions)
        }
        .sensoryFeedback(.success, trigger: tape.reading.held) { _, new in new != nil }
    }

    @ViewBuilder
    private var reading: some View {
        let held = tape.reading.held != nil
        VStack(spacing: 12) {
            Label(held ? "Held" : "Live", systemImage: held ? "checkmark.circle.fill" : "waveform")
                .foregroundStyle(held ? Color.green : Color.accentColor)
                .font(.subheadline.weight(.medium))
            if let centimeters = tape.reading.held ?? tape.reading.live {
                VStack(spacing: 2) {
                    Text(unit.format(unit.displayLength(centimeters: centimeters)))
                        .font(.largeTitle.weight(.semibold).monospacedDigit())
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    if unit != Metric.circumferenceCentimeters {
                        Text(Metric.circumferenceCentimeters.format(centimeters))
                            .font(.headline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(tape.reading.warning ?? "Extend the tape to see a reading.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
            }
            if held {
                Button(tape.state == .connected ? "Retake" : "Clear Reading", action: tape.clear)
                    .buttonStyle(.bordered)
            } else {
                Button("Hold Reading", action: tape.hold)
                    .buttonStyle(.borderedProminent)
                    .disabled((tape.reading.live ?? 0) <= 0)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
    }

    @ViewBuilder
    private var connection: some View {
        switch tape.state {
        case .idle, .failed:
            Button("Connect Bluetooth Tape", systemImage: "antenna.radiowaves.left.and.right", action: tape.start)
        case .denied:
            Button("Bluetooth Settings", systemImage: "gearshape") {
                openURL(URL(string: UIApplication.openSettingsURLString)!)
            }
            Button("Try Again", action: tape.start)
        case .starting, .scanning, .choosing:
            if tape.state != .choosing { progress("Looking for tapes…") }
            ForEach(tape.devices) { device in
                Button {
                    tape.select(device)
                } label: {
                    HStack {
                        Label(device.name, systemImage: "ruler")
                        Spacer()
                        if tape.devices.count > 1 {
                            Text("\(device.signal) dBm").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Button("Cancel", role: .cancel, action: tape.stop)
        case .connecting:
            progress("Connecting to tape…")
            Button("Cancel", role: .cancel, action: tape.stop)
        case .reconnecting(let attempt):
            progress("Reconnecting… (\(attempt)/12)")
            Button("Cancel", role: .cancel, action: tape.stop)
        case .connected:
            Button("Disconnect Tape", systemImage: "xmark.circle", action: tape.stop)
        }
    }

    private func progress(_ text: String) -> some View {
        HStack {
            ProgressView()
            Text(text).foregroundStyle(.secondary)
        }
    }

    private var instructions: String {
        switch tape.state {
        case .idle:
            "Set your ES-Tape to centimeters and circumference mode. Tap M to change units or hold M to switch modes."
        case .starting, .scanning, .choosing:
            "Extend the tape slightly, then choose it from the list. Close any other app connected to the tape."
        case .connecting, .reconnecting:
            "Keep the tape awake and close to your iPhone."
        case .connected:
            if tape.reading.held == nil {
                "Press the checkmark on the tape or tap Hold Reading. Use circumference mode for body measurements."
            } else {
                "Check the value against the tape, then tap Save."
            }
        case .denied:
            "Allow Bluetooth for Logalyst in Settings or enter the measurement by hand."
        case .failed(let message):
            message
        }
    }
}
