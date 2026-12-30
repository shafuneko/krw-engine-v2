import SwiftUI

enum ProcessPickerMode {
    case manual
    case autoAttach([KRWProcessRow])
}

struct ProcessPickerView: View {
    @ObservedObject var model: EngineModel
    let mode: ProcessPickerMode
    var onFinish: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var isAuto: Bool {
        if case .autoAttach = mode { return true }
        return false
    }

    private var candidates: [KRWProcessRow] {
        switch mode {
        case .manual:
            return model.processes
        case .autoAttach(let rows):
            return rows
        }
    }

    private var filtered: [KRWProcessRow] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { return candidates }
        return candidates.filter {
            $0.name.localizedCaseInsensitiveContains(query) ||
                String($0.pid).contains(query) ||
                String($0.uid).contains(query) ||
                String($0.gid).contains(query) ||
                $0.kaddrHex.localizedCaseInsensitiveContains(query) ||
                $0.path.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List {
            if isAuto {
                Section {
                    Text("Multiple candidate processes were found. Choose the target for this session, or cancel and select later in Settings. Each row shows pid, uid, gid, and kernel proc address.")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            if !isAuto {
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
                }
                if model.ready && !model.processError.isEmpty {
                    Section {
                        Text(model.processError)
                            .font(.footnote)
                            .foregroundColor(KRWTheme.danger)
                    }
                }
            }
            if filtered.isEmpty && !isAuto && model.ready && model.processError.isEmpty {
                Section {
                    Text("No matching process")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            ForEach(filtered) { row in
                Button {
                    select(row)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name)
                                .font(.subheadline)
                            Text(row.credentialsLabel)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            Text(row.kaddrHex)
                                .font(.system(.caption2, design: .monospaced))
                                .foregroundColor(.secondary)
                            if !row.path.isEmpty {
                                Text(row.path)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Spacer()
                        if row.pid == model.attachedPid {
                            Image(systemName: "checkmark")
                                .foregroundColor(KRWTheme.success)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundColor(.primary)
            }
        }
        .searchable(text: $search, prompt: "Filter by name, pid, uid, gid, kaddr, or path")
        .navigationTitle(isAuto ? "Choose Target Process" : "Processes")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if isAuto {
                    Button("Cancel") {
                        onFinish?()
                        dismiss()
                    }
                } else {
                    Button("Refresh") {
                        model.loadProcesses()
                    }
                    .disabled(!model.ready)
                }
            }
        }
        .onAppear {
            if !isAuto, model.ready {
                model.loadProcesses()
            }
        }
    }

    private func select(_ row: KRWProcessRow) {
        model.selectProcess(row)
        onFinish?()
        dismiss()
    }
}
