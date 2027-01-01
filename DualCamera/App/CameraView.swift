import AVFoundation
import SwiftUI

struct CameraView: View {
    @StateObject private var engine = CameraEngine()
    @Environment(\.scenePhase) private var scenePhase
    /// Distance from the finger to the small picture's centre while dragging it.
    @State private var grab: CGSize?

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
                .overlay(alignment: .bottom) { banner.padding(14) }
            controls
        }
        .padding(.bottom, 12)
    }

    private var preview: some View {
        GeometryReader { geometry in
            PreviewSurface(layer: engine.previewLayer)
                .contentShape(Rectangle())
                .gesture(moveInset(in: geometry.size))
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
        if let url = engine.unsavedVideo {
            VStack(spacing: 10) {
                Text("الفيديو اتسجل بس متحفظش في الصور. احفظه من هنا.")
                HStack(spacing: 20) {
                    ShareLink("حفظ أو مشاركة", item: url)
                    Button("إخفاء") { engine.unsavedVideo = nil }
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
            if engine.layout.mode == .pictureInPicture {
                sideButton("نص ونص", "rectangle.split.1x2") { engine.layout.mode = .split }
            } else {
                sideButton("صغيرة", "pip") { engine.layout.mode = .pictureInPicture }
            }
        }
        .padding(.horizontal, 28)
    }

    private func sideButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.title2).frame(height: 28)
                Text(title).font(.caption)
            }
            .frame(width: 72, height: 60)
            .contentShape(Rectangle())
        }
        .foregroundStyle(.white)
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
