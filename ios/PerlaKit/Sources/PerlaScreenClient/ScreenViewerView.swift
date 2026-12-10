#if os(iOS)
import GameController
import SwiftUI
import UIKit

/// Full-screen remote-desktop viewer for a paired Mac. Pushed route with all
/// chrome hidden — same immersive pattern as TerminalWorkspaceView: floating
/// .ultraThinMaterial controls, chrome toggle, status overlay, HUD, key bar.
///
/// Chrome toggles via a dedicated button (NOT a whole-view tap gesture —
/// taps are remote clicks once input is live).
struct ScreenViewerView: View {
    let machine: PerlaMachine
    let displays: [PerlaLink.ScreenDisplayInfo]
    var initialWindow: UInt32?
    var loadWindows: (() async throws -> [ScreenWindowChoice])?
    /// Modern's controls: back and a menu on top, what you reach for at the bottom.
    var modernChrome = false
    /// Opens the Mac's Accessibility setting, so a view-only stream can be controlled.
    var onEnableControl: (() -> Void)?
    let onLeave: () -> Void

    @State private var controller: ScreenStreamController?
    /// The Mac's setting was opened from here: say what to do there.
    @State private var askedForControl = false
    @State private var chromeVisible = true
    @State private var hudVisible = false
    @State private var keyboardVisible = false
    /// A keyboard is attached (an iPad's Magic Keyboard, a Bluetooth one): it has these keys itself.
    @State private var hardwareKeyboard = GCKeyboard.coalesced != nil
    /// The key row anyway, with a keyboard attached. Off unless you turn it on in the menu.
    @AppStorage("perla.screen.keyRowWithKeyboard") private var keyRowWithKeyboard = false
    private var keyBarVisible: Bool { !hardwareKeyboard || keyRowWithKeyboard }
    /// How far the top corner's window controls reach in (iPad windows): the back button starts after them.
    @State private var cornerInset: CGFloat = 0
    @State private var fillScreen = UserDefaults.standard.bool(forKey: "perla.screen.fillmode")
    /// Adapted, fill the screen until you pinch; see `screenFill`.
    @State private var adaptedFill = true
    @AppStorage("perla.screen.trackpad") private var trackpadMode = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    /// How many Mac points an adapted window gets per point of this screen;
    /// 0 = match pixels.
    @AppStorage("perla.screen.adaptDensity") private var adaptDensity = 0.0
    @State private var visibleSize: CGSize = .zero
    @State private var showsWindows = false
    @State private var openedInitialWindow = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var keyBarHeight: CGFloat = 0
    @State private var layout = DeckLayout(size: .zero, fold: nil)
    /// nil = follow the fold.
    @State private var deckPreference: Bool?

    /// Screen height hidden by the software keyboard and the key bar.
    private var coveredBottom: CGFloat {
        keyboardHeight + (keyBarVisible && keyboardVisible ? keyBarHeight : 0)
    }

    /// The display being streamed. Only one is ever captured and encoded at a
    /// time: switching stops this stream before the next one starts.
    @State private var display: PerlaLink.ScreenDisplayInfo?
    /// Refreshed while viewing, so a monitor plugged in later shows up.
    @State private var knownDisplays: [PerlaLink.ScreenDisplayInfo] = []
    private static let displayKey = "perla.screen.display"

    /// The display you used last time (by name: ids change on replug), else the main one.
    private var startingDisplay: PerlaLink.ScreenDisplayInfo? {
        let saved = UserDefaults.standard.string(forKey: Self.displayKey)
        return displays.first { $0.name == saved } ?? displays.first(where: \.isMain) ?? displays.first
    }

    private func show(_ next: PerlaLink.ScreenDisplayInfo) {
        guard next.id != display?.id else { return }
        // Stop first: the Mac tears this capture down before the next begins.
        controller?.shutdown()
        display = next
        UserDefaults.standard.set(next.name, forKey: Self.displayKey)
        let c = ScreenStreamController(machine: machine, display: next)
        controller = c
        c.start()
    }

