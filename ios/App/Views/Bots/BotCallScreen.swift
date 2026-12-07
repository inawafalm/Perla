import PerlaKit
import SwiftUI

// A call with a bot, as a call looks on a phone: who it's with, how long it's been, and mute,
// speaker and hang up along the bottom.

struct BotCallScreen: View {
    private var call: BotCall { .shared }

    var body: some View {
        @Bindable var call = call
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Text(call.bot?.name ?? "Bot")
                    .font(.largeTitle.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                status
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 48)
            .padding(.horizontal, 24)
            Spacer(minLength: 24)
            BotAvatar(name: call.bot?.name ?? "B", size: 132)
                // It breathes while the line is open.
                .phaseAnimator([1.0, 1.06], trigger: call.state == .live) { view, scale in
                    view.scaleEffect(call.state == .live ? scale : 1)
                } animation: { _ in .easeInOut(duration: 1.6).repeatForever(autoreverses: true) }
            Spacer(minLength: 24)
            controls(call)
                .padding(.bottom, 36)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(.white)
        .background {
            LinearGradient(colors: [Color(white: 0.16), .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .accessibilityIdentifier("bot-call")
    }

    @ViewBuilder
    private var status: some View {
        switch call.state {
        case .ringing:
            VStack(spacing: 14) {
                Text("is calling")
                // What it's calling about, so you can decide.
                if let about = call.about {
                    Text(about).font(.body).foregroundStyle(.white.opacity(0.85)).lineLimit(5)
                }
            }
        case .idle, .connecting:
            Text("Calling…")
        case .live:
            if call.isThinking {
                Text("Checking at the Mac…")
            } else if let began = call.began {
                // 0:07, 12:40: how long the call has been going.
                Text(began, style: .timer).monospacedDigit()
            }
        case .ended(let reason):
            Text(reason ?? "Call Ended")
        }
    }

    @ViewBuilder
    private func controls(_ call: BotCall) -> some View {
        if call.state == .ringing {
            HStack(spacing: 70) {
                answer("Decline", symbol: "phone.down.fill", color: .red, id: "call-decline") { call.decline() }
                answer("Accept", symbol: "phone.fill", color: .green, id: "call-accept") { Task { await call.accept() } }
            }
        } else if case .ended = call.state {
            Button("Close") { call.dismiss() }
                .font(.title3.weight(.medium))
                .padding(.horizontal, 36)
                .padding(.vertical, 14)
                .background(.white.opacity(0.18), in: .capsule)
                .accessibilityIdentifier("call-close")
        } else {
            HStack(spacing: 34) {
                round("Mute", symbol: call.isMuted ? "mic.slash.fill" : "mic.fill", on: call.isMuted) { call.isMuted.toggle() }
                round("Speaker", symbol: "speaker.wave.3.fill", on: call.onSpeaker) { call.onSpeaker.toggle() }
                Button("End", systemImage: "phone.down.fill") { call.hangUp() }
                    .labelStyle(.iconOnly)
                    .font(.title)
                    .frame(width: 72, height: 72)
                    .background(.red, in: .circle)
                    .accessibilityLabel("Hang Up")
                    .accessibilityIdentifier("call-end")
            }
        }
    }

    /// Pick up or decline, each with its word under it.
    private func answer(_ title: String, symbol: String, color: Color, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.title)
                    .frame(width: 72, height: 72)
                    .background(color, in: .circle)
                Text(title).font(.footnote)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    /// A round call button: lit when what it names is on.
    private func round(_ title: String, symbol: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(on ? .black : .white)
            .frame(width: 72, height: 72)
            .background(on ? AnyShapeStyle(.white) : AnyShapeStyle(.white.opacity(0.18)), in: .circle)
            .accessibilityAddTraits(on ? .isSelected : [])
    }
}
