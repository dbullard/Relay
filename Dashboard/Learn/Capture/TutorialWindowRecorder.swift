//
//  TutorialWindowRecorder.swift
//  Relay
//
//  Records Relay's own window to an HEVC movie for the Learn Relay lessons.
//  DEBUG builds on macOS only: see Tools/TutorialCapture/capture-tutorial-media.sh.
//

#if os(macOS) && DEBUG
import AppKit
import AVFoundation
import CoreVideo
import QuartzCore

/// Snapshots a window (and any sheet attached to it) with `NSView.cacheDisplay`, which draws the
/// app's own views and needs no Screen Recording permission, and appends the frames to a movie.
@MainActor
final class TutorialWindowRecorder {
    enum RecorderError: Error {
        case cannotCreateWriter(Error)
        case cannotAddInput
        case cannotStart(Error?)
    }

    let window: NSWindow
    let outputURL: URL
    /// Movie size in pixels. Frames are drawn at this size, so the window content is scaled to fit.
    let pixelSize: CGSize
    let framesPerSecond: Double
    /// Drawn over each finished frame (the capture pointer). The context is bottom-up, in
    /// pixels; `scale` is pixels per window point.
    var overlay: ((CGContext, CGFloat) -> Void)?

    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var timer: Timer?
    private var startTime: CFTimeInterval = 0
    private var lastPresentationTime: CMTime = .invalid
    private(set) var frameCount = 0
    private(set) var droppedFrameCount = 0
    /// Total time spent drawing frames, to spot when snapshots can't keep up.
    private(set) var totalDrawTime: CFTimeInterval = 0

    init(window: NSWindow, outputURL: URL, pixelSize: CGSize, framesPerSecond: Double = 30) {
        self.window = window
        self.outputURL = outputURL
        self.pixelSize = pixelSize
        self.framesPerSecond = framesPerSecond
    }

