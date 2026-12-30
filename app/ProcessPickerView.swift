import SwiftUI

struct ProcessPickerView: View {
    @ObservedObject var model: EngineModel
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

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

    private var appCount: Int {
        model.processes.filter { $0.hasBundleInfo }.count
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
                        Text("Loading processes…")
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
                    Text("\(model.processes.count) processes · \(appCount) identified apps")
                } footer: {
                    Text("KRW Engine never attaches automatically. Tap a row to attach; the last selection is only highlighted for convenience.")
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
            if model.ready {
                model.loadProcesses()
            }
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

    @ViewBuilder
    private func processRow(_ row: KRWProcessRow) -> some View {
        Button {
            model.selectProcess(row)
            dismiss()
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
                if row.pid == model.attachedPid {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(KRWTheme.success)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundColor(.primary)
    }
}
