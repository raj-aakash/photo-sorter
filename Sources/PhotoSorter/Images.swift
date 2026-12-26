// Reading pictures, and finding shots that look alike. Everything happens on this Mac.
import AppKit
import ImageIO
import Vision

// MARK: full pictures

final class Loader {
    private var cache: [String: CGImage] = [:], failed = Set<String>(), busy: [String: Operation] = [:]
    private let q: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated; return q }()
    var changed: () -> Void = {}
    private let size = min(3200, Int((NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }.max() ?? 2560)))

    func image(_ p: Photo) -> CGImage? { cache[p.id] }
    func isFailed(_ p: Photo) -> Bool { failed.contains(p.id) }
    func reset() { q.cancelAllOperations(); cache = [:]; failed = []; busy = [:] }

    /// Keeps the current photo, the next 8 and the last 3 in memory.
    func focus(_ i: Int, in photos: [Photo]) {
        let order = [i] + Array(i + 1 ..< i + 9) + Array((i - 3 ..< i).reversed())
        let want = order.filter(photos.indices.contains).map { photos[$0] }
        let ids = Set(want.map(\.id))
        cache = cache.filter { ids.contains($0.key) }
        for (id, op) in busy where !ids.contains(id) { op.cancel(); busy[id] = nil }
        for (n, p) in want.enumerated() where cache[p.id] == nil && !failed.contains(p.id) {
            if let op = busy[p.id] { if n == 0 { op.queuePriority = .veryHigh }; continue }
            guard let url = p.display else { continue }
            let id = p.id, size = size
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                guard op?.isCancelled == false else { return }
                let img = Loader.decode(url, size)
                DispatchQueue.main.async {
                    guard let self, let op, self.busy[id] === op else { return }
                    self.busy[id] = nil
                    if let img { self.cache[id] = img } else { self.failed.insert(id) }
                    self.changed()
                }
            }
            op.queuePriority = n == 0 ? .veryHigh : (n < 4 ? .high : .normal)
            busy[id] = op
            q.addOperation(op)
        }
    }

    /// A file moved while it was being read: forget the failure so it is read again.
    func retry(_ p: Photo) { failed.remove(p.id); busy[p.id]?.cancel(); busy[p.id] = nil }

    static func decode(_ url: URL, _ size: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        func make(_ always: Bool) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(src, 0, [
                (always ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent): true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
        }
        // Raw files carry a ready-made preview, which is much faster than developing the raw.
        // For full size, a preview is only good enough if it is about as large as the photo.
        if rawExts.contains(url.pathExtension.lowercased()), let t = make(false) {
            let at = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
            let full = [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight].compactMap { at?[$0] as? Int }.max() ?? 0
            if max(t.width, t.height) >= (size > 3200 ? min(size, full * 9 / 10) : min(size, 1500)) { return t }
        }
        return make(true)
    }
}

// MARK: thumbnails and similar shots

/// Small pictures for the strip, and Apple's on-device image matching. Nothing leaves the Mac.
final class Similar {
    /// Lower is stricter. Measured on camera photos: shots in a burst score 0.2 to 0.5, unrelated photos 0.75 and up.
    static let limit: Float = 0.45
    private let thumbs = NSCache<NSString, CGImage>()
    private var prints: [String: VNFeaturePrintObservation] = [:], finished = Set<String>(), loading = Set<String>()
    private var bad: [String: URL] = [:]     // where a photo was when it could not be read
    private let q: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .utility; return q }()
    private let fast: OperationQueue = { let q = OperationQueue(); q.maxConcurrentOperationCount = 3; q.qualityOfService = .userInitiated; return q }()
    private var generation = 0
    var changed: () -> Void = {}

    init() { thumbs.countLimit = 400 }
    func reset() { q.cancelAllOperations(); fast.cancelAllOperations(); generation += 1; prints = [:]; finished = []; loading = []; bad = [:]; thumbs.removeAllObjects() }

    func thumb(_ p: Photo) -> CGImage? {
        if let t = thumbs.object(forKey: p.id as NSString) { return t }
        if bad[p.id] == nil || bad[p.id] != p.display { load(p, on: fast) }
        return nil
    }

    /// Compares the photos near the current one first, then the rest.
    func analyse(_ photos: [Photo], from i: Int) {
        q.cancelAllOperations()
        for p in photos[min(i, photos.count)...] + photos[..<min(i, photos.count)].reversed() where !finished.contains(p.id) { load(p, on: q) }
    }

    private func load(_ p: Photo, on queue: OperationQueue) {
        let id = p.id, g = generation, needPrint = !finished.contains(id)
        if queue === fast { guard loading.insert(id).inserted else { return } }
        guard let url = p.display else { finished.insert(id); return }
        queue.addOperation { [weak self] in
            let img = Loader.decode(url, 360)
            var print: VNFeaturePrintObservation?
            if needPrint, let img { autoreleasepool {
                let r = VNGenerateImageFeaturePrintRequest()
                try? VNImageRequestHandler(cgImage: img).perform([r])
                print = r.results?.first
            } }
            DispatchQueue.main.async {
                guard let self, self.generation == g else { return }
                self.loading.remove(id)
                if let img { self.thumbs.setObject(img, forKey: id as NSString); self.bad[id] = nil; self.finished.insert(id) }
                else {      // do not wait for it, and only try again if the file has moved
                    self.bad[id] = url
                    if FileManager.default.fileExists(atPath: url.path) { self.finished.insert(id) }
                }
                if let print { self.prints[id] = print }
                self.changed()
            }
        }
    }

    func alike(_ a: Photo, _ b: Photo) -> Bool {
        guard let x = prints[a.id], let y = prints[b.id] else { return false }
        var d: Float = 9
        return (try? x.computeDistance(&d, to: y)) != nil && d < Similar.limit
    }

    /// The run of similar shots around photo i. One odd frame in the middle does not split a run.
    func group(_ i: Int, in photos: [Photo]) -> (range: ClosedRange<Int>, ready: Bool) {
        func linked(_ k: Int) -> Bool {   // between k and k+1
            for a in max(0, k - 2) ... k { for b in (k + 1) ... min(photos.count - 1, k + 3) where b - a <= 3 && alike(photos[a], photos[b]) { return true } }
            return false
        }
        var lo = i, hi = i
        while lo > 0, linked(lo - 1) { lo -= 1 }
        while hi < photos.count - 1, linked(hi) { hi += 1 }
        return (lo ... hi, photos[i ... min(photos.count - 1, hi + 3)].allSatisfy { finished.contains($0.id) || (bad[$0.id] != nil && bad[$0.id] == $0.display) })
    }
}
