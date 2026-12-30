import SwiftUI
import UIKit

struct HomeView: View {
    @EnvironmentObject private var model: EngineModel
    @State private var showSettings = false
    @State private var logExpanded = true

    private var versionText: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String) ?? "2.0.0"
    }

    var body: some View {
        ZStack {
            KRWTheme.background.ignoresSafeArea()
            NavigationStack {
                ScrollView {
                    VStack(spacing: 16) {
                        header
                        statusCard
                        logCard
                    }
                    .padding(16)
                }
                .background(KRWTheme.background.ignoresSafeArea())
                .navigationTitle("KRW Engine")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button {
                            showSettings = true
                        } label: {
                            Image(systemName: "gearshape.fill")
                        }
                        .accessibilityLabel("Settings")
                    }
                }
                .sheet(item: $model.autoAttachPrompt) { prompt in
                    NavigationStack {
                        ProcessPickerView(
                            model: model,
                            mode: .autoAttach(prompt.candidates),
                            onFinish: { model.autoAttachPrompt = nil }
                        )
                    }
                    .preferredColorScheme(.dark)
                }
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
        }
    }

    private var header: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "scope").foregroundColor(KRWTheme.accent)
                Text("KRW Engine").font(.title2.bold())
                Text("v\(versionText)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Text(model.deviceSummary)
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            if model.exploitState != .ready {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.mcpRunning ? KRWTheme.success :
                                (model.mcpBusy ? KRWTheme.warning : .secondary))
                        .frame(width: 7, height: 7)
                    Text(mcpSummaryText)
                        .font(.caption2)
                        .foregroundColor(model.mcpRunning ? KRWTheme.accent : .secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private var mcpSummaryText: String {
        if model.mcpRunning { return "MCP \(model.mcpEndpoint)" }
        if model.mcpBusy { return "MCP starting…" }
        return "MCP OFF — enable in Settings"
    }

    // MARK: Status card

    private var stateColor: Color {
        switch model.exploitState {
        case .idle: return .secondary
        case .running: return KRWTheme.accent
        case .ready: return KRWTheme.success
        case .failed: return KRWTheme.danger
        }
    }

    private var stateBadge: String {
        switch model.exploitState {
        case .idle: return "Kernel R/W off"
        case .running: return "Kernel R/W starting"
        case .ready: return "Kernel R/W active"
        case .failed: return "Kernel R/W off"
        }
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 9, height: 9)
                Text(model.exploitState.title)
                    .font(.headline)
                    .foregroundColor(stateColor)
                Spacer()
                Text(stateBadge)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            switch model.exploitState {
            case .idle:
                idleView
            case .running:
                runningView
            case .ready:
                readyView
            case .failed:
                failedView
            }
            if model.stopping {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Stopping / cleaning up…")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
        }
        .krwCard()
    }

    private var idleView: some View {
        VStack(spacing: 14) {
            Text("No kernel session is active. Run Exploit to recover the KASLR slide, run the ANE primitive, establish the carrier, and verify process-memory access.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                model.runExploit()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "bolt.fill")
                    Text("Run Exploit").font(.title3.bold())
                }
                .frame(maxWidth: .infinity, minHeight: 60)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(KRWTheme.accent)
            .foregroundColor(Color.black.opacity(0.88))
            .disabled(model.busy)
            Text("Read-only by default · No injection into target processes · Keep-alive starts after success")
                .font(.caption2)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
    }

    private var runningView: some View {
        let steps = ["KASLR", "ANE", "Carrier", "Ready"]
        let current = model.phase.stepIndex
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ProgressView()
                Text(model.phase == .layout ? "Layout / self-test" : "Exploit running")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(KRWTheme.accent)
                Spacer()
                Text("Step \(current + 1)/4")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            VStack(spacing: 10) {
                ForEach(0..<steps.count, id: \.self) { index in
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(index <= current ? KRWTheme.accent.opacity(0.22) : Color.white.opacity(0.06))
                                .frame(width: 24, height: 24)
                            if index < current {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(KRWTheme.success)
                            } else if index == current {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundColor(KRWTheme.accent)
                            } else {
                                Text("\(index + 1)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                        Text(steps[index])
                            .font(.subheadline.weight(index == current ? .semibold : .regular))
                            .foregroundColor(index <= current ? .primary : .secondary)
                        Spacer()
                        if index < current {
                            Text("done").font(.caption2).foregroundColor(KRWTheme.success)
                        } else if index == current {
                            Text("in progress").font(.caption2).foregroundColor(KRWTheme.accent)
                        }
                    }
                }
            }
            if !model.phaseDetail.isEmpty {
                Text(model.phaseDetail)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .krwInsetBox()
            }
            Text("Keep the app in the foreground until the exploit finishes.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var readyView: some View {
        VStack(alignment: .leading, spacing: 10) {
            statusRow("Kernel slide", model.kernelSlide)
            statusRow("Kernel base", model.kernelBase)
            statusRow("Carrier", model.carrier)
            HStack(alignment: .top, spacing: 8) {
                Text("Target process")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(model.attachedLabel)
                        .font(.footnote)
                        .foregroundColor(model.attachedPid > 0 ? .primary : KRWTheme.warning)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                    if model.attachedPid > 0 {
                        Text(model.attachedCredentialsLabel)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                        Text(model.attachedKaddrHex)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                }
                NavigationLink {
                    ProcessPickerView(model: model, mode: .manual)
                } label: {
                    Text("Change")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(KRWTheme.accent)
                }
                .accessibilityLabel("Change target process")
            }
            statusRow("Keep-alive", model.keepAliveStatus,
                      valueColor: keepAliveColor)
            statusRow("Overlay", "Off — Phase 2")
            statusRow("MCP server",
                      model.mcpRunning ? model.mcpEndpoint :
                        (model.mcpBusy ? "Starting…" : "OFF — enable in Settings"),
                      valueColor: model.mcpRunning ? KRWTheme.accent : .secondary)
            if !model.mcpError.isEmpty {
                Text(model.mcpError)
                    .font(.caption2)
                    .foregroundColor(KRWTheme.danger)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Button {
                    model.restartExploit()
                } label: {
                    Label("Re-Exploit", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .disabled(model.busy)
                Button(role: .destructive) {
                    model.stopExploit()
                } label: {
                    Label("Stop / Cleanup", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(KRWTheme.danger)
                .disabled(model.busy)
            }
            .font(.caption.weight(.semibold))
            Text("External kernel R/W only. The target process is never injected. Writes stay disabled until enabled in Settings.")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var keepAliveColor: Color {
        if model.keepAliveActive { return KRWTheme.success }
        if model.keepAliveStatus.contains("failed") { return KRWTheme.danger }
        if model.keepAliveStatus.hasPrefix("ON") { return KRWTheme.warning }
        return .secondary
    }

    private var failedView: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !model.failureStage.isEmpty {
                Text("Failed during: \(model.failureStage)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            ScrollView {
                Text(model.failureText)
                    .font(KRWTheme.mono)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 150)
            .krwInsetBox()
            HStack(spacing: 10) {
                Button {
                    UIPasteboard.general.string =
                        "Stage: \(model.failureStage)\n\(model.failureText)"
                    KRELogWrite("[ui] error copied to clipboard")
                } label: {
                    Label("Copy Error", systemImage: "doc.on.doc")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button {
                    model.runExploit()
                } label: {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(KRWTheme.accent)
                .foregroundColor(Color.black.opacity(0.88))
                .disabled(model.busy)
            }
            .font(.caption.weight(.semibold))
        }
    }

    private func statusRow(_ label: String, _ value: String,
                           valueColor: Color = .primary) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.footnote)
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(.footnote)
                .foregroundColor(valueColor)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }

    // MARK: Log card

    private var logCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    withAnimation { logExpanded.toggle() }
                } label: {
                    Label("Log", systemImage: logExpanded ? "chevron.down" : "chevron.right")
                        .font(.headline)
                }
                .buttonStyle(.plain)
                Spacer()
                Button {
                    UIPasteboard.general.string = model.logText
                    KRELogWrite("[ui] log copied to clipboard")
                } label: {
                    Label("Copy", systemImage: "doc.on.doc")
                }
                .font(.caption)
                ShareLink(item: model.logShareText) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                .font(.caption)
                Button(role: .destructive) {
                    model.clearLog()
                } label: {
                    Image(systemName: "trash")
                }
                .font(.caption)
                .accessibilityLabel("Clear log")
            }
            if logExpanded {
                ScrollView {
                    Text(model.logText)
                        .font(KRWTheme.monoSmall)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 240)
                .krwInsetBox()
            }
            Text(model.logFileNote)
                .font(.caption2)
                .foregroundColor(.secondary)
                .lineLimit(2)
        }
        .krwCard()
    }
}
