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
                row.nameSource.localizedCaseInsensitiveContains(query) ||
                row.kaddrHex.localizedCaseInsensitiveContains(query) ||
                String(row.pid).contains(query) ||
                String(row.uid).contains(query) ||
                String(row.gid).contains(query)
        }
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
                    Text("\(model.processes.count) processes")
                } footer: {
                    Text("Tap a row to attach the target. KRW Engine never attaches automatically. Only pid, name, uid, gid, kaddr, and nameSource are listed.")
                }
            }
        }
        .searchable(text: $search, prompt: "Search name, pid, uid, gid, kaddr")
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
    }

    @ViewBuilder
    private func processRow(_ row: KRWProcessRow) -> some View {
        Button {
            model.selectProcess(row)
            dismiss()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    Text(row.credentialsLabel)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text(row.kaddrHex)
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
