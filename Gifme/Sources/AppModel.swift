import AppKit
import AVFoundation
import CoreGraphics

enum AppActivity: Equatable {
    case idle
    case recording
    case encoding
    case editing
    case copied(bytes: Int, frames: Int, duration: TimeInterval)
    case failed(String)
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var cameras: [CameraOption] = []
    @Published private(set) var selectedCameraID = ""
    @Published private(set) var hotkey: Hotkey?
    @Published private(set) var isLearningHotkey = false
    @Published private(set) var isWaitingForSecondTap = false
    @Published private(set) var showInDock = true
    @Published private(set) var cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
    @Published private(set) var hasInputAccess = CGPreflightListenEventAccess()
    @Published private(set) var cameraIsReady = false
    @Published private(set) var activity: AppActivity = .idle
    @Published private(set) var recordingStartedAt: Date?
    @Published private(set) var lastGIFData: Data?
    @Published private(set) var editWindowExpiresAt: Date?

    let cameraCapture = CameraCapture()

    private let hotkeyMonitor = HotkeyMonitor()
    private let defaults = UserDefaults.standard
    private var localKeyMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var hasStarted = false
    private var lastGIFFrameCount = 0
    private var lastGIFDuration: TimeInterval = 0
    private var currentPressStartedAt: TimeInterval?
    private var pendingTapStartedAt: TimeInterval?
    private var tapSequence = 0
    private var isLatchedRecording = false
    private var handledInitialWindow = false

    private lazy var gifEditorPanel = GIFEditorPanelController(
        onEditedGIF: { [weak self] gif in
            self?.acceptEditedGIF(gif)
        },
        onProcessingChanged: { [weak self] isProcessing in
            guard let self else { return }
            if isProcessing {
                self.activity = .editing
            }
        },
        onInputCaptureChanged: { [weak self] isCapturingInput in
            self?.hotkeyMonitor.isPaused = isCapturingInput
        },
        onFailure: { [weak self] message in
            self?.activity = .failed(message)
        }
    )

    private static let holdThreshold: TimeInterval = 0.2
    private static let editWindowDuration: TimeInterval = 10

    private enum DefaultsKey {
        static let cameraID = "selectedCameraID"
        static let hotkey = "hotkey"
        static let showInDock = "showInDock"
    }

