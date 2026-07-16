import AppKit
import ImageIO
import SwiftUI

struct EditedGIF {
    let data: Data
    let frameCount: Int
    let duration: TimeInterval
}

enum GIFEditingError: LocalizedError {
    case codexNotInstalled
    case couldNotStartCodex(String)
    case codexFailed(String)
    case missingOutput
    case invalidOutput

    var errorDescription: String? {
        switch self {
        case .codexNotInstalled:
            return "Codex is not installed. Install the Codex CLI and sign in, then try again."
        case let .couldNotStartCodex(message):
            return "Gifme could not start Codex: \(message)"
        case let .codexFailed(message):
            return message.isEmpty ? "Codex could not edit this GIF." : "Codex could not edit this GIF: \(message)"
        case .missingOutput:
            return "Codex finished without creating an edited GIF. Try a more specific prompt."
        case .invalidOutput:
            return "Codex created a file, but it was not a valid animated GIF."
        }
    }
}

fileprivate struct GIFEditingSession {
    let id: String?
    let directory: URL
}

final class CodexGIFEditor {
    private let fileManager = FileManager.default

    fileprivate func edit(
        data: Data,
        prompt: String,
        completion: @escaping (Result<(EditedGIF, GIFEditingSession), Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let directory = try makeJobDirectory()
                let inputURL = directory.appendingPathComponent("input.gif")
                try data.write(to: inputURL, options: .atomic)

                let instruction = Self.initialInstruction(userPrompt: prompt)
                let sessionID = try runCodex(
                    arguments: Self.initialArguments(directory: directory, prompt: instruction),
                    directory: directory
                )
                let edited = try loadOutput(from: directory)
                completion(.success((edited, GIFEditingSession(id: sessionID, directory: directory))))
            } catch {
                completion(.failure(error))
            }
        }
    }

    fileprivate func followUp(
        data: Data,
        prompt: String,
        session: GIFEditingSession,
        completion: @escaping (Result<(EditedGIF, GIFEditingSession), Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                let previousURL = session.directory.appendingPathComponent("previous.gif")
                let outputURL = session.directory.appendingPathComponent("output.gif")
                try? fileManager.removeItem(at: previousURL)
                try? fileManager.removeItem(at: outputURL)
                try data.write(to: previousURL, options: .atomic)

                let instruction = Self.followUpInstruction(userPrompt: prompt)
                let sessionID: String?
                if let existingID = session.id {
                    sessionID = try runCodex(
                        arguments: Self.resumeArguments(sessionID: existingID, prompt: instruction),
                        directory: session.directory
                    ) ?? existingID
                } else {
                    sessionID = try runCodex(
                        arguments: Self.initialArguments(directory: session.directory, prompt: instruction),
                        directory: session.directory
                    )
                }

                let edited = try loadOutput(from: session.directory)
                completion(.success((edited, GIFEditingSession(id: sessionID, directory: session.directory))))
            } catch {
                completion(.failure(error))
            }
        }
    }

    private func makeJobDirectory() throws -> URL {
        let caches = try fileManager.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = caches
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "dev.vogel.gifme", isDirectory: true)
            .appendingPathComponent("CodexEdits", isDirectory: true)
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func runCodex(arguments: [String], directory: URL) throws -> String? {
        guard let executable = Self.codexExecutable() else {
            throw GIFEditingError.codexNotInstalled
        }

        let logURL = directory.appendingPathComponent("codex-events.jsonl")
        try? fileManager.removeItem(at: logURL)
        fileManager.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer { try? logHandle.close() }

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = logHandle
        process.standardError = logHandle

        var environment = ProcessInfo.processInfo.environment
        let home = fileManager.homeDirectoryForCurrentUser.path
        let extraPaths = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        environment["PATH"] = (extraPaths + [environment["PATH"] ?? ""]).joined(separator: ":")
        process.environment = environment

        do {
            try process.run()
        } catch {
            throw GIFEditingError.couldNotStartCodex(error.localizedDescription)
        }
        process.waitUntilExit()

        let logData = (try? Data(contentsOf: logURL)) ?? Data()
        let logText = String(decoding: logData, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            let lastLine = logText.split(separator: "\n").last.map(String.init) ?? ""
            throw GIFEditingError.codexFailed(lastLine)
        }

        return Self.sessionID(in: logText)
    }

    private func loadOutput(from directory: URL) throws -> EditedGIF {
        let outputURL = directory.appendingPathComponent("output.gif")
        guard fileManager.fileExists(atPath: outputURL.path) else {
            throw GIFEditingError.missingOutput
        }
        let data = try Data(contentsOf: outputURL)
        guard let metadata = Self.metadata(for: data), metadata.frameCount > 1 else {
            throw GIFEditingError.invalidOutput
        }
        return EditedGIF(data: data, frameCount: metadata.frameCount, duration: metadata.duration)
    }

    private static func codexExecutable() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".local/bin/codex"),
            URL(fileURLWithPath: "/opt/homebrew/bin/codex"),
            URL(fileURLWithPath: "/usr/local/bin/codex"),
            URL(fileURLWithPath: "/Applications/Codex.app/Contents/Resources/codex"),
            URL(fileURLWithPath: "/Applications/ChatGPT.app/Contents/Resources/codex"),
            home.appendingPathComponent(".codex/plugins/.plugin-appserver/codex")
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func initialArguments(directory: URL, prompt: String) -> [String] {
        [
            "exec",
            "--skip-git-repo-check",
            "--cd", directory.path,
            "--model", "gpt-5.6-sol",
            "--config", "model_reasoning_effort=\"low\"",
            "--config", "service_tier=\"fast\"",
            "--config", "approval_policy=\"never\"",
            "--sandbox", "workspace-write",
            "--json",
            "--output-last-message", directory.appendingPathComponent("codex-response.txt").path,
            prompt
        ]
    }

    private static func resumeArguments(sessionID: String, prompt: String) -> [String] {
        [
            "exec", "resume",
            "--skip-git-repo-check",
            "--model", "gpt-5.6-sol",
            "--config", "model_reasoning_effort=\"low\"",
            "--config", "service_tier=\"fast\"",
            "--config", "approval_policy=\"never\"",
            "--json",
            "--output-last-message", "codex-response.txt",
            sessionID,
            prompt
        ]
    }

    private static func initialInstruction(userPrompt: String) -> String {
        """
        Edit the animated GIF at input.gif according to this request:

        \(userPrompt)

        This is an open-ended visual-effects task, not a preset filter. Inspect the GIF and use whatever local media, vision, drawing, or image-generation tools are useful. For effects involving a person, face, head, hand, or other moving subject, track the subject across frames so the effect follows it. Preserve animation timing, dimensions, and seamless looping unless the request specifically calls for a change.

        You must finish by writing the edited, animated, looping GIF to output.gif in the current directory. Do not only explain the method. Work only inside the current job directory and do not modify the Gifme app or unrelated user files.
        """
    }

    private static func followUpInstruction(userPrompt: String) -> String {
        """
        Revise the current edited GIF using this feedback:

        \(userPrompt)

        The current edited GIF is previous.gif. Inspect it and apply the requested revision. You must finish by writing a valid animated, looping GIF to output.gif in the current directory. Preserve animation timing and dimensions unless the feedback requests otherwise. Do not only describe the revision, and do not modify files outside this job directory.
        """
    }

    private static func sessionID(in log: String) -> String? {
        for line in log.split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["type"] as? String == "thread.started",
                  let id = object["thread_id"] as? String else {
                continue
            }
            return id
        }
        return nil
    }

    private static func metadata(for data: Data) -> (frameCount: Int, duration: TimeInterval)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "com.compuserve.gif" else {
            return nil
        }
        let frameCount = CGImageSourceGetCount(source)
        var duration: TimeInterval = 0
        for index in 0..<frameCount {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] else {
                continue
            }
            duration += gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                ?? gif[kCGImagePropertyGIFDelayTime] as? Double
                ?? 0.1
        }
        return (frameCount, duration)
    }
}

