import UIKit
import ImageIO
import CoreImage
import CryptoKit

struct DecodedImage: @unchecked Sendable {
    let image: UIImage
    let sourceRegion: CGRect
    let needsTiles: Bool
    let ratio: Double
}
/// Pages decoded recently or ahead of time, so turning to them shows them at once instead of a
/// spinner, a small page and then a jump, and so regrouping pages (when a spread is found) doesn't
/// reload what's on screen. Decoding the next spreads starts as soon as a page is shown.
@MainActor
final class DecodedPages {
    static let shared = DecodedPages()
    struct Options: Hashable, Sendable {
        var trim: Bool
        var enhance: Bool
        var quality: ImageQuality
    }
    private final class Entry: @unchecked Sendable {
        let data: Data
        let decoded: DecodedImage
        init(data: Data, decoded: DecodedImage) { self.data = data; self.decoded = decoded }
    }
    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.totalCostLimit = 220_000_000 // bytes of decoded pixels, about 8-12 enhanced pages
        return cache
    }()
    private var inFlight: [String: Task<Entry, any Error>] = [:]
    private func key(_ page: MangaPage, _ options: Options) -> String {
        "\(page.id)|\(page.half.map { "\($0)" } ?? "-")|\(options.trim)|\(options.enhance)|\(options.quality.rawValue)"
    }
    /// The decoded image if it's ready now (shown without waiting for a run-loop turn).
    func ready(_ page: MangaPage, _ options: Options) -> DecodedImage? { cache.object(forKey: key(page, options) as NSString)?.decoded }

    /// The page's bytes and decoded image: from the cache, from a decode already running, or decoded now.
    func load(_ page: MangaPage, chapter: Chapter, pipeline: ImagePipeline, options: Options) async throws -> (Data, DecodedImage) {
        let entry = try await entry(page, chapter: chapter, pipeline: pipeline, options: options, priority: .userInitiated)
        return (entry.data, entry.decoded)
    }
    /// Decodes pages in the background (the next spreads) so they are ready when you turn to them.
    func prefetch(_ pages: [MangaPage], chapter: Chapter, pipeline: ImagePipeline, options: Options) {
        for page in pages where cache.object(forKey: key(page, options) as NSString) == nil && inFlight[key(page, options)] == nil {
            Task { _ = try? await entry(page, chapter: chapter, pipeline: pipeline, options: options, priority: .utility) }
        }
    }
    private func entry(_ page: MangaPage, chapter: Chapter, pipeline: ImagePipeline, options: Options,
                       priority: TaskPriority) async throws -> Entry {
        let id = key(page, options)
        if let hit = cache.object(forKey: id as NSString) { return hit }
        if let running = inFlight[id] { return try await running.value }
        let limit = DisplayQuality.longSide(options.quality)
        let screen = DisplayQuality.screenLongSide
        let half = page.half
        let task = Task<Entry, any Error>(priority: priority) {
            let data = try await pipeline.data(for: page, chapter: chapter)
            // Decode (and enhance) off the main thread, several pages in parallel.
            let decoded = try await Task.detached(priority: priority) {
                try PageDecoder.decode(data, trim: options.trim, limit: limit, enhance: options.enhance, half: half,
                                       enhanceTarget: screen)
            }.value
            return Entry(data: data, decoded: decoded)
        }
        inFlight[id] = task
        defer { inFlight[id] = nil }
        let result = try await task.value
        let cost = Int(result.decoded.image.size.width * result.decoded.image.size.height * result.decoded.image.scale * result.decoded.image.scale)
            * ((result.decoded.image.cgImage?.bitsPerPixel ?? 32) / 8)
        cache.setObject(result, forKey: id as NSString, cost: cost)
        return result
    }
}

/// Picks how many pixels to decode per page for this device: its screen's real pixel size,
/// headroom for zooming, its memory, and Low Power Mode.
@MainActor
enum DisplayQuality {
    /// The screen's long side in real pixels: what a page needs to be sharp when it fills the screen.
    static var screenLongSide: Double {
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.nativeBounds.size
            ?? CGSize(width: 1290, height: 2796)
        return Double(max(screen.width, screen.height))
    }
    static func longSide(_ quality: ImageQuality) -> Double {
        let screen = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.nativeBounds.size
            ?? CGSize(width: 1290, height: 2796)
        let long = Double(max(screen.width, screen.height))
        let roomy = ProcessInfo.processInfo.physicalMemory >= 7_500_000_000
        switch quality {
        case .dataSaver:
            return min(max(long, 1600), 2560)
        case .maximum:
            return roomy ? 8192 : 6144
        case .automatic:
            var factor = roomy ? 2.0 : 1.5          // room to zoom in before detail runs out
            if ProcessInfo.processInfo.isLowPowerModeEnabled { factor = 1.2 }
            return min(max(long * factor, 2048), roomy ? 6144 : 4096)
        }
    }
}