    /// Mac Deck below the screen: automatic when the Duo is folded like a
    /// laptop (the fold runs across the view), or turned on by hand.
    private var deckActive: Bool {
        guard let controller, controller.state == .streaming, !controller.inputUnavailable else { return false }
        return deckPreference ?? (layout.fold != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            screen
            if deckActive, let controller {
                // The fold itself stays empty; nothing is usable across it.
                Color.black.frame(height: layout.fold?.height ?? 0)
                MacDeck(controller: controller, keyboardVisible: $keyboardVisible)
                    .frame(height: deckHeight)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.snappy(duration: 0.3), value: deckActive)
        .background(Color.black.ignoresSafeArea())
        .onGeometryChange(for: DeckLayout.self) { proxy in
            DeckLayout(size: proxy.size, fold: Self.horizontalFold(in: proxy))
        } action: { new in
            // Folding or unfolding hands the choice back to the device pose.
            if (new.fold == nil) != (layout.fold == nil) { deckPreference = nil }
            layout = new
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .statusBarHidden(!chromeVisible)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let controller, keyBarVisible, keyboardVisible, !deckActive,
               controller.state == .streaming, !controller.inputUnavailable {
                ScreenKeyBar(controller: controller)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keyBarHeight = $0 }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
                  let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen
            else { return }
            keyboardHeight = max(0, screen.bounds.maxY - frame.minY)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in hardwareKeyboard = true }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hardwareKeyboard = GCKeyboard.coalesced != nil
        }
        .onAppear {
            knownDisplays = displays
            guard controller == nil, let first = startingDisplay else { return }
            show(first)
        }
        .onDisappear {
            controller?.shutdown()
        }
        .task {
            // Notice monitors plugged in or out while you watch.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                if let list = try? await ScreenDisplayProbe.query(host: machine.host, port: UInt16(machine.port),
                                                                  token: machine.linkToken ?? ""), !list.isEmpty {
                    knownDisplays = list
                }
            }
        }
        // Opened from the window list: fit that window as soon as the stream is up.
        .onChange(of: controller?.state) { _, state in
            guard state == .streaming, !openedInitialWindow, let window = initialWindow,
                  visibleSize != .zero else { return }
            openedInitialWindow = true
            controller?.adapt(window: window, to: windowSize(for: visibleSize))
        }
        .sheet(isPresented: $showsWindows) {
            if let loadWindows {
                WindowPickerSheet(load: loadWindows) { choice in
                    showsWindows = false
                    controller?.adapt(window: choice.id, to: windowSize(for: visibleSize))
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                controller?.backgrounded()
            default:
                break
            }
        }
    }

    /// Below the fold, or the lower 45% when flat.
    private var deckHeight: CGFloat {
        if let fold = layout.fold { return max(layout.size.height - fold.maxY, 160) }
        return layout.size.height * 0.45
    }

    /// An active fold that runs across the view: the Duo in laptop pose.
    private static func horizontalFold(in proxy: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return proxy.reservedRegions(kind: .division)
            .first { $0.isActive && $0.frame.width > $0.frame.height * 2 }?
            .frame
    }

    /// The size to give an adapted window. Phones have few points and dense
    /// pixels, so a window of the same points shows a Mac app huge and soft
    /// (a 3x screen enlarges the Mac's 2x pixels). Matching pixels shows it
    /// one to one; on a 2x screen that's the same as matching points.
    private func windowSize(for area: CGSize) -> CGSize {
        let density = adaptDensity > 0 ? adaptDensity : max(1, displayScale / 2)
        return CGSize(width: area.width * density, height: area.height * density)
    }

    /// An adapted window rarely lands exactly on the phone's shape (terminals
    /// snap to whole rows), so close enough fills the screen and crops the
    /// sliver. A window that can't get that small (a minimum size) stays whole.
    private func screenFill(_ controller: ScreenStreamController) -> Binding<Bool> {
        guard controller.adapted != nil else { return $fillScreen }
        let video = controller.videoSize
        let close = video.height > 0 && visibleSize.height > 0
            && abs((video.width / video.height) / (visibleSize.width / visibleSize.height) - 1) < 0.08
        return Binding { close && adaptedFill } set: { adaptedFill = $0 }
    }

    private var screen: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let controller {
                let adapted = controller.adapted != nil
                ScreenVideoView(
                    controller: controller,
                    videoSize: controller.videoSize,
                    keyboardVisible: $keyboardVisible,
                    fillScreen: screenFill(controller),
                    trackpadMode: trackpadMode,
                    deckCursor: deckActive ? controller.cursor : nil
                )
                // A new stream (other display) needs its own render view.
                .id(ObjectIdentifier(controller))
                .ignoresSafeArea(edges: deckActive ? [.top, .horizontal] : .all)
                // Adapted, the window sits above the keyboard and key bar
                // instead of under them, and is sized to exactly this area.
                .padding(.bottom, adapted && !deckActive ? coveredBottom : 0)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                    visibleSize = size
                    controller.adaptedAreaChanged(to: windowSize(for: size))
                }
                .onChange(of: fillScreen) { _, on in
                    UserDefaults.standard.set(on, forKey: "perla.screen.fillmode")
                }
                .onChange(of: adaptDensity) {
                    controller.adaptedAreaChanged(to: windowSize(for: visibleSize))
                }
                // A fitted window gets the whole screen: controls wait behind the handle.
                .onChange(of: controller.adapted.map { "\($0.windowID ?? 0)" }) { _, window in
                    adaptedFill = true
                    withAnimation(.easeInOut(duration: 0.2)) { chromeVisible = window == nil }
                }

                statusOverlay(controller)

                if hudVisible, controller.state == .streaming {
                    hud(controller)
                }
                if chromeVisible {
                    if modernChrome { modernControls(controller) } else { overlayControls(controller) }
                }
                chromeToggle
            }
        }
        .background(CornerInsetReader { cornerInset = $0 })
    }

    // MARK: - Overlays

    @ViewBuilder
    private func statusOverlay(_ controller: ScreenStreamController) -> some View {
        switch controller.state {
        case .connecting:
            VStack(spacing: 10) {
                ProgressView()
                    .tint(PerlaTheme.accent)
                Text("Connecting to \(machine.name)…")
                    .font(.subheadline)
                    .foregroundStyle(PerlaTheme.textSecondary)
            }
        case .failed(let message):
            retryOverlay(
                icon: "wifi.exclamationmark",
                title: message,
                subtitle: message.contains("permission")
                    ? "Open Perla Link on the Mac and grant Screen Recording."
                    : nil,
                controller: controller
            )
        case .stopped(let reason):
            retryOverlay(
                icon: "display.trianglebadge.exclamationmark",
                title: stoppedDescription(reason),
                subtitle: nil,
                controller: controller
            )
        case .streaming, .idle:
            EmptyView()
        }
    }

    private func retryOverlay(icon: String, title: String, subtitle: String?, controller: ScreenStreamController) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(PerlaTheme.textTertiary)
            Text(title)
                .font(.subheadline)
                .foregroundStyle(PerlaTheme.textSecondary)
                .multilineTextAlignment(.center)
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(PerlaTheme.textTertiary)
                    .multilineTextAlignment(.center)
            }
            Button("Retry") { controller.retry() }
                .buttonStyle(.borderedProminent)
                .tint(PerlaTheme.accent)
        }
        .padding(24)
        .frame(maxWidth: 420)
    }

    private func stoppedDescription(_ reason: String) -> String {
        switch reason {
        case "replaced": return "Another device took over this screen."
        case "displayDisconnected": return "That display was disconnected from \(machine.name)."
        case "captureFailed": return "Screen capture stopped on \(machine.name)."
        default: return "The stream ended."
        }
    }

    private func hud(_ controller: ScreenStreamController) -> some View {
        VStack {
            Spacer()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    let s = controller.stats
                    let latency = controller.latencyMs.map { String(format: "%.0f ms", $0) } ?? "— ms"
                    Text(String(
                        format: "%.0f×%.0f · %.0f fps · %@ · %@ %.1f ms",
                        controller.videoSize.width, controller.videoSize.height, s.fps, latency,
                        s.paced ? "paced" : "direct", s.jitterMs
                    ))
                    if let h = controller.hostStats {
                        Text(String(
                            format: "rung %d/%d · %d Mb/s · enc %.1f ms · %@",
                            h.rung + 1, h.rungCount, h.bitrateMbps, h.encodeMs, h.path
                        ))
                    }
                }
                .font(.caption.monospaced())
                .foregroundStyle(PerlaTheme.textSecondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .allowsHitTesting(false)
    }

    /// Small persistent handle — the ONLY chrome control that never hides,
    /// since a whole-view tap gesture would swallow remote clicks.
    private var chromeToggle: some View {
        VStack {
            HStack {
                Spacer()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { chromeVisible.toggle() }
                } label: {
                    Image(systemName: chromeVisible ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PerlaTheme.textSecondary)
                        .frame(width: 34, height: 34)
                        .background(.ultraThinMaterial.opacity(chromeVisible ? 1 : 0.6), in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.leading, cornerInset)
            .padding(.top, 8)
            Spacer()
        }
    }

    private func overlayControls(_ controller: ScreenStreamController) -> some View {
        VStack {
            HStack(spacing: 10) {
                circleButton(icon: "chevron.left") { onLeave() }
                Spacer()

                if let error = controller.adaptError {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                } else if controller.hostStats?.path == "relay" {
                    Text("Relayed connection, may lag")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                if controller.inputUnavailable {
                    Text("View only — grant Accessibility on the Mac")
                        .font(.caption)
                        .foregroundStyle(PerlaTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                } else if controller.state == .streaming {
                    if knownDisplays.count > 1 { displayMenu }
                    circleButton(icon: deckActive ? "rectangle.portrait" : "rectangle.split.1x2") {
                        deckPreference = !deckActive
                    }
                    .accessibilityLabel(deckActive ? "Hide Mac Deck" : "Show Mac Deck")
                    if loadWindows != nil {
                        circleButton(icon: "macwindow.on.rectangle") { showsWindows = true }
                            .accessibilityLabel("Windows")
                    }
                    adaptButton(controller)
                    circleButton(icon: controller.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                        controller.soundOn.toggle()
                    }
                    .accessibilityLabel(controller.soundOn ? "Mute Mac Sound" : "Play Mac Sound")
                    qualityMenu(controller)
                    circleButton(icon: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard") {
                        keyboardVisible.toggle()
                    }
                }
                circleButton(icon: "gauge.with.needle") {
                    withAnimation(.easeInOut(duration: 0.2)) { hudVisible.toggle() }
                }
                // Room for the chrome toggle handle on the far right.
                Color.clear.frame(width: 34, height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.leading, cornerInset)
            .padding(.top, 8)
            Spacer()
        }
        .transition(.opacity)
    }

    // MARK: - Modern controls

    /// Back and one menu on top, the controls you reach for along the bottom, and, while the Mac
    /// can't be controlled, the way to turn that on.
    private func modernControls(_ controller: ScreenStreamController) -> some View {
        VStack {
            HStack(spacing: 10) {
                circleButton(icon: "chevron.left") { onLeave() }
                    .accessibilityLabel("Back")
                Spacer(minLength: 4)
                if let notice = notice(controller) {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                }
                Spacer(minLength: 4)
                if controller.state == .streaming { moreMenu(controller) }
                // Room for the chrome toggle handle on the far right.
                Color.clear.frame(width: 34, height: 1)
            }
            .padding(.horizontal, 16)
            .padding(.leading, cornerInset)
            .padding(.top, 8)
            Spacer()
            if controller.state == .streaming, !keyboardVisible, !deckActive {
                if controller.inputUnavailable { controlPrompt } else { bottomBar(controller) }
            }
        }
        .transition(.opacity)
    }

    private func notice(_ controller: ScreenStreamController) -> String? {
        if let error = controller.adaptError { return error }
        if controller.hostStats?.path == "relay" { return "Relayed connection, may lag" }
        return nil
    }

    /// Keyboard, sound, fitting a window and choosing one: within a thumb's reach.
    private func bottomBar(_ controller: ScreenStreamController) -> some View {
        HStack(spacing: 2) {
            barButton(keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard", "Keyboard") {
                keyboardVisible.toggle()
            }
            barButton(controller.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                      controller.soundOn ? "Mute Mac Sound" : "Play Mac Sound") {
                controller.soundOn.toggle()
            }
            barButton(controller.adapted == nil ? "arrow.down.forward.and.arrow.up.backward" : "arrow.up.backward.and.arrow.down.forward",
                      controller.adapted == nil ? "Fit Window to This Screen" : "Show the Whole Desktop") {
                if controller.adapted != nil { controller.endAdapt() } else { controller.adapt(to: windowSize(for: visibleSize)) }
            }
            if loadWindows != nil {
                barButton("macwindow.on.rectangle", "Windows") { showsWindows = true }
            }
            barButton(trackpadMode ? "rectangle.and.hand.point.up.left.fill" : "hand.tap",
                      trackpadMode ? "Trackpad, Switch to Touch" : "Touch, Switch to Trackpad") {
                trackpadMode.toggle()
            }
        }
        .padding(.horizontal, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .padding(.bottom, 10)
    }

    private func barButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(PerlaTheme.textPrimary)
                .frame(width: 48, height: 48)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// View only: the Mac hasn't let Perla click and type. One tap opens the setting on the Mac.
    private var controlPrompt: some View {
        VStack(spacing: 10) {
            Label("View only", systemImage: "eye").font(.headline)
            Text(askedForControl
                 ? "On the Mac, turn on Perla in the Accessibility list, then tap Try Again."
                 : "To click and type on \(machine.name), Perla needs Accessibility on the Mac.")
                .font(.footnote)
                .foregroundStyle(PerlaTheme.textSecondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 10) {
                if let onEnableControl {
                    Button("Open Setting on Mac") {
                        onEnableControl()
                        askedForControl = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                if askedForControl {
                    Button("Try Again") { restartStream() }.buttonStyle(.bordered)
                }
            }
            .tint(PerlaTheme.accent)
        }
        .foregroundStyle(PerlaTheme.textPrimary)
        .padding(18)
        .frame(maxWidth: 360)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    /// Starts the same display again, so a setting changed on the Mac takes effect.
    private func restartStream() {
        guard let current = display else { return }
        controller?.shutdown()
        display = nil
        show(current)
    }

    /// Everything else, in one place.
    private func moreMenu(_ controller: ScreenStreamController) -> some View {
        Menu {
            if knownDisplays.count > 1 {
                Menu("Display", systemImage: "display.2") {
                    ForEach(knownDisplays) { option in
                        Button {
                            show(option)
                        } label: {
                            Label(option.name, systemImage: option.id == display?.id ? "checkmark" : "display")
                        }
                    }
                }
            }
            if !controller.inputUnavailable {
                Toggle(isOn: Binding(get: { deckActive }, set: { deckPreference = $0 })) {
                    Label("Mac Deck", systemImage: "rectangle.split.1x2")
                }
            }
            Toggle(isOn: $fillScreen) { Label("Fill Screen", systemImage: "arrow.up.left.and.arrow.down.right") }
            Menu("Quality", systemImage: "slider.horizontal.3") {
                Picker("Fitted window size", selection: $adaptDensity) {
                    Text("Sharp (match pixels)").tag(0.0)
                    Text("Largest text").tag(1.0)
                    Text("Larger text").tag(1.25)
                    Text("Standard").tag(1.5)
                    Text("Smaller text").tag(1.75)
                    Text("Most content").tag(2.0)
                }
                .pickerStyle(.menu)
                Picker("Frame rate", selection: Binding(
                    get: { controller.fpsCap ?? 0 },
                    set: { controller.fpsCap = $0 == 0 ? nil : $0 }
                )) {
                    Text("Auto (up to 120)").tag(0)
                    Text("60 fps").tag(60)
                    Text("30 fps").tag(30)
                }
                .pickerStyle(.menu)
                Picker("Resolution", selection: Binding(
                    get: { controller.resolutionCap ?? 0 },
                    set: { controller.resolutionCap = $0 == 0 ? nil : $0 }
                )) {
                    Text("Auto (native)").tag(0)
                    Text("1440p").tag(2560)
                    Text("1080p").tag(1920)
                }
                .pickerStyle(.menu)
                Picker("Motion", selection: Binding(
                    get: { controller.pacing },
                    set: { controller.pacing = $0 }
                )) {
                    Text("Auto").tag(FramePacer.Preference.auto)
                    Text("Lowest latency").tag(FramePacer.Preference.lowestLatency)
                    Text("Smoothest").tag(FramePacer.Preference.smoothest)
                }
                .pickerStyle(.menu)
            }
            Toggle(isOn: Binding(get: { hudVisible }, set: { on in withAnimation(.easeInOut(duration: 0.2)) { hudVisible = on } })) {
                Label("Connection Stats", systemImage: "gauge.with.needle")
            }
            if hardwareKeyboard {
                Toggle(isOn: $keyRowWithKeyboard) { Label("Shortcut Keys", systemImage: "command") }
            }
            Divider()
            Button("Stop Streaming", systemImage: "stop.fill", role: .destructive) { onLeave() }
        } label: {
            Image(systemName: "ellipsis")
                .font(.body.weight(.semibold))
                .foregroundStyle(PerlaTheme.textPrimary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("More")
    }

    /// Explicit quality ceilings — Auto lets the adaptive ladder run the
    /// full range; a cap holds it at/below that rung. Selections persist.
    private func qualityMenu(_ controller: ScreenStreamController) -> some View {
        Menu {
            // Aspect-fill: no letterbox, edges crop (pinch exits).
            Toggle("Fill screen", isOn: $fillScreen)
            Picker("Adapted window size", selection: $adaptDensity) {
                Text("Sharp (match pixels)").tag(0.0)
                Text("Largest text").tag(1.0)
                Text("Larger text").tag(1.25)
                Text("Standard").tag(1.5)
                Text("Smaller text").tag(1.75)
                Text("Most content").tag(2.0)
            }
            .pickerStyle(.menu)
            Picker("Touch", selection: $trackpadMode) {
                Label("Tap where you touch", systemImage: "hand.tap").tag(false)
                Label("Trackpad", systemImage: "rectangle.and.hand.point.up.left").tag(true)
            }
            Divider()
            Picker("Frame rate", selection: Binding(
                get: { controller.fpsCap ?? 0 },
                set: { controller.fpsCap = $0 == 0 ? nil : $0 }
            )) {
                Text("Auto (up to 120)").tag(0)
                Text("60 fps").tag(60)
                Text("30 fps").tag(30)
            }
            Picker("Resolution", selection: Binding(
                get: { controller.resolutionCap ?? 0 },
                set: { controller.resolutionCap = $0 == 0 ? nil : $0 }
            )) {
                Text("Auto (native)").tag(0)
                Text("1440p").tag(2560)
                Text("1080p").tag(1920)
            }
            // Client-only, unlike the caps above: no reconnect, applies live.
            Picker("Motion", selection: Binding(
                get: { controller.pacing },
                set: { controller.pacing = $0 }
            )) {
                Text("Auto").tag(FramePacer.Preference.auto)
                Text("Lowest latency").tag(FramePacer.Preference.lowestLatency)
                Text("Smoothest").tag(FramePacer.Preference.smoothest)
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.body.weight(.semibold))
                .foregroundStyle(PerlaTheme.textPrimary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }

    /// Switch between the Mac's displays (built-in, external monitors).
    private var displayMenu: some View {
        Menu {
            ForEach(knownDisplays) { option in
                Button {
                    show(option)
                } label: {
                    Label {
                        Text(option.name)
                        Text("\(option.pixelWidth)×\(option.pixelHeight)\(option.isMain ? " · main" : "")")
                    } icon: {
                        Image(systemName: option.id == display?.id ? "checkmark" : "display")
                    }
                }
            }
        } label: {
            Image(systemName: "display.2")
                .font(.body.weight(.semibold))
                .foregroundStyle(PerlaTheme.textPrimary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .accessibilityLabel("Displays, showing \(display?.name ?? "")")
    }

    /// Adapt: the Mac window you last tapped, resized to this screen and
    /// streamed alone. Tapping again goes back to the whole desktop.
    private func adaptButton(_ controller: ScreenStreamController) -> some View {
        Button {
            if controller.adapted != nil {
                controller.endAdapt()
            } else {
                controller.adapt(to: windowSize(for: visibleSize))
            }
        } label: {
            Group {
                if let adapted = controller.adapted {
                    Label(adapted.app ?? "Window", systemImage: "xmark")
                } else {
                    Label("Adapt", systemImage: "arrow.down.forward.and.arrow.up.backward")
                }
            }
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .foregroundStyle(PerlaTheme.textPrimary)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(controller.adapted == nil ? "Adapt window to this screen" : "Show the whole desktop")
    }

    private func circleButton(icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(PerlaTheme.textPrimary)
                .frame(width: 40, height: 40)
                .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

/// How far a top-leading corner control (an iPad window's close and resize buttons) reaches into this
/// view, beyond its safe area. A button drawn there would be under them: a click lands on the window.
private struct CornerInsetReader: UIViewRepresentable {
    let changed: (CGFloat) -> Void

    func makeUIView(context: Context) -> Probe {
        let view = Probe()
        view.isUserInteractionEnabled = false
        view.changed = changed
        return view
    }

    func updateUIView(_ view: Probe, context: Context) { view.changed = changed }

    final class Probe: UIView {
        var changed: ((CGFloat) -> Void)?
        private var last: CGFloat = -1

        override func layoutSubviews() {
            super.layoutSubviews()
            report()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        private func report() {
            guard #available(iOS 26, *) else { return }
            let corner = edgeInsets(for: .safeArea(cornerAdaptation: .horizontal))
            let leading = effectiveUserInterfaceLayoutDirection == .rightToLeft
                ? corner.right - safeAreaInsets.right : corner.left - safeAreaInsets.left
            let inset = max(0, leading.rounded())
            guard inset != last else { return }
            last = inset
            let changed = changed
            DispatchQueue.main.async { changed?(inset) }
        }
    }
}

nonisolated struct DeckLayout: Equatable, Sendable {
    var size: CGSize
    /// The active fold across the view, if any.
    var fold: CGRect?
}

/// The Mac's open windows as a grid; picking one fits it to this screen.
private struct WindowPickerSheet: View {
    let load: () async throws -> [ScreenWindowChoice]
    let onPick: (ScreenWindowChoice) -> Void
    @State private var windows: [ScreenWindowChoice]?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let windows {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(windows) { choice in
                            Button { onPick(choice) } label: { WindowChoiceCard(choice: choice) }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding()
                } else if let error {
                    Text(error).foregroundStyle(.secondary).padding(40)
                } else {
                    ProgressView().padding(60)
                }
            }
            .navigationTitle("Windows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
            }
            .task {
                do { windows = try await load() } catch { self.error = error.localizedDescription }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Preview, icon and title of one Mac window.
public struct WindowChoiceCard: View {
    let choice: ScreenWindowChoice

    public init(choice: ScreenWindowChoice) { self.choice = choice }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Group {
                if let data = choice.thumbnail, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "macwindow").font(.largeTitle).foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 100, maxHeight: 100)
            .background(Color.black.opacity(0.06), in: .rect(cornerRadius: 8))
            .clipShape(.rect(cornerRadius: 8))
            HStack(spacing: 6) {
                if let data = choice.icon, let icon = UIImage(data: data) {
                    Image(uiImage: icon).resizable().frame(width: 18, height: 18)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.app).font(.caption.weight(.semibold)).lineLimit(1)
                    // Always two lines, so every card is the same height.
                    Text(choice.title ?? " ").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(8)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
#endif
