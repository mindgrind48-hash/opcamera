import SwiftUI
import UniformTypeIdentifiers

public struct AGLUTStudioView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var settings: AGSettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var showImporter = false
    @State private var renameTarget: AGLUTMetadata?
    @State private var newName = ""
    @State private var errorMsg: String?

    public init() {}

    public var body: some View {
        NavigationStack {
            List {
                Section("Active LUT Stack") {
                    if settings.renderConfig.activeLUTs.isEmpty {
                        Text("No LUTs active. Tap any LUT below to preview or bake into captures.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach($settings.renderConfig.activeLUTs, id: \.lutID) { $app in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(app.name).font(.headline)
                                    Spacer()
                                    Button(app.previewOnly ? "Preview Only" : "Baked") {
                                        app.previewOnly.toggle()
                                        settings.save()
                                    }
                                    .font(.caption.bold())
                                    .foregroundStyle(app.previewOnly ? .cyan : AGTheme.amber)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.white.opacity(0.08), in: Capsule())

                                    Button(role: .destructive) {
                                        settings.renderConfig.activeLUTs.removeAll { $0.lutID == app.lutID }
                                        settings.save()
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                    }
                                }
                                AGLabeledSlider(title: "Intensity", value: $app.intensity, range: 0...1)
                            }
                        }
                    }
                }

                Section("LUT Library (.cube)") {
                    if appState.availableLUTs.isEmpty {
                        Text("Import standard 3D `.cube` files (17³, 33³, 65³) using the + button.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(appState.availableLUTs) { lut in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(lut.name).font(.body.weight(.semibold))
                                Text("\(lut.category) · \(lut.dimension)³ 3D LUT")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Add") {
                                if !settings.renderConfig.activeLUTs.contains(where: { $0.lutID == lut.id }) {
                                    settings.renderConfig.activeLUTs.append(AGLUTApplication(lutID: lut.id, name: lut.name))
                                    settings.save()
                                    AGHaptics.success()
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(AGTheme.amber)
                            .foregroundStyle(.black)
                        }
                        .swipeActions(edge: .trailing) {
                            Button("Delete", role: .destructive) {
                                try? appState.lutEngine.deleteLUT(id: lut.id)
                                settings.renderConfig.activeLUTs.removeAll { $0.lutID == lut.id }
                                settings.save()
                                appState.reloadLUTLibrary()
                            }
                            Button("Rename") {
                                renameTarget = lut
                                newName = lut.name
                            }.tint(.blue)
                        }
                    }
                }
            }
            .navigationTitle("AG LUT Studio")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showImporter = true } label: { Image(systemName: "plus") }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [UTType(filenameExtension: "cube") ?? .plainText],
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    do {
                        _ = try appState.lutEngine.importCube(from: url)
                        appState.reloadLUTLibrary()
                        AGHaptics.success()
                    } catch {
                        errorMsg = error.localizedDescription
                    }
                case .failure(let err):
                    errorMsg = err.localizedDescription
                }
            }
            .alert("Rename LUT", isPresented: Binding(get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } })) {
                TextField("New name", text: $newName)
                Button("Save") {
                    if let t = renameTarget {
                        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                        try? appState.lutEngine.renameLUT(id: t.id, newName: trimmed)
                        if !trimmed.isEmpty {
                            for i in settings.renderConfig.activeLUTs.indices where settings.renderConfig.activeLUTs[i].lutID == t.id {
                                settings.renderConfig.activeLUTs[i].name = trimmed
                            }
                            settings.save()
                        }
                        appState.reloadLUTLibrary()
                    }
                    renameTarget = nil
                }
                Button("Cancel", role: .cancel) { renameTarget = nil }
            }
            .alert("LUT Import Error", isPresented: Binding(get: { errorMsg != nil }, set: { if !$0 { errorMsg = nil } })) {
                Button("OK", role: .cancel) { errorMsg = nil }
            } message: {
                Text(errorMsg ?? "")
            }
        }
    }
}
