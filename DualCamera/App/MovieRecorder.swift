import AVFoundation

/// Writes composed frames and microphone audio to one movie. Use from a single queue.
final class MovieRecorder {
    enum Failure: Error { case empty, writing }

    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audio: AVAssetWriterInput?
    private var started = false
    private var lastVideoTime = CMTime.invalid

    var hasFailed: Bool { writer.status == .failed }

    init(url: URL, size: CGSize, audioSettings: [String: Any]?) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        // Periodic fragments keep the file readable if the app is killed mid-recording.
        writer.movieFragmentInterval = CMTime(value: 5, timescale: 1)
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: Int(size.width),
            AVVideoHeightKey: Int(size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 14_000_000,
                AVVideoExpectedSourceFrameRateKey: 30
            ]
        ])
        video.expectsMediaDataInRealTime = true
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        guard writer.canAdd(video) else { throw Failure.writing }
        writer.add(video)

        if let audioSettings {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw Failure.writing }
            writer.add(input)
            audio = input
        } else {
            audio = nil
        }
        guard writer.startWriting() else { throw writer.error ?? Failure.writing }
    }

    func appendVideo(_ buffer: CVPixelBuffer, at time: CMTime) {
        guard writer.status == .writing else { return }
        if !started {
            writer.startSession(atSourceTime: time)
            started = true
        }
        guard video.isReadyForMoreMediaData, !lastVideoTime.isValid || time > lastVideoTime else { return }
        if adaptor.append(buffer, withPresentationTime: time) { lastVideoTime = time }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        // The movie starts at its first picture, so earlier sound is dropped.
        guard started, writer.status == .writing, let audio, audio.isReadyForMoreMediaData else { return }
        audio.append(sample)
    }

    func finish(completion: @escaping (Result<URL, Error>) -> Void) {
        guard writer.status == .writing else {
            completion(.failure(writer.error ?? Failure.writing))
            return
        }
        guard lastVideoTime.isValid else {
            writer.cancelWriting()
            completion(.failure(Failure.empty))
            return
        }
        video.markAsFinished()
        audio?.markAsFinished()
        writer.finishWriting { [writer] in
            if writer.status == .completed {
                completion(.success(writer.outputURL))
            } else {
                completion(.failure(writer.error ?? Failure.writing))
            }
        }
    }
}