actor PageDecoder {
    static let shared = PageDecoder()
    private var checkedChapter: String?
    private var fingerprints: [SHA256.Digest: Set<Int>] = [:]
    func isRepeated(_ data: Data, chapter: String, index: Int) -> Bool {
        if checkedChapter != chapter { checkedChapter = chapter; fingerprints.removeAll() }
        let digest = SHA256.hash(data: data)
        fingerprints[digest, default: []].insert(index)
        return fingerprints[digest, default: []].count >= 3
    }
    func render(_ data: Data, trim: Bool, limit: Double, enhance: Bool, half: MangaPage.Half?) throws -> DecodedImage {
        try Task.checkCancellation()
        return try Self.decode(data, trim: trim, limit: limit, enhance: enhance, half: half)
    }
    private let tileContext = CIContext(options: [.cacheIntermediates: false])
    func tile(_ data: Data, region: CGRect, pixels: CGSize) throws -> UIImage? {
        try Task.checkCancellation()
        guard let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else { return nil }
        let bounds = source.extent
        let rect = CGRect(x: bounds.minX + region.minX * bounds.width, y: bounds.maxY - region.maxY * bounds.height,
                          width: region.width * bounds.width, height: region.height * bounds.height)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let scale = min(pixels.width / rect.width, pixels.height / rect.height, 2,
                        sqrt(4_000_000 / (rect.width * rect.height)))
        let output = source.clampedToExtent().applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0
        ])
        let transform = CGAffineTransform(scaleX: scale, y: scale)
        guard let cg = tileContext.createCGImage(output, from: rect.applying(transform).integral) else { return nil }
        return UIImage(cgImage: cg)
    }
    /// Normal pages decode to the device's quality limit on the long side. Webtoon strips (tall and
    /// narrow) keep their full width so text stays sharp, up to 16384 px tall.
    static func maxPixels(width: Double, height: Double, limit: Double = 4096) -> Double {
        let long = max(width, height)
        if height > width * 2.5 && width <= 1600 { return min(long, 16384) }
        return min(long, limit)
    }
    /// `enhanceTarget`: the long side enhancement aims for (the screen's pixel size). Enlarging
    /// beyond what the screen shows only made each page slower to prepare.
    static func decode(_ data: Data, trim: Bool = true, limit: Double = 4096, enhance: Bool = false,
                       half: MangaPage.Half? = nil, enhanceTarget: Double? = nil) throws -> DecodedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Double,
              let height = properties[kCGImagePropertyPixelHeight] as? Double,
              width > 0, height > 0, width * height <= 120_000_000,
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0,
                [kCGImageSourceCreateThumbnailFromImageAlways: true,
                 kCGImageSourceCreateThumbnailWithTransform: true,
                 kCGImageSourceShouldCacheImmediately: true,
                 kCGImageSourceThumbnailMaxPixelSize: enhance ? maxPixels(width: width, height: height, limit: limit) : min(maxPixels(width: width, height: height, limit: limit), max(width, height) * sqrt(8_000_000 / (width * height)))] as CFDictionary)
        else { throw SourceError.invalidImage }
        var base = cg
        var left = 0.0
        if let half, cg.width > 1 {
            let mid = cg.width / 2
            let rect = half == .left ? CGRect(x: 0, y: 0, width: mid, height: cg.height)
                                     : CGRect(x: mid, y: 0, width: cg.width - mid, height: cg.height)
            if let cropped = cg.cropping(to: rect) { base = cropped; left = rect.minX }
        }
        let full = CGRect(x: 0, y: 0, width: base.width, height: base.height)
        let crop = trim ? (cropMargins(base) ?? full) : full
        var final = base.cropping(to: crop) ?? base
        let region = CGRect(x: (left + crop.minX) / CGFloat(cg.width), y: crop.minY / CGFloat(cg.height),
                            width: crop.width / CGFloat(cg.width), height: crop.height / CGFloat(cg.height))
        // Long strips (webtoons, manhwa) are enhanced whenever they're narrower than the screen shows
        // them. Only strips under 720 px used to be, so typical 720-900 px strips were stretched raw
        // and their JPEG blocks showed as crunchiness.
        if enhance, final.height <= final.width * 3 || final.width < 1300 {
            let target = final.height > final.width * 3
                ? 1440 * Double(final.height) / Double(final.width)
                : min(limit * 0.66, enhanceTarget ?? limit * 0.66)
            final = PageEnhancer.enhance(final, targetLongSide: target) ?? final
        }
        return DecodedImage(image: UIImage(cgImage: final), sourceRegion: region, needsTiles: !enhance && max(width, height) > Double(max(cg.width, cg.height)) * 1.01, ratio: Double(final.width) / Double(final.height))
    }
    /// Removes plain white or black scan margins (the bars beside single pages).
    /// Conservative: an edge row/column is trimmed only when ~98% of it is blank,
    /// and never more than 15% per side, so artwork is not cut.
    static func cropMargins(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height
        guard w > 32, h > 32 else { return nil }
        let scale = min(1, 400.0 / Double(max(w, h)))
        let sw = max(1, Int(Double(w) * scale)), sh = max(1, Int(Double(h) * scale))
        var pixels = [UInt8](repeating: 0, count: sw * sh)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: sw, height: sh, bitsPerComponent: 8, bytesPerRow: sw,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: sw, height: sh))
            return true
        }
        guard drawn else { return nil }
        // Row 0 of the buffer is the top of the image.
        func blank(_ values: [UInt8], white: Bool) -> Bool {
            let hits = values.reduce(0) { $0 + ((white ? $1 >= 225 : $1 <= 30) ? 1 : 0) }
            return Double(hits) >= Double(values.count) * 0.98
        }
        func column(_ x: Int) -> [UInt8] { (0..<sh).map { pixels[$0 * sw + x] } }
        func row(_ y: Int) -> [UInt8] { Array(pixels[(y * sw)..<(y * sw + sw)]) }
        func edge(count: Int, line: (Int) -> [UInt8], reversed: Bool) -> Int {
            let limit = Int(Double(count) * 0.15)
            var best = 0
            for white in [true, false] {
                var n = 0
                while n < limit, blank(line(reversed ? count - 1 - n : n), white: white) { n += 1 }
                best = max(best, n)
            }
            return best
        }
        // Keep a little paper around the art so text never sits flush against the screen edge.
        let padX = max(1, Int(Double(sw) * 0.018)), padY = max(1, Int(Double(sh) * 0.012))
        let left = max(0, edge(count: sw, line: column, reversed: false) - padX)
        let right = max(0, edge(count: sw, line: column, reversed: true) - padX)
        let top = max(0, edge(count: sh, line: row, reversed: false) - padY)
        let bottom = max(0, edge(count: sh, line: row, reversed: true) - padY)
        guard left + right + top + bottom > 0 else { return nil }
        let fx = Double(w) / Double(sw), fy = Double(h) / Double(sh)
        let rect = CGRect(x: Double(left) * fx, y: Double(top) * fy,
                          width: Double(sw - left - right) * fx, height: Double(sh - top - bottom) * fy).integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard rect.width > Double(w) * 0.6, rect.height > Double(h) * 0.6 else { return nil }
        return rect
    }
}

