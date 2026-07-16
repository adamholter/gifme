import AVFoundation
import CoreVideo
import ImageIO
import XCTest
@testable import Gifme

final class CameraCaptureTests: XCTestCase {
    func testCameraSessionIsDetachedWhileIdle() {
        let capture = CameraCapture()

        XCTAssertFalse(capture.session.isRunning)
        XCTAssertTrue(capture.session.inputs.isEmpty)
        XCTAssertTrue(capture.session.outputs.isEmpty)
    }

    func testFunctionKeyHIDUsageMapping() throws {
        let data = Data(#"{"keyCode":107,"modifiers":0,"keyName":"F14"}"#.utf8)
        let hotkey = try JSONDecoder().decode(Hotkey.self, from: data)

        XCTAssertEqual(hotkey.hidUsage, 0x69)
    }

    func testEditShortcutRecognizesBothPlusKeys() {
        XCTAssertTrue(HotkeyMonitor.isEditShortcut(
            keyCode: 69,
            eventFlags: [],
            characters: "+"
        ))
        XCTAssertTrue(HotkeyMonitor.isEditShortcut(
            keyCode: 24,
            eventFlags: .maskShift,
            characters: "+"
        ))
        XCTAssertFalse(HotkeyMonitor.isEditShortcut(
            keyCode: 24,
            eventFlags: [],
            characters: "="
        ))
    }

    func testGIFDelayQuantizationDoesNotAccumulateRoundingDrift() {
        let timestamps = [0.0, 0.133, 0.266, 0.399].map {
            CMTime(seconds: $0, preferredTimescale: 1_000)
        }

        let delays = CameraCapture.gifFrameDelays(
            timestamps: timestamps,
            targetDuration: 0.25
        )

        XCTAssertEqual(delays, [0.07, 0.06, 0.07, 0.05])
        XCTAssertEqual(delays.reduce(0, +), 0.25, accuracy: 0.001)
    }

    func testSyntheticFramesProduceLoopingGIFAtDoubleSpeed() throws {
        let capture = CameraCapture()
        let finished = expectation(description: "GIF encoding finished")

        capture.startRecording { startResult in
            guard case .success = startResult else {
                XCTFail("Recording failed to start: \(startResult)")
                finished.fulfill()
                return
            }

            do {
                capture.processFrame(try self.makeSampleBuffer(timestamp: 0.0, red: 40))
                capture.processFrame(try self.makeSampleBuffer(timestamp: 0.1, red: 220))
            } catch {
                XCTFail("Could not create a synthetic camera frame: \(error)")
                finished.fulfill()
                return
            }

            capture.stopRecording { stopResult in
                defer { finished.fulfill() }

                guard case let .success(gif) = stopResult else {
                    XCTFail("GIF encoding failed: \(stopResult)")
                    return
                }

                XCTAssertEqual(gif.frameCount, 2)
                XCTAssertGreaterThan(gif.duration, 0)

                guard let source = CGImageSourceCreateWithData(gif.data as CFData, nil) else {
                    XCTFail("Result was not readable as an image")
                    return
                }

                XCTAssertEqual(CGImageSourceGetCount(source), 2)

                let fileProperties = CGImageSourceCopyProperties(source, nil)! as NSDictionary
                let fileGIF = fileProperties[kCGImagePropertyGIFDictionary] as! NSDictionary
                XCTAssertEqual((fileGIF[kCGImagePropertyGIFLoopCount] as! NSNumber).intValue, 0)

                let frameProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
                let frameGIF = frameProperties[kCGImagePropertyGIFDictionary] as! NSDictionary
                let delay = (frameGIF[kCGImagePropertyGIFUnclampedDelayTime] as! NSNumber).doubleValue
                XCTAssertEqual(delay, 0.05, accuracy: 0.001)
            }
        }

        wait(for: [finished], timeout: 5)
    }

    private func makeSampleBuffer(timestamp: Double, red: UInt8) throws -> CMSampleBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attributes = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true
        ] as CFDictionary
        let pixelStatus = CVPixelBufferCreate(
            kCFAllocatorDefault,
            32,
            32,
            kCVPixelFormatType_32BGRA,
            attributes,
            &pixelBuffer
        )
        guard pixelStatus == kCVReturnSuccess, let pixelBuffer else {
            throw TestError.pixelBuffer(pixelStatus)
        }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        if let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
            for y in 0..<CVPixelBufferGetHeight(pixelBuffer) {
                let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
                for x in 0..<CVPixelBufferGetWidth(pixelBuffer) {
                    row[x * 4] = 30
                    row[x * 4 + 1] = 90
                    row[x * 4 + 2] = red
                    row[x * 4 + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(pixelBuffer, [])

        var formatDescription: CMVideoFormatDescription?
        let formatStatus = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else {
            throw TestError.coreMedia(formatStatus)
        }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(seconds: timestamp, preferredTimescale: 600),
            decodeTimeStamp: .invalid
        )
        var sampleBuffer: CMSampleBuffer?
        let sampleStatus = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: formatDescription,
            sampleTiming: &timing,
            sampleBufferOut: &sampleBuffer
        )
        guard sampleStatus == noErr, let sampleBuffer else {
            throw TestError.coreMedia(sampleStatus)
        }

        return sampleBuffer
    }
}

private enum TestError: Error {
    case pixelBuffer(CVReturn)
    case coreMedia(OSStatus)
}
