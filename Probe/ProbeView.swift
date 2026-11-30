import Foundation
import SwiftUI

struct ProbeView: View {
    @StateObject private var runner = ProbeRunner()

    var body: some View {
        NavigationView {
            Form {
                Section("设备") {
                    LabeledRow("型号", runner.deviceName)
                    LabeledRow("预设", runner.preset.name)
                    LabeledRow("任务", "\(runner.preset.tasks.count) 项 · 约 \(runner.preset.estimatedMinutes) 分钟")
                }

                Section("一键预设") {
                    Button {
                        if runner.isSuiteRunning {
                            runner.stopSuite()
                        } else {
                            runner.startPreset()
                        }
                    } label: {
                        Label(
                            runner.isSuiteRunning ? "停止预设" : "开始预设",
                            systemImage: runner.isSuiteRunning ? "stop.circle.fill" : "play.circle.fill"
                        )
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(runner.isSuiteRunning ? .red : .accentColor)

                    Text(runner.suiteStatus)
                        .font(.footnote)
                        .foregroundStyle(.secondary)

                    if let current = runner.currentTaskRun {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(current.task.title)
                                .font(.subheadline.weight(.semibold))
                            Text(current.task.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            ProgressView(value: runner.currentTaskProgress)
                            Text("剩余 \(Int(ceil(runner.currentTaskRemaining))) 秒")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if runner.cooldownRemaining > 0 {
                        Text("冷却 \(Int(ceil(runner.cooldownRemaining))) 秒")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("任务队列") {
                    ForEach(Array(runner.taskRuns.enumerated()), id: \.element.id) { index, taskRun in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(index + 1)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 20, alignment: .leading)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(taskRun.task.title)
                                    .font(.subheadline)
                                Text(taskRun.task.detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(taskRun.state.title)
                                .font(.caption)
                                .foregroundStyle(stateColor(taskRun.state))
                        }
                    }
                }

                if !runner.rows.isEmpty {
                    Section("播放器") {
                        ForEach(runner.rows) { row in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text("#\(row.id)")
                                        .monospacedDigit()
                                    Spacer()
                                    Text("\(row.status) · \(row.frames) frames")
                                    Text("\(row.fps, specifier: "%.1f") fps")
                                        .monospacedDigit()
                                }
                                Text("\(row.timeControl) · buffer empty \(row.bufferEmpty ? "yes" : "no") · keep up \(row.likelyToKeepUp ? "yes" : "no")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if !row.waitingReason.isEmpty {
                                    Text(row.waitingReason)
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                                if let error = row.error {
                                    Text(error)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                        }
                    }
                }

                Section {
                    Text("遥测：192.168.2.6:8099/probe")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("运行期间保持前台，屏幕会自动常亮。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Dulo Probe")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("停止") {
                        runner.stopSuite()
                    }
                    .disabled(!runner.isSuiteRunning && !runner.isRunning)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onDisappear {
            runner.stopSuite()
        }
    }

    private func stateColor(_ state: ProbeTaskState) -> Color {
        switch state {
        case .done: return .green
        case .running: return .accentColor
        case .failed: return .red
        case .cancelled: return .gray
        case .pending, .cooling: return .gray
        }
    }
}

private struct LabeledRow: View {
    let title: String
    let value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
    }
}
