import SwiftUI

/// The languages the user speaks. They decide what the phone listens for, and which computers
/// can be trusted with a dictation.
struct LanguagesView: View {
    private var store = SharedStore.shared
    @State private var isAdding = false

    var body: some View {
        List {
            Section {
                ForEach(store.languages, id: \.self) { Text(SpokenLanguages.name($0)) }
                    .onMove { store.languages.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { store.languages.remove(atOffsets: $0) }
                    // Without any, there would be nothing to listen for.
                    .deleteDisabled(store.languages.count == 1)
                Button("Add a language") { isAdding = true }
            } footer: {
                Text("Put the one you speak most first. Kylian prefers a model that knows all of them.")
            }
        }
        .navigationTitle("Languages You Speak")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if store.languages.count > 1 { EditButton() } }
        .sheet(isPresented: $isAdding) { LanguagePicker() }
        .onChange(of: store.languages) { Task { await NodeMonitor.shared.refresh() } }
    }
}

private struct LanguagePicker: View {
    @Environment(\.dismiss) private var dismiss
    private var store = SharedStore.shared
    @State private var languages: [String] = []
    @State private var search = ""

    var body: some View {
        NavigationStack {
            List(matches, id: \.self) { language in
                Button(SpokenLanguages.name(language)) {
                    store.languages.append(language)
                    dismiss()
                }
                .foregroundStyle(.primary)
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle("Add a Language")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { languages = await available() }
        }
    }

    private var matches: [String] {
        search.isEmpty ? languages : languages.filter {
            SpokenLanguages.name($0).localizedStandardContains(search)
        }
    }

    /// Apple's model has one per region. Parakeet only knows the language.
    private func available() async -> [String] {
        let known = Set(store.languages.map(SpokenLanguages.code))
        let regional = await OnDeviceSpeech.languages()
        let covered = Set(regional.map(SpokenLanguages.code))
        return (regional + PhoneParakeet.languages.subtracting(covered))
            .filter { !known.contains(SpokenLanguages.code($0)) }
            .sorted { SpokenLanguages.name($0).localizedCompare(SpokenLanguages.name($1)) == .orderedAscending }
    }
}
