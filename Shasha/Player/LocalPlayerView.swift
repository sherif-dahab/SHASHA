import SwiftUI

struct LocalPlayerView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var player: LocalPlayer

    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var scrubbing = false
    @State private var scrub: Double = 0
    @State private var landscape = false
    @State private var showAirPlayInfo = false

    init(item: MediaItem, startAt: Double) {
        _player = StateObject(wrappedValue: LocalPlayer(item: item, startAt: startAt))
    }

    private var shownTime: Double { scrubbing ? scrub : player.time }
    private var airPlayable: Bool {
        AirPlayPresenter.supportedExtensions.contains(player.item.url.pathExtension.lowercased())
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VLCVideoView(player: player)
                .ignoresSafeArea()

            // Tap anywhere to show/hide the controls.
            Color.clear
                .contentShape(Rectangle())
                .ignoresSafeArea()
                .onTapGesture { toggleControls() }

            if showControls {
                controls.transition(.opacity)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .statusBar(hidden: !showControls)
        .onAppear {
            player.play()
            UIApplication.shared.isIdleTimerDisabled = true
            scheduleHide()
        }
        .onDisappear {
            player.close()
            hideTask?.cancel()
            if model.nowPlaying == nil { UIApplication.shared.isIdleTimerDisabled = false }
            if landscape { Orientation.set(landscape: false) }
        }
        .onChange(of: player.ended) { ended in
            if ended { model.localItem = nil }
        }
        .alert("AirPlay مع الملف ده", isPresented: $showAirPlayInfo) {
            Button("ابعت للتلفزيون") { castToTV() }
            Button("إلغاء", role: .cancel) {}
        } message: {
            Text("AirPlay بيبعت الصورة لملفات MP4 و MOV بس. ملفات \(player.item.ext) لو اتبعتت بـ AirPlay هيروح الصوت بس.\n\nزرار التلفزيون 📺 بيبعت الفيلم كامل بالصورة لأي صيغة، ويكمّل من نفس الدقيقة.")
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
            Button { close() } label: {
                Image(systemName: "xmark").font(.title3.weight(.semibold))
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
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(LinearGradient(colors: [.black.opacity(0.8), .clear], startPoint: .top, endPoint: .bottom).ignoresSafeArea())
    }

    private var centerButtons: some View {
        HStack(spacing: 56) {
            Button { player.skip(-10); scheduleHide() } label: {
                Image(systemName: "gobackward.10").font(.system(size: 32))
            }
            Button { player.toggle(); scheduleHide() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 44))
                    .frame(width: 84, height: 84)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            Button { player.skip(10); scheduleHide() } label: {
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

    private func close() {
        player.close()
        model.localItem = nil
    }

    private func airPlay() {
        if airPlayable {
            let t = player.time
            player.pause()
            AirPlayPresenter.present(player.item.url, startAt: t)
        } else {
            player.pause()
            showAirPlayInfo = true
        }
    }

    private func castToTV() {
        let t = player.time
        let item = player.item
        player.close()
        model.castFromLocal(item, at: t)
    }
}
