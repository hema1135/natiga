import AVFoundation
import SwiftUI

struct CameraView: View {
    @StateObject private var engine = CameraEngine()
    @Environment(\.scenePhase) private var scenePhase
    /// Distance from the finger to the small picture's centre while dragging it.
    @State private var grab: CGSize?
    @State private var zoomAtPinchStart: CGFloat?
    @State private var showsAngles = UserDefaults.standard.bool(forKey: "showAngles")

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch engine.state {
            case .starting:
                ProgressView("بشغّل الكاميرتين…")
            case .running:
                camera
            case .unsupported:
                notice("الجهاز ده مش بيدعم تشغيل الكاميرتين", "محتاج iPhone XS أو XR أو أحدث.")
            case .denied:
                VStack(spacing: 20) {
                    notice("التطبيق محتاج إذن الكاميرا", "افتح الإعدادات وفعّل الكاميرا والميكروفون.")
                    Button("افتح الإعدادات") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            case .failed(let text):
                notice("الكاميرا مشتغلتش", text)
            }
        }
        .onAppear { engine.start() }
        .onChange(of: scenePhase) { phase in
            if phase == .background { engine.stopRecording() }
        }
        .task(id: engine.message) {
            guard engine.message != nil else { return }
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled { engine.message = nil }
        }
    }

    private var camera: some View {
        VStack(spacing: 12) {
            preview
                .overlay(alignment: .top) { status.padding(.top, 14) }
                .overlay(alignment: .bottom) {
                    VStack(spacing: 10) {
                        banner
                        if showsAngles { angles }
                    }
                    .padding(12)
                }
            controls
        }
        .padding(.bottom, 12)
    }

    private var preview: some View {
        GeometryReader { geometry in
            PreviewSurface(layer: engine.previewLayer)
                .contentShape(Rectangle())
                .gesture(moveInset(in: geometry.size))
                .simultaneousGesture(pinchMainCamera)
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    if engine.layout.mode == .pictureInPicture,
                       engine.layout.insetRect(in: geometry.size).contains(tap.location) {
                        engine.layout.backIsMain.toggle()
                    }
                })
        }
        .aspectRatio(9 / 16, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityLabel("معاينة الكاميرتين")
    }

    private var pinchMainCamera: some Gesture {
        MagnificationGesture()
            .onChanged { scale in
                let back = engine.layout.backIsMain
                let start = zoomAtPinchStart ?? (back ? engine.backZoom : engine.frontZoom)
                zoomAtPinchStart = start
                engine.setZoom(start * scale, for: back ? .back : .front)
            }
            .onEnded { _ in zoomAtPinchStart = nil }
    }

    private var angles: some View {
        VStack(spacing: 14) {
            cameraRow("الخلفية", zoom: engine.backZoom, position: .back, turns: $engine.layout.backTurns)
            if engine.hasUltraWide {
                Picker("عدسة الخلفية", selection: Binding(get: { engine.usesUltraWide }, set: { engine.setUltraWide($0) })) {
                    Text("عدسة عادية").tag(false)
                    Text("عدسة واسعة").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(engine.recordingSince != nil || engine.isSwitchingLens)
            }
            Divider()
            cameraRow("الأمامية", zoom: engine.frontZoom, position: .front, turns: $engine.layout.frontTurns)
        }
        .padding(14)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .environment(\.layoutDirection, .rightToLeft)
    }

    private func cameraRow(_ name: String, zoom: CGFloat, position: AVCaptureDevice.Position, turns: Binding<Int>) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.subheadline.bold()).frame(width: 64, alignment: .leading)
            Slider(value: Binding(get: { zoom }, set: { engine.setZoom($0, for: position) }), in: 1...CameraEngine.maxZoom)
                .accessibilityLabel("زوم \(name)")
            Text(String(format: "%.1f×", zoom)).font(.caption.monospacedDigit()).frame(width: 36)
            Button { turns.wrappedValue = (turns.wrappedValue + 1) % 4 } label: {
                Image(systemName: "rotate.right").font(.title3).frame(width: 40, height: 40)
            }
            // Separate files store their rotation when recording starts.
            .disabled(engine.recordingSince != nil && engine.saveMode != .combined)
            .accessibilityLabel("لف \(name)")
        }
    }

    private func moveInset(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { drag in
                guard engine.layout.mode == .pictureInPicture else { return }
                if grab == nil {
                    let rect = engine.layout.insetRect(in: size)
                    guard rect.contains(drag.startLocation) else { return }
                    grab = CGSize(width: rect.midX - drag.startLocation.x, height: rect.midY - drag.startLocation.y)
                }
                guard let grab else { return }
                engine.layout.insetCenter = CGPoint(x: (drag.location.x + grab.width) / size.width,
                                                    y: (drag.location.y + grab.height) / size.height)
            }
            .onEnded { _ in grab = nil }
    }

    @ViewBuilder private var status: some View {
        if let since = engine.recordingSince {
            TimelineView(.periodic(from: since, by: 1)) { context in
                let seconds = max(0, Int(context.date.timeIntervalSince(since)))
                Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
                    .font(.headline.monospacedDigit())
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(.red, in: Capsule())
            }
        }
    }

    @ViewBuilder private var banner: some View {
        if !engine.unsavedVideos.isEmpty {
            VStack(spacing: 10) {
                Text("التسجيل تم بس متحفظش في الصور. احفظه من هنا.")
                HStack(spacing: 20) {
                    ShareLink("حفظ أو مشاركة", items: engine.unsavedVideos)
                    Button("إخفاء") { engine.unsavedVideos = [] }
                }
            }
            .padding(14)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        } else if let message = engine.message {
            Text(message)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var controls: some View {
        HStack {
            sideButton("تبديل", "arrow.triangle.2.circlepath") { engine.layout.backIsMain.toggle() }
            if engine.layout.mode == .pictureInPicture {
                sideButton("نص ونص", "rectangle.split.1x2") { engine.layout.mode = .split }
            } else {
                sideButton("صغيرة", "pip") { engine.layout.mode = .pictureInPicture }
            }
            Spacer()
            Button { engine.toggleRecording() } label: {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 76, height: 76)
                    if engine.isSaving {
                        ProgressView()
                    } else {
                        RoundedRectangle(cornerRadius: engine.recordingSince == nil ? 31 : 8)
                            .fill(.red)
                            .frame(width: engine.recordingSince == nil ? 62 : 32,
                                   height: engine.recordingSince == nil ? 62 : 32)
                    }
                }
            }
            .disabled(engine.isSaving)
            .accessibilityLabel(engine.recordingSince == nil ? "ابدأ التسجيل" : "وقف التسجيل")
            Spacer()
            Menu {
                Picker("حفظ الفيديو", selection: $engine.saveMode) {
                    ForEach(SaveMode.allCases, id: \.self) { Text("\($0.title): \($0.detail)").tag($0) }
                }
            } label: {
                sideLabel(engine.saveMode.title, "square.and.arrow.down.on.square")
            }
            .foregroundStyle(.white)
            .disabled(engine.recordingSince != nil)
            .accessibilityLabel("حفظ الفيديو: \(engine.saveMode.title)")
            sideButton("الزوايا", "slider.horizontal.3") { showsAngles.toggle() }
        }
        .padding(.horizontal, 12)
    }

    private func sideButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { sideLabel(title, icon) }
        .foregroundStyle(.white)
    }

    private func sideLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.title2).frame(height: 28)
            Text(title).font(.caption).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(width: 60, height: 60)
        .contentShape(Rectangle())
    }

    private func notice(_ title: String, _ text: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.title3.bold())
            Text(text).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(24)
    }
}

private struct PreviewSurface: UIViewRepresentable {
    let layer: AVSampleBufferDisplayLayer

    final class Surface: UIView {
        var display: CALayer?
        override func layoutSubviews() {
            super.layoutSubviews()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            display?.frame = bounds
            CATransaction.commit()
        }
    }

    func makeUIView(context: Context) -> Surface {
        let view = Surface()
        layer.videoGravity = .resizeAspectFill
        view.display = layer
        view.layer.addSublayer(layer)
        return view
    }

    func updateUIView(_ view: Surface, context: Context) {}
}
