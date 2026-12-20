import AppKit
import PhotoFunCore

/// Crash recovery: documents with unsaved changes are copied to a recovery folder while they are
/// edited, and offered back the next time the app starts after it did not quit normally.
enum Recovery {
    struct Info: Codable {
        var title: String
        var originalPath: String?
        var saved: Date
    }

    struct Entry {
        let id: String
        let info: Info
        let documentURL: URL
    }

    /// All reads and writes of recovery files happen here, so a late write cannot follow its own removal.
    static let queue = DispatchQueue(label: "photofun.recovery")
    /// Replaces the default folder (used by the self-test).
    static var directoryOverride: URL?

    static var directory: URL {
        if let override = directoryOverride { return override }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("PhotoFun/Recovery", isDirectory: true)
    }

    static func documentURL(_ id: String) -> URL { directory.appendingPathComponent(id + "." + DocumentFile.fileExtension) }
    static func infoURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".json") }

    static func write(_ document: Document, id: String, info: Info) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try DocumentFile.encode(document).write(to: documentURL(id), options: .atomic)
        try JSONEncoder().encode(info).write(to: infoURL(id), options: .atomic)
    }

    static func remove(id: String) {
        try? FileManager.default.removeItem(at: documentURL(id))
        try? FileManager.default.removeItem(at: infoURL(id))
    }

    /// Recovery copies left behind, oldest first.
    static func pending() -> [Entry] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var entries = [Entry]()
        for file in files where file.pathExtension == "json" {
            let id = file.deletingPathExtension().lastPathComponent
            guard let data = try? Data(contentsOf: file), let info = try? JSONDecoder().decode(Info.self, from: data),
                  FileManager.default.fileExists(atPath: documentURL(id).path) else { continue }
            entries.append(Entry(id: id, info: info, documentURL: documentURL(id)))
        }
        return entries.sorted { $0.info.saved < $1.info.saved }
    }
}

extension EditorWindowController {
    // MARK: Autosave

    static let autosaveInterval: TimeInterval = 30

    func startAutosave() {
        autosaveTimer?.invalidate()
        let timer = Timer(timeInterval: EditorWindowController.autosaveInterval, repeats: true) { [weak self] _ in
            _ = self?.autosave()
        }
        RunLoop.main.add(timer, forMode: .common)
        autosaveTimer = timer
    }

    func stopAutosave() {
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        discardRecoveryCopy()
    }

    /// Writes a recovery copy if there are unsaved changes since the last one. The document is a
    /// value, so it is encoded in the background while editing carries on. Returns whether a copy was started.
    @discardableResult
    func autosave(wait: Bool = false) -> Bool {
        guard model.isDirty, model.changeCount != autosavedChange else { return false }
        autosavedChange = model.changeCount
        let document = model.document, id = recoveryID
        let info = Recovery.Info(title: model.title, originalPath: model.fileURL?.path, saved: Date())
        let work = {
            do {
                try Recovery.write(document, id: id, info: info)
            } catch {
                NSLog("PhotoFun: could not write the recovery copy: \(error.localizedDescription)")
            }
        }
        if wait { Recovery.queue.sync(execute: work) } else { Recovery.queue.async(execute: work) }
        return true
    }

    /// The document was saved or closed on purpose: its recovery copy is no longer wanted.
    func discardRecoveryCopy() {
        let id = recoveryID
        autosavedChange = model.changeCount
        Recovery.queue.async { Recovery.remove(id: id) }
    }

    // MARK: Clipping masks

    /// Clips the active layer to the layer below it, or releases it again.
    @objc func toggleClippingMask(_ sender: Any?) {
        let doc = model.document
        let index = doc.activeIndex
        if doc.layers[index].clipped {
            model.perform("Release Clipping Mask") { $0.setClipped(false, at: index) }
        } else if doc.canClip(at: index) {
            model.perform("Create Clipping Mask") { $0.setClipped(true, at: index) }
        } else {
            NSSound.beep()
            showStatusMessage("There is no layer directly below to clip to.")
        }
    }

    // MARK: Shape fill and stroke

    private func changeShape(_ name: String, _ change: (inout ShapeContent) -> Void) {
        let doc = model.document
        let index = doc.activeIndex
        guard var shape = doc.layers[index].shape else {
            NSSound.beep()
            showStatusMessage("Select a shape layer first.")
            return
        }
        change(&shape)
        guard shape != doc.layers[index].shape else { return }
        model.perform(name) { $0.setShape(shape, at: index) }
    }

    /// Sets the active shape layer's fill colour; nil removes the fill.
    func setShapeFill(_ color: RGBA?) {
        changeShape("Shape Fill") { shape in
            shape.fill = color ?? RGBA(r: shape.fill.r, g: shape.fill.g, b: shape.fill.b, a: 0)
        }
    }

    /// Sets the active shape layer's outline; nil removes it.
    func setShapeStroke(_ color: RGBA?, width: Double) {
        changeShape("Shape Stroke") { shape in
            shape.stroke = color
            shape.strokeWidth = color == nil ? nil : max(1, width)
        }
    }

    // MARK: Refine edge

    private static func refinement(_ values: [Double]) -> EdgeRefinement {
        EdgeRefinement(smooth: values[1], feather: values[2], shift: Int(values[3].rounded()), edgeRadius: Int(values[0].rounded()))
    }

    @objc func refineEdge(_ sender: Any?) {
        guard let selection = model.document.effectiveSelection else { NSSound.beep(); return }
        let params = [
            SliderParam(name: "Edge Detection", min: 0, max: 40, value: 0, integer: true),
            SliderParam(name: "Smooth", min: 0, max: 20, value: 0),
            SliderParam(name: "Feather", min: 0, max: 50, value: 0),
            SliderParam(name: "Shift Edge", min: -20, max: 20, value: 0, integer: true),
        ]
        let model = self.model
        let image = model.composite
        let dialog = SliderDialog(params: params) { values in
            let refined = selection.refined(EditorWindowController.refinement(values), image: image)
            model.setSelectionLive(refined.isEmpty ? nil : refined)
        }
        let chosen = dialog.run(title: "Refine Edge")
        model.setSelectionLive(selection)
        if let values = chosen { refineSelection(EditorWindowController.refinement(values)) }
    }

    /// Refines the selection's edge against the picture as one undo step.
    func refineSelection(_ settings: EdgeRefinement) {
        guard let selection = model.document.effectiveSelection else { NSSound.beep(); return }
        let refined = selection.refined(settings, image: model.composite)
        guard refined != selection else { return }
        model.performOverlay("Refine Edge") { $0.selection = refined.isEmpty ? nil : refined }
    }
}