    func start() throws {
        try? FileManager.default.removeItem(at: outputURL)
        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        } catch {
            throw RecorderError.cannotCreateWriter(error)
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(pixelSize.width),
            AVVideoHeightKey: Int(pixelSize.height),
            AVVideoCompressionPropertiesKey: [
                // UI footage is mostly flat colour and compresses well; this keeps a 10 s clip
                // around 1 MB without visible ringing on text.
                AVVideoAverageBitRateKey: 1_400_000,
                AVVideoExpectedSourceFrameRateKey: Int(framesPerSecond),
                AVVideoMaxKeyFrameIntervalKey: Int(framesPerSecond * 2)
            ] as [String: Any]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: Int(pixelSize.width),
                kCVPixelBufferHeightKey as String: Int(pixelSize.height),
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true
            ]
        )
        guard writer.canAdd(input) else { throw RecorderError.cannotAddInput }
        writer.add(input)
        guard writer.startWriting() else { throw RecorderError.cannotStart(writer.error) }
        writer.startSession(atSourceTime: .zero)

        self.writer = writer
        self.input = input
        self.adaptor = adaptor
        startTime = CACurrentMediaTime()
        lastPresentationTime = .invalid
        frameCount = 0
        droppedFrameCount = 0

        captureFrame()
        let timer = Timer(timeInterval: 1.0 / framesPerSecond, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureFrame() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Stops capturing and finishes the movie file.
    func stop() async {
        timer?.invalidate()
        timer = nil
        guard let writer, let input else { return }
        input.markAsFinished()
        await writer.finishWriting()
        self.writer = nil
        self.input = nil
        self.adaptor = nil
    }

    /// The window as it looks now, scaled to `pixelSize`.
    func snapshot() -> CGImage? {
        guard let context = CGContext(
            data: nil,
            width: Int(pixelSize.width),
            height: Int(pixelSize.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        draw(into: context)
        return context.makeImage()
    }

    // MARK: - Frames

    private func captureFrame() {
        guard let input, let adaptor, input.isReadyForMoreMediaData, let pool = adaptor.pixelBufferPool else {
            droppedFrameCount += 1
            return
        }
        // Real elapsed time, so the movie plays at the speed the storyboard ran even when a
        // snapshot takes longer than a frame.
        let elapsed = CACurrentMediaTime() - startTime
        let time = CMTime(seconds: elapsed, preferredTimescale: 600)
        if lastPresentationTime.isValid, time <= lastPresentationTime { return }

        var bufferOut: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &bufferOut)
        guard let buffer = bufferOut else { droppedFrameCount += 1; return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: CVPixelBufferGetWidth(buffer),
            height: CVPixelBufferGetHeight(buffer),
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { droppedFrameCount += 1; return }
        let drawStart = CACurrentMediaTime()
        draw(into: context)
        totalDrawTime += CACurrentMediaTime() - drawStart
        if adaptor.append(buffer, withPresentationTime: time) {
            lastPresentationTime = time
            frameCount += 1
        } else {
            droppedFrameCount += 1
        }
    }

    /// Draws the window's content, then any attached sheet at its place over the window.
    private func draw(into context: CGContext) {
        let target = CGRect(origin: .zero, size: pixelSize)
        context.setFillColor(NSColor.black.cgColor)
        context.fill(target)
        guard let contentView = window.contentView else { return }
        let windowFrame = window.frame
        let contentRect = window.contentRect(forFrameRect: windowFrame)
        let scale = pixelSize.width / contentRect.width

        if let image = Self.image(of: contentView) {
            context.interpolationQuality = .high
            context.draw(image, in: target)
        }

        var sheet = window.attachedSheet
        while let current = sheet, let sheetView = current.contentView {
            if let image = Self.image(of: sheetView) {
                // Window coordinates are bottom-up, like the context.
                let sheetRect = current.contentRect(forFrameRect: current.frame)
                let rect = CGRect(
                    x: (sheetRect.minX - contentRect.minX) * scale,
                    y: (sheetRect.minY - contentRect.minY) * scale,
                    width: sheetRect.width * scale,
                    height: sheetRect.height * scale
                )
                // A sheet's material background is drawn by the window server, so the snapshot
                // has none and the window would show through. Back it with the dark sheet colour.
                let backing = CGPath(roundedRect: rect, cornerWidth: 12 * scale, cornerHeight: 12 * scale, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -6 * scale), blur: 30 * scale,
                                  color: NSColor.black.withAlphaComponent(0.45).cgColor)
                context.addPath(backing)
                context.setFillColor(CGColor(gray: 0.14, alpha: 1))
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(backing)
                context.clip()
                context.draw(image, in: rect)
                context.restoreGState()
            }
            sheet = current.attachedSheet
        }

        // Popovers attached to the window are child windows. Like sheets, their material is
        // drawn by the window server (the snapshot of their frame view comes out as a
        // rainbow edge), so draw the content over a dark backing instead.
        for child in window.childWindows ?? [] where child.isVisible {
            guard let content = child.contentView, let image = Self.image(of: content) else { continue }
            let childRect = child.contentRect(forFrameRect: child.frame)
            let rect = CGRect(
                x: (childRect.minX - contentRect.minX) * scale,
                y: (childRect.minY - contentRect.minY) * scale,
                width: childRect.width * scale,
                height: childRect.height * scale
            )
            let backing = CGPath(roundedRect: rect, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil)
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -4 * scale), blur: 18 * scale,
                              color: NSColor.black.withAlphaComponent(0.4).cgColor)
            context.addPath(backing)
            context.setFillColor(CGColor(gray: 0.16, alpha: 1))
            context.fillPath()
            context.restoreGState()
            context.saveGState()
            context.addPath(backing)
            context.clip()
            context.draw(image, in: rect)
            context.restoreGState()
        }

        overlay?(context, scale)
    }

    /// Draws `view` at 1x. `bitmapImageRepForCachingDisplay` would draw at the screen's backing
    /// scale (2x), which takes four times as long and capped recordings at about 4 fps.
    private static func image(of view: NSView) -> CGImage? {
        let bounds = view.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int(bounds.width.rounded()),
                pixelsHigh: Int(bounds.height.rounded()),
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ) else { return nil }
        rep.size = bounds.size
        view.cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }
}

extension CGImage {
    /// Writes the image as a JPEG (poster frames for the lessons).
    @discardableResult
    func writeJPEG(to url: URL, quality: Double = 0.82) -> Bool {
        let rep = NSBitmapImageRep(cgImage: self)
        guard let data = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else { return false }
        return (try? data.write(to: url)) != nil
    }
}
#endif
