import SwiftUI
import ImageIO

public struct AGLibraryView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var favoritesOnly = false
    @State private var rawOnly = false
    @State private var selectedItem: AGVaultItem?

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 3)]

    public init() {}

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Toggle("Fav", isOn: $favoritesOnly).toggleStyle(.button).tint(AGTheme.amber)
                    Toggle("RAW", isOn: $rawOnly).toggleStyle(.button).tint(AGTheme.amber)
                    Spacer()
                    Text("\(filtered.count) photos")
                        .font(AGTheme.readoutFont(size: 11))
                        .foregroundStyle(AGTheme.muted)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)

                if filtered.isEmpty {
                    ContentUnavailableView(
                        "No Captures Yet",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Photos captured in OPcamera are preserved with untouched originals and non-destructive recipes.")
                    )
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(filtered) { item in
                                Button {
                                    selectedItem = item
                                } label: {
                                    ZStack(alignment: .topTrailing) {
                                        IGAsyncThumbnailView(url: appState.library.urlForRendered(item))
                                            .frame(height: 120)
                                            .clipped()

                                        HStack(spacing: 3) {
                                            if item.isRAW { badge("RAW", color: AGTheme.amber) }
                                            if item.groupLabel?.contains("Styles 3") == true { badge("S3", color: .cyan) }
                                            if item.isLivePhoto { badge("LIVE", color: .white) }
                                            if item.isFavorite {
                                                Image(systemName: "heart.fill")
                                                    .font(.system(size: 10))
                                                    .foregroundStyle(.red)
                                            }
                                        }
                                        .padding(5)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .searchable(text: $searchText, prompt: "Search lens, look, mode")
            .navigationTitle("OPcamera Library")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
            }
            .sheet(item: $selectedItem) { item in
                AGEditorView(item: item)
            }
        }
    }

    private var filtered: [AGVaultItem] {
        appState.library.filteredItems(searchText: searchText, favoritesOnly: favoritesOnly, rawOnly: rawOnly, minRating: 0)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(AGTheme.readoutFont(size: 8, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(color, in: RoundedRectangle(cornerRadius: 3))
    }
}

/// Fast memory-safe thumbnail loader using `CGImageSourceCreateThumbnailAtIndex`
/// so opening the Library NEVER decodes full 48MP/18MP bitmaps into RAM!
private struct IGAsyncThumbnailView: View {
    let url: URL
    @State private var image: UIImage?

    private static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 180
        return c
    }()

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Rectangle().fill(AGTheme.surfaceElevated)
            }
        }
        .task(id: url) {
            if let cached = Self.cache.object(forKey: url as NSURL) {
                image = cached
                return
            }
            let targetURL = url
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                autoreleasepool {
                    guard let src = CGImageSourceCreateWithURL(targetURL as CFURL, nil) else { return nil }
                    let opts: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 300
                    ]
                    guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
                    return UIImage(cgImage: cg)
                }
            }.value
            if let decoded {
                Self.cache.setObject(decoded, forKey: targetURL as NSURL)
                image = decoded
            }
        }
    }
}
