//
//  Components.swift
//  Moect
//

import SwiftUI
import UIKit

final class ImageCache {
    static let shared = ImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 120
    }

    func image(for path: String) -> UIImage? {
        cache.object(forKey: path as NSString)
    }

    func store(_ image: UIImage, for path: String) {
        cache.setObject(image, forKey: path as NSString)
    }
}

struct AvatarView: View {
    let name: String
    let path: String?
    var size: CGFloat = 46
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: AvatarView.colors(for: name),
                                   startPoint: .topLeading,
                                   endPoint: .bottomTrailing)
                    Text(String(name.isEmpty ? "?" : name.prefix(1)))
                        .font(.system(size: size * 0.42, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .task(id: path) {
            guard let path, !path.isEmpty else {
                image = nil
                return
            }
            if let cached = ImageCache.shared.image(for: path) {
                image = cached
                return
            }
            let loaded = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: path)
            }.value
            if let loaded {
                ImageCache.shared.store(loaded, for: path)
            }
            image = loaded
        }
        .accessibilityHidden(true)
    }

    static func colors(for name: String) -> [Color] {
        let palette: [[Color]] = [
            [Color(red: 0.03, green: 0.76, blue: 0.38), Color(red: 0.10, green: 0.62, blue: 0.86)],
            [Color(red: 0.55, green: 0.36, blue: 0.96), Color(red: 0.93, green: 0.34, blue: 0.62)],
            [Color(red: 0.96, green: 0.55, blue: 0.16), Color(red: 0.95, green: 0.30, blue: 0.30)],
            [Color(red: 0.13, green: 0.59, blue: 0.95), Color(red: 0.22, green: 0.82, blue: 0.75)],
            [Color(red: 0.45, green: 0.45, blue: 0.90), Color(red: 0.26, green: 0.66, blue: 0.96)],
        ]
        var hash: UInt64 = 1469598103934665603
        for byte in name.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1099511628211
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

struct LocalImage: View {
    let path: String?
    var contentMode: ContentMode = .fill
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                ZStack {
                    Color(.secondarySystemFill)
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .task(id: path) {
            guard let path, !path.isEmpty else {
                image = nil
                return
            }
            if let cached = ImageCache.shared.image(for: path) {
                image = cached
                return
            }
            let loaded = await Task.detached(priority: .utility) {
                UIImage(contentsOfFile: path)
            }.value
            if let loaded {
                ImageCache.shared.store(loaded, for: path)
            }
            image = loaded
        }
    }
}

struct NoticeBanner: View {
    let text: String
    var symbol: String = "checkmark.circle.fill"

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.green)
            Text(text)
                .font(.subheadline)
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
        .padding(.horizontal, 20)
    }
}

struct TagBadge: View {
    let text: String
    var tint: Color = .green

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 24)
    }
}
