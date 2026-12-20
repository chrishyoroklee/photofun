import Foundation

public struct Guide: Equatable, Codable {
    /// A vertical guide sits at an x position; a horizontal one at a y position.
    public var vertical: Bool
    public var position: Int
    public init(vertical: Bool, position: Int) { self.vertical = vertical; self.position = position }
}

public enum AlignEdge {
    case left, horizontalCenter, right, top, verticalCenter, bottom
}

// Layer groups. The layer list stays flat (bottom first): a group is a header layer whose
// members are the contiguous run of layers directly below it that name it as an ancestor.
extension Document {
    mutating func newID() -> Int {
        idCounter += 1
        return idCounter
    }

    /// Gives every layer a unique id and drops group links that do not point at a group above the layer.
    mutating func fixStructure() {
        var seen = Set<Int>()
        for i in layers.indices {
            if layers[i].id <= 0 || seen.contains(layers[i].id) {
                idCounter = max(idCounter, layers.map { $0.id }.max() ?? 0)
                layers[i].id = newID()
            }
            seen.insert(layers[i].id)
        }
        idCounter = max(idCounter, layers.map { $0.id }.max() ?? 0)
        for i in layers.indices {
            guard let p = layers[i].parentID else { continue }
            let ok = layers[(i + 1)...].contains { $0.id == p && $0.isGroup }
            if !ok { layers[i].parentID = nil }
        }
        activeIndex = min(max(0, activeIndex), max(0, layers.count - 1))
    }

    public func index(ofLayerID id: Int) -> Int? { layers.firstIndex { $0.id == id } }

    /// Ids of the groups enclosing a layer, innermost first.
    public func ancestorIDs(of index: Int) -> [Int] {
        var out = [Int]()
        var current = layers[index].parentID
        var guardCount = 0
        while let id = current, guardCount <= layers.count {
            out.append(id)
            current = self.index(ofLayerID: id).flatMap { layers[$0].parentID }
            guardCount += 1
        }
        return out
    }

    public func depth(of index: Int) -> Int { ancestorIDs(of: index).count }

    /// A layer on its own, or a group header together with all its members.
    public func blockRange(at index: Int) -> Range<Int> {
        guard layers.indices.contains(index) else { return index..<index }
        guard layers[index].isGroup else { return index..<(index + 1) }
        let id = layers[index].id
        var lo = index
        while lo > 0 && ancestorIDs(of: lo - 1).contains(id) { lo -= 1 }
        return lo..<(index + 1)
    }

    /// False when the layer or any group around it is hidden.
    public func isEffectivelyVisible(_ index: Int) -> Bool {
        if !layers[index].visible { return false }
        for id in ancestorIDs(of: index) {
            if let g = self.index(ofLayerID: id), !layers[g].visible { return false }
        }
        return true
    }

    /// True when a collapsed group hides this layer's row in the layers panel.
    public func isHiddenByCollapsedGroup(_ index: Int) -> Bool {
        for id in ancestorIDs(of: index) {
            if let g = self.index(ofLayerID: id), layers[g].collapsed { return true }
        }
        return false
    }

    // MARK: Rendering

    func renderMembers(of parent: Int?, in range: Range<Int>, onto out: inout Bitmap, rect r: IntRect) {
        var i = range.lowerBound
        while i < range.upperBound {
            let layer = layers[i]
            if layer.parentID == parent {
                // Layers directly above that are clipped to this one are drawn inside its outline.
                var end = i + 1
                if !layer.isGroup && !layer.isAdjustment {
                    while end < range.upperBound, layers[end].parentID == parent, layers[end].clipped, !layers[end].isGroup {
                        end += 1
                    }
                }
                if !layer.isGroup && layer.visible && layer.opacity > 0 {
                    if end > i + 1 {
                        renderClipped(base: layer, members: (i + 1)..<end, onto: &out, rect: r)
                    } else {
                        Document.render(layer, onto: &out, rect: r)
                    }
                }
                i = end
                continue
            }
            // Bottom of a nested group: its header is the next layer up that belongs to `parent`.
            var j = i + 1
            while j < range.upperBound && layers[j].parentID != parent { j += 1 }
            guard j < range.upperBound, layers[j].isGroup else {
                if !layer.isGroup && layer.visible && layer.opacity > 0 { Document.render(layer, onto: &out, rect: r) }
                i += 1
                continue
            }
            let group = layers[j]
            if group.visible && group.opacity > 0 {
                let passThrough = group.opacity >= 1 && group.blendMode == .normal && group.activeMask == nil
                if passThrough {
                    renderMembers(of: group.id, in: i..<j, onto: &out, rect: r)
                } else {
                    renderIsolated(group: group, members: i..<j, onto: &out, rect: r)
                }
            }
            i = j + 1
        }
    }

