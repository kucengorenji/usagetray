import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings → Automation: folders that fill a shelf by themselves, and the
/// user's own commands for what's on one.
struct AutomationSettings: View {
    @State private var folders = WatchedFolders.paths
    @State private var actions = CustomActions.all
    @State private var editing: CustomAction?

    var body: some View {
        Form {
            Section {
                if folders.isEmpty {
                    Text("No folders yet.")
                        .foregroundColor(.secondary)
                }
                ForEach(folders, id: \.self) { path in
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                            .resizable()
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(FileManager.default.displayName(atPath: path))
                            Text(path)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        RemoveButton { remove(folder: path) }
                    }
                }
                Button("Add Folder…", action: chooseFolders)
            } header: {
                Text("Watched Folders")
            } footer: {
                Text("A new file in one of these lands on a shelf by itself — try Downloads, or where your screenshots go. Files still downloading wait until they're finished.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Section {
                if actions.isEmpty {
                    Text("No actions yet.")
                        .foregroundColor(.secondary)
                }
                ForEach(actions) { action in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(action.name)
                            Text(action.command)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Spacer()
                        Button("Edit") { editing = action }
                            .buttonStyle(.borderless)
                        RemoveButton { remove(action: action) }
                    }
                }
                Button("Add Action…") {
                    editing = CustomAction(name: "", command: "")
                }
            } header: {
                Text("Custom Actions")
            } footer: {
                Text("Shell commands of your own, in the ⌄ menu under Custom Actions. They run on the selection (or the whole shelf) in a login shell: \"$@\" is the files, and so is $DROPSINI_FILES, one per line. The first line a command prints is shown on the shelf.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { action in
            CustomActionEditor(action: action) { saved in
                if let index = actions.firstIndex(where: { $0.id == saved.id }) {
                    actions[index] = saved
                } else {
                    actions.append(saved)
                }
                CustomActions.all = actions
            }
        }
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Watch"
        panel.message = "Choose folders whose new files should land on a shelf"
        panel.begin { response in
            guard response == .OK else { return }
            let added = panel.urls.map(\.path).filter { !folders.contains($0) }
            folders += added
            WatchedFolders.paths = folders
        }
    }

    private func remove(folder path: String) {
        folders.removeAll { $0 == path }
        WatchedFolders.paths = folders
    }

    private func remove(action: CustomAction) {
        actions.removeAll { $0.id == action.id }
        CustomActions.all = actions
    }
}

/// Names a custom action and says what it runs.
private struct CustomActionEditor: View {
    @State var action: CustomAction
    let onSave: (CustomAction) -> Void
    @Environment(\.dismiss) private var dismiss

    private var canSave: Bool {
        !action.name.trimmingCharacters(in: .whitespaces).isEmpty
            && !action.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            (action.name.isEmpty ? Text("New Custom Action") : Text(verbatim: action.name))
                .font(.headline)
            TextField("Name, as it appears in the menu", text: $action.name)
                .textFieldStyle(.roundedBorder)
            Text("Command")
                .font(.subheadline)
            TextEditor(text: $action.command)
                .font(.system(.body, design: .monospaced))
                .frame(height: 90)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.secondary.opacity(0.3)))
            Text("For example:  open -a \"Preview\" \"$@\"   or   imageoptim \"$@\"")
                .font(.caption)
                .foregroundColor(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    action.name = action.name.trimmingCharacters(in: .whitespaces)
                    onSave(action)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

/// Settings → Excluded Apps: where shake and hold-a-key keep out of the way.
struct ExcludedAppsSettings: View {
    @State private var bundleIDs = AppExclusions.bundleIDs

    var body: some View {
        Form {
            Section {
                if bundleIDs.isEmpty {
                    Text("No apps excluded.")
                        .foregroundColor(.secondary)
                }
                ForEach(bundleIDs, id: \.self) { bundleID in
                    HStack {
                        let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                        Image(nsImage: appURL.map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage())
                            .resizable()
                            .frame(width: 20, height: 20)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(appURL.map { FileManager.default.displayName(atPath: $0.path) } ?? bundleID)
                            Text(bundleID)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        RemoveButton {
                            bundleIDs.removeAll { $0 == bundleID }
                            AppExclusions.bundleIDs = bundleIDs
                        }
                    }
                }
                Button("Add App…", action: chooseApps)
            } header: {
                Text("Don't Open Shelves While Dragging In")
            } footer: {
                Text("Shaking and holding a key mid-drag do nothing while one of these apps is in front — handy in a design tool or a game, where the cursor moves fast on purpose. The hotkey, the menu bar icon and the notch still work everywhere.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseApps() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Exclude"
        panel.begin { response in
            guard response == .OK else { return }
            let added = panel.urls
                .compactMap { Bundle(url: $0)?.bundleIdentifier }
                .filter { !bundleIDs.contains($0) }
            bundleIDs += added
            AppExclusions.bundleIDs = bundleIDs
        }
    }
}

private struct RemoveButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle.fill")
                .foregroundColor(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Remove")
        .accessibilityLabel("Remove")
    }
}