@MainActor
final class GIFEditorPanelController: NSObject, ObservableObject, NSWindowDelegate {
    enum Stage {
        case prompt
        case processing
        case preview(EditedGIF, pinned: Bool)
        case failed(String)
    }

    @Published fileprivate var stage: Stage = .prompt
    @Published fileprivate var prompt = ""

    private let editor = CodexGIFEditor()
    private let onEditedGIF: (EditedGIF) -> Void
    private let onProcessingChanged: (Bool) -> Void
    private let onInputCaptureChanged: (Bool) -> Void
    private let onFailure: (String) -> Void
    private var sourceData: Data?
    private var session: GIFEditingSession?
    private var dismissalGeneration = 0

    private lazy var panel: NSPanel = {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 150),
            styleMask: [.titled, .closable, .utilityWindow, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "Edit GIF"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: GIFEditorPanelView(model: self))
        return panel
    }()

    init(
        onEditedGIF: @escaping (EditedGIF) -> Void,
        onProcessingChanged: @escaping (Bool) -> Void,
        onInputCaptureChanged: @escaping (Bool) -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        self.onEditedGIF = onEditedGIF
        self.onProcessingChanged = onProcessingChanged
        self.onInputCaptureChanged = onInputCaptureChanged
        self.onFailure = onFailure
        super.init()
    }

    func presentPrompt(sourceData: Data) {
        self.sourceData = sourceData
        session = nil
        prompt = ""
        stage = .prompt
        onInputCaptureChanged(true)
        showPanel(size: NSSize(width: 430, height: 150), activate: true)
    }

    fileprivate func submitPrompt() {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty, let sourceData else { return }

        stage = .processing
        panel.orderOut(nil)
        onInputCaptureChanged(false)
        onProcessingChanged(true)

        editor.edit(data: sourceData, prompt: request) { [weak self] result in
            DispatchQueue.main.async {
                self?.handle(result)
            }
        }
    }

    fileprivate func pinPreview() {
        guard case let .preview(gif, pinned) = stage, !pinned else { return }
        dismissalGeneration += 1
        stage = .preview(gif, pinned: true)
        prompt = ""
        onInputCaptureChanged(true)
        showPanel(size: NSSize(width: 390, height: 390), activate: true)
    }

    fileprivate func submitFeedback() {
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty,
              case let .preview(gif, pinned: true) = stage,
              let session else {
            return
        }

        stage = .processing
        panel.orderOut(nil)
        onInputCaptureChanged(false)
        onProcessingChanged(true)

        editor.followUp(data: gif.data, prompt: request, session: session) { [weak self] result in
            DispatchQueue.main.async {
                self?.handle(result)
            }
        }
    }

    fileprivate func dismiss() {
        dismissalGeneration += 1
        panel.orderOut(nil)
        onInputCaptureChanged(false)
    }

    func windowWillClose(_ notification: Notification) {
        onInputCaptureChanged(false)
    }

    private func handle(_ result: Result<(EditedGIF, GIFEditingSession), Error>) {
        onProcessingChanged(false)
        switch result {
        case let .success((gif, session)):
            sourceData = gif.data
            self.session = session
            onEditedGIF(gif)
            stage = .preview(gif, pinned: false)
            showPanel(size: NSSize(width: 330, height: 280), activate: false)
            scheduleDismissal()
        case let .failure(error):
            let message = error.localizedDescription
            onFailure(message)
            stage = .failed(message)
            showPanel(size: NSSize(width: 390, height: 150), activate: false)
            scheduleDismissal(after: 6)
        }
    }

    private func showPanel(size: NSSize, activate: Bool) {
        var frame = panel.frame
        frame.size = size
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        frame.origin = NSPoint(
            x: screenFrame.maxX - size.width - 20,
            y: screenFrame.maxY - size.height - 20
        )
        panel.setFrame(frame, display: true, animate: panel.isVisible)
        if activate {
            NSApplication.shared.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    private func scheduleDismissal(after seconds: TimeInterval = 4) {
        dismissalGeneration += 1
        let generation = dismissalGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.dismissalGeneration == generation else { return }
            if case let .preview(_, pinned) = self.stage, pinned { return }
            self.panel.orderOut(nil)
        }
    }
}