    /// Draws a layer together with the layers clipped to it: they are composited onto its pixels
    /// and keep its outline, then the result is blended with the base layer's settings and effects.
    private func renderClipped(base: Layer, members: Range<Int>, onto out: inout Bitmap, rect r: IntRect) {
        var margin = base.style.margin
        for k in members { margin = max(margin, layers[k].style.margin) }
        let area = r.insetBy(-margin).intersection(bounds)
        if area.isEmpty { return }
        var tmp = base.croppedPixels(to: area)
        let n = area.width * area.height
        if let m = base.activeMask {
            let w = width
            tmp.data.withUnsafeMutableBufferPointer { p in
                for y in 0..<area.height {
                    for x in 0..<area.width {
                        let i = (y * area.width + x) * 4 + 3
                        p[i] = UInt8((Int(p[i]) * Int(m.data[(area.y + y) * w + area.x + x]) + 127) / 255)
                    }
                }
            }
        }
        var outline = [UInt8](repeating: 0, count: n)
        for i in 0..<n { outline[i] = tmp.data[i * 4 + 3] }
        let local = IntRect(x: 0, y: 0, width: area.width, height: area.height)
        for k in members {
            var l = layers[k]
            guard l.visible, l.opacity > 0 else { continue }
            l.setStore(PixelStore(full: l.croppedPixels(to: area)))
            if let m = l.mask { l.mask = m.cropped(to: area) }
            Document.render(l, onto: &tmp, rect: local)
        }
        tmp.data.withUnsafeMutableBufferPointer { p in
            for i in 0..<n { p[i * 4 + 3] = outline[i] }
        }
        var composed = Layer(name: base.name, store: PixelStore(cropped: tmp, frame: area, canvasWidth: width, canvasHeight: height))
        composed.opacity = base.opacity
        composed.blendMode = base.blendMode
        composed.style = base.style
        Document.render(composed, onto: &out, rect: r)
    }

    /// The layer a clipped layer at `index` takes its outline from, if there is one.
    public func clipBase(of index: Int) -> Int? {
        guard layers.indices.contains(index), !layers[index].isGroup else { return nil }
        var i = index - 1
        while i >= 0, layers[i].parentID == layers[index].parentID, !layers[i].isGroup {
            if !layers[i].clipped || i == 0 || layers[i - 1].parentID != layers[index].parentID || layers[i - 1].isGroup {
                return layers[i].isAdjustment ? nil : i
            }
            i -= 1
        }
        return nil
    }

    /// Whether the layer at `index` has a layer below it that it could be clipped to.
    public func canClip(at index: Int) -> Bool {
        guard layers.indices.contains(index), index > 0, !layers[index].isGroup else { return false }
        let below = layers[index - 1]
        return below.parentID == layers[index].parentID && !below.isGroup && (!below.isAdjustment || below.clipped)
    }

    /// Clips the layer to the one below it, or releases it.
    @discardableResult
    public mutating func setClipped(_ clipped: Bool, at index: Int) -> Bool {
        guard layers.indices.contains(index) else { return false }
        if clipped && !canClip(at: index) { return false }
        layers[index].clipped = clipped
        return true
    }

