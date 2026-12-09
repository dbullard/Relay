import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where Person and Team Assignments modules get people's photos.
enum PersonPhotoSource: String, Codable, CaseIterable, Identifiable, Equatable {
    /// The person photo folder chosen in Relay's settings (matched by name).
    case localFolder
    /// The person's Planning Center profile photo (or Planning Center's initials image).
    case planningCenter
    /// The photo folder first; Planning Center for anyone not in it.
    case localThenPlanningCenter

    var id: String { rawValue }

    var title: String {
        switch self {
        case .localFolder: return "Photo folder"
        case .planningCenter: return "Planning Center"
        case .localThenPlanningCenter: return "Folder, then Planning Center"
        }
    }

    var usesLocalFolder: Bool { self != .planningCenter }
    var usesPlanningCenter: Bool { self != .localFolder }

    static let settingsFootnote = "Photo folder matches image files to names, using the Person Images Folder in Dashboard Settings > General. Planning Center uses each person's profile photo."
}

/// Loads Planning Center avatar images (public links on avatars.planningcenteronline.com,
/// served with a one-year cache lifetime). Decoded images stay in memory; the bytes also
/// land in the shared URL cache, so a relaunch rarely downloads them again.
enum PCOAvatarImageLoader {
    #if os(macOS)
    typealias PlatformImage = NSImage
    #else
    typealias PlatformImage = UIImage
    #endif

    private nonisolated(unsafe) static let cache: NSCache<NSString, PlatformImage> = {
        let cache = NSCache<NSString, PlatformImage>()
        cache.countLimit = 200
        return cache
    }()

    /// A usable https link, or nil.
    nonisolated static func url(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty,
              let url = URL(string: raw), url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    /// The link asking Planning Center's avatar server for a square image `pixelSize` wide.
    ///
    /// Avatar links end in `?g=224x224#` (a resize request); the server honours other sizes,
    /// so a full-tile Person background can ask for more than the 224 px thumbnail. Links
    /// from other hosts, or without a `g` size, come back unchanged.
    nonisolated static func url(from raw: String?, pixelSize: Int) -> URL? {
        guard let url = url(from: raw) else { return nil }
        guard url.host?.lowercased() == "avatars.planningcenteronline.com",
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var items = components.queryItems,
              let index = items.firstIndex(where: { $0.name == "g" }) else { return url }
        let size = min(max(pixelSize, 32), 1024)
        items[index].value = "\(size)x\(size)#"
        components.queryItems = items
        // URLComponents leaves "#" alone inside a query value; the server needs it escaped.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "#", with: "%23")
        return components.url ?? url
    }

    /// True for Planning Center's generated initials image, used when a person has no photo.
    nonisolated static func isInitialsImage(_ url: URL) -> Bool {
        url.path.lowercased().contains("/uploads/initials/")
    }

    /// A real profile photo link sized to `pixelSize`, or nil when the person has no photo
    /// (Relay draws its own initials, or keeps its own background, instead).
    nonisolated static func photoURL(from raw: String?, pixelSize: Int) -> URL? {
        guard let url = url(from: raw, pixelSize: pixelSize), !isInitialsImage(url) else { return nil }
        return url
    }

    nonisolated static func cachedImage(for url: URL) -> PlatformImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    /// The image at `url`, or nil when it can't be downloaded or decoded.
    nonisolated static func image(for url: URL) async -> PlatformImage? {
        if let cached = cachedImage(for: url) { return cached }
        var request = URLRequest(url: url)
        request.cachePolicy = .returnCacheDataElseLoad
        request.timeoutInterval = 15
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let image = PlatformImage(data: data) else { return nil }
        cache.setObject(image, forKey: url.absoluteString as NSString)
        return image
    }
}

/// A leader's round Planning Center photo. Shows a person symbol while loading, when there
/// is no photo, and (with a question mark) for a leader position nobody is scheduled for.
struct PCOLeaderAvatar: View {
    let leader: PCOItemLeaders.Leader
    let size: CGFloat
    let placeholderColor: Color

    @State private var image: PCOAvatarImageLoader.PlatformImage?

    init(leader: PCOItemLeaders.Leader, size: CGFloat, placeholderColor: Color) {
        self.leader = leader
        self.size = size
        self.placeholderColor = placeholderColor
        _image = State(initialValue: PCOAvatarImageLoader.url(from: leader.photoURL)
            .flatMap(PCOAvatarImageLoader.cachedImage(for:)))
    }

    var body: some View {
        ZStack {
            if let image {
                platformImage(image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: leader.isUnfilledPosition ? "person.crop.circle.badge.questionmark" : "person.crop.circle.fill")
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(placeholderColor)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .task(id: leader.photoURL) {
            guard let url = PCOAvatarImageLoader.url(from: leader.photoURL) else {
                image = nil
                return
            }
            if let loaded = await PCOAvatarImageLoader.image(for: url) {
                image = loaded
            }
        }
    }

    private func platformImage(_ image: PCOAvatarImageLoader.PlatformImage) -> Image {
        #if os(macOS)
        Image(nsImage: image)
        #else
        Image(uiImage: image)
        #endif
    }
}
