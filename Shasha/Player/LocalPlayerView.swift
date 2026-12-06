import SwiftUI

struct LocalPlayerView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var player: LocalPlayer

    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing = false
    @State private var scrub: Double = 0
    @State private var landscape = false
    @State private var showAirPlayInfo = false

    // On-screen feedback for gestures
    @State private var seekBubble: (right: Bool, seconds: Int)?
    @State private var seekBubbleTask: Task<Void, Never>?
    @State private var volumeLevel: Float?
    @State private var volumeStart: Float = 0
    @State private var volumeAccum: CGFloat = 0
    @State private var centerIcon: String?
    @State private var centerIconTask: Task<Void, Never>?

    private var shownTime: Double { scrubbing ? scrub : player.time }
    private var airPlayable: Bool {
        AirPlayPresenter.supportedExtensions.contains(player.item.url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoView(player: player)
                .ignoresSafeArea()

            VolumeHost().frame(width: 1, height: 1).opacity(0.01)

            PlayerGestures(
                onTap: toggleControls,
                onDoubleTap: { right in seekBy(right ? 10 : -10, right: right) },
                onTwoFingerTap: {
                    player.toggle()
                    flashCenter(player.isPlaying ? "play.fill" : "pause.fill")
                },
                onHorizontalSwipe: { forward in seekBy(forward ? 10 : -10, right: forward) },
                onVolumeBegan: {
                    volumeStart = SystemVolume.shared.current
                    volumeAccum = 0
                    volumeLevel = volumeStart
                },
                onVolumeChanged: { delta in
                    volumeAccum += delta
                    let v = max(0, min(1, volumeStart + Float(volumeAccum)))
                    volumeLevel = v
                    SystemVolume.shared.set(v)
                },
                onVolumeEnded: {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { volumeLevel = nil }
                },
                onSwipeDown: minimize
            )
            .ignoresSafeArea()

            feedbackOverlay

            if showControls {
                controls.transition(.opacity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .statusBar(hidden: !showControls)
        .onAppear {
            player.start()
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleHide()
        }
        .onDisappear {
            hideTask?.cancel()
            if landscape { Orientation.set(landscape: false) }
        }
        .alert("AirPlay مع الملف ده", isPresented: $showAirPlayInfo) {
            Button("ابعت للتلفزيون") { castToTV() }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("AirPlay بيبعت الصورة لملفات MP4 و MOV بس. ملفات \(player.item.ext) لو اتبعتت بـ AirPlay هيروح الصوت بس.\n\nزرار التلفزيون 📺 بيبعت الفيلم كامل بالصورة لأي صيغة، ويكمّل من نفس الدقيقة.")
        }
    }

    // MARK: - Gesture feedback

    private var feedbackOverlay: some View {
        ZStack {
            if let b = seekBubble {
                HStack {
                    if b.right { Spacer() }
                    Label("\(b.seconds > 0 ? "+" : "")\(b.seconds)", systemImage: b.right ? "goforward" : "gobackward")
                        .font(.title2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 22).padding(.vertical, 14)
                        .background(Color.black.opacity(0.55), in: Capsule())
                        .padding(.horizontal, 40)
                    if !b.right { Spacer() }
                }
                .transition(.opacity)
            }

            if let v = volumeLevel {
                HStack {
                    Spacer()
                    VStack(spacing: 10) {
                        Image(systemName: v == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        ZStack(alignment: .bottom) {
                            Capsule().fill(Color.white.opacity(0.25))
                            Capsule().fill(Color.accentColor).frame(height: 160 * CGFloat(v))
                        }
                        .frame(width: 8, height: 160)
                        Text("\(Int(v * 100))").font(.caption.monospacedDigit())
                    }
                    .padding(14)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
                    .padding(.trailing, 30)
                }
            }

            if let icon = centerIcon {
                Image(systemName: icon)
                    .font(.system(size: 44))
                    .frame(width: 96, height: 96)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .transition(.opacity)
            }
        }
        .foregroundColor(.white)
        .allowsHitTesting(false)
    }

    private func seekBy(_ seconds: Int, right: Bool) {
        player.skip(Double(seconds))
        // Repeated taps on the same side add up: +10, +20, +30…
        let total = (seekBubble?.right == right ? seekBubble!.seconds : 0) + seconds
        withAnimation(.easeOut(duration: 0.15)) { seekBubble = (right, total) }
        seekBubbleTask?.cancel()
        seekBubbleTask = Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { seekBubble = nil }
        }
    }

    private func flashCenter(_ icon: String) {
        withAnimation(.easeOut(duration: 0.15)) { centerIcon = icon }
        centerIconTask?.cancel()
        centerIconTask = Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.25)) { centerIcon = nil }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 0) {
            topBar
            Spacer()
            centerButtons
            Spacer()
            bottomBar
        }
        .foregroundColor(.white)
    }

    private var topBar: some View {
        HStack(spacing: 20) {
            Button { minimize() } label: {
                Image(systemName: "chevron.down").font(.title3.weight(.semibold))
            }

            Text(player.item.title)
                .font(.headline)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if player.subtitleTracks.count > 1 {
                Menu {
                    Picker("الترجمة", selection: Binding(get: { player.currentSubtitle }, set: { player.setSubtitle($0) })) {
                        ForEach(player.subtitleTracks) { Text($0.name).tag($0.id) }
                    }
                } label: {
                    Image(systemName: "captions.bubble").font(.title3)
                }
            }

            if player.audioTracks.count > 2 {
                Menu {
                    Picker("الصوت", selection: Binding(get: { player.currentAudio }, set: { player.setAudio($0) })) {
                        ForEach(player.audioTracks) { Text($0.name).tag($0.id) }
                    }
                } label: {
                    Image(systemName: "waveform").font(.title3)
                }
            }

            Button {
                landscape.toggle()
                Orientation.set(landscape: landscape)
                scheduleHide()
            } label: {
                Image(systemName: "rotate.right").font(.title3)
            }

            Button { airPlay() } label: {
                Image(systemName: "airplayvideo").font(.title3)
            }

            Button { castToTV() } label: {
                Image(systemName: "tv").font(.title3).foregroundColor(.accentColor)
            }

            Button { model.closeLocal() } label: {
                Image(systemName: "xmark").font(.title3.weight(.semibold))
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private var centerButtons: some View {
        HStack(spacing: 56) {
            Button { seekBy(-10, right: false); scheduleHide() } label: {
                Image(systemName: "gobackward.10").font(.system(size: 32))
            }
            Button { player.toggle(); scheduleHide() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .frame(width: 84, height: 84)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            Button { seekBy(10, right: true); scheduleHide() } label: {
                Image(systemName: "goforward.10").font(.system(size: 32))
            }
        }
        .shadow(radius: 6)
    }

    private var bottomBar: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(get: { shownTime }, set: { scrub = $0 }),
                in: 0...max(player.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        scrub = player.time
                        scrubbing = true
                        hideTask?.cancel()
                    } else {
                        player.seek(to: scrub)
                        scrubbing = false
                        scheduleHide()
                    }
                }
            )
            HStack {
                Text(NetUtils.formatTime(shownTime))
                Spacer()
                Text("-" + NetUtils.formatTime(max(0, player.duration - shownTime)))
            }
            .font(.caption.monospacedDigit())
            .foregroundColor(.white.opacity(0.8))
        }
        .padding(.horizontal, 20)
        .padding(.top, 24)
        .padding(.bottom, 10)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    // MARK: - Actions

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { showControls.toggle() }
        if showControls { scheduleHide() }
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, player.isPlaying, !scrubbing else { return }
            withAnimation(.easeInOut(duration: 0.3)) { showControls = false }
        }
    }

    private func minimize() {
        if landscape {
            landscape = false
            Orientation.set(landscape: false)
        }
        model.localExpanded = false
    }

    private func airPlay() {
        player.pause()
        if airPlayable {
            AirPlayPresenter.present(player.item.url, startAt: player.time)
        } else {
            showAirPlayInfo = true
        }
    }

    private func castToTV() {
        model.castFromLocal(player.item, at: player.time)
    }
}

/// The small bar at the bottom when the movie is minimized; the video keeps playing in it.
struct LocalMiniPlayerView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var player: LocalPlayer

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                Rectangle().fill(Color.accentColor)
                    .frame(width: player.duration > 0 ? g.size.width * player.time / player.duration : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 2)

            HStack(spacing: 12) {
                VLCVideoView(player: player)
                    .frame(width: 107, height: 60)
                    .clipShape(RoundedRectangle(cornerRadius: 4))

                Text(player.item.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                }
                Button { model.closeLocal() } label: {
                    Image(systemName: "xmark").font(.title3)
                }
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Color(white: 0.11))
        .environment(\.layoutDirection, .leftToRight)
        .contentShape(Rectangle())
        .onTapGesture { model.localExpanded = true }
        .gesture(DragGesture(minimumDistance: 20).onEnded { v in
            if v.translation.height < -30 { model.localExpanded = true }
        })
    }
}
