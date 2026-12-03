import CoreGraphics
import Foundation
import SwiftUI

// 说明：全部使用 iOS 15 可用 API（overlay(alignment:content:)、Font.system(_:design:)、
// onTapGesture、@State、@ObservedObject）。未使用 NavigationStack / @Observable / Regex 字面量。
// 常量一律写成 static，避免私有实例存储属性影响合成初始化器；两个 View 都提供显式 init。

struct StatsOverlay: View {
    @ObservedObject private var model: StatsModel

    private static let maxLines = 8

    init(model: StatsModel) {
        _model = ObservedObject(wrappedValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(visibleLines, id: \.self) { line in
                // 宽度锁死在父视图整宽：面板不跟着数字长短伸缩，只有高度随换行变。
                Text(line)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.system(.caption2, design: .monospaced))
        .foregroundColor(.white.opacity(0.92))
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.55))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var visibleLines: [String] {
        Array(model.lines.prefix(Self.maxLines))
    }
}

struct StatsOverlayModifier: ViewModifier {
    @ObservedObject private var model: StatsModel
    @State private var tapTimestamps: [Date] = []

    private static let tapWindow: TimeInterval = 3
    private static let requiredTaps = 5
    private static let tapAreaSize: CGFloat = 60

    init(model: StatsModel) {
        _model = ObservedObject(wrappedValue: model)
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                if model.isVisible {
                    StatsOverlay(model: model)
                }
            }
            .overlay(alignment: .bottomLeading) {
                tapArea
            }
    }

    private var tapArea: some View {
        Color.clear
            .frame(width: Self.tapAreaSize, height: Self.tapAreaSize)
            .contentShape(Rectangle())
            .onTapGesture {
                registerTap()
            }
    }

    private func registerTap() {
        let now = Date()
        var timestamps = tapTimestamps.filter { now.timeIntervalSince($0) <= Self.tapWindow }
        timestamps.append(now)
        if timestamps.count >= Self.requiredTaps {
            tapTimestamps = []
            model.toggle()
        } else {
            tapTimestamps = timestamps
        }
    }
}

extension View {
    func statsOverlay(model: StatsModel = StatsModel.shared) -> some View {
        modifier(StatsOverlayModifier(model: model))
    }
}