/// Hands a decoded page to the panel finder at a small, fast size.
private struct PanelSource: @unchecked Sendable {
    let image: CGImage
    static func detect(_ source: PanelSource, rightToLeft: Bool) -> [PanelRect] {
        let image = source.image
        let scale = min(1, 420.0 / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        var gray = [UInt8](repeating: 255, count: w * h)
        let drawn: Bool = gray.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        return PanelDetector.panels(gray: gray, width: w, height: h, rightToLeft: rightToLeft)
    }
}

@MainActor
final class ZoomPageView: UIView, UIScrollViewDelegate {
    let scroll = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let retry = UIButton(type: .system)
    private let message = UILabel()
    private var work: Task<Void, Never>?
    private let detail = UIImageView()
    private var detailWork: Task<Void, Never>?
    private var originalData: Data?
    private(set) var failureCategory: String?
    var decodedSize: CGSize? { imageView.image?.size }
    private var sourceRegion = CGRect.zero
    private var needsTiles = false
    private var comparing = false
    struct Viewport {
        let center: CGPoint
        let magnification: CGFloat
    }
    var pendingViewport: Viewport?
    var viewport: Viewport? {
        let size = imageView.bounds.size
        guard size.width > 0, size.height > 0, scroll.zoomScale > baseScale * 1.05 else { return nil }
        let point = imageView.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll)
        return Viewport(center: CGPoint(x: point.x / size.width, y: point.y / size.height), magnification: scroll.zoomScale / baseScale)
    }
    private func restoreViewport() {
        guard let position = pendingViewport, imageView.image != nil, bounds.width > 0, bounds.height > 0 else { return }
        pendingViewport = nil
        let size = imageView.bounds.size
        let scale = min(scroll.maximumZoomScale, position.magnification * baseScale)
        let w = bounds.width / scale, h = bounds.height / scale
        scroll.zoom(to: CGRect(x: position.center.x * size.width - w / 2, y: position.center.y * size.height - h / 2,
                               width: w, height: h), animated: false)
    }
    private var lastSize = CGSize.zero
    /// True while the quick plain decode is on screen and the enhanced page is still being prepared.
    private(set) var showingPreview = false
    private var previewRatio: Double?
    private var baseScale: CGFloat = 1
    private var preference = ReaderPreferences()
    private var start: (() -> Void)?
    enum Alignment { case center, leftEdge, rightEdge }
    var alignment: Alignment = .center
    /// Single tap, with where it landed across the screen (0 = left edge, 1 = right edge).
    var tapped: ((CGFloat) -> Void)?
    /// Part of a continuous vertical strip: pinned to the top, sub-pixel overflow ignored.
    var seamless = false
    private(set) var pageIndex = 0
    /// Guided view: the page's panels in reading order, and which one is showing (-1 = the whole page).
    private var panels: [PanelRect] = []
    private var panelIndex = -1
    private var panelWork: Task<Void, Never>?
    /// Posted with the page index when "Set as cover" is chosen from a page's long-press menu.
    static let useAsCover = Notification.Name("EclipseUsePageAsCover")
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = ReaderBackdrop.current
        scroll.delegate = self; scroll.backgroundColor = ReaderBackdrop.current
        scroll.showsVerticalScrollIndicator = false; scroll.showsHorizontalScrollIndicator = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.bouncesZoom = true; scroll.alwaysBounceHorizontal = false; scroll.alwaysBounceVertical = false; scroll.isDirectionalLockEnabled = true
        imageView.contentMode = .scaleAspectFit
        imageView.addSubview(detail)
        let compare = UILongPressGestureRecognizer(target: self, action: #selector(compareOriginal(_:)))
        compare.numberOfTouchesRequired = 2
        scroll.addGestureRecognizer(compare)
        // Smooth downscaling (mipmapped) keeps screentones and crosshatching free of shimmering moiré.
        imageView.layer.minificationFilter = .trilinear
        imageView.layer.magnificationFilter = .linear
        addSubview(scroll); scroll.addSubview(imageView)
        addSubview(spinner); addSubview(message); addSubview(retry)
        message.textColor = .lightGray; message.font = .preferredFont(forTextStyle: .subheadline)
        message.numberOfLines = 0; message.textAlignment = .center
        retry.setTitle("Retry page", for: .normal); retry.tintColor = .white
        retry.addTarget(self, action: #selector(retryPage), for: .touchUpInside)
        retry.isHidden = true
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(zoom(_:)))
        doubleTap.numberOfTapsRequired = 2; scroll.addGestureRecognizer(doubleTap)
        let singleTap = UITapGestureRecognizer(target: self, action: #selector(toggleControls(_:)))
        singleTap.require(toFail: doubleTap); scroll.addGestureRecognizer(singleTap)
        scroll.accessibilityLabel = "Manga page. Pinch or double tap to zoom."
        scroll.addInteraction(UIContextMenuInteraction(delegate: self))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }
    deinit { work?.cancel() }
    func configure(page: MangaPage, index: Int, chapter: Chapter, pipeline: ImagePipeline,
                   preferences: ReaderPreferences, loaded: @escaping (Int, Double) -> Void) {
        failureCategory = nil
        preference = preferences
        pageIndex = index
        imageView.accessibilityIdentifier = "art-\(index)"
        imageView.accessibilityLabel = page.label; imageView.isAccessibilityElement = false
        start = { [weak self] in
            guard let self else { return }
            clearDetail(); work?.cancel(); imageView.image = nil; imageView.isAccessibilityElement = false; message.text = nil; retry.isHidden = true; spinner.startAnimating()
            showingPreview = false; previewRatio = nil
            let trim = preferences.trimMargins ?? true
            let enhance = preferences.enhance ?? true
            let options = DecodedPages.Options(trim: trim, enhance: enhance, quality: preferences.quality ?? .automatic)
            // A page decoded ahead of time (or shown a moment ago) appears at once, without a spinner.
            if let ready = DecodedPages.shared.ready(page, options) {
                spinner.stopAnimating(); imageView.image = ready.image; resetFit()
            }
            work = Task { [weak self] in
                do {
                    // Show a plain decode first (a fraction of the time), then swap in the enhanced page
                    // when it's ready: scrolling a long strip no longer reaches a black, empty page.
                    if enhance, DecodedPages.shared.ready(page, options) == nil {
                        var plain = options; plain.enhance = false
                        if let (_, quick) = try? await DecodedPages.shared.load(page, chapter: chapter, pipeline: pipeline, options: plain),
                           !Task.isCancelled, let self, self.imageView.image == nil {
                            self.spinner.stopAnimating(); self.imageView.image = quick.image
                            self.showingPreview = true; self.previewRatio = quick.ratio
                            self.resetFit(); loaded(index, quick.ratio)
                        }
                    }
                    let (data, decoded) = try await DecodedPages.shared.load(page, chapter: chapter, pipeline: pipeline, options: options)
                    let repeated = page.half == nil && page.url.scheme == "https"
                    let duplicate = repeated ? await PageDecoder.shared.isRepeated(data, chapter: chapter.id, index: index) : false
                    try Task.checkCancellation()
                    guard let self else { return }
                    failureCategory = duplicate ? "Repeated image" : nil
                    message.text = duplicate ? "The source returned this image on several pages. Open the chapter in the browser to check it." : nil
                    originalData = data; sourceRegion = decoded.sourceRegion; needsTiles = decoded.needsTiles
                    spinner.stopAnimating()
                    let swapInPlace = showingPreview && imageView.image != nil
                        && abs((previewRatio ?? 0) - decoded.ratio) < 0.002
                    showingPreview = false; previewRatio = nil
                    imageView.image = decoded.image
                    if swapInPlace {
                        // Same shape as the preview: keep the zoom and position you may already have.
                        scheduleDetail()
                    } else {
                        resetFit(); restoreViewport(); scheduleDetail(); loaded(index, decoded.ratio)
                    }
                    findPanels(rightToLeft: preferences.direction == .rightToLeft)
                } catch is CancellationError { }
                catch let e as URLError where e.code == .cancelled { }
                catch {
                    guard let self, !Task.isCancelled else { return }
                    if error as? SourceError == .invalidImage { await pipeline.cache.remove(page.url) }
                    spinner.stopAnimating()
                    if page.url.host == "offline" {
                        failureCategory = "Offline page unreadable"
                        message.text = "This offline page is missing or damaged. Open reader options and choose Repair offline page."
                    } else if error as? SourceError == .restricted {
                        failureCategory = "Website sign-in required"
                        message.text = "Open the site in the browser and check your sign-in, then retry."
                    } else {
                        failureCategory = error is URLError ? "Network error" : "Page unavailable"
                        message.text = error.localizedDescription
                    }
                    retry.isHidden = false
                }
            }
        }
        start?()
    }
    func cancel() { clearDetail(); work?.cancel(); work = nil; panelWork?.cancel(); start = nil; imageView.image = nil }

    // MARK: Guided view
    private func findPanels(rightToLeft: Bool) {
        panels = []; panelIndex = -1; panelWork?.cancel()
        guard preference.guided == true, preference.mode == .paged, let cg = imageView.image?.cgImage else { return }
        let box = PanelSource(image: cg)
        panelWork = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { PanelSource.detect(box, rightToLeft: rightToLeft) }.value
            guard !Task.isCancelled, let self else { return }
            self.panels = found
        }
    }
    /// Moves to the next or previous panel. Returns false when the page should turn instead.
    func stepPanel(forward: Bool) -> Bool {
        guard preference.guided == true, panels.count >= 2, imageView.image != nil else { return false }
        if forward {
            guard panelIndex < panels.count - 1 else { panelIndex = -1; return false }
            panelIndex += 1
        } else {
            guard panelIndex >= 0 else { return false }
            panelIndex -= 1
        }
        showPanel()
        return true
    }
    private func showPanel() {
        let animated = !UIAccessibility.isReduceMotionEnabled
        guard panels.indices.contains(panelIndex), let image = imageView.image else {
            UIView.animate(withDuration: animated ? 0.35 : 0) { self.scroll.setZoomScale(self.baseScale, animated: false); self.centerImage() }
            return
        }
        let panel = panels[panelIndex]
        let size = image.size
        // A little paper around the panel, then fit it to the screen's shape.
        var rect = CGRect(x: panel.x * size.width, y: panel.y * size.height, width: panel.width * size.width, height: panel.height * size.height)
            .insetBy(dx: -size.width * 0.015, dy: -size.height * 0.015)
            .intersection(CGRect(origin: .zero, size: size))
        let aspect = bounds.width / max(1, bounds.height)
        if rect.width / rect.height > aspect {
            let h = rect.width / aspect; rect = rect.insetBy(dx: 0, dy: -(h - rect.height) / 2)
        } else {
            let w = rect.height * aspect; rect = rect.insetBy(dx: -(w - rect.width) / 2, dy: 0)
        }
        UIView.animate(withDuration: animated ? 0.38 : 0, delay: 0, options: [.curveEaseInOut]) {
            self.scroll.zoom(to: rect, animated: false)
        }
    }
    func suspend() { clearDetail(); panelWork?.cancel(); work?.cancel(); work = nil; imageView.image = nil }
    func resume() { if imageView.image == nil && work == nil { start?() } }
    func updatePreferences(_ preferences: ReaderPreferences) {
        let changedFit = preference.fit != preferences.fit
        let changedTrim = (preference.trimMargins ?? true) != (preferences.trimMargins ?? true)
        preference = preferences
        if changedTrim { start?() } else if changedFit { resetFit() }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let previousCenter = imageView.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), from: scroll)
        let relative = scroll.zoomScale / max(0.001, baseScale)
        scroll.frame = bounds
        spinner.center = CGPoint(x: bounds.midX, y: bounds.midY)
        message.frame = CGRect(x: 16, y: bounds.midY - 70, width: max(0, bounds.width - 32), height: 110)
        retry.frame = CGRect(x: 16, y: bounds.midY + 45, width: max(0, bounds.width - 32), height: 50)
        if lastSize != bounds.size {
            let restore = lastSize != .zero && relative > 1.01
            lastSize = bounds.size
            resetFit()
            if restore {
                let zoom = min(scroll.maximumZoomScale, baseScale * relative)
                let size = CGSize(width: bounds.width / zoom, height: bounds.height / zoom)
                scroll.zoom(to: CGRect(x: previousCenter.x - size.width / 2, y: previousCenter.y - size.height / 2,
                                       width: size.width, height: size.height), animated: false)
            }
        }
        restoreViewport(); scheduleDetail()
    }
    private func resetFit() {
        guard let image = imageView.image, bounds.width > 0, bounds.height > 0 else { return }
        panelIndex = -1
        scroll.minimumZoomScale = 0.001; scroll.maximumZoomScale = 8
        scroll.zoomScale = 1
        imageView.frame = CGRect(origin: .zero, size: image.size); scroll.contentSize = image.size
        let width = bounds.width / image.size.width
        let height = bounds.height / image.size.height
        baseScale = preference.fit == .width ? width : min(width, height)
        scroll.minimumZoomScale = baseScale
        scroll.maximumZoomScale = max(baseScale * 6, 2)
        scroll.setZoomScale(baseScale, animated: false)
        centerImage()
        imageView.isAccessibilityElement = true
        scroll.contentOffset = .zero
    }
    private func centerImage() {
        // Center by positioning the image view itself. contentInset/contentOffset
        // centering was clamped by UIScrollView and left pages stranded at an edge.
        scroll.contentInset = .zero
        let size = imageView.frame.size
        let spareX = max(0, bounds.width - size.width)
        let x: CGFloat
        switch alignment {
        case .center: x = spareX * 0.5
        case .leftEdge: x = 0
        case .rightEdge: x = spareX
        }
        imageView.frame.origin = CGPoint(x: x, y: seamless ? 0 : max(0, bounds.height - size.height) * 0.5)
        let slack: CGFloat = seamless ? 2 : 0.5
        scroll.panGestureRecognizer.isEnabled = size.width > bounds.width + slack || size.height > bounds.height + slack
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerImage() }
    private func clearDetail() {
        detailWork?.cancel(); detail.image = nil; originalData = nil; comparing = false
    }
    @objc private func compareOriginal(_ gesture: UILongPressGestureRecognizer) {
        comparing = gesture.state == .began || gesture.state == .changed
        scheduleDetail()
    }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { scheduleDetail() }
    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { scheduleDetail() }
    func scheduleDetail() {
        detailWork?.cancel()
        guard let data = originalData, comparing || (needsTiles && scroll.zoomScale * traitCollection.displayScale > 1) else {
            detail.image = nil
            return
        }
        let box = imageView.bounds
        guard let window else { return }
        let visible = imageView.convert(scroll.bounds, from: scroll).intersection(box)
            .intersection(imageView.convert(window.bounds, from: window))
        guard !visible.isEmpty, !visible.isNull, box.width > 0, box.height > 0 else { return }
        let region = CGRect(x: sourceRegion.minX + visible.minX / box.width * sourceRegion.width,
                            y: sourceRegion.minY + visible.minY / box.height * sourceRegion.height,
                            width: visible.width / box.width * sourceRegion.width,
                            height: visible.height / box.height * sourceRegion.height)
        let density = scroll.zoomScale * traitCollection.displayScale
        let pixels = CGSize(width: visible.width * density, height: visible.height * density)
        detailWork = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                let tile = try await PageDecoder.shared.tile(data, region: region, pixels: pixels)
                try Task.checkCancellation()
                self?.detail.frame = visible
                self?.detail.image = tile
            } catch {}
        }
    }
    @objc private func retryPage() { start?() }
    @objc private func toggleControls(_ recognizer: UITapGestureRecognizer) {
        let width = window?.bounds.width ?? bounds.width
        let x = recognizer.location(in: window ?? self).x
        tapped?(width > 0 ? min(1, max(0, x / width)) : 0.5)
    }
    @objc private func zoom(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if scroll.zoomScale > baseScale * 1.05 { scroll.setZoomScale(baseScale, animated: !UIAccessibility.isReduceMotionEnabled) }
        else {
            let scale = min(scroll.maximumZoomScale, baseScale * preference.doubleTapZoom)
            let point = recognizer.location(in: imageView)
            let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
            scroll.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
                        animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
}

@MainActor
final class PageCanvasController: UIViewController {
    let groupIndex: Int
    let group: PageGroup
    private var canvases: [ZoomPageView] = []
    private let pages: [MangaPage]
    private let chapter: Chapter
    private let pipeline: ImagePipeline
    private let preferences: ReaderPreferences
    private let tapped: (CGFloat) -> Void
    private let dimensions: (Int, Double) -> Void
    init(groupIndex: Int, group: PageGroup, pages: [MangaPage], chapter: Chapter,
         pipeline: ImagePipeline, preferences: ReaderPreferences, tap: @escaping (CGFloat) -> Void,
         dimensions: @escaping (Int, Double) -> Void) {
        self.groupIndex = groupIndex; self.group = group; self.pages = pages; self.chapter = chapter
        self.pipeline = pipeline; self.preferences = preferences; tapped = tap; self.dimensions = dimensions
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unsupported") }
    var restoredViewports: [String: ZoomPageView.Viewport] = [:]
    func viewports() -> [String: ZoomPageView.Viewport] {
        var result: [String: ZoomPageView.Viewport] = [:]
        for canvas in canvases {
            if let page = pages[safe: canvas.pageIndex] { result[page.id] = canvas.viewport }
        }
        return result
    }
    private var ratios: [Double] = []
    override func loadView() {
        view = UIView(); view.backgroundColor = ReaderBackdrop.current
        let order = group.displayOrder(preferences.direction)
        for (slot, index) in order.enumerated() {
            let canvas = ZoomPageView(frame: .zero); canvas.alignment = .center
            canvas.tapped = tapped; view.addSubview(canvas); canvases.append(canvas)
            let page = pages[index]
            canvas.pendingViewport = restoredViewports[page.id]
            if let w = page.width, let h = page.height, w > 0, h > 0 { ratios.append(w / h) } else { ratios.append(0.707) }
            canvas.configure(page: page, index: index, chapter: chapter, pipeline: pipeline, preferences: preferences) { [weak self] i, ratio in
                guard let self else { return }
                if abs(self.ratios[slot] - ratio) > 0.001 { self.ratios[slot] = ratio; self.view.setNeedsLayout() }
                self.dimensions(i, ratio)
            }
        }
    }
    // Facing pages are laid out as one book-like unit: both pages share a height,
    // sit flush at the spine, and the pair is centered in the viewport. This keeps
    // pages from being stranded at the screen edges with a black gap in between.
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0, !canvases.isEmpty else { return }
        if canvases.count == 1 { canvases[0].frame = bounds; return }
        let total = ratios.reduce(0, +)
        let height = min(bounds.height, bounds.width / max(0.01, total))
        var x = (bounds.width - height * total) / 2
        let y = (bounds.height - height) / 2
        for (canvas, ratio) in zip(canvases, ratios) {
            let width = height * ratio
            canvas.frame = CGRect(x: x, y: y, width: width, height: height).integral
            x += width
        }
    }
    func releaseImages() { canvases.forEach { $0.suspend() } }
    /// Guided view works on single pages; spreads turn as usual.
    func stepPanel(forward: Bool) -> Bool { canvases.count == 1 ? canvases[0].stepPanel(forward: forward) : false }
    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated); canvases.forEach { $0.resume() }
    }
    // UIKit may reuse this canvas immediately during a reverse turn. Its decoded
    // image lives with the controller and can be reclaimed under memory pressure.
}

