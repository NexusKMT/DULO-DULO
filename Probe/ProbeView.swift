import Foundation
import SwiftUI

struct ProbeView: View {
    @StateObject private var runner = ProbeRunner()

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("Clip", selection: $runner.selectedClipID) {
                        ForEach(ProbeClip.all) { clip in
                            Text(clip.title).tag(clip.id)
                        }
                    }
                    Picker("Mode", selection: $runner.mode) {
                        ForEach(ProbeMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Stepper("Players: \(runner.playerCount)", value: $runner.playerCount, in: 1...16)
                    Button(runner.isRunning ? "Stop" : "Start") {
                        if runner.isRunning {
                            runner.stop()
                        } else {
                            runner.start()
                        }
                    }
                    .disabled(!runner.isRunning && runner.selectedClip?.url == nil)
                }

                Section {
                    if let clip = runner.selectedClip {
                        Text(clip.detail)
                            .font(.caption)
                        Text(clip.source)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(runner.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("Players") {
                    ForEach(runner.rows) { row in
                        HStack {
                            Text("#\(row.id)")
                                .monospacedDigit()
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(row.status) · \(row.frames) frames")
                                Text("\(row.fps, specifier: "%.1f") fps · ready \(row.ready ? "yes" : "no")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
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
                    Text("Telemetry: 192.168.2.6:8099/probe")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("A9 Decode Probe")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Stop") {
                        runner.stop()
                    }
                    .disabled(!runner.isRunning)
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onDisappear {
            runner.stop()
        }
    }
}
