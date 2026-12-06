import SwiftUI
import AppKit

private struct SendableAvatarImage: @unchecked Sendable {
    let image: NSImage?
}

@MainActor
private enum DecodedAvatarCache {
    static let images: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 128
        return cache
    }()
}

@MainActor
final class AvatarImage: ObservableObject {
    @Published var image: NSImage?
}

struct AgentAvatarView: View {
    @ObservedObject var store: ChatStore
    let avatarId: String
    var size: CGFloat = 36
    @StateObject private var loaded = AvatarImage()
    var body: some View {
        let cacheKey = store.avatarSessionKey + ":" + avatarId
        let displayImage = loaded.image ?? (store.hasConnection ? DecodedAvatarCache.images.object(forKey: cacheKey as NSString) : nil)
        ZStack {
            Color(nsColor: .controlBackgroundColor)
            if let image = displayImage {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit().padding(2)
            } else {
                Image(systemName: "person.crop.square").font(.system(size: size * 0.5)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.23))
        .accessibilityLabel("Agent 头像")
        .task(id: cacheKey + (store.hasConnection ? ":configured" : ":unconfigured")) {
            guard store.hasConnection else { loaded.image = nil; return }
            if let cached = DecodedAvatarCache.images.object(forKey: cacheKey as NSString) {
                if loaded.image !== cached { loaded.image = cached }
                return
            }
            loaded.image = nil
            let data = await store.avatarData(avatarId)
            guard !Task.isCancelled, let data else { return }
            let decoded = await Task.detached(priority: .userInitiated) {
                SendableAvatarImage(image: NSImage(data: data))
            }.value.image
            guard !Task.isCancelled, let decoded else { return }
            DecodedAvatarCache.images.setObject(decoded, forKey: cacheKey as NSString)
            loaded.image = decoded
        }
    }
}