/// Long-press a page: share it, save it to Photos, or make it the series cover.
extension ZoomPageView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard let image = imageView.image else { return nil }
        let index = pageIndex
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let share = UIAction(title: "Share page", image: UIImage(systemName: "square.and.arrow.up")) { _ in
                self?.present(UIActivityViewController(activityItems: [image], applicationActivities: nil))
            }
            let save = UIAction(title: "Save to Photos", image: UIImage(systemName: "square.and.arrow.down")) { _ in
                UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
            }
            let cover = UIAction(title: "Set as cover", image: UIImage(systemName: "photo")) { _ in
                NotificationCenter.default.post(name: ZoomPageView.useAsCover, object: nil, userInfo: ["index": index])
            }
            var actions = [share, save, cover]
            if let self, self.panelIndex >= 0 {
                actions.append(UIAction(title: "Show whole page") { [weak self] _ in self?.panelIndex = -1; self?.showPanel() })
                actions.append(UIAction(title: "Skip panel") { [weak self] _ in _ = self?.stepPanel(forward: true) })
            }
            return UIMenu(children: actions)
        }
    }
    // The lifted page is a snapshot of this view alone, above the reader's warm filter and dimming
    // (they're drawn over the whole reader), so it would show the page untinted. Draw them into it.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        tintedPreview()
    }
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        tintedPreview()
    }
    private func tintedPreview() -> UITargetedPreview? {
        let warmth = ReaderTint.warmth, dimming = ReaderTint.dimming
        guard warmth > 0 || dimming > 0, window != nil, scroll.bounds.width > 1, scroll.bounds.height > 1 else { return nil }
        let bounds = scroll.bounds
        let picture = UIGraphicsImageRenderer(bounds: CGRect(origin: .zero, size: bounds.size)).image { context in
            scroll.drawHierarchy(in: CGRect(origin: .zero, size: bounds.size), afterScreenUpdates: false)
            let area = CGRect(origin: .zero, size: bounds.size)
            if warmth > 0 {
                context.cgContext.setBlendMode(.multiply)
                UIColor(red: 1.0, green: 0.62, blue: 0.32, alpha: warmth).setFill()
                context.fill(area)
            }
            if dimming > 0 {
                context.cgContext.setBlendMode(.normal)
                UIColor(white: 0, alpha: dimming).setFill()
                context.fill(area)
            }
        }
        let view = UIImageView(image: picture)
        view.frame = CGRect(origin: .zero, size: bounds.size)
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), from: scroll)
        return UITargetedPreview(view: view, parameters: parameters, target: UIPreviewTarget(container: self, center: center))
    }
    private func present(_ controller: UIViewController) {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = self
            popover.sourceRect = CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
        }
        top?.present(controller, animated: true)
    }
}