private struct GIFEditorPanelView: View {
    @ObservedObject var model: GIFEditorPanelController
    @FocusState private var promptIsFocused: Bool

    var body: some View {
        Group {
            switch model.stage {
            case .prompt:
                promptView
            case .processing:
                EmptyView()
            case let .preview(gif, pinned):
                previewView(gif: gif, pinned: pinned)
            case let .failed(message):
                failureView(message)
            }
        }
        .padding(16)
        .background(.regularMaterial)
    }

    private var promptView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Add any effect", systemImage: "wand.and.stars")
                    .font(.headline)
                Spacer()
                Button(action: model.dismiss) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            TextField("Describe the effect…", text: $model.prompt, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...3)
                .focused($promptIsFocused)
                .onSubmit(model.submitPrompt)
        }
        .onAppear {
            DispatchQueue.main.async { promptIsFocused = true }
        }
    }

    private func previewView(gif: EditedGIF, pinned: Bool) -> some View {
        VStack(spacing: 12) {
            AnimatedGIFView(data: gif.data)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("GIF edited, copied to clipboard.")
                    .font(.callout.weight(.medium))
                Spacer()
            }

            if pinned {
                HStack(spacing: 8) {
                    TextField("What should Codex change?", text: $model.prompt)
                        .textFieldStyle(.roundedBorder)
                        .focused($promptIsFocused)
                        .onSubmit(model.submitFeedback)
                    Button("Send", action: model.submitFeedback)
                        .buttonStyle(.borderedProminent)
                        .disabled(model.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .onAppear {
                    DispatchQueue.main.async { promptIsFocused = true }
                }
            } else {
                Text("Click to keep open and give feedback")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if !pinned { model.pinPreview() }
        }
    }

    private func failureView(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("GIF edit failed")
                    .font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }
}

private struct AnimatedGIFView: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> NSImageView {
        let view = NSImageView()
        view.imageScaling = .scaleProportionallyUpOrDown
        view.imageAlignment = .alignCenter
        view.animates = true
        return view
    }

    func updateNSView(_ view: NSImageView, context: Context) {
        view.image = NSImage(data: data)
        view.animates = true
    }
}
