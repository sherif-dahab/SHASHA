import SwiftUI
import UniformTypeIdentifiers

struct LibraryView: View {
    @EnvironmentObject var model: AppModel
    @State private var showImporter = false

    var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()

                if model.items.isEmpty {
                    EmptyLibraryView(onAdd: { showImporter = true })
                } else {
                    List {
                        ForEach(model.items) { item in
                            Button { model.open(item) } label: { MediaRow(item: item) }
                                .listRowBackground(Color.black)
                                .contextMenu {
                                    Button { model.open(item) } label: { Label("شغّل على الموبايل", systemImage: "iphone") }
                                    Button { model.castTapped(item) } label: { Label("اعرض على التلفزيون", systemImage: "tv") }
                                    Button(role: .destructive) { model.delete(item) } label: { Label("امسح", systemImage: "trash") }
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button(role: .destructive) { model.delete(item) } label: { Label("امسح", systemImage: "trash") }
                                }
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    Button { model.castTapped(item) } label: { Label("التلفزيون", systemImage: "tv") }
                                        .tint(.accentColor)
                                }
                        }
                        // room for the mini player
                        if model.nowPlaying != nil || (model.local != nil && !model.localExpanded) {
                            Color.clear.frame(height: 80).listRowBackground(Color.black)
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { model.refreshLibrary() }
                }

                VStack(spacing: 0) {
                    if let p = model.local, !model.localExpanded {
                        LocalMiniPlayerView(player: p)
                    }
                    if model.nowPlaying != nil {
                        MiniPlayerView()
                            .onTapGesture { model.showPlayer = true }
                    }
                }
                .transition(.move(edge: .bottom))

                if model.importing || model.busy {
                    ProgressView(model.importing ? "بنسخ الملفات…" : "ببعت للتلفزيون…")
                        .padding(24)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                        .frame(maxHeight: .infinity)
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { model.local != nil && model.localExpanded },
                set: { if !$0 { model.localExpanded = false } })
            ) {
                if let p = model.local {
                    LocalPlayerView(player: p)
                        .environmentObject(model)
                        .preferredColorScheme(.dark)
                }
            }
            .navigationTitle("أفلامي")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { model.showDevices = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.selected == nil ? "tv" : "tv.fill")
                            Text(model.selected?.name ?? "اختار التلفزيون")
                                .lineLimit(1)
                                .font(.subheadline)
                        }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus.circle.fill").font(.title3) }
                }
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { model.importFiles(urls) }
            }
            .sheet(isPresented: $model.showDevices) {
                DevicesView()
                    .environmentObject(model)
                    .environment(\.layoutDirection, .rightToLeft)
                    .preferredColorScheme(.dark)
            }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $model.showPlayer) {
            PlayerView()
                .environmentObject(model)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
        }
        .alert("حصلت مشكلة", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("تمام", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}

struct MediaRow: View {
    let item: MediaItem
    @State private var thumb: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color(white: 0.14)
                if let t = thumb {
                    Image(uiImage: t).resizable().scaledToFill()
                } else {
                    Image(systemName: "film").font(.title2).foregroundColor(.accentColor)
                }
            }
            .frame(width: 112, height: 63)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.body.weight(.medium))
                    .foregroundColor(.white)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Badge(text: item.ext)
                    if item.subtitle != nil { Badge(text: "ترجمة") }
                    Text(item.sizeText).foregroundColor(.gray)
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .task { thumb = await ThumbnailCache.shared.image(for: item.url) }
    }
}

struct Badge: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .foregroundColor(.black)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
    }
}

struct EmptyLibraryView: View {
    let onAdd: () -> Void
    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "film.stack").font(.system(size: 56)).foregroundColor(.accentColor)
            Text("مفيش أفلام لسه").font(.title3.bold())
            VStack(alignment: .leading, spacing: 10) {
                Text("• دوس + واختار الفيلم من تطبيق الملفات (Files).")
                Text("• أو من VLC: دوس مطوّل على الفيلم ← Share ← Shasha.")
                Text("• لو عايز ترجمة: حط ملف .srt بنفس اسم الفيلم.")
                Text("• دوس على الفيلم يشتغل على الموبايل، ومن جوه دوس 📺 يتنقل للتلفزيون.")
            }
            .font(.callout)
            .foregroundColor(.gray)
            Button(action: onAdd) {
                Label("ضيف فيلم", systemImage: "plus")
                    .font(.headline)
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .background(Color.accentColor, in: Capsule())
                    .foregroundColor(.black)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct MiniPlayerView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { g in
                Rectangle().fill(Color.accentColor)
                    .frame(width: model.duration > 0 ? g.size.width * model.position / model.duration : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 2)
            .environment(\.layoutDirection, .leftToRight)

            HStack(spacing: 12) {
                Image(systemName: "tv").foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.nowPlaying?.title ?? "").font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(model.selected?.name ?? "").font(.caption).foregroundColor(.gray).lineLimit(1)
                }
                Spacer()
                Button { Task { await model.togglePlay() } } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.title2)
                }
                .foregroundColor(.white)
            }
            .padding(.horizontal, 16)
            .frame(height: 60)
        }
        .background(Color(white: 0.11))
    }
}
