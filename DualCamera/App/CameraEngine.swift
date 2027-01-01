import AVFoundation
import Photos
import UIKit

/// Runs both cameras together, composes them, and records the result.
/// Published state and the public methods belong to the main thread.
final class CameraEngine: NSObject, ObservableObject {
    enum State: Equatable {
        case starting, running, unsupported, denied
        case failed(String)
    }

    @Published private(set) var state: State = .starting
    @Published private(set) var recordingSince: Date?
    @Published private(set) var isSaving = false
    @Published var message: String?
    /// A finished video that could not be added to Photos.
    @Published var unsavedVideo: URL?
    @Published var layout = SceneLayout() {
        didSet {
            let layout = layout
            dataQueue.async { self.activeLayout = layout }
        }
    }

    let previewLayer = AVSampleBufferDisplayLayer()

    private let sessionQueue = DispatchQueue(label: "camera.session")
    private let dataQueue = DispatchQueue(label: "camera.data", qos: .userInteractive)
    private var didStart = false

    // Session queue only.
    private var session: AVCaptureMultiCamSession?
    private let backOutput = AVCaptureVideoDataOutput()
    private let frontOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()

    // Data queue only.
    private let compositor = FrameCompositor()
    private var activeLayout = SceneLayout()
    private var latestFront: CVPixelBuffer?
    private var recorder: MovieRecorder?
    private var audioSettings: [String: Any]?
    private var simulatedFeed: DispatchSourceTimer?

    // MARK: Start

    func start() {
        guard !didStart else { return }
        didStart = true
        #if targetEnvironment(simulator)
        startSimulatedFeed()
        #else
        guard AVCaptureMultiCamSession.isMultiCamSupported else {
            state = .unsupported
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { camera in
            guard camera else {
                DispatchQueue.main.async { self.state = .denied }
                return
            }
            AVCaptureDevice.requestAccess(for: .audio) { microphone in
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { _ in
                    self.sessionQueue.async { self.startSession(withAudio: microphone) }
                }
            }
        }
        #endif
    }

    private struct SetupError: Error { let text: String }

    private func startSession(withAudio: Bool) {
        do {
            let session = try makeSession(withAudio: withAudio)
            self.session = session
            observe(session)
            session.startRunning()
            DispatchQueue.main.async {
                self.state = .running
                if !withAudio { self.message = "الميكروفون مقفول، الفيديو هيتسجل من غير صوت." }
            }
        } catch {
            let text = (error as? SetupError)?.text ?? error.localizedDescription
            DispatchQueue.main.async { self.state = .failed(text) }
        }
    }

    private func makeSession(withAudio: Bool) throws -> AVCaptureMultiCamSession {
        let session = AVCaptureMultiCamSession()
        session.beginConfiguration()
        var cameras: [AVCaptureDeviceInput] = []
        do {
            defer { session.commitConfiguration() }
            cameras.append(try addCamera(.back, output: backOutput, to: session))
            cameras.append(try addCamera(.front, output: frontOutput, to: session))
            if withAudio { addMicrophone(to: session) }
        }

        // Two cameras share limited hardware bandwidth: drop to 720p if 1080p doesn't fit.
        for width: Int32 in [1920, 1280] {
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            for camera in cameras { try setFormat(of: camera, maxWidth: width) }
            if session.hardwareCost <= 1 { return session }
        }
        throw SetupError(text: "الجهاز مش قادر يشغل الكاميرتين مع بعض.")
    }

    private func addCamera(_ position: AVCaptureDevice.Position,
                           output: AVCaptureVideoDataOutput,
                           to session: AVCaptureMultiCamSession) throws -> AVCaptureDeviceInput {
        let failure = SetupError(text: position == .back ? "الكاميرا الخلفية مش متاحة." : "الكاميرا الأمامية مش متاحة.")
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
        else { throw failure }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw failure }
        session.addInputWithNoConnections(input)

        output.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: dataQueue)
        guard session.canAddOutput(output),
              let port = input.ports(for: .video,
                                     sourceDeviceType: device.deviceType,
                                     sourceDevicePosition: position).first
        else { throw failure }
        session.addOutputWithNoConnections(output)

