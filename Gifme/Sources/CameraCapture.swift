import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

struct CameraOption: Identifiable, Hashable {
    let id: String
    let name: String
}

struct GIFResult {
    let data: Data
    let frameCount: Int
    let duration: TimeInterval
}

enum CameraCaptureError: LocalizedError {
    case cameraUnavailable
    case cannotUseCamera
    case cannotAddVideoOutput
    case recordingAlreadyInProgress
    case recordingNotInProgress
    case cannotStoreFrame
    case cannotCreateGIF
    case noFramesCaptured

    var errorDescription: String? {
        switch self {
        case .cameraUnavailable:
            return "The selected camera is no longer available."
        case .cannotUseCamera:
            return "Gifme could not connect to the selected camera."
        case .cannotAddVideoOutput:
            return "Gifme could not read video frames from this camera."
        case .recordingAlreadyInProgress:
            return "A recording is already in progress."
        case .recordingNotInProgress:
            return "No recording is in progress."
        case .cannotStoreFrame:
            return "Gifme could not store a camera frame. Check that your disk has free space."
        case .cannotCreateGIF:
            return "The GIF encoder could not create the output."
        case .noFramesCaptured:
            return "No frames were captured. Hold the shortcut a little longer."
        }
    }
}

final class CameraCapture: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    static let captureFrameRate = 10.0
    static let speedMultiplier = 2.0

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "dev.vogel.gifme.camera-session")
    private let videoQueue = DispatchQueue(label: "dev.vogel.gifme.video-frames")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let ciContext = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    private struct CapturedFrame {
        let url: URL
        let timestamp: CMTime
    }

    private var recordingDirectory: URL?
    private var recordingStartedAt: TimeInterval?
    private var capturedFrames: [CapturedFrame] = []
    private var lastSampleTimestamp: CMTime?
    private var frameStorageError: Error?

    static func availableCameras() -> [CameraOption] {
        var seen = Set<String>()
        return discoveredDevices()
            .filter { seen.insert($0.uniqueID).inserted }
            .map { CameraOption(id: $0.uniqueID, name: $0.localizedName) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func startRecording(completion: @escaping (Result<Void, Error>) -> Void) {
        let startedAt = ProcessInfo.processInfo.systemUptime

        videoQueue.async { [weak self] in
            guard let self else { return }
            do {
                try self.beginFrameCapture(startedAt: startedAt)
                DispatchQueue.main.async {
                    completion(.success(()))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func startRecording(
        cameraID: String,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        let startedAt = ProcessInfo.processInfo.systemUptime

        sessionQueue.async { [weak self] in
            guard let self else { return }

            do {
                var setupError: Error?
                self.videoQueue.sync {
                    do {
                        try self.beginFrameCapture(startedAt: startedAt)
                    } catch {
                        setupError = error
                    }
                }
                if let setupError {
                    throw setupError
                }

                try self.configureSession(cameraID: cameraID)
                self.session.startRunning()
                guard self.session.isRunning else {
                    throw CameraCaptureError.cannotUseCamera
                }

                DispatchQueue.main.async {
                    completion(.success(()))
                }
            } catch {
                self.releaseSession()
                self.discardRecording()
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func stopRecording(completion: @escaping (Result<GIFResult, Error>) -> Void) {
        let stoppedAt = ProcessInfo.processInfo.systemUptime
        stopSession()

        videoQueue.async { [weak self] in
            guard let self else { return }
            guard let directory = self.recordingDirectory,
                  let startedAt = self.recordingStartedAt else {
                DispatchQueue.main.async {
                    completion(.failure(CameraCaptureError.recordingNotInProgress))
                }
                return
            }

            let frames = self.capturedFrames
            let storageError = self.frameStorageError
            self.recordingDirectory = nil
            self.recordingStartedAt = nil
            self.capturedFrames = []
            self.lastSampleTimestamp = nil
            self.frameStorageError = nil

            defer {
                try? FileManager.default.removeItem(at: directory)
            }

            do {
                if let storageError {
                    throw storageError
                }
                guard !frames.isEmpty else {
                    throw CameraCaptureError.noFramesCaptured
                }

                let gifURL = directory.appendingPathComponent("output.gif")
                guard let destination = CGImageDestinationCreateWithURL(
                    gifURL as CFURL,
                    UTType.gif.identifier as CFString,
                    frames.count,
                    nil
                ) else {
                    throw CameraCaptureError.cannotCreateGIF
                }

                let gifProperties = [
                    kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFLoopCount: 0
                    ]
                ] as CFDictionary
                CGImageDestinationSetProperties(destination, gifProperties)

                let targetDuration = max(0.02, (stoppedAt - startedAt) / Self.speedMultiplier)
                let delays = Self.gifFrameDelays(
                    timestamps: frames.map(\.timestamp),
                    targetDuration: targetDuration
                )
                var outputDuration: TimeInterval = 0

                for index in frames.indices {
                    let frame = frames[index]
                    guard let source = CGImageSourceCreateWithURL(frame.url as CFURL, nil),
                          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                        throw CameraCaptureError.cannotCreateGIF
                    }

                    let delay = delays[index]
                    let frameProperties = [
                        kCGImagePropertyGIFDictionary: [
                            kCGImagePropertyGIFDelayTime: delay,
                            kCGImagePropertyGIFUnclampedDelayTime: delay
                        ]
                    ] as CFDictionary
                    CGImageDestinationAddImage(destination, image, frameProperties)
                    outputDuration += delay
                }

                guard CGImageDestinationFinalize(destination) else {
                    throw CameraCaptureError.cannotCreateGIF
                }

                let data = try Data(contentsOf: gifURL)
                let gif = GIFResult(
                    data: data,
                    frameCount: frames.count,
                    duration: outputDuration
                )
                DispatchQueue.main.async {
                    completion(.success(gif))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func stopSession() {
        sessionQueue.async { [weak self] in
            self?.releaseSession()
        }
    }

    private func configureSession(cameraID: String) throws {
        guard let device = Self.discoveredDevices().first(where: { $0.uniqueID == cameraID }) else {
            throw CameraCaptureError.cameraUnavailable
        }
        let input = try AVCaptureDeviceInput(device: device)

        session.beginConfiguration()
        do {
            session.inputs.forEach(session.removeInput)
            guard session.canAddInput(input) else {
                throw CameraCaptureError.cannotUseCamera
            }
            session.addInput(input)

            if session.outputs.isEmpty {
                videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                videoOutput.alwaysDiscardsLateVideoFrames = true
                videoOutput.setSampleBufferDelegate(self, queue: videoQueue)

                guard session.canAddOutput(videoOutput) else {
                    throw CameraCaptureError.cannotAddVideoOutput
                }
                session.addOutput(videoOutput)
            }

            if session.canSetSessionPreset(.high) {
                session.sessionPreset = .high
            }

            if let connection = videoOutput.connection(with: .video),
               connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = true
            }
            session.commitConfiguration()
        } catch {
            session.commitConfiguration()
            throw error
        }
    }

    private func beginFrameCapture(startedAt: TimeInterval) throws {
        guard recordingDirectory == nil else {
            throw CameraCaptureError.recordingAlreadyInProgress
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("Gifme-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true
        )

        recordingDirectory = directory
        recordingStartedAt = startedAt
        capturedFrames = []
        lastSampleTimestamp = nil
        frameStorageError = nil
    }

    private func releaseSession() {
        if session.isRunning {
            session.stopRunning()
        }
        session.beginConfiguration()
        session.inputs.forEach(session.removeInput)
        session.outputs.forEach(session.removeOutput)
        session.commitConfiguration()
    }

    private func discardRecording() {
        videoQueue.async { [weak self] in
            guard let self else { return }
            if let directory = self.recordingDirectory {
                try? FileManager.default.removeItem(at: directory)
            }
            self.recordingDirectory = nil
            self.recordingStartedAt = nil
            self.capturedFrames = []
            self.lastSampleTimestamp = nil
            self.frameStorageError = nil
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        processFrame(sampleBuffer)
    }

    func processFrame(_ sampleBuffer: CMSampleBuffer) {
        guard let recordingDirectory, frameStorageError == nil else { return }

        let timestamp = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if let lastSampleTimestamp {
            let elapsed = CMTimeGetSeconds(timestamp - lastSampleTimestamp)
            let samplingInterval = 1.0 / Self.captureFrameRate
            guard elapsed >= samplingInterval * 0.98 else { return }
        }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let sourceImage = CIImage(cvPixelBuffer: pixelBuffer)
        let maxDimension = max(sourceImage.extent.width, sourceImage.extent.height)
        let scale = min(1, 640 / maxDimension)
        let image = sourceImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let bounds = image.extent.integral

        guard let renderedImage = ciContext.createCGImage(
            image,
            from: bounds,
            format: .RGBA8,
            colorSpace: colorSpace
        ) else {
            return
        }

        let frameURL = recordingDirectory.appendingPathComponent(
            String(format: "%06d.jpg", capturedFrames.count)
        )
        guard let destination = CGImageDestinationCreateWithURL(
            frameURL as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            frameStorageError = CameraCaptureError.cannotStoreFrame
            return
        }

        let frameProperties = [
            kCGImageDestinationLossyCompressionQuality: 0.9
        ] as CFDictionary
        CGImageDestinationAddImage(destination, renderedImage, frameProperties)

        guard CGImageDestinationFinalize(destination) else {
            frameStorageError = CameraCaptureError.cannotStoreFrame
            return
        }

        capturedFrames.append(CapturedFrame(url: frameURL, timestamp: timestamp))
        lastSampleTimestamp = timestamp
    }

    private static func gifDelay(_ delay: TimeInterval) -> TimeInterval {
        guard delay.isFinite else {
            return 1.0 / (captureFrameRate * speedMultiplier)
        }
        return max(0.02, (delay * 100).rounded() / 100)
    }

    static func gifFrameDelays(
        timestamps: [CMTime],
        targetDuration: TimeInterval
    ) -> [TimeInterval] {
        guard !timestamps.isEmpty else { return [] }

        var delays: [TimeInterval] = []
        var idealElapsed: TimeInterval = 0
        var encodedElapsed: TimeInterval = 0

        for index in timestamps.indices {
            let delay: TimeInterval
            if index < timestamps.index(before: timestamps.endIndex) {
                let nextTimestamp = timestamps[timestamps.index(after: index)]
                let interval = CMTimeGetSeconds(nextTimestamp - timestamps[index]) / speedMultiplier
                idealElapsed += interval.isFinite && interval > 0
                    ? interval
                    : 1.0 / (captureFrameRate * speedMultiplier)

                let minimumElapsed = Double(index + 1) * 0.02
                let desiredElapsed = max(minimumElapsed, (idealElapsed * 100).rounded() / 100)
                delay = gifDelay(desiredElapsed - encodedElapsed)
            } else {
                let minimumTotal = Double(timestamps.count) * 0.02
                let desiredTotal = max(targetDuration, idealElapsed + 0.02, minimumTotal)
                delay = gifDelay((desiredTotal * 100).rounded() / 100 - encodedElapsed)
            }

            delays.append(delay)
            encodedElapsed += delay
        }

        return delays
    }

    private static func discoveredDevices() -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [
                .builtInWideAngleCamera,
                .external,
                .continuityCamera,
                .deskViewCamera
            ],
            mediaType: .video,
            position: .unspecified
        ).devices
    }

    deinit {
        stopSession()
    }
}
