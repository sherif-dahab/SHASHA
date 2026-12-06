import SwiftUI

struct PlayerView: View {
    @EnvironmentObject var model: AppModel
    @State private var scrubbing = false
    @State private var scrub: Double = 0
    @State private var thumb: UIImage?

    private var shownPosition: Double { scrubbing ? scrub : model.position }

    var body: some View {
        VStack(spacing: 22) {
            Capsule().fill(Color.gray.opacity(0.5)).frame(width: 40, height: 5).padding(.top, 10)

            Spacer(minLength: 0)

            ZStack {
                RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.12))
                if let t = thumb {
                    Image(uiImage: t).resizable().scaledToFill()
                } else {
                    Image(systemName: "tv").font(.system(size: 64)).foregroundColor(.accentColor)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 24)

            VStack(spacing: 6) {
                Text(model.nowPlaying?.title ?? "")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                Label(model.selected?.name ?? "", systemImage: "tv")
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
            .padding(.horizontal, 24)

            VStack(spacing: 22) {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(get: { shownPosition }, set: { scrub = $0 }),
                        in: 0...max(model.duration, 1),
                        onEditingChanged: { editing in
                            if editing {
                                scrub = model.position
                                scrubbing = true
                            } else {
                                let target = scrub
                                scrubbing = false
                                Task { await model.seek(to: target) }
                            }
                        }
                    )
                    .disabled(model.duration <= 0)
                    HStack {
                        Text(NetUtils.formatTime(shownPosition))
                        Spacer()
                        Text(NetUtils.formatTime(model.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.gray)
                }

                HStack(spacing: 44) {
                    Button { Task { await model.skip(-10) } } label: {
                        Image(systemName: "gobackward.10").font(.system(size: 30))
                    }
                    Button { Task { await model.togglePlay() } } label: {
                        Image(systemName: model.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 72))
                            .foregroundColor(.accentColor)
                    }
                    Button { Task { await model.skip(30) } } label: {
                        Image(systemName: "goforward.30").font(.system(size: 30))
                    }
                }
                .foregroundColor(.white)

                HStack(spacing: 36) {
                    Button { Task { await model.changeVolume(-3) } } label: {
                        Image(systemName: "speaker.wave.1.fill").font(.title2)
                    }
                    Button { Task { await model.stop() } } label: {
                        Label("إيقاف", systemImage: "stop.fill")
                            .font(.headline)
                            .padding(.horizontal, 20).padding(.vertical, 10)
                            .background(Color(white: 0.18), in: Capsule())
                    }
                    Button { Task { await model.changeVolume(3) } } label: {
                        Image(systemName: "speaker.wave.3.fill").font(.title2)
                    }
                }
                .foregroundColor(.white)
            }
            .padding(.horizontal, 24)
            .environment(\.layoutDirection, .leftToRight)

            if model.state == "TRANSITIONING" {
                ProgressView("التلفزيون بيحمّل الفيلم…").foregroundColor(.gray)
            } else if let v = model.volume {
                Text("الصوت: \(v)").font(.caption).foregroundColor(.gray)
            }

            Spacer(minLength: 0)

            Text("تقدر تقفل شاشة الموبايل عادي، بس متقفلش التطبيق من قايمة التطبيقات وإلا الفيلم هيقف.")
                .font(.footnote)
                .foregroundColor(.gray)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
        .task(id: model.nowPlaying?.id) {
            if let item = model.nowPlaying { thumb = await ThumbnailCache.shared.image(for: item.url) }
        }
    }
}
