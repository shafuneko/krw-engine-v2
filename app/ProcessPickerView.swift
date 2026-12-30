import SwiftUI

struct ProcessPickerView: View {
    @ObservedObject var model: EngineModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var detailRow: KRWProcessRow?

    private var filtered: [KRWProcessRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return model.processes }
        return model.processes.filter { row in
            row.name.localizedCaseInsensitiveContains(query) ||
                row.displayName.localizedCaseInsensitiveContains(query) ||
                row.bundleIdentifier.localizedCaseInsensitiveContains(query) ||
                row.path.localizedCaseInsensitiveContains(query) ||
                row.kaddrHex.localizedCaseInsensitiveContains(query) ||
                row.nameSource.localizedCaseInsensitiveContains(query) ||
                String(row.pid).contains(query) ||
                String(row.ppid).contains(query) ||
                String(row.uid).contains(query) ||
                String(row.gid).contains(query)
        }
    }

    private var identifiedCount: Int {
        model.processes.filter { $0.hasBundleInfo || !$0.path.isEmpty }.count
    }

    var body: some View {
        List {
            if !model.ready {
                Section {
                    Text("Run Exploit first. The process list is read through kernel R/W.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            } else if model.processes.isEmpty && model.processError.isEmpty {
                Section {
                    HStack(spacing: 8) {
                        ProgressView()
                        Text("Loading lightweight process list…")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
            } else if !model.processError.isEmpty {
                Section {
                    Text(model.processError)
                        .font(.footnote)
                        .foregroundColor(KRWTheme.danger)
                }
            }
            if model.ready && !model.processes.isEmpty {
                Section {
                    if filtered.isEmpty {
                        Text("No matching process")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                    ForEach(filtered) { row in
                        processRow(row)
                    }
                } header: {
                    Text("\(model.processes.count) processes · lightweight list · \(identifiedCount) with details")
                } footer: {
                    Text(model.processDetailsEnabled
                         ? "Tap a row to fetch details for that process only (path, app name, bundle id, ppid). Metadata is never bulk-loaded when this screen opens. Tap Attach in the detail sheet to select the target."
                         : "Lazy details are OFF in Settings. Tapping a row attaches immediately using only pid/name/uid/gid/kaddr; no path or app-info lookup is performed.")
                }
            }
        }
        .searchable(text: $search, prompt: "Search name, app, bundle id, path, pid, uid")
        .navigationTitle("Select Target Process")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Refresh") {
                    model.loadProcesses()
                }
                .disabled(!model.ready)
            }
        }
        .onAppear {
            KRELogFootprint("picker-open")
            if model.ready {
                model.loadProcesses()
            }
        }
        .onDisappear {
            KRELogFootprint("picker-close")
        }
        .sheet(item: $detailRow) { row in
            ProcessDetailSheet(model: model, row: row) { chosen in
                model.selectProcess(chosen)
                detailRow = nil
                dismiss()
            }
            .preferredColorScheme(.dark)
        }
    }

    private func isLastSelection(_ row: KRWProcessRow) -> Bool {
        if model.lastAttachPid > 0 && row.pid == model.lastAttachPid { return true }
        if !model.lastAttachName.isEmpty &&
            row.name.caseInsensitiveCompare(model.lastAttachName) == .orderedSame {
            return true
        }
        return false
    }

    private func badgeTitle(_ row: KRWProcessRow) -> String {
        if row.hasBundleInfo { return "APP" }
        if row.uid == 0 { return "SYS" }
        return "USER"
    }

    private func badgeColor(_ row: KRWProcessRow) -> Color {
        if row.hasBundleInfo { return KRWTheme.accent }
        if row.uid == 0 { return .secondary }
        return KRWTheme.warning
    }

    private func handleTap(_ row: KRWProcessRow) {
        if model.processDetailsEnabled {
            detailRow = row
        } else {
            model.selectProcess(row)
            dismiss()
        }
    }

    @ViewBuilder
    private func processRow(_ row: KRWProcessRow) -> some View {
        Button {
            handleTap(row)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(row.hasBundleInfo ? row.displayTitle : row.name)
                            .font(.subheadline.weight(row.hasBundleInfo ? .semibold : .regular))
                            .lineLimit(2)
                        Text(badgeTitle(row))
                            .font(.system(size: 9, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .foregroundColor(badgeColor(row))
                            .background(badgeColor(row).opacity(0.16))
                            .clipShape(Capsule())
                        if isLastSelection(row) {
                            Text("Last")
                                .font(.system(size: 9, weight: .bold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .foregroundColor(KRWTheme.success)
                                .background(KRWTheme.success.opacity(0.16))
                                .clipShape(Capsule())
                        }
                    }
                    if row.hasBundleInfo {
                        Text("\(row.name) · \(row.credentialsLabel)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    } else {
                        Text(row.credentialsLabel)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    if !row.path.isEmpty {
                        Text(row.path)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Text(row.pathSource.isEmpty ? "kaddr \(row.kaddrHex)" :
                            "kaddr \(row.kaddrHex) · path:\(row.pathSource)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                }
                Spacer(minLength: 4)
                VStack(alignment: .trailing, spacing: 4) {
                    if row.pid == model.attachedPid {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(KRWTheme.success)
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(.primary)
    }
}

/// Fetches metadata for a single tapped process only. The Attach button is
/// always available even if metadata lookup fails.
struct ProcessDetailSheet: View {
    @ObservedObject var model: EngineModel
    let row: KRWProcessRow
    let onAttach: (KRWProcessRow) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var details: KRWProcessDetails?
    @State private var loading = false
    @State private var errorMessage: String?
    @State private var didStart = false

    private var mergedRow: KRWProcessRow {
        if let details { return row.withDetails(details) }
        return row
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Process") {
                    detailRow("Name", row.name)
                    detailRow("PID", "\(row.pid)")
                    detailRow("UID / GID", "\(row.uid) / \(row.gid)")
                    detailRow("Kernel address", row.kaddrHex)
                    if isLastSelection {
                        detailRow("Last selected", "Yes")
                    }
                }
                Section("Lazy Details") {
                    if !model.processDetailsEnabled {
                        Text("Lazy details are OFF in Settings. No metadata lookup was performed.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    } else if loading {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading details for pid \(row.pid)…")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                        }
                    } else if let details {
                        detailRow("App", details.displayName.isEmpty ? "-" : details.displayName)
                        detailRow("Bundle ID", details.bundleIdentifier.isEmpty ? "-" : details.bundleIdentifier)
                        detailRow("Parent PID", details.ppid > 0 ? "\(details.ppid)" : "-")
                        detailRow("Path", details.path.isEmpty ? "Not available" : details.path,
                                  monospaced: true)
                        detailRow("Path source", details.pathSource.isEmpty ? "-" : details.pathSource)
                    } else if let errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundColor(KRWTheme.danger)
                    } else {
                        Text("No details loaded.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                Section {
                    Button {
                        onAttach(mergedRow)
                    } label: {
                        Label("Attach This Process", systemImage: "target")
                            .frame(maxWidth: .infinity)
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(KRWTheme.accent)
                    .foregroundColor(Color.black.opacity(0.88))
                } footer: {
                    Text("Attaching only records the manual selection in KRW Engine. Read-only remains the default.")
                }
            }
            .navigationTitle("Process Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                guard !didStart else { return }
                didStart = true
                guard model.processDetailsEnabled else { return }
                loading = true
                errorMessage = nil
                model.loadProcessDetails(for: row) { loaded, error in
                    loading = false
                    if let loaded {
                        details = loaded
                        if loaded.displayName.isEmpty && loaded.bundleIdentifier.isEmpty &&
                            loaded.path.isEmpty && loaded.ppid == 0 {
                            errorMessage = "Details unavailable (path/app metadata lookup returned empty)."
                        }
                    } else {
                        errorMessage = error ?? "Detail lookup failed."
                    }
                }
            }
        }
    }

    private var isLastSelection: Bool {
        if model.lastAttachPid > 0 && row.pid == model.lastAttachPid { return true }
        return !model.lastAttachName.isEmpty &&
            row.name.caseInsensitiveCompare(model.lastAttachName) == .orderedSame
    }

    private func detailRow(_ title: String, _ value: String,
                           monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.footnote)
                .foregroundColor(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced
                      ? Font.system(.caption, design: .monospaced)
                      : Font.footnote)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
    }
}