    /// Composites a group's members on their own, then blends the result with the group's settings.
    private func renderIsolated(group: Layer, members: Range<Int>, onto out: inout Bitmap, rect r: IntRect) {
        var margin = 0
        for k in members { margin = max(margin, layers[k].style.margin) }
        let area = r.insetBy(-margin).intersection(bounds)
        if area.width * area.height * 2 < width * height {
            // Small update: work on a cropped copy instead of a canvas-sized buffer.
            var cropped = [Layer]()
            for k in members {
                var l = layers[k]
                l.setStore(PixelStore(full: l.croppedPixels(to: area)))
                if let m = l.mask { l.mask = m.cropped(to: area) }
                if l.parentID == group.id { l.parentID = nil }
                cropped.append(l)
            }
            let sub = Document(width: area.width, height: area.height, layers: cropped, activeIndex: 0)
            var tmp = Bitmap(width: area.width, height: area.height)
            sub.renderMembers(of: nil, in: 0..<cropped.count, onto: &tmp,
                              rect: IntRect(x: r.x - area.x, y: r.y - area.y, width: r.width, height: r.height))
            Document.blend(tmp, origin: (area.x, area.y), onto: &out, rect: r, opacity: group.opacity,
                           mode: group.blendMode, mask: group.activeMask)
        } else {
            var tmp = Bitmap(width: width, height: height)
            renderMembers(of: group.id, in: members, onto: &tmp, rect: r)
            Document.blend(tmp, onto: &out, rect: r, opacity: group.opacity, mode: group.blendMode, mask: group.activeMask)
        }
    }

    // MARK: Group editing

    /// Adds an empty group above the active layer (or above the active group).
    @discardableResult
    public mutating func addGroup(name: String? = nil) -> Int {
        let index = addLayer(name: name ?? "Group \(layers.filter { $0.isGroup }.count + 1)",
                             bitmap: Bitmap.blank(width: width, height: height))
        layers[index].isGroup = true
        return index
    }

    /// Wraps the layer (or group) at `index` in a new group and selects the new group.
    @discardableResult
    public mutating func groupLayer(at index: Int, name: String? = nil) -> Int? {
        guard layers.indices.contains(index) else { return nil }
        let block = blockRange(at: index)
        var header = Layer(name: name ?? "Group \(layers.filter { $0.isGroup }.count + 1)",
                           bitmap: Bitmap.blank(width: width, height: height))
        header.id = newID()
        header.isGroup = true
        header.parentID = layers[index].parentID
        layers[index].parentID = header.id
        layers.insert(header, at: block.upperBound)
        activeIndex = block.upperBound
        return activeIndex
    }

    /// Removes a group header, leaving its members where they are.
    @discardableResult
    public mutating func ungroup(at index: Int) -> Bool {
        guard layers.indices.contains(index), layers[index].isGroup else { return false }
        let block = blockRange(at: index)
        guard block.count > 1 || layers.count > 1 else { return false }
        let id = layers[index].id, parent = layers[index].parentID
        for i in block where layers[i].parentID == id { layers[i].parentID = parent }
        layers.remove(at: index)
        activeIndex = max(0, min(index - 1, layers.count - 1))
        return true
    }

    /// Replaces a group with one layer that looks the same.
    @discardableResult
    public mutating func mergeGroup(at index: Int) -> Bool {
        guard layers.indices.contains(index), layers[index].isGroup else { return false }
        let block = blockRange(at: index)
        var members = Array(layers[block])
        members[members.count - 1].opacity = 1
        members[members.count - 1].blendMode = .normal
        members[members.count - 1].visible = true
        members[members.count - 1].parentID = nil
        let sub = Document(width: width, height: height, layers: members, activeIndex: 0)
        var merged = Layer(name: layers[index].name, bitmap: sub.flattenedBitmap())
        merged.id = layers[index].id
        merged.parentID = layers[index].parentID
        merged.opacity = layers[index].opacity
        merged.blendMode = layers[index].blendMode
        merged.visible = layers[index].visible
        layers.replaceSubrange(block, with: [merged])
        activeIndex = block.lowerBound
        return true
    }

