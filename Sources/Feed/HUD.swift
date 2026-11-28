import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Bottom-left overlay: the page's identity and title, plus the two actions
/// worth having on a device in your hand — copy the id, mark a dislike.
struct FeedDebugHUD: View {
    @ObservedObject var store: FeedStreamStore

    @State private var copied = false
    @State private var dislikedIds: Set<String> = []

    var body: some View {
        if let video = store.items.first(where: { $0.streamId == store.activeStreamId })?.video {
            VStack(alignment: .leading, spacing: 9) {
                header(video)
                if !video.title.isEmpty {
                    Text(video.title)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(11)
            .frame(maxWidth: 296, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .environment(\.colorScheme, .dark)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.5)
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, 14)
            .padding(.bottom, 28)
        }
    }

    // MARK: - Header

    private func header(_ video: VideoItem) -> some View {
        HStack(spacing: 6) {
            Text(AppVersion.displayString)
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.45))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 3, style: .continuous))

            Button {
                copy(video.id)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 8, weight: .bold))
                    Text(copied ? "已复制" : Self.shortID(video.id))
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                }
                .foregroundStyle(copied ? DuloCoral : .white.opacity(0.85))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            let isDisliked = dislikedIds.contains(video.id)
            iconButton(
                isDisliked ? "heart.slash.fill" : "hand.thumbsdown",
                tint: isDisliked ? DuloCoral : .white.opacity(0.55)
            ) {
                guard !isDisliked else { return }
                recordDislike(video.id)
            }
        }
    }

    // MARK: - Pieces

    private func iconButton(_ symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 20)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    /// Ids are long and the interesting end is the suffix Douyin's own tooling
    /// prints, so show the tail instead of the head.
    private static func shortID(_ id: String) -> String {
        guard id.count > 12 else { return id }
        return "…" + id.suffix(10)
    }

    // MARK: - Actions

    private func copy(_ id: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = id
        #endif
        withAnimation(.easeInOut(duration: 0.15)) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(.easeInOut(duration: 0.15)) { copied = false }
        }
    }

    private func recordDislike(_ id: String) {
        withAnimation(.easeInOut(duration: 0.15)) { dislikedIds.insert(id) }
        guard let url = URL(string: "\(AppSettings.assetsBaseUrl)/dislike/\(id)") else { return }
        var request = URLRequest(url: url, cachePolicy: .useProtocolCachePolicy, timeoutInterval: 10)
        request.httpMethod = "POST"
        // The sink's own append is the record of a dislike; no client store needed.
        Task.detached {
            _ = try? await URLSession.shared.data(for: request)
        }
    }
}
