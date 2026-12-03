import SwiftUI
import UIKit

/// The shared emoji picker, pushed from the habit editor and the group editor. Shows the chosen emoji big at the top,
/// a search field (English and Chinese keywords), a "type your own" field, recent picks, and labelled sections.
/// Picking an emoji writes the binding (the editor keeps its draft) and goes back.
struct EmojiPickerView: View {
    @Binding var selection: String
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var recents = EmojiRecents.load()
    @State private var typeMessage: String?

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 7)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(verbatim: selection.isEmpty ? "⭐" : selection)
                    .font(.system(size: 72))
                    .frame(maxWidth: .infinity)
                    .accessibilityLabel(Text(tr("Chosen emoji: \(EmojiCatalog.spokenName(selection))")))

                TextField(tr("Search emoji"), text: $query)
                    .textFieldStyle(.plain)
                    .padding(Theme.Space.m)
                    .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(Theme.row))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("emoji-search")

                VStack(alignment: .leading, spacing: 4) {
                    EmojiTextField(placeholder: tr("Type your own")) { typed in
                        if let one = EmojiValidator.single(typed) { typeMessage = nil; pick(one) }
                        else { typeMessage = tr("Type one emoji, not letters or numbers.") }
                    }
                    .frame(height: 36)
                    if let typeMessage { Text(typeMessage).font(.caption).foregroundStyle(Theme.warn) }
                }

                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    if !recents.isEmpty { section(tr("Recent"), recents.map { EmojiCatalog.entry(for: $0) ?? fallbackEntry($0) }) }
                    ForEach(EmojiCatalog.sections) { s in section(tr(s.title), s.entries) }
                } else {
                    let found = EmojiCatalog.search(query)
                    if found.isEmpty { Text(tr("No emoji found")).foregroundStyle(Theme.textSecondary) }
                    else { grid(found) }
                }
            }
            .padding()
        }
        .campfireScreen()
        .navigationTitle(tr("Choose emoji"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func section(_ title: String, _ entries: [EmojiEntry]) -> some View {
        Text(verbatim: title).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.textSecondary)
            .accessibilityAddTraits(.isHeader)
        grid(entries)
    }

    private func grid(_ entries: [EmojiEntry]) -> some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(entries) { entry in
                Button { pick(entry.emoji) } label: {
                    Text(verbatim: entry.emoji).font(.system(size: 30))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip)
                            .fill(entry.emoji == selection ? Theme.warn.opacity(0.3) : .clear))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: entry.name))
                .accessibilityAddTraits(entry.emoji == selection ? .isSelected : [])
            }
        }
    }

    private func fallbackEntry(_ emoji: String) -> EmojiEntry {
        let name = EmojiCatalog.spokenName(emoji)
        return EmojiEntry(emoji: emoji, en: name, zh: name, enKeywords: [], zhKeywords: [])
    }

    private func pick(_ emoji: String) {
        selection = emoji
        EmojiRecents.record(emoji)
        recents = EmojiRecents.load()
        dismiss()
    }
}

/// A text field that opens the emoji keyboard (when the user has it enabled) and reports what was typed.
struct EmojiTextField: UIViewRepresentable {
    let placeholder: String
    let onType: (String) -> Void

    final class EmojiInput: UITextField {
        override var textInputMode: UITextInputMode? {
            UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
        }
    }

    func makeUIView(context: Context) -> UITextField {
        let field = EmojiInput()
        field.placeholder = placeholder
        field.borderStyle = .none
        field.backgroundColor = UIColor(named: "CreamRow")
        field.layer.cornerRadius = Theme.Radius.chip
        field.leftView = UIView(frame: CGRect(x: 0, y: 0, width: Theme.Space.m, height: 1))
        field.leftViewMode = .always
        field.returnKeyType = .done
        field.accessibilityIdentifier = "emoji-type-own"
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ uiView: UITextField, context: Context) { context.coordinator.onType = onType }

    func makeCoordinator() -> Coordinator { Coordinator(onType: onType) }

    final class Coordinator: NSObject {
        var onType: (String) -> Void
        init(onType: @escaping (String) -> Void) { self.onType = onType }
        @objc func changed(_ field: UITextField) {
            let text = field.text ?? ""
            guard !text.isEmpty else { return }
            field.text = ""
            onType(text)
        }
    }
}

/// The editor row that opens the picker: the current emoji big, and a label.
struct EmojiPickerRow: View {
    @Binding var emoji: String

    var body: some View {
        NavigationLink {
            EmojiPickerView(selection: $emoji)
        } label: {
            HStack(spacing: 12) {
                Text(verbatim: emoji.isEmpty ? "⭐" : emoji).font(.largeTitle)
                Text(tr("Choose emoji"))
            }
        }
        .accessibilityIdentifier("emoji-row")
        .accessibilityLabel(Text(tr("Emoji: \(EmojiCatalog.spokenName(emoji))")))
    }
}