    /// Moves a layer (or a whole group) one step up the stack, entering or leaving groups on the way.
    @discardableResult
    public mutating func moveLayerUp(at index: Int) -> Int? {
        guard layers.indices.contains(index) else { return nil }
        let block = blockRange(at: index)
        let above = block.upperBound
        guard above < layers.count else { return nil }
        let parent = layers[index].parentID
        if layers[above].isGroup && layers[above].id == parent {
            // Top of its group: step out, above the header.
            layers[index].parentID = layers[above].parentID
            let header = layers.remove(at: above)
            layers.insert(header, at: block.lowerBound)
            activeIndex = index + 1
            return activeIndex
        }
        if layers[above].parentID != parent {
            // The sibling above is a group and `above` is its lowest member: step in at the bottom.
            let chain = ancestorIDs(of: above)
            guard let entered = chain.first(where: { id in
                self.index(ofLayerID: id).map { layers[$0].parentID == parent } ?? false
            }) else { return nil }
            layers[index].parentID = entered
            activeIndex = index
            return index
        }
        if layers[above].isGroup {
            // An empty sibling group directly above: step into it.
            layers[index].parentID = layers[above].id
            activeIndex = index
            return index
        }
        let moved = layers.remove(at: above)
        layers.insert(moved, at: block.lowerBound)
        activeIndex = index + 1
        return activeIndex
    }

    /// Moves a layer (or a whole group) one step down the stack, entering or leaving groups on the way.
    @discardableResult
    public mutating func moveLayerDown(at index: Int) -> Int? {
        guard layers.indices.contains(index) else { return nil }
        let block = blockRange(at: index)
        let parent = layers[index].parentID
        let below = block.lowerBound - 1
        let leavesGroup: Bool
        if let p = parent {
            leavesGroup = below < 0 || !ancestorIDs(of: below).contains(p)
        } else {
            leavesGroup = false
        }
        if leavesGroup, let p = parent, let g = self.index(ofLayerID: p) {
            // Bottom of its group: step out below it. The position is already right.
            layers[index].parentID = layers[g].parentID
            activeIndex = index
            return index
        }
        if below < 0 { return nil }
        if layers[below].isGroup && layers[below].parentID == parent {
            // A sibling group directly below: step in at its top (just under its header).
            let header = layers.remove(at: below)
            layers.insert(header, at: block.upperBound - 1)
            layers[index - 1].parentID = header.id
            activeIndex = index - 1
            return activeIndex
        }
        guard layers[below].parentID == parent else { return nil }
        let moved = layers.remove(at: below)
        layers.insert(moved, at: block.upperBound - 1)
        activeIndex = index - 1
        return activeIndex
    }

    // MARK: Vector and placed layers

    /// Adds a vector shape layer above the active layer.
    @discardableResult
    public mutating func addShapeLayer(_ shape: ShapeContent, name: String? = nil) -> Int {
        let index = addLayer(name: name ?? "Shape \(layers.filter { $0.shape != nil }.count + 1)",
                             bitmap: shape.rasterized(width: width, height: height))
        layers[index].shape = shape
        return index
    }

    /// Replaces a shape layer's outline and redraws it.
    public mutating func setShape(_ shape: ShapeContent, at index: Int) {
        guard layers.indices.contains(index) else { return }
        layers[index].bitmap = shape.rasterized(width: width, height: height)
        layers[index].shape = shape
    }

    /// Places an image as a new layer that remembers its original pixels. With no transform given
    /// the image is centred and, if larger than the canvas, scaled down to fit.
    @discardableResult
    public mutating func placeImage(_ image: Bitmap, name: String? = nil, transform: Affine? = nil) -> Int {
        var t = transform ?? .identity
        if transform == nil, image.width > 0, image.height > 0 {
            let fit = min(1, min(Double(width) / Double(image.width), Double(height) / Double(image.height)))
            t = Affine(a: fit, d: fit, tx: ((Double(width) - Double(image.width) * fit) / 2).rounded(.down),
                       ty: ((Double(height) - Double(image.height) * fit) / 2).rounded(.down))
        }
        let smart = SmartContent(source: image, transform: t)
        let index = addLayer(name: name, bitmap: smart.rendered(width: width, height: height))
        layers[index].smart = smart
        return index
    }

