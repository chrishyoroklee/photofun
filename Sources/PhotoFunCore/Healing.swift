import Foundation

// Retouching: seamless patching (healing brush, spot healing, content-aware fill).
extension Bitmap {
    /// Fills the zero-weight entries of a single-channel image smoothly from the known ones
    /// (multi-resolution push-pull, then a few relaxation passes).
    static func membraneFill(_ values: inout [Float], known: [Bool], width w: Int, height h: Int) {
        if w <= 0 || h <= 0 { return }
        if !known.contains(false) { return }
        if !known.contains(true) { return }
        if w > 1 || h > 1 {
            let w2 = (w + 1) / 2, h2 = (h + 1) / 2
            var small = [Float](repeating: 0, count: w2 * h2)
            var smallKnown = [Bool](repeating: false, count: w2 * h2)
            for y in 0..<h2 {
                for x in 0..<w2 {
                    var sum: Float = 0, n: Float = 0
                    for dy in 0..<2 {
                        let sy = y * 2 + dy
                        if sy >= h { continue }
                        for dx in 0..<2 {
                            let sx = x * 2 + dx
                            if sx < w && known[sy * w + sx] { sum += values[sy * w + sx]; n += 1 }
                        }
                    }
                    if n > 0 { small[y * w2 + x] = sum / n; smallKnown[y * w2 + x] = true }
                }
            }
            membraneFill(&small, known: smallKnown, width: w2, height: h2)
            // Bilinear upsample into the unknown entries.
            for y in 0..<h {
                let fy = (Float(y) + 0.5) / 2 - 0.5
                let y0 = max(0, Int(fy.rounded(.down))), y1 = min(h2 - 1, y0 + 1)
                let ty = min(1, max(0, fy - Float(y0)))
                for x in 0..<w where !known[y * w + x] {
                    let fx = (Float(x) + 0.5) / 2 - 0.5
                    let x0 = max(0, Int(fx.rounded(.down))), x1 = min(w2 - 1, x0 + 1)
                    let tx = min(1, max(0, fx - Float(x0)))
                    let top = small[y0 * w2 + x0] * (1 - tx) + small[y0 * w2 + x1] * tx
                    let bottom = small[y1 * w2 + x0] * (1 - tx) + small[y1 * w2 + x1] * tx
                    values[y * w + x] = top * (1 - ty) + bottom * ty
                }
            }
        }
        // Relax so the fill meets its border without visible steps.
        for _ in 0..<4 {
            for y in 0..<h {
                for x in 0..<w where !known[y * w + x] {
                    var sum: Float = 0, n: Float = 0
                    if x > 0 { sum += values[y * w + x - 1]; n += 1 }
                    if x < w - 1 { sum += values[y * w + x + 1]; n += 1 }
                    if y > 0 { sum += values[(y - 1) * w + x]; n += 1 }
                    if y < h - 1 { sum += values[(y + 1) * w + x]; n += 1 }
                    if n > 0 { values[y * w + x] = sum / n }
                }
            }
        }
    }

