import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel

    private let panelRadius: CGFloat = 18
    private let controlRadius: CGFloat = 10

    var body: some View {
        VStack(spacing: 18) {
            header
            preview
            controls
            statusBar
        }
        .padding(24)
        .frame(minWidth: 620, idealWidth: 700, maxWidth: 760)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.accentColor.gradient)
                Image(systemName: "photo.stack.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text("Gifme")
                    .font(.title2.weight(.semibold))
                Text("Hold or double-tap to record.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                Text(statusLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(.quaternary.opacity(0.65), in: Capsule())
        }
    }

    private var preview: some View {
        ZStack {
            Color.black.opacity(0.9)

            if model.cameraAuthorization == .authorized && !model.cameras.isEmpty {
                CameraPreview(session: model.cameraCapture.session)
                    .opacity(model.cameraIsReady ? 1 : 0.35)
            }

            if model.cameraAuthorization != .authorized {
                permissionPlaceholder
            } else if model.cameras.isEmpty {
                emptyCameraPlaceholder
            } else if !model.cameraIsReady {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
            } else if !model.isRecording {
                VStack(spacing: 8) {
                    Image(systemName: "video.slash.fill")
                        .font(.system(size: 24, weight: .medium))
                    Text("Camera is off until you record")
                        .font(.callout.weight(.medium))
                }
                .foregroundStyle(.white.opacity(0.82))
            }

            if model.isRecording {
                VStack {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(.red)
                            .frame(width: 9, height: 9)
                        Text("REC")
                            .font(.caption.weight(.bold))
                        recordingDuration
                            .font(.caption.monospacedDigit())
                        Spacer()
                    }
                    .foregroundStyle(.white)
                    .padding(12)

                    Spacer()
                }
            }
        }
        .aspectRatio(16 / 9, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
                .stroke(model.isRecording ? Color.red : Color.white.opacity(0.12), lineWidth: model.isRecording ? 3 : 1)
        }
        .shadow(color: .black.opacity(0.14), radius: 18, y: 8)
        .animation(.easeOut(duration: 0.16), value: model.isRecording)
    }

    private var permissionPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill")
                .font(.system(size: 28))
                .foregroundStyle(.white.opacity(0.9))
            Text(model.cameraAccessDenied ? "Camera access is off" : "Camera access is required")
                .font(.headline)
                .foregroundStyle(.white)
            Button(model.cameraAccessDenied ? "Open Camera Settings" : "Allow Camera") {
                model.requestCameraAccess()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private var emptyCameraPlaceholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "video.slash.fill")
                .font(.system(size: 28))
                .foregroundStyle(.white.opacity(0.9))
            Text("No camera found")
                .font(.headline)
                .foregroundStyle(.white)
            Button("Refresh Cameras") {
                model.refreshCameras()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
    }

    private var recordingDuration: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { context in
            let duration = context.date.timeIntervalSince(model.recordingStartedAt ?? context.date)
            Text(duration.formatted(.number.precision(.fractionLength(1))) + "s")
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            controlRow(
                icon: "video.fill",
                title: "Camera",
                detail: "Source used for every GIF"
            ) {
                HStack(spacing: 8) {
                    Picker("Camera", selection: Binding(
                        get: { model.selectedCameraID },
                        set: { model.selectCamera($0) }
                    )) {
                        if model.cameras.isEmpty {
                            Text("No cameras").tag(model.selectedCameraID)
                        } else {
                            ForEach(model.cameras) { camera in
                                Text(camera.name).tag(camera.id)
                            }
                        }
                    }
                    .labelsHidden()
                    .frame(width: 230)
                    .disabled(model.controlsAreDisabled || model.cameras.isEmpty)

                    Button {
                        model.refreshCameras()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.bordered)
                    .help("Refresh cameras")
                    .disabled(model.controlsAreDisabled)
                }
            }

            Divider()
                .padding(.leading, 52)

            controlRow(
                icon: "keyboard.fill",
                title: "Shortcut",
                detail: model.isLearningHotkey
                    ? "Press a key · Esc cancels"
                    : "Hold for push-to-record · Double-tap for hands-free"
            ) {
                Button {
                    model.beginLearningHotkey()
                } label: {
                    Text(model.isLearningHotkey ? "Listening…" : (model.hotkey?.displayName ?? "Set shortcut"))
                        .font(.body.weight(.medium).monospaced())
                        .frame(minWidth: 108)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.controlsAreDisabled)
            }

            if model.hotkey != nil && !model.hasInputAccess {
                Divider()
                    .padding(.leading, 52)

                HStack(spacing: 12) {
                    Image(systemName: "lock.open.fill")
                        .frame(width: 28)
                        .foregroundStyle(.orange)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Enable Input Monitoring")
                            .font(.body.weight(.medium))
                        Text("macOS requires this for a global press-and-release shortcut.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Button("Enable") {
                        model.requestInputAccess()
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        model.openInputSettings()
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .help("Open Input Monitoring settings")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
        .background(.background.opacity(0.75), in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        }
    }

    private func controlRow<Accessory: View>(
        icon: String,
        title: String,
        detail: String,
        @ViewBuilder accessory: () -> Accessory
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body.weight(.medium))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
            accessory()
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 68)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(statusColor.opacity(0.13))
                Image(systemName: statusSymbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(statusColor)
                    .symbolEffect(.pulse, isActive: model.isRecording || model.isEncoding)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.statusTitle)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(model.statusDetail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if model.lastGIFData != nil && !model.controlsAreDisabled {
                Button("Copy Again") {
                    model.copyLastGIFAgain()
                }
                .buttonStyle(.bordered)
            } else {
                Text("\(Int(CameraCapture.captureFrameRate)) fps · \(Int(CameraCapture.speedMultiplier))× speed · loops")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: panelRadius, style: .continuous))
    }

    private var statusLabel: String {
        if model.isRecording { return "Recording" }
        if model.isEncoding { return "Encoding" }
        if model.isEditing { return "Editing" }
        if case .copied = model.activity { return "Copied" }
        if case .failed = model.activity { return "Needs attention" }
        return model.cameraIsReady && model.hotkey != nil && model.hasInputAccess ? "Ready" : "Setup"
    }

    private var statusSymbol: String {
        switch model.activity {
        case .recording: return "record.circle.fill"
        case .encoding: return "wand.and.stars"
        case .editing: return "sparkles"
        case .copied: return "checkmark"
        case .failed: return "exclamationmark"
        case .idle: return model.cameraIsReady && model.hotkey != nil && model.hasInputAccess ? "checkmark" : "slider.horizontal.3"
        }
    }

    private var statusColor: Color {
        switch model.activity {
        case .recording: return .red
        case .encoding: return .blue
        case .editing: return .purple
        case .copied: return .green
        case .failed: return .orange
        case .idle: return model.cameraIsReady && model.hotkey != nil && model.hasInputAccess ? .green : .secondary
        }
    }
}
