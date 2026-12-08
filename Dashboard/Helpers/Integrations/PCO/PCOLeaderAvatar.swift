import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
