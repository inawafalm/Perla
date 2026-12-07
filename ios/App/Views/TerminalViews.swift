import PerlaKit
import SwiftTerm
import SwiftUI

struct TerminalScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: TerminalSession
    @State private var confirmClose = false
    @State private var controlsVisible = false

    var body: some View {
        TerminalHost(session: session)
            // Every edge, with the system bars hidden too; only the keyboard
            // still pushes the terminal up.
            .ignoresSafeArea(.container, edges: .all)
            .background(Theme.terminalBackground.ignoresSafeArea())
            .overlay {
                if session.ended {
                    ContentUnavailableView("Terminal closed", systemImage: "moon.zzz",
                                           description: Text("The process on your Mac has exited."))
                        .background(.background)
                }
            }
            .overlay {
                controls
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    .ignoresSafeArea(.container, edges: .all)
            }
            .navigationTitle(session.title)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .statusBarHidden(true)
            .persistentSystemOverlays(.hidden)
            .confirmationDialog("Close \(session.title)?", isPresented: $confirmClose, titleVisibility: .visible) {
                Button("Close on Mac", role: .destructive) {
                    Task { await model.killTerminal(session.name) }
                    dismiss()
                }
            } message: {
                Text("Whatever is running in this terminal on your Mac will stop.")
            }
            .task(id: model.state) {
                if model.state == .connected, !session.isAttached { await session.attach() }
            }
    }

    /// The only thing on top of the terminal: a small handle at the edge that
    /// opens Back, Keyboard and the options.
    private var controls: some View {
        VStack(spacing: 8) {
            if controlsVisible {
                Button("Back", systemImage: "chevron.backward") { dismiss() }
                    .modifier(TerminalControl())
                Button("Keyboard", systemImage: "keyboard") { session.toggleKeyboard() }
                    .modifier(TerminalControl())
                Menu {
                    Section(session.title) {}
                    Section("Text size") {
                        Button("Larger", systemImage: "plus.magnifyingglass") { session.fontSize += 1 }
                        Button("Smaller", systemImage: "minus.magnifyingglass") {
                            session.fontSize = max(8, session.fontSize - 1)
                        }
                    }
                    Button("Leave running", systemImage: "arrow.uturn.backward") {
                        model.closeTerminal(session.name)
                        dismiss()
                    }
                    Button("Close on Mac", systemImage: "xmark", role: .destructive) { confirmClose = true }
                } label: {
                    Label("Terminal Options", systemImage: "ellipsis")
                }
                .modifier(TerminalControl())
            }
            Button(controlsVisible ? "Hide Controls" : "Show Controls",
                   systemImage: controlsVisible ? "chevron.right" : "chevron.left") {
                controlsVisible.toggle()
            }
            .modifier(TerminalControl())
            .opacity(controlsVisible ? 1 : 0.55)
        }
    }
}

private struct TerminalControl: ViewModifier {
    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            // The terminal behind is light or dark with the system, so the
            // glyph has to follow it.
            .foregroundStyle(.primary)
    }
}

/// Hosts the session-owned SwiftTerm view, and keeps its colors the same as the
/// Sessions terminal: they follow light and dark, and text a program colored for
/// the other brightness is adjusted until it stays readable.
struct TerminalHost: UIViewRepresentable {
    let session: TerminalSession
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    final class Coordinator {
        var appliedScheme: ColorScheme?
        var appliedContrast: ColorSchemeContrast?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> TerminalView {
        session.view.removeFromSuperview()
        applyAppearance(to: session.view, context: context)
        return session.view
    }

    func updateUIView(_ view: TerminalView, context: Context) {
        applyAppearance(to: view, context: context)
    }

    /// Setting colors redraws the whole screen, so only do it when they change.
    private func applyAppearance(to view: TerminalView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.appliedScheme != colorScheme || coordinator.appliedContrast != contrast else { return }
        coordinator.appliedScheme = colorScheme
        coordinator.appliedContrast = contrast

        let environment = context.environment
        func native(_ color: SwiftUI.Color) -> UIColor { UIColor(cgColor: color.resolve(in: environment).cgColor) }
        view.nativeForegroundColor = native(Theme.ink)
        view.nativeBackgroundColor = native(Theme.terminalBackground)
        view.caretColor = native(Theme.accent)
        view.minimumContrastRatio = contrast == .increased ? 7 : 4.5
    }
}
