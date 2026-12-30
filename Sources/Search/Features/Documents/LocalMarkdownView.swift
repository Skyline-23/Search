import AppKit
import Combine
import LocalDocuments
import SwiftUI
import UniformTypeIdentifiers

enum LocalMarkdown {
    static func accepts(_ url: URL, enabled: Bool) -> Bool {
        enabled && url.isFileURL && ["", "localhost"].contains(url.host?.lowercased() ?? "")
            && ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}

extension Tab {
    /// Modal like File › Open when there is no sheet host. Capture the
    /// document before the panel runs; neither action follows the active tab.
    @discardableResult
    func saveMarkdown(as copy: Bool = false) -> Bool {
        guard let document = markdown else { return false }
        do {
            if copy {
                let panel = NSSavePanel()
                panel.title = "Save Markdown As"
                panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
                panel.directoryURL = document.url.deletingLastPathComponent()
                panel.nameFieldStringValue = document.url.lastPathComponent
                guard panel.runModal() == .OK, let destination = panel.url else { return false }
                try saveMarkdownCopy(document, to: destination)
            } else {
                try document.save()
            }
            return true
        } catch {
            let alert = NSAlert()
            alert.messageText = "Couldn’t save \(document.url.lastPathComponent)"
            alert.informativeText = "\(error.localizedDescription)\n\nYour edits are still in the tab. Use Save As… to keep another copy."
            alert.runModal()
            return false
        }
    }

    func reviewMarkdownChanges() -> Bool {
        Self.reviewMarkdownChanges(in: [self])
    }

    static func reviewMarkdownChanges(in tabs: [Tab]) -> Bool {
        // A later Cancel must not erase the draft in a tab that stays open.
        var discard: [(Tab, MarkdownDocument)] = []
        for tab in tabs {
            guard tab.reviewMarkdownChanges(discarding: &discard) else { return false }
        }
        for (tab, document) in discard where tab.markdown === document {
            document.discardChanges()
            tab.markdownEditor?.reset()
        }
        return true
    }

    private func reviewMarkdownChanges(discarding discard: inout [(Tab, MarkdownDocument)]) -> Bool {
        guard let document = markdown, document.isDirty else { return true }
        if let browser = delegate as? Browser, browser.active !== self,
           browser.tabs.contains(where: { $0 === self }) {
            browser.select(self, taking: true)
        }
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(document.url.lastPathComponent)”?"
        alert.informativeText = "Your edits haven’t been written to \(document.url.path)."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return saveMarkdown()
        case .alertThirdButtonReturn:
            discard.append((self, document))
            return true
        default: return false
        }
    }
}

extension Browser {
    var tabsWithMarkdownDrafts: [Tab] {
        (tabs + parkedTabs).filter { $0.markdown?.isDirty == true }
    }
}

/// The View menu is reachable even when Tab inserts a literal tab in source.
struct MarkdownEditMenu: View {
    @ObservedObject var document: MarkdownDocument

    var body: some View {
        Toggle("Edit Markdown", isOn: $document.isEditing)
    }
}

struct LocalMarkdownView: View {
    @State private var links = PassthroughSubject<URL, Never>()
    let tab: Tab
    @ObservedObject var document: MarkdownDocument

    var body: some View {
        GeometryReader { geometry in
            let split = geometry.size.width >= 720
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Picker("Document mode", selection: $document.isEditing) {
                        Text("Preview").tag(false)
                        Text("Edit").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 0)
                    if !document.isEditing {
                        Toggle("Full Width", isOn: $document.fullWidth)
                            .toggleStyle(.checkbox)
                            .help("Use the whole pane for the preview")
                    }
                    if document.isDirty {
                        Text("Edited")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Unsaved changes")
                    }
                    Menu {
                        Button("Save As…") { tab.saveMarkdown(as: true) }
                    } label: {
                        Text("Save")
                    } primaryAction: {
                        tab.saveMarkdown()
                    }
                    .fixedSize()
                    .help("Save \(document.url.lastPathComponent), or choose Save As…")
                }
                .controlSize(.small)
                .padding(.horizontal, 14)
                .frame(height: 40)
                Divider()
                Group {
                    if document.isEditing && split {
                        HSplitView {
                            MarkdownSource(tab: tab, document: document)
                                .frame(minWidth: 220, idealWidth: geometry.size.width / 2)
                            preview.frame(minWidth: 220, idealWidth: geometry.size.width / 2)
                        }
                    } else if document.isEditing {
                        MarkdownSource(tab: tab, document: document)
                    } else {
                        preview
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .simultaneousGesture(TapGesture().onEnded { tab.report(.keys) })
        }
    }

    private var preview: some View {
        LocalMarkdownPreview(draft: document.draft, url: document.url, fullWidth: document.fullWidth, links: links)
            .onReceive(links) { [weak tab] url in
                guard let tab else { return }
                (tab.delegate as? Browser)?.open(url, foreground: true, from: tab)
            }
    }
}

extension Tab: MarkdownFocus {
    var acceptsEditorFocus: Bool {
        guard markdown?.isEditing == true, let browser = delegate as? Browser else { return false }
        return browser.active === self && !browser.fieldShowing && !browser.peekInFront
    }
}

private struct MarkdownSource: NSViewRepresentable {
    let tab: Tab
    let document: MarkdownDocument

    func makeNSView(context: Context) -> NSScrollView {
        let editor = tab.markdownEditor ?? MarkdownEditor(document: document)
        tab.markdownEditor = editor
        editor.attach(to: tab)
        return editor.scroll
    }

    func updateNSView(_ view: NSScrollView, context: Context) {}
}
