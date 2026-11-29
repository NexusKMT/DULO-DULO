import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

/// Portrait, zero-UI vertical video feed. Port of the Android `FeedScreen`.
@MainActor
struct FeedScreen: View {
    @ObservedObject var viewModel: FeedViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var store: FeedStreamStore?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let store {
                #if canImport(UIKit)
                VerticalPager(store: store, viewModel: viewModel)
                    .ignoresSafeArea()
                #endif
            }
            if viewModel.videos.isEmpty && !viewModel.isLoading {
                statusOverlay
            }
        }
        .task(id: viewModel.videos.isEmpty) {
            if store == nil && !viewModel.videos.isEmpty {
                let created = FeedStreamStore(videos: viewModel.videos)
                store = created
                // Shards land after the first page is already playing; hand them
                // to the live queue instead of rebuilding the stream.
                viewModel.onMoreVideos = { [weak created] items in
                    created?.appendVideos(items)
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            updateIdleTimer(phase: phase)
        }
        .onChange(of: viewModel.videos.isEmpty) { _ in
            updateIdleTimer(phase: scenePhase)
        }
        .onAppear {
            updateIdleTimer(phase: scenePhase)
        }
        .onDisappear {
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = false
            #endif
        }
    }

    /// Manages the display idle timer for immersive full-screen browsing (Douyin/TikTok style).
    /// Keeps display awake while actively viewing feed content in foreground; immediately
    /// releases idle timer assertion upon backgrounding or leaving feed.
    private func updateIdleTimer(phase: ScenePhase) {
        #if canImport(UIKit)
        let shouldKeepAwake = (phase == .active) && !viewModel.videos.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != shouldKeepAwake {
            UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
        }
        #endif
    }

    /// Empty/error state, mirroring the Android feed's retry surface.
    private var statusOverlay: some View {
        VStack(spacing: 16) {
            Text(viewModel.error ?? "未检测到局域网视频")
                .foregroundStyle(.white.opacity(0.7))
            Button {
                viewModel.loadFeed()
            } label: {
                Text("重试")
                    .foregroundStyle(.white)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .background(Color(red: 0xEF / 255.0, green: 0x51 / 255.0, blue: 0x42 / 255.0))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
        }
    }
}