    /// Replaces `region` with detail copied from (x + dx, y + dy), colour-shifted so it meets its
    /// surroundings seamlessly. With no offset the region is filled smoothly from its border.
    public func healed(region: Mask, offset: (dx: Int, dy: Int)?) -> Bitmap {
        precondition(region.width == width && region.height == height, "heal region size mismatch")
        guard let hole = region.bounds() else { return self }
        let box = hole.insetBy(-6).intersection(bounds)
        let bw = box.width, bh = box.height
        var known = [Bool](repeating: true, count: bw * bh)
        for y in 0..<bh {
            for x in 0..<bw where region.data[(box.y + y) * width + box.x + x] != 0 { known[y * bw + x] = false }
        }
        // If the region covers its whole box there is nothing to match against: leave it alone.
        guard known.contains(true) else { return self }
        let w = width, h = height
        @inline(__always) func sourceIndex(_ x: Int, _ y: Int) -> Int? {
            guard let o = offset else { return nil }
            let sx = min(w - 1, max(0, x + o.dx)), sy = min(h - 1, max(0, y + o.dy))
            return (sy * w + sx) * 4
        }
        var out = self
        var diff = [Float](repeating: 0, count: bw * bh)
        for c in 0..<4 {
            for y in 0..<bh {
                for x in 0..<bw {
                    let i = ((box.y + y) * w + box.x + x) * 4
                    let src: Float = sourceIndex(box.x + x, box.y + y).map { Float(data[$0 + c]) } ?? 0
                    diff[y * bw + x] = Float(data[i + c]) - src
                }
            }
            Bitmap.membraneFill(&diff, known: known, width: bw, height: bh)
            for y in 0..<bh {
                for x in 0..<bw where !known[y * bw + x] {
                    let i = ((box.y + y) * w + box.x + x) * 4
                    let src: Float = sourceIndex(box.x + x, box.y + y).map { Float(data[$0 + c]) } ?? 0
                    let healed = src + diff[y * bw + x]
                    let m = Float(region.data[(box.y + y) * w + box.x + x]) / 255
                    out.data[i + c] = clampByte(Float(data[i + c]) * (1 - m) + healed * m)
                }
            }
        }
        return out
    }

    /// Finds a nearby area whose texture best continues the surroundings of `region`.
    public func healSourceOffset(for region: Mask) -> (dx: Int, dy: Int)? {
        guard let hole = region.bounds() else { return nil }
        let band = 5
        let outer = hole.insetBy(-band).intersection(bounds)
        // Sample the ring of pixels just outside the region.
        var ring = [(x: Int, y: Int)]()
        for y in outer.y..<outer.maxY {
            for x in outer.x..<outer.maxX where region.data[y * width + x] == 0 { ring.append((x, y)) }
        }
        if ring.isEmpty { return nil }
        let stride = max(1, ring.count / 300)
        let samples = Swift.stride(from: 0, to: ring.count, by: stride).map { ring[$0] }
        let reach = max(hole.width, hole.height) * 3 + 40
        let step = max(1, min(hole.width, hole.height) / 6)
        var best: (dx: Int, dy: Int)?
        var bestScore = Float.infinity
        var dy = -reach
        while dy <= reach {
            defer { dy += step }
            var dx = -reach
            while dx <= reach {
                defer { dx += step }
                // The source area must lie inside the image and clear of the region itself.
                let moved = IntRect(x: outer.x + dx, y: outer.y + dy, width: outer.width, height: outer.height)
                if moved.intersection(bounds) != moved { continue }
                if !moved.intersection(hole).isEmpty { continue }
                // Variance of the colour difference: a constant shift is free, texture mismatch is not.
                var sum = [Float](repeating: 0, count: 3), sumSq: Float = 0
                var solid = true
                for p in samples {
                    let i = (p.y * width + p.x) * 4, j = ((p.y + dy) * width + p.x + dx) * 4
                    if data[j + 3] < 128 { solid = false; break }
                    for c in 0..<3 {
                        let d = Float(data[i + c]) - Float(data[j + c])
                        sum[c] += d
                        sumSq += d * d
                    }
                }
                if !solid { continue }
                let n = Float(samples.count)
                var score = sumSq / n
                for c in 0..<3 { score -= (sum[c] / n) * (sum[c] / n) }
                // Prefer closer sources when the match is otherwise equal.
                score += Float(abs(dx) + abs(dy)) * 0.002
                if score < bestScore { bestScore = score; best = (dx, dy) }
            }
        }
        return best
    }

    /// Removes whatever is inside `region` by patching it from the best-matching nearby area.
    public func contentAwareFilled(region: Mask) -> Bitmap {
        healed(region: region, offset: healSourceOffset(for: region))
    }
}
