import SwiftUI

struct DictionaryView: View {
    private var store = SharedStore.shared

    @State private var showingEditor = false
    @State private var editingEntryId: String?
    @State private var draftSpoken = ""
    @State private var draftReplacement = ""
    @State private var draftCaseSensitive = false

    var body: some View {
        NavigationStack {
            Group {
                if store.dictionary.isEmpty {
                    ContentUnavailableView(
                        "Personal Dictionary",
                        systemImage: "character.book.closed",
                        description: Text("Add names, jargon, or snippets. They are kept on this iPhone and work with every node.")
                    )
                } else {
                    List {
                        Section {
                            ForEach(store.dictionary) { entry in
                                Button {
                                    beginEdit(entry)
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.replacement)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text("When it hears “\(entry.spoken)”")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if entry.caseSensitive {
                                            Text("Aa")
                                                .font(.caption2.monospaced().weight(.semibold))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                            .onDelete { offsets in
                                deleteEntries(at: offsets)
                            }
                        } footer: {
                            Text("Kept on this iPhone and used with every node.")
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("Dictionary")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        editingEntryId = nil
                        draftSpoken = ""
                        draftReplacement = ""
                        draftCaseSensitive = false
                        showingEditor = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Add dictionary entry")
                }
            }
            .sheet(isPresented: $showingEditor) {
                NavigationStack {
                    Form {
                        Section("Replacement Rule") {
                            TextField("Spoken phrase (e.g. tail scale)", text: $draftSpoken)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("Exact output (e.g. Tailscale)", text: $draftReplacement)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Toggle("Case sensitive match", isOn: $draftCaseSensitive)
                        }
                    }
                    .navigationTitle(editingEntryId == nil ? "New Entry" : "Edit Entry")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingEditor = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                saveDraft()
                            }
                            .disabled(
                                draftSpoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                                draftReplacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                        }
                    }
                }
                .presentationDetents([.medium])
            }
        }
    }

    private func beginEdit(_ entry: DictionaryEntry) {
        editingEntryId = entry.id
        draftSpoken = entry.spoken
        draftReplacement = entry.replacement
        draftCaseSensitive = entry.caseSensitive
        showingEditor = true
    }

    private func saveDraft() {
        let spoken = draftSpoken.trimmingCharacters(in: .whitespacesAndNewlines)
        let replacement = draftReplacement.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty, !replacement.isEmpty else { return }

        let entry = DictionaryEntry(
            id: editingEntryId ?? UUID().uuidString.lowercased(),
            spoken: spoken,
            replacement: replacement,
            caseSensitive: draftCaseSensitive
        )

        var next = store.dictionary
        if let idx = next.firstIndex(where: { $0.id == entry.id || $0.spoken.lowercased() == entry.spoken.lowercased() }) {
            next[idx] = entry
        } else {
            next.append(entry)
        }
        store.dictionary = next
        showingEditor = false
    }

    private func deleteEntries(at offsets: IndexSet) {
        var next = store.dictionary
        for idx in offsets.sorted(by: >) where next.indices.contains(idx) {
            next.remove(at: idx)
        }
        store.dictionary = next
    }
}
