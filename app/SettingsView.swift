import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: EngineModel
    @Environment(\.dismiss) private var dismiss
    @State private var showImporter = false

    private var versionText: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
            as? String) ?? "2.0.0"
    }

    private var importTypes: [UTType] {
        var types: [UTType] = [.plainText, .html]
        if let js = UTType(filenameExtension: "js") {
            types.insert(js, at: 0)
        }
        return types
    }

    var body: some View {
        NavigationStack {
            List {
                targetSection
                memorySection
                backgroundSection
                overlaySection
                mcpSection
                scriptsSection
                loggingSection
                dangerSection
                aboutSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: importTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    if let url = urls.first {
                        model.importScript(url: url)
                    }
                case .failure(let error):
                    model.scriptError = "Import failed: \(error.localizedDescription)"
                }
            }
        }
    }

    private func valueRow(_ title: String, _ value: String,
                          color: Color = .secondary) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
            Spacer(minLength: 8)
            Text(value)
                .foregroundColor(color)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.footnote)
    }

    // MARK: Sections

    private var targetSection: some View {
        Section {
            valueRow("Attached", model.attachedLabel,
                     color: model.attachedPid > 0 ? .primary : .secondary)
            if model.attachedPid > 0 {
                valueRow("Credentials", model.attachedCredentialsLabel, color: .primary)
                valueRow("Kernel address", model.attachedKaddrHex, color: .primary)
            }
            if model.lastAttachPid > 0 {
                valueRow("Last selected",
                         "\(model.lastAttachName.isEmpty ? "?" : model.lastAttachName) (pid \(model.lastAttachPid))")
            }
            Toggle(isOn: Binding(
                get: { model.processDetailsEnabled },
                set: { model.setProcessDetailsEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Fetch details on row tap (experimental)")
                    Text(model.processDetailsEnabled
                         ? "Picker is lightweight; tapping a row loads path/app info for that process only."
                         : "OFF: pid/name/uid/gid/kaddr only; tapping a row attaches directly.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            NavigationLink {
                ProcessPickerView(model: model)
            } label: {
                Label("Choose target process…", systemImage: "list.bullet.rectangle")
            }
            if !model.processError.isEmpty {
                Text(model.processError)
                    .font(.footnote)
                    .foregroundColor(KRWTheme.danger)
            }
        } header: {
            Text("Target Process")
        } footer: {
            Text("No automatic attachment: Run Exploit and app launch never select or attach a target; you must pick one manually here. The picker opens with a lightweight pid/name/uid/gid/kaddr list and never bulk-loads paths or app metadata. With lazy details ON, tapping a row fetches path, app name/bundle id, and ppid for that single process and shows an Attach button. Turn it OFF for a metadata-free fallback where tapping a row attaches directly. The last selection is only highlighted for convenience.")
        }
    }

    private var memorySection: some View {
        Section {
            valueRow("Read-only mode",
                     model.writeEnabled ? "OFF (opt-in)" : "ON (default)",
                     color: model.writeEnabled ? KRWTheme.warning : KRWTheme.success)
            Toggle(isOn: Binding(
                get: { model.writeEnabled || model.writeBusy },
                set: { model.setWriteAccess($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Allow memory writes (opt-in)")
                    Text(model.writeBusy ? "Running readback self-test…" : model.writeStatus)
                        .font(.caption)
                        .foregroundColor(writeStatusColor)
                }
            }
            .disabled(model.busy || !model.ready)
        } header: {
            Text("Memory")
        } footer: {
            Text("Read-only is the default. Enabling writes runs a write/readback self-test on KRW Engine's own marker; if it fails, the gate stays closed. setValue/editAll and MCP write tools are refused while read-only. No injection into target processes.")
        }
    }

    private var writeStatusColor: Color {
        if model.writeEnabled { return KRWTheme.warning }
        if model.writeStatus.contains("failed") || model.writeStatus.contains("failed:") {
            return KRWTheme.danger
        }
        if model.writeStatus == "Run Exploit first" { return KRWTheme.warning }
        return .secondary
    }

    private var backgroundSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.keepAliveEnabled },
                set: { model.setKeepAlivePreference($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Keep-alive in background")
                    Text(model.keepAliveStatus)
                        .font(.caption)
                        .foregroundColor(keepAliveStatusColor)
                }
            }
        } header: {
            Text("Background")
        } footer: {
            Text("Default ON. After a successful exploit, KRW Engine plays a silent audio loop (UIBackgroundModes audio, AVAudioSession playback + mixWithOthers) so the engine and MCP server keep working while another app is in front. When OFF, moving to the background stops the MCP server and deinitializes KRW.")
        }
    }

    private var keepAliveStatusColor: Color {
        if model.keepAliveActive { return KRWTheme.success }
        if model.keepAliveStatus.hasPrefix("ON (failed") { return KRWTheme.danger }
        if model.keepAliveEnabled { return KRWTheme.warning }
        return .secondary
    }

    private var overlaySection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.floatingIconEnabled },
                set: { model.setFloatingIconEnabled($0) }
            )) {
                Text("Show floating icon")
            }
            Picker("Icon position", selection: Binding(
                get: { model.overlayIconPosition },
                set: { model.setOverlayIconPosition($0) }
            )) {
                Text("Right center (default)").tag("right-center")
                Text("Left center").tag("left-center")
                Text("Right top").tag("right-top")
                Text("Left top").tag("left-top")
            }
            Picker("Menu initial size", selection: Binding(
                get: { model.overlayMenuSize },
                set: { model.setOverlayMenuSize($0) }
            )) {
                Text("370 × 420 (default)").tag("370x420")
                Text("370 × 600").tag("370x600")
                Text("340 × 460").tag("340x460")
            }
            valueRow("Overlay status", "Not available — Phase 2")
        } header: {
            Text("Overlay (Phase 2)")
        } footer: {
            Text("Reserved for the Phase 2 SpringBoard overlay (H5GG GlobalView-style icon + HTML mod menu). These preferences are stored now and will be applied when the overlay ships. No overlay is installed in Phase 1.")
        }
    }

    private var mcpSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.mcpRunning || model.mcpBusy },
                set: { model.setMCPEnabled($0) }
            )) {
                Text(model.mcpBusy ? "MCP server (starting…)" : "MCP server")
            }
            .disabled(model.mcpBusy)
            HStack {
                Text("Port")
                Spacer()
                TextField("8765", text: Binding(
                    get: { model.mcpPortText },
                    set: { model.updateMCPPort($0) }
                ))
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 96)
                .disabled(model.mcpRunning || model.mcpBusy)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Server status")
                        .font(.footnote)
                    Spacer()
                    Text(model.mcpRunning ? "Listening" :
                            (model.mcpBusy ? "Starting…" : "Stopped"))
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(model.mcpRunning ? KRWTheme.success :
                            (model.mcpBusy ? KRWTheme.warning : .secondary))
                }
                Text("Connection URL (LAN)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(model.mcpEndpoint)
                    .font(KRWTheme.mono)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Token (random each launch)")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(model.mcpToken)
                    .font(KRWTheme.mono)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 12) {
                    Button {
                        UIPasteboard.general.string = model.mcpEndpoint
                    } label: {
                        Label("Copy URL", systemImage: "doc.on.doc")
                    }
                    Button {
                        UIPasteboard.general.string = model.mcpToken
                    } label: {
                        Label("Copy Token", systemImage: "key")
                    }
                }
                .font(.caption)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.vertical, 4)
            if !model.mcpError.isEmpty {
                Text(model.mcpError)
                    .font(.footnote)
                    .foregroundColor(KRWTheme.danger)
            }
        } header: {
            Text("MCP Server (LAN)")
        } footer: {
            Text("JSON-RPC 2.0 over Streamable HTTP at POST /mcp (Bearer or X-API-Key). Default port 8765, default ON (token required; turn OFF here if not needed). The token is random per launch and is never written to the log. Read-only tools work without opt-in; write tools follow the Memory gate. The server stays reachable in the background only while keep-alive is active. On Home the Ready card shows the live MCP URL or OFF.")
        }
    }

    private var scriptsSection: some View {
        Section {
            if model.scripts.isEmpty {
                Text("No scripts in Documents/scripts")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            ForEach(model.scripts) { script in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(script.name)
                            .font(.subheadline)
                        Text("\(script.size) bytes · \(scriptDate(script.modified))")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        model.deleteScript(named: script.name)
                    } label: {
                        Image(systemName: "trash")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Delete \(script.name)")
                }
            }
            Button {
                showImporter = true
            } label: {
                Label("Import .js / .html…", systemImage: "square.and.arrow.down")
            }
            if !model.scriptError.isEmpty {
                Text(model.scriptError)
                    .font(.footnote)
                    .foregroundColor(KRWTheme.danger)
            }
        } header: {
            Text("Scripts")
        } footer: {
            Text("Saved in Documents/scripts and visible to MCP save_script/read_script/list_scripts and the Phase 2 overlay menu. Cheat-specific settings belong in H5GG-compatible HTML/JS mods, not in the app.")
        }
    }

    private var loggingSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { model.logSaveEnabled },
                set: { model.setLogSaveEnabled($0) }
            )) {
                Text("Save log to krw-engine.log")
            }
            Text(KRELogFilePath())
                .font(.system(.caption2, design: .monospaced))
                .foregroundColor(.secondary)
                .textSelection(.enabled)
        } header: {
            Text("Logging")
        } footer: {
            Text("Logs are always kept in memory (latest 800 lines) and shown on Home. Turn off to stop appending to Documents/krw-engine.log.")
        }
    }

    private var dangerSection: some View {
        Section {
            Button {
                model.restartExploit()
            } label: {
                Label("Re-Exploit (stop → run)", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(model.busy || model.exploitState == .running)
            Button(role: .destructive) {
                model.stopExploit()
            } label: {
                Label("Stop / Cleanup", systemImage: "stop.circle")
            }
            .disabled(model.busy || model.exploitState == .idle)
        } header: {
            Text("Danger Zone")
        } footer: {
            Text("Stop restores kernel state, clears scan results and the JS context, closes the write gate, and releases the attached target. Re-Exploit stops an active session first and then starts a fresh exploit.")
        }
    }

    private var aboutSection: some View {
        Section {
            valueRow("App version", "v\(versionText)", color: .primary)
            valueRow("Engine", KREEngineVersion(), color: .primary)
            valueRow("Phase", "Phase 1 — native app, engine core, LAN MCP", color: .primary)
        } header: {
            Text("About")
        } footer: {
            Text("KRW Engine v2 clean rebuild. Terminus kernel R/W, H5GG-compatible JS API, and H5GG HTML assets (MIT). Target: iPhone 17 (iPhone18,3) / iOS 27.2.1 (24B156), non-jailbroken. Real-device validation is still required.")
        }
    }

    private func scriptDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
