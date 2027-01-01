import AVFoundation
import CoreImage
import XCTest
@testable import DualCamera

final class DualCameraTests: XCTestCase {
    private let size = CGSize(width: 1080, height: 1920)

    private func solid(_ color: CIColor, width: Int = 1080, height: Int = 1920) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        CIContext().render(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: width, height: height)), to: buffer!)
        return buffer!
    }

    /// Names the strongest channel at a top-left based point.
    private func channel(_ buffer: CVPixelBuffer, _ x: CGFloat, _ y: CGFloat) -> String {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let p = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
            + Int(y) * CVPixelBufferGetBytesPerRow(buffer) + Int(x) * 4
        let (b, r) = (p[0], p[2])
        return r > 200 && b < 80 ? "red" : b > 200 && r < 80 ? "blue" : "other(\(p[2]),\(p[1]),\(p[0]))"
    }

    func testBothCamerasAppearWhereTheLayoutSays() throws {
        let compositor = FrameCompositor()
        let back = solid(.blue, width: 720, height: 1280), front = solid(.red)
        var layout = SceneLayout()
        let inset = layout.insetRect(in: size)

        var out = try XCTUnwrap(compositor.compose(back: back, front: front, layout: layout))
        XCTAssertEqual(channel(out, inset.midX, inset.midY), "red")
        XCTAssertEqual(channel(out, 540, 1700), "blue")
        XCTAssertEqual(channel(out, 10, 10), "blue")

        layout.backIsMain = false
        out = try XCTUnwrap(compositor.compose(back: back, front: front, layout: layout))
        XCTAssertEqual(channel(out, inset.midX, inset.midY), "blue")
        XCTAssertEqual(channel(out, 540, 1700), "red")

        layout = SceneLayout(mode: .split)
        out = try XCTUnwrap(compositor.compose(back: back, front: front, layout: layout))
        XCTAssertEqual(channel(out, 540, 940), "blue")
        XCTAssertEqual(channel(out, 540, 980), "red")
    }

    func testInsetStaysInsideTheFrame() {
        for point in [CGPoint(x: -2, y: -2), CGPoint(x: 3, y: 3)] {
            let rect = SceneLayout(insetCenter: point).insetRect(in: size)
            XCTAssertTrue(CGRect(origin: .zero, size: size).contains(rect))
        }
    }

    private func silence(at time: CMTime, frames: Int) throws -> CMSampleBuffer {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        pcm.frameLength = AVAudioFrameCount(frames)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44_100), presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil,
                             formatDescription: format.formatDescription, sampleCount: frames, sampleTimingEntryCount: 1,
                             sampleTimingArray: &timing, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &sample)
        let result = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(result, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
                                                                     flags: 0, bufferList: pcm.audioBufferList), noErr)
        return result
    }

    func testRecordingProducesPlayableVideoWithSound() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let recorder = try MovieRecorder(url: url, size: size, audioSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1
        ])
        let frame = try XCTUnwrap(FrameCompositor().compose(back: solid(.blue), front: solid(.red), layout: SceneLayout()))
        for i in 0..<60 {
            let time = CMTime(value: CMTimeValue(3000 + i), timescale: 30)
            recorder.appendVideo(frame, at: time)
            recorder.appendAudio(try silence(at: time, frames: 1470))
            try await Task.sleep(nanoseconds: 33_000_000)
        }
        let saved: URL = try await withCheckedThrowingContinuation { c in recorder.finish { c.resume(with: $0) } }

        let asset = AVURLAsset(url: saved)
        let video = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(video.count, 1)
        XCTAssertEqual(audio.count, 1)
        let natural = try await video[0].load(.naturalSize)
        XCTAssertEqual(natural, size)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, 2, accuracy: 0.3)
    }

    func testStoppingBeforeAnyFrameReportsFailure() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).mov")
        let recorder = try MovieRecorder(url: url, size: size, audioSettings: nil)
        let failed: Bool = await withCheckedContinuation { c in
            recorder.finish { if case .failure = $0 { c.resume(returning: true) } else { c.resume(returning: false) } }
        }
        XCTAssertTrue(failed)
    }
}