    /// Applies a transform to a layer. Shape and placed layers are redrawn from their source, so
    /// they stay sharp; other layers are resampled.
    public mutating func transformLayer(at index: Int, by t: Affine) {
        guard layers.indices.contains(index), !layers[index].isGroup, !layers[index].isAdjustment else { return }
        if let shape = layers[index].shape {
            setShape(shape.transformed(by: t), at: index)
        } else if var smart = layers[index].smart {
            smart.transform = smart.transform.concatenating(t)
            layers[index].bitmap = smart.rendered(width: width, height: height)
            layers[index].smart = smart
        } else {
            layers[index].bitmap = layers[index].bitmap.warped(by: t, width: width, height: height)
        }
        if let m = layers[index].mask {
            layers[index].mask = m.mapped { $0.warped(by: t, width: width, height: height) }
        }
    }

    // MARK: Moving, aligning, distributing

    /// Bounds of a layer's pixels, or of everything in a group.
    public func contentBounds(at index: Int) -> IntRect? {
        var box: IntRect?
        for i in blockRange(at: index) where !layers[i].isGroup && !layers[i].isAdjustment {
            if let b = layers[i].pixelBounds { box = box.map { $0.union(b) } ?? b }
        }
        return box
    }

    /// Moves a layer, or every layer of a group, by whole pixels.
    public mutating func moveLayerContent(at index: Int, dx: Int, dy: Int) {
        if dx == 0 && dy == 0 { return }
        for i in blockRange(at: index) where !layers[i].isGroup {
            layers[i] = layers[i].repositioned(dx: dx, dy: dy)
        }
    }

    /// Aligns a layer (or group) to a rectangle — the selection's bounds, or the canvas.
    @discardableResult
    public mutating func alignLayer(at index: Int, _ edge: AlignEdge, to target: IntRect? = nil) -> Bool {
        guard layers.indices.contains(index), let box = contentBounds(at: index) else { return false }
        let t = target ?? effectiveSelection?.bounds() ?? bounds
        var dx = 0, dy = 0
        switch edge {
        case .left: dx = t.x - box.x
        case .horizontalCenter: dx = (t.x + t.width / 2) - (box.x + box.width / 2)
        case .right: dx = t.maxX - box.maxX
        case .top: dy = t.y - box.y
        case .verticalCenter: dy = (t.y + t.height / 2) - (box.y + box.height / 2)
        case .bottom: dy = t.maxY - box.maxY
        }
        moveLayerContent(at: index, dx: dx, dy: dy)
        return true
    }

    /// Spaces the given layers (or groups) evenly between the outermost two, by their centres.
    @discardableResult
    public mutating func distributeLayers(_ indices: [Int], horizontally: Bool) -> Bool {
        var items = [(index: Int, center: Double)]()
        for i in indices {
            guard layers.indices.contains(i), let b = contentBounds(at: i) else { continue }
            items.append((i, horizontally ? Double(b.x) + Double(b.width) / 2 : Double(b.y) + Double(b.height) / 2))
        }
        guard items.count >= 3 else { return false }
        items.sort { $0.center < $1.center }
        let first = items[0].center, last = items[items.count - 1].center
        for (n, item) in items.enumerated() {
            let wanted = first + (last - first) * Double(n) / Double(items.count - 1)
            let delta = Int((wanted - item.center).rounded())
            moveLayerContent(at: item.index, dx: horizontally ? delta : 0, dy: horizontally ? 0 : delta)
        }
        return true
    }

    /// The direct members of the group containing `index` (or the top-level layers), as block-top indices.
    public func siblings(of index: Int) -> [Int] {
        let parent = layers[index].parentID
        return layers.indices.filter { layers[$0].parentID == parent }
    }
}
