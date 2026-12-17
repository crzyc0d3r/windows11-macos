import SwiftUI
import Win11ShellCore

/// The recording controls share the taskbar's nonactivating panel. Capturing
/// never needs to make the editor key or leave a floating window over an app.
@MainActor
@Observable
final class SnippingTray {
    enum Status {
        case idle
        case recording(Date)
        case result(message: String, canEdit: Bool)
    }

    private(set) var status = Status.idle
    @ObservationIgnored private weak var tool: SnippingToolController?
    @ObservationIgnored private var dismissal: Task<Void, Never>?
    var isSelecting: Bool { tool?.isSelecting == true }

    var isVisible: Bool {
        if case .idle = status { return false }
        return true
    }

    func connect(_ tool: SnippingToolController) {
        self.tool = tool
        tool.onRecordingChanged = { [weak self] recording in
            self?.dismissal?.cancel()
            self?.status = recording ? .recording(Date()) : .idle
        }
        tool.onResult = { [weak self] message, canEdit in
            guard let self else { return }
            dismissal?.cancel()
            status = .result(message: message, canEdit: canEdit)
            dismissal = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(7)) } catch { return }
                self?.status = .idle
            }
        }
    }

    func stop() { tool?.stopFromTaskbar() }
    func discard() { tool?.discardFromTaskbar() }
    func showResult() {
        guard case .result(_, let canEdit) = status else { return }
        dismissal?.cancel()
        status = .idle
        if canEdit { tool?.openEditorOrCapture() }
    }
}

struct SnippingTrayButton: View {
    let tray: SnippingTray

    var body: some View {
        Group {
            switch tray.status {
            case .idle:
                EmptyView()
            case .recording(let start):
                Button(action: tray.stop) {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.circle.fill")
                            .foregroundStyle(.red)
                            .font(.system(size: 18))
                        TimelineView(.periodic(from: start, by: 1)) { context in
                            Text(SnippingGeometry.formatRecordingDuration(context.date.timeIntervalSince(start)))
                                .monospacedDigit()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Stop and save recording")
                .help("Stop and save recording (Win+Shift+S)")
                .contextMenu {
                    Button("Stop and save", action: tray.stop)
                    Button("Discard recording", role: .destructive, action: tray.discard)
                }
            case .result(let message, let canEdit):
                Button(action: tray.showResult) {
                    Label(canEdit ? "Edit capture" : message, systemImage: canEdit ? "scissors" : "info.circle")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(canEdit ? "\(message). Edit capture" : message)
                .help(message)
            }
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .medium))
        .frame(width: TaskbarLayout.snipWidth - 4, height: 32)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }
}