    init() {
        selectedCameraID = defaults.string(forKey: DefaultsKey.cameraID) ?? ""
        if let data = defaults.data(forKey: DefaultsKey.hotkey) {
            hotkey = try? JSONDecoder().decode(Hotkey.self, from: data)
        }
        if defaults.object(forKey: DefaultsKey.showInDock) != nil {
            showInDock = defaults.bool(forKey: DefaultsKey.showInDock)
        }

        NSApplication.shared.setActivationPolicy(showInDock ? .regular : .accessory)

        hotkeyMonitor.hotkey = hotkey
        hotkeyMonitor.onKeyDown = { [weak self] in
            self?.shortcutPressed()
        }
        hotkeyMonitor.onKeyUp = { [weak self] in
            self?.shortcutReleased()
        }
        hotkeyMonitor.onEditRequested = { [weak self] in
            self?.requestEditLastGIF() ?? false
        }

        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPermissions()
            }
        })
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshCameras()
            }
        })
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshCameras()
            }
        })
    }

    var isRecording: Bool {
        activity == .recording
    }

    var isEncoding: Bool {
        activity == .encoding
    }

    var isEditing: Bool {
        activity == .editing
    }

    var controlsAreDisabled: Bool {
        isRecording || isEncoding || isEditing
    }

    var cameraAccessDenied: Bool {
        cameraAuthorization == .denied || cameraAuthorization == .restricted
    }

    var statusTitle: String {
        switch activity {
        case .recording:
            return isWaitingForSecondTap ? "Tap again for hands-free" : "Recording"
        case .encoding:
            return "Finishing GIF"
        case .editing:
            return "Codex is editing GIF"
        case .copied:
            return "Copied to clipboard"
        case let .failed(message):
            return message
        case .idle:
            if cameraAuthorization != .authorized { return "Camera access needed" }
            if cameras.isEmpty { return "No camera found" }
            if !cameraIsReady { return "Starting camera" }
            if hotkey == nil { return "Set a shortcut" }
            if !hasInputAccess { return "Input Monitoring needed" }
            if isWaitingForSecondTap { return "Tap again to start" }
            return "Ready"
        }
    }

    var statusDetail: String {
        switch activity {
        case .recording:
            if isLatchedRecording {
                return "Tap \(hotkey?.displayName ?? "the shortcut") once to finish"
            }
            if isWaitingForSecondTap {
                return "Tap \(hotkey?.displayName ?? "the shortcut") again to keep recording"
            }
            return "Release \(hotkey?.displayName ?? "the shortcut") to finish"
        case .encoding:
            return "Encoding the last frame and updating the clipboard"
        case .editing:
            return "GPT-5.6 Sol · low reasoning · Fast Mode"
        case let .copied(bytes, frames, duration):
            let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
            let detail = "\(frames) frames · \(duration.formatted(.number.precision(.fractionLength(1))))s · \(size)"
            return editWindowExpiresAt == nil ? detail : "\(detail) · press + to edit"
        case .failed:
            return "Check the controls above, then try again"
        case .idle:
            if cameraAuthorization != .authorized {
                return "Allow Gifme to use the camera you select"
            }
            if cameras.isEmpty {
                return "Connect a camera, then refresh the list"
            }
            if !cameraIsReady {
                return "Preparing \(selectedCameraName)"
            }
            if hotkey == nil {
                return "Choose a key you do not normally type"
            }
            if !hasInputAccess {
                return "Required for \(hotkey?.displayName ?? "the shortcut") to work in other apps"
            }
            if isWaitingForSecondTap {
                return "Press \(hotkey?.displayName ?? "the shortcut") once more"
            }
            return "Hold or double-tap \(hotkey?.displayName ?? "the shortcut") to record"
        }
    }

    var selectedCameraName: String {
        cameras.first(where: { $0.id == selectedCameraID })?.name ?? "camera"
    }

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        refreshCameras()
        refreshPermissions()

        if cameraAuthorization == .notDetermined {
            requestCameraAccess()
        }
    }

    func refreshCameras() {
        cameras = CameraCapture.availableCameras()

        if !cameras.contains(where: { $0.id == selectedCameraID }) {
            selectedCameraID = cameras.first?.id ?? ""
            if !selectedCameraID.isEmpty {
                defaults.set(selectedCameraID, forKey: DefaultsKey.cameraID)
            }
        }

        cameraIsReady = cameraAuthorization == .authorized && !selectedCameraID.isEmpty
    }

    func selectCamera(_ cameraID: String) {
        guard cameraID != selectedCameraID, !controlsAreDisabled else { return }
        selectedCameraID = cameraID
        defaults.set(cameraID, forKey: DefaultsKey.cameraID)
        activity = .idle
        cameraIsReady = cameraAuthorization == .authorized
        cameraCapture.stopSession()
    }

    func setShowInDock(_ isVisible: Bool) {
        guard isVisible != showInDock else { return }
        showInDock = isVisible
        defaults.set(isVisible, forKey: DefaultsKey.showInDock)
        NSApplication.shared.setActivationPolicy(isVisible ? .regular : .accessory)

        if isVisible {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    }

    func shouldDismissInitialWindow() -> Bool {
        guard !handledInitialWindow else { return false }
        handledInitialWindow = true
        return !showInDock
    }

    func prepareToOpenWindow() {
        handledInitialWindow = true
    }

    func requestCameraAccess() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            refreshPermissions()
            refreshCameras()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshPermissions()
                }
            }
        case .denied, .restricted:
            openCameraSettings()
        @unknown default:
            break
        }
    }

    func beginLearningHotkey() {
        guard !controlsAreDisabled, !isLearningHotkey else { return }

        resetShortcutGesture()
        isLearningHotkey = true
        hotkeyMonitor.isPaused = true
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            guard !event.isARepeat else { return nil }

            if event.keyCode == 53 {
                self.cancelLearningHotkey()
                return nil
            }

            self.setHotkey(Hotkey(event: event))
            return nil
        }
    }

    func cancelLearningHotkey() {
        removeLocalKeyMonitor()
        isLearningHotkey = false
        hotkeyMonitor.isPaused = false
    }

    func requestInputAccess() {
        _ = CGRequestListenEventAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.refreshPermissions()
        }
    }

    func openCameraSettings() {
        openSystemSettings(anchor: "Privacy_Camera")
    }

    func openInputSettings() {
        openSystemSettings(anchor: "Privacy_ListenEvent")
    }

    func copyLastGIFAgain() {
        guard let lastGIFData else { return }
        do {
            try copyToPasteboard(lastGIFData)
            activity = .copied(
                bytes: lastGIFData.count,
                frames: lastGIFFrameCount,
                duration: lastGIFDuration
            )
        } catch {
            activity = .failed(error.localizedDescription)
        }
    }

    @discardableResult
    private func requestEditLastGIF() -> Bool {
        guard !isRecording,
              !isEncoding,
              !isEditing,
              let lastGIFData,
              let editWindowExpiresAt,
              Date() <= editWindowExpiresAt else {
            return false
        }
        hotkeyMonitor.setEditHotKeysEnabled(false)
        self.editWindowExpiresAt = nil
        gifEditorPanel.presentPrompt(sourceData: lastGIFData)
        return true
    }

    private func setHotkey(_ hotkey: Hotkey) {
        resetShortcutGesture()
        removeLocalKeyMonitor()
        self.hotkey = hotkey
        isLearningHotkey = false

        if let data = try? JSONEncoder().encode(hotkey) {
            defaults.set(data, forKey: DefaultsKey.hotkey)
        }

        hotkeyMonitor.hotkey = hotkey
        hotkeyMonitor.isPaused = false
        refreshPermissions()

        if !hasInputAccess {
            requestInputAccess()
        }
    }

    private func shortcutPressed() {
        let now = ProcessInfo.processInfo.systemUptime
        if isLatchedRecording {
            isLatchedRecording = false
            resetShortcutGesture()
            finishRecording()
            return
        }
        guard !isEncoding, !isEditing else { return }

        if let pendingTapStartedAt,
           now - pendingTapStartedAt <= NSEvent.doubleClickInterval {
            cancelPendingTap()
            isLatchedRecording = true
            return
        }

        guard !isRecording else { return }
        currentPressStartedAt = now
        beginRecording()
    }

    private func shortcutReleased() {
        if isLatchedRecording {
            currentPressStartedAt = nil
            return
        }
        guard isRecording, let pressStartedAt = currentPressStartedAt else { return }

        currentPressStartedAt = nil
        let now = ProcessInfo.processInfo.systemUptime
        let pressDuration = now - pressStartedAt
        guard pressDuration < Self.holdThreshold else {
            cancelPendingTap()
            finishRecording()
            return
        }

        pendingTapStartedAt = pressStartedAt
        isWaitingForSecondTap = true
        tapSequence += 1
        let sequence = tapSequence
        let remainingInterval = max(0, NSEvent.doubleClickInterval - pressDuration)

        DispatchQueue.main.asyncAfter(deadline: .now() + remainingInterval) { [weak self] in
            guard let self, self.tapSequence == sequence, !self.isLatchedRecording else { return }
            self.cancelPendingTap()
            self.finishRecording()
        }
    }

    private func beginRecording() {
        guard cameraAuthorization == .authorized else {
            resetShortcutGesture()
            activity = .failed("Camera access is not enabled")
            return
        }
        guard cameraIsReady else {
            resetShortcutGesture()
            activity = .failed("The camera is not ready")
            return
        }
        guard !isEncoding, !isRecording else { return }

        editWindowExpiresAt = nil
        hotkeyMonitor.setEditHotKeysEnabled(false)
        activity = .recording
        recordingStartedAt = Date()
        cameraCapture.startRecording(cameraID: selectedCameraID) { [weak self] result in
            guard let self else { return }
            if case let .failure(error) = result {
                self.resetShortcutGesture()
                self.recordingStartedAt = nil
                self.activity = .failed(error.localizedDescription)
            }
        }
    }

    private func finishRecording() {
        guard isRecording else { return }

        activity = .encoding
        recordingStartedAt = nil
        cameraCapture.stopRecording { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(gif):
                do {
                    try self.copyToPasteboard(gif.data)
                    self.lastGIFData = gif.data
                    self.lastGIFFrameCount = gif.frameCount
                    self.lastGIFDuration = gif.duration
                    self.openEditWindow()
                    self.activity = .copied(
                        bytes: gif.data.count,
                        frames: gif.frameCount,
                        duration: gif.duration
                    )
                } catch {
                    self.activity = .failed(error.localizedDescription)
                }
            case let .failure(error):
                self.activity = .failed(error.localizedDescription)
            }
        }
    }

    private func acceptEditedGIF(_ gif: EditedGIF) {
        do {
            try copyToPasteboard(gif.data)
            lastGIFData = gif.data
            lastGIFFrameCount = gif.frameCount
            lastGIFDuration = gif.duration
            editWindowExpiresAt = nil
            hotkeyMonitor.setEditHotKeysEnabled(false)
            activity = .copied(
                bytes: gif.data.count,
                frames: gif.frameCount,
                duration: gif.duration
            )
        } catch {
            activity = .failed(error.localizedDescription)
        }
    }

    private func openEditWindow() {
        let expiration = Date().addingTimeInterval(Self.editWindowDuration)
        editWindowExpiresAt = expiration
        hotkeyMonitor.setEditHotKeysEnabled(true)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.editWindowDuration) { [weak self] in
            guard self?.editWindowExpiresAt == expiration else { return }
            self?.editWindowExpiresAt = nil
            self?.hotkeyMonitor.setEditHotKeysEnabled(false)
        }
    }

    private func cancelPendingTap() {
        tapSequence += 1
        pendingTapStartedAt = nil
        isWaitingForSecondTap = false
    }

    private func resetShortcutGesture() {
        cancelPendingTap()
        currentPressStartedAt = nil
        isLatchedRecording = false
    }

    private func refreshPermissions() {
        let previousCameraAuthorization = cameraAuthorization
        cameraAuthorization = AVCaptureDevice.authorizationStatus(for: .video)
        hasInputAccess = hotkeyMonitor.isRunning || CGPreflightListenEventAccess()

        if cameraAuthorization != .authorized {
            cameraIsReady = false
        } else if hasStarted, previousCameraAuthorization != .authorized {
            refreshCameras()
        }

        if hotkey != nil {
            if !hotkeyMonitor.isRunning {
                hasInputAccess = hotkeyMonitor.start()
            } else {
                hasInputAccess = true
            }
        } else {
            hotkeyMonitor.stop()
        }
    }

    private func copyToPasteboard(_ data: Data) throws {
        let caches = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let folder = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "Gifme", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent("latest.gif")
        try data.write(to: fileURL, options: .atomic)

        let item = NSPasteboardItem()
        item.setData(data, forType: NSPasteboard.PasteboardType("com.compuserve.gif"))
        item.setString(fileURL.absoluteString, forType: .fileURL)

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.writeObjects([item]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    private func openSystemSettings(anchor: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func removeLocalKeyMonitor() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    deinit {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
        }
        observers.forEach(NotificationCenter.default.removeObserver)
        hotkeyMonitor.stop()
        cameraCapture.stopSession()
    }
}