        let connection = AVCaptureConnection(inputPorts: [port], output: output)
        guard session.canAddConnection(connection) else { throw failure }
        session.addConnection(connection)
        if #available(iOS 17.0, *) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
        } else if connection.isVideoOrientationSupported {
            connection.videoOrientation = .portrait
        }
        if position == .front, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = true
        }
        return input
    }

    private func addMicrophone(to session: AVCaptureMultiCamSession) {
        guard let device = AVCaptureDevice.default(for: .audio),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(audioOutput) else { return }
        session.addInputWithNoConnections(input)
        session.addOutputWithNoConnections(audioOutput)
        audioOutput.setSampleBufferDelegate(self, queue: dataQueue)
        let ports = input.ports(for: .audio, sourceDeviceType: device.deviceType, sourceDevicePosition: .unspecified)
        guard let port = ports.first ?? input.ports.first(where: { $0.mediaType == .audio }) else { return }
        let connection = AVCaptureConnection(inputPorts: [port], output: audioOutput)
        guard session.canAddConnection(connection) else { return }
        session.addConnection(connection)
        let settings = audioOutput.recommendedAudioSettingsForAssetWriter(writingTo: .mov)
        dataQueue.async { self.audioSettings = settings }
    }

    private func setFormat(of input: AVCaptureDeviceInput, maxWidth: Int32) throws {
        let device = input.device
        func width(_ f: AVCaptureDevice.Format) -> Int32 { CMVideoFormatDescriptionGetDimensions(f.formatDescription).width }
        let candidates = device.formats.filter { format in
            let size = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return format.isMultiCamSupported
                && CMFormatDescriptionGetMediaSubType(format.formatDescription) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                && size.width <= maxWidth && size.width * 9 == size.height * 16
                && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }
        }
        // Largest picture first; binned formats use less bandwidth at the same size.
        guard let best = candidates.max(by: {
            (width($0), $0.isVideoBinned ? 1 : 0) < (width($1), $1.isVideoBinned ? 1 : 0)
        }) else { throw SetupError(text: "مفيش جودة مناسبة لتشغيل الكاميرتين مع بعض.") }

        let frame = CMTime(value: 1, timescale: 30)
        try device.lockForConfiguration()
        device.activeFormat = best
        device.activeVideoMinFrameDuration = frame
        device.activeVideoMaxFrameDuration = frame
        device.unlockForConfiguration()
        input.videoMinFrameDurationOverride = frame
    }

    private func observe(_ session: AVCaptureSession) {
        let center = NotificationCenter.default
        center.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            if self.recordingSince != nil { self.message = "الكاميرا اتوقفت، والتسجيل لحد هنا بيتحفظ." }
            self.stopRecording()
        }
        center.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.stopRecording()
            self.sessionQueue.async {
                if let session = self.session, !session.isRunning { session.startRunning() }
            }
        }
    }

    // MARK: Recording

    func toggleRecording() {
        if recordingSince == nil { startRecording() } else { stopRecording() }
    }

    private func startRecording() {
        guard state == .running, !isSaving else { return }
        recordingSince = Date()
        UIApplication.shared.isIdleTimerDisabled = true
        dataQueue.async {
            let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let url = folder.appendingPathComponent("DualCamera-\(UUID().uuidString).mov")
            do {
                self.recorder = try MovieRecorder(url: url, size: self.compositor.size, audioSettings: self.audioSettings)
            } catch {
                DispatchQueue.main.async {
                    self.recordingSince = nil
                    UIApplication.shared.isIdleTimerDisabled = false
                    self.message = "التسجيل مبدأش: \(error.localizedDescription)"
                }
            }
        }
    }

    func stopRecording() {
        guard recordingSince != nil else { return }
        recordingSince = nil
        isSaving = true
        UIApplication.shared.isIdleTimerDisabled = false
        // Keeps the app alive long enough to close the file when it is sent to the background.
        var task = UIBackgroundTaskIdentifier.invalid
        let endTask = {
            guard task != .invalid else { return }
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: endTask)

        let done = { (text: String?, unsaved: URL?) in
            DispatchQueue.main.async {
                self.isSaving = false
                if let text { self.message = text }
                self.unsavedVideo = unsaved
                endTask()
            }
        }
        dataQueue.async {
            guard let recorder = self.recorder else { return done(nil, nil) }
            self.recorder = nil
            recorder.finish { result in
                switch result {
                case .success(let url): self.saveToPhotos(url, done: done)
                case .failure(let error): done("الفيديو متسجلش: \(error.localizedDescription)", nil)
                }
            }
        }
    }

    private func saveToPhotos(_ url: URL, done: @escaping (String?, URL?) -> Void) {
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        } completionHandler: { saved, _ in
            if saved {
                try? FileManager.default.removeItem(at: url)
                done("الفيديو اتحفظ في الصور ✓", nil)
            } else {
                done(nil, url)
            }
        }
    }

    // MARK: Frames (data queue)

    private func handleFrame(back: CVPixelBuffer, at time: CMTime) {
        guard let frame = compositor.compose(back: back, front: latestFront, layout: activeLayout) else { return }
        show(frame, at: time)
        guard let recorder else { return }
        recorder.appendVideo(frame, at: time)
        if recorder.hasFailed { DispatchQueue.main.async { self.stopRecording() } }
    }

    private func show(_ frame: CVPixelBuffer, at time: CMTime) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: frame, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: frame, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sample)
        guard let sample else { return }
        if let all = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary] {
            all.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        if previewLayer.status == .failed || previewLayer.requiresFlushToResumeDecoding { previewLayer.flush() }
        previewLayer.enqueue(sample)
    }

    // MARK: Simulator

    #if targetEnvironment(simulator)
    /// The simulator has no cameras, so plain coloured frames stand in for them.
    private func startSimulatedFeed() {
        func frame(_ color: CIColor) -> CVPixelBuffer? {
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, 1080, 1920, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
            if let buffer { CIContext().render(CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 1080, height: 1920)), to: buffer) }
            return buffer
        }
        guard let back = frame(CIColor(red: 0.1, green: 0.35, blue: 0.5)),
              let front = frame(CIColor(red: 0.85, green: 0.5, blue: 0.25)) else { return }
        let timer = DispatchSource.makeTimerSource(queue: dataQueue)
        timer.schedule(deadline: .now(), repeating: 1.0 / 30)
        timer.setEventHandler { [weak self] in
            self?.latestFront = front
            self?.handleFrame(back: back, at: CMClockGetTime(CMClockGetHostTimeClock()))
        }
        timer.resume()
        simulatedFeed = timer
        state = .running
    }
    #endif
}

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            recorder?.appendAudio(sampleBuffer)
        } else if let image = CMSampleBufferGetImageBuffer(sampleBuffer) {
            if output === frontOutput {
                latestFront = image
            } else {
                // The back camera sets the pace; each frame uses the newest front picture.
                handleFrame(back: image, at: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            }
        }
    }
}
