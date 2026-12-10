import CoreVideo
import Metal
import MetalKit
import UIKit

/// Region specification (reserved for RePad Region Engine floating zoomed windows).
struct VideoRenderRegion {
    let sourceRect: CGRect   // Normalized [0..1] in source video frame
    let displayRect: CGRect  // Points in MTKView bounds
    let opacity: Float
}

private struct VideoVertex {
    var position: SIMD2<Float>
    var texCoord: SIMD2<Float>
}

private struct RegionUniforms {
    var opacity: Float
}

/// Zero-copy NV12 -> Metal renderer sharing a single decoded CVPixelBuffer across
/// the main aspect-fit viewport and any future floating zoomed regions.
final class MetalVideoRenderer: NSObject, MTKViewDelegate {
    let mtkView: MTKView

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLRenderPipelineState
    private var textureCache: CVMetalTextureCache?

    private let frameLock = NSLock()
    private var latestPixelBuffer: CVPixelBuffer?
    private var pendingDraw = false
    private var videoSize = CGSize(width: 1920, height: 1080)

    /// Extra floating regions drawn on top of the main video from the same frame.
    var overlayRegions: [VideoRenderRegion] = []

    /// Exact aspect-fit rectangle of the main video inside `mtkView.bounds` (shared with hit-testing).
    var mainVideoRect: CGRect {
        let bounds = mtkView.bounds
        guard bounds.width > 0, bounds.height > 0, videoSize.width > 0, videoSize.height > 0 else {
            return bounds
        }
        let viewAspect = bounds.width / bounds.height
        let videoAspect = videoSize.width / videoSize.height
        if videoAspect > viewAspect {
            let h = bounds.width / videoAspect
            return CGRect(x: 0, y: (bounds.height - h) * 0.5, width: bounds.width, height: h)
        } else {
            let w = bounds.height * videoAspect
            return CGRect(x: (bounds.width - w) * 0.5, y: 0, width: w, height: bounds.height)
        }
    }

    init?(frame: CGRect) {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue(),
              let library = device.makeDefaultLibrary(),
              let vertFn = library.makeFunction(name: "videoVertex"),
              let fragFn = library.makeFunction(name: "videoFragmentNV12") else {
            return nil
        }

        self.device = device
        self.commandQueue = queue

        let view = MTKView(frame: frame, device: device)
        view.colorPixelFormat = .bgra8Unorm
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.framebufferOnly = true
        view.isPaused = true
        view.enableSetNeedsDisplay = false
        if let metalLayer = view.layer as? CAMetalLayer {
            // Cut swapchain buffering from 3 -> 2 drawables for lower display latency
            metalLayer.maximumDrawableCount = 2
        }
        self.mtkView = view

        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = vertFn
        desc.fragmentFunction = fragFn
        desc.colorAttachments[0].pixelFormat = view.colorPixelFormat
        desc.colorAttachments[0].isBlendingEnabled = true
        desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha

        guard let pipeline = try? device.makeRenderPipelineState(descriptor: desc) else {
            return nil
        }
        self.pipelineState = pipeline

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        self.textureCache = cache

        super.init()
        view.delegate = self
    }

    func submitFrame(_ pixelBuffer: CVPixelBuffer) {
        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)

        frameLock.lock()
        latestPixelBuffer = pixelBuffer
        if w > 0 && h > 0 {
            videoSize = CGSize(width: w, height: h)
        }
        // Coalesce draws: always render only the newest frame, never build a backlog
        let shouldSchedule = !pendingDraw
        if shouldSchedule {
            pendingDraw = true
        }
        frameLock.unlock()

        if shouldSchedule {
            DispatchQueue.main.async { [weak self] in
                self?.mtkView.draw()
            }
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        frameLock.lock()
        let pixelBuffer = latestPixelBuffer
        pendingDraw = false
        frameLock.unlock()

        guard let pixelBuffer,
              let cache = textureCache,
              let drawable = view.currentDrawable,
              let rpd = view.currentRenderPassDescriptor else {
            return
        }

        let yW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
        let yH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
        let uvW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
        let uvH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)

        var yCVTex: CVMetalTexture?
        var uvCVTex: CVMetalTexture?
        let st1 = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil, .r8Unorm, yW, yH, 0, &yCVTex
        )
        let st2 = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil, .rg8Unorm, uvW, uvH, 1, &uvCVTex
        )
        guard st1 == kCVReturnSuccess, st2 == kCVReturnSuccess,
              let yTex = yCVTex.flatMap({ CVMetalTextureGetTexture($0) }),
              let uvTex = uvCVTex.flatMap({ CVMetalTextureGetTexture($0) }) else {
            return
        }

        guard let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        encoder.setRenderPipelineState(pipelineState)
        encoder.setFragmentTexture(yTex, index: 0)
        encoder.setFragmentTexture(uvTex, index: 1)

        let bounds = view.bounds
        // 1. Draw main aspect-fit viewport
        drawRegion(
            encoder: encoder,
            bounds: bounds,
            sourceRect: CGRect(x: 0, y: 0, width: 1, height: 1),
            displayRect: mainVideoRect,
            opacity: 1.0
        )

        // 2. Draw any floating zoomed regions from the exact same textures
        for region in overlayRegions {
            drawRegion(
                encoder: encoder,
                bounds: bounds,
                sourceRect: region.sourceRect,
                displayRect: region.displayRect,
                opacity: region.opacity
            )
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    private func drawRegion(
        encoder: MTLRenderCommandEncoder,
        bounds: CGRect,
        sourceRect: CGRect,
        displayRect: CGRect,
        opacity: Float
    ) {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let x0 = Float((displayRect.minX / bounds.width) * 2.0 - 1.0)
        let x1 = Float((displayRect.maxX / bounds.width) * 2.0 - 1.0)
        let y0 = Float(1.0 - (displayRect.minY / bounds.height) * 2.0)
        let y1 = Float(1.0 - (displayRect.maxY / bounds.height) * 2.0)

        let u0 = Float(sourceRect.minX)
        let u1 = Float(sourceRect.maxX)
        let v0 = Float(sourceRect.minY)
        let v1 = Float(sourceRect.maxY)

        let verts: [VideoVertex] = [
            VideoVertex(position: SIMD2(x0, y0), texCoord: SIMD2(u0, v0)),
            VideoVertex(position: SIMD2(x1, y0), texCoord: SIMD2(u1, v0)),
            VideoVertex(position: SIMD2(x0, y1), texCoord: SIMD2(u0, v1)),
            VideoVertex(position: SIMD2(x1, y1), texCoord: SIMD2(u1, v1)),
        ]
        var uniforms = RegionUniforms(opacity: opacity)
        encoder.setVertexBytes(verts, length: MemoryLayout<VideoVertex>.stride * verts.count, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<RegionUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
}
