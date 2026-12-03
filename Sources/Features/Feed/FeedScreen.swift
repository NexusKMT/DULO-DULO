import SwiftUI

#if canImport(UIKit)
import UIKit
#endif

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
        .statsOverlay()
        .task(id: viewModel.videos) {
            guard !viewModel.videos.isEmpty else {
                store = nil
                return
            }
            store = FeedStreamStore(videos: viewModel.videos)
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

    private func updateIdleTimer(phase: ScenePhase) {
        #if canImport(UIKit)
        let shouldKeepAwake = (phase == .active) && !viewModel.videos.isEmpty
        if UIApplication.shared.isIdleTimerDisabled != shouldKeepAwake {
            UIApplication.shared.isIdleTimerDisabled = shouldKeepAwake
        }
        #endif
    }

    private var statusOverlay: some View {
        VStack(spacing: 16) {
            Text(viewModel.error ?? "未检测到局域网视频")
                .foregroundStyle(.white.opacity(0.7))
            Button {
                viewModel.loadFeed(forceReload: true)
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
