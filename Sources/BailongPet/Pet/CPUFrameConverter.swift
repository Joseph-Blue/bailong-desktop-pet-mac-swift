import Accelerate
import CoreVideo
import Darwin
import Foundation

final class ConverterWorkspacePool: @unchecked Sendable {
    static let shared = ConverterWorkspacePool()

    final class ScratchBuffer {
        private(set) var pointer: UnsafeMutableRawPointer?
        private var capacity = 0

        func reserve(_ size: Int) throws -> UnsafeMutableRawPointer? {
            guard size > 0 else { return pointer }
            if size > capacity {
                let aligned = FramePixelPool.pageAlignedSize(size)
                var address: vm_address_t = 0
                let kr = vm_allocate(mach_task_self_, &address, vm_size_t(aligned), VM_FLAGS_ANYWHERE)
                guard kr == KERN_SUCCESS, address != 0,
                      let next = UnsafeMutableRawPointer(bitPattern: UInt(address)) else {
                    if address != 0 {
                        FramePixelPool.deallocate(address, size: aligned)
                    }
                    throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.reserve.message"))
                }
                releaseStorage()
                pointer = next
                capacity = aligned
            }
            return pointer
        }

        private func releaseStorage() {
            guard let pointer, capacity > 0 else { return }
            FramePixelPool.deallocate(vm_address_t(UInt(bitPattern: pointer)), size: capacity)
            self.pointer = nil
            capacity = 0
        }

        deinit { releaseStorage() }
    }

    final class WorkspaceSet {
        let linear = ScratchBuffer()
        let scaled = ScratchBuffer()
        let scaleWork = ScratchBuffer()
        let conversionWork = ScratchBuffer()
    }

    private let lock = NSLock()
    private var cachedSet: WorkspaceSet?
    private var epoch = 0

    func borrow() -> (workspaces: WorkspaceSet, epoch: Int) {
        let (reused, token) = lock.withLock { () -> (WorkspaceSet?, Int) in
            let reused = cachedSet
            cachedSet = nil
            return (reused, epoch)
        }
        return (reused ?? WorkspaceSet(), token)
    }

    func restore(_ workspaces: WorkspaceSet, epoch token: Int) {
        let discarded: WorkspaceSet? = lock.withLock {
            guard cachedSet == nil, epoch == token else { return workspaces }
            cachedSet = workspaces
            return nil
        }
        _ = discarded
    }

    func markIdle() {
        let stale: WorkspaceSet? = lock.withLock {
            epoch += 1
            let stale = cachedSet
            cachedSet = nil
            return stale
        }
        _ = stale
    }
}

// 仅由所属 StreamingAnimation 的解码队列使用。工作区通过共享池借还，发布的 CGImage 独占像素内存。
final class CPUFrameConverter {
    private let resolution: Int
    private let cleanIsolatedPixels: Bool
    private let outputSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let outputInfo = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
    private let linearSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private var sourceSpace: CGColorSpace?
    private var converter: vImageConverter?
    private var toLinear: vImageConverter?
    private var fromLinear: vImageConverter?
    private var sourcePremultiplied = false
    private var sourceResizing = false
    private let flags = vImage_Flags(kvImageDoNotTile)

    init(resolution: Int, cleanIsolatedPixels: Bool = false) {
        self.resolution = resolution; self.cleanIsolatedPixels = cleanIsolatedPixels
    }

    func frame(from buffer: CVPixelBuffer, bounds: CGRect?) throws -> Frame {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              let colorSpace = CVImageBufferGetColorSpace(buffer)?.takeUnretainedValue(),
              let alphaMode = CVBufferCopyAttachment(buffer, kCVImageBufferAlphaChannelModeKey, nil) else {
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message"))
        }
        let premultiplied = CFEqual(alphaMode, kCVImageBufferAlphaChannelMode_PremultipliedAlpha)
        guard premultiplied || CFEqual(alphaMode, kCVImageBufferAlphaChannelMode_StraightAlpha) else {
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.2"))
        }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let resizing = width != resolution || height != resolution
        try prepareConverter(colorSpace, premultiplied: premultiplied, resizing: resizing)
        try check(CVPixelBufferLockBaseAddress(buffer, .readOnly), L10n.text(.diagnostics,"cpuFrameConverter.frame.text"))
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.3")) }
        var input = vImage_Buffer(data: base, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(buffer))
        let rowBytes = resolution * 4, byteCount = rowBytes * resolution
        let (workspaces, poolEpoch) = ConverterWorkspacePool.shared.borrow()
        defer { ConverterWorkspacePool.shared.restore(workspaces, epoch: poolEpoch) }
        if resizing {
            // 与原 Core Image 链一致：先转线性光、预乘 Alpha，再缩放，最后转回 sRGB。
            // 浮点工作区跨帧复用，避免在视频编码的非线性 RGB 上直接插值导致色调变化。
            var source = vImage_Buffer(data: try workspaces.linear.reserve(width * height * 16), height: input.height, width: input.width, rowBytes: width * 16)
            try convert(toLinear!, input: &input, output: &source, workspace: workspaces.conversionWork)
            var destination = vImage_Buffer(data: try workspaces.scaled.reserve(resolution * resolution * 16), height: vImagePixelCount(resolution), width: vImagePixelCount(resolution), rowBytes: resolution * 16)
            let scalingFlags = flags | vImage_Flags(kvImageHighQualityResampling)
            let size = vImageScale_ARGBFFFF(&source, &destination, nil, scalingFlags | vImage_Flags(kvImageGetTempBufferSize))
            guard size >= 0 else { throw failure(L10n.text(.diagnostics,"cpuFrameConverter.frame.text.2"), size) }
            try check(vImageScale_ARGBFFFF(&source, &destination, try workspaces.scaleWork.reserve(size), scalingFlags), L10n.text(.diagnostics,"cpuFrameConverter.frame.text.3"))
            // Lanczos 在边缘会过冲；恢复合法预乘范围再交给颜色转换。
            let samples = destination.data.assumingMemoryBound(to: Float.self)
            for i in stride(from: 0, to: resolution * resolution * 4, by: 4) {
                let alpha = min(1, max(0, samples[i + 3])); samples[i + 3] = alpha
                for channel in 0..<3 { samples[i + channel] = min(alpha, max(0, samples[i + channel])) }
            }
            input = destination
        }
        let storage = try FramePixelBuffer(byteCount: byteCount)
        let retainedStorage = Unmanaged.passRetained(storage)
        // Frame 与 CGDataProvider 共同持有 FramePixelBuffer；仅当双方都释放后才在 deinit 归还或释放内存。
        guard let provider = CGDataProvider(
            dataInfo: retainedStorage.toOpaque(),
            data: storage.pointer,
            size: byteCount,
            releaseData: { info, _, _ in
                guard let info else { return }
                Unmanaged<FramePixelBuffer>.fromOpaque(info).release()
            }
        ) else {
            retainedStorage.release()
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.5"))
        }
        var output = vImage_Buffer(data: storage.pointer, height: vImagePixelCount(resolution), width: vImagePixelCount(resolution), rowBytes: rowBytes)
        try convert(resizing ? fromLinear! : converter!, input: &input, output: &output, workspace: workspaces.conversionWork)
        if cleanIsolatedPixels {
            IsolatedPixelCleanup.apply(to: storage.bytes, width: resolution, height: resolution, rowBytes: rowBytes)
        }
        guard let image = CGImage(width: resolution, height: resolution, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: rowBytes, space: outputSpace, bitmapInfo: outputInfo,
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.6"))
        }
        let visible: CGRect
        if let bounds {
            visible = bounds
        } else {
            var x0 = resolution, y0 = resolution, x1 = -1, y1 = -1
            let source = storage.bytes
            for y in 0..<resolution {
                for x in 0..<resolution {
                    if source[y * rowBytes + x * 4 + 3] > 0 {
                        x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y)
                    }
                }
            }
            let scale = 512.0 / Double(resolution)
            visible = x1 < 0 ? .zero : CGRect(
                x: Double(x0) * scale, y: Double(y0) * scale,
                width: Double(x1 - x0 + 1) * scale, height: Double(y1 - y0 + 1) * scale
            )
        }
        return Frame(image: image, storage: storage, bounds: visible)
    }

    private func prepareConverter(_ colorSpace: CGColorSpace, premultiplied: Bool, resizing: Bool) throws {
        if let sourceSpace, CFEqual(sourceSpace, colorSpace), sourcePremultiplied == premultiplied, sourceResizing == resizing { return }
        var input = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(colorSpace),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.union(CGBitmapInfo(rawValue: (premultiplied ? CGImageAlphaInfo.premultipliedFirst : .first).rawValue)), version: 0, decode: nil, renderingIntent: .defaultIntent)
        var output = vImage_CGImageFormat(bitsPerComponent: 8, bitsPerPixel: 32, colorSpace: Unmanaged.passUnretained(outputSpace),
            bitmapInfo: outputInfo, version: 0, decode: nil, renderingIntent: .defaultIntent)
        var floating = vImage_CGImageFormat(bitsPerComponent: 32, bitsPerPixel: 128, colorSpace: Unmanaged.passUnretained(linearSpace),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.union(.floatComponents).union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)), version: 0, decode: nil, renderingIntent: .defaultIntent)
        converter = resizing ? nil : try makeConverter(&input, &output)
        toLinear = resizing ? try makeConverter(&input, &floating) : nil
        fromLinear = resizing ? try makeConverter(&floating, &output) : nil
        sourceSpace = colorSpace; sourcePremultiplied = premultiplied; sourceResizing = resizing
    }
    private func makeConverter(_ input: inout vImage_CGImageFormat, _ output: inout vImage_CGImageFormat) throws -> vImageConverter {
        var error: vImage_Error = 0
        guard let next = vImageConverter_CreateWithCGImageFormat(&input, &output, nil, flags, &error)?.takeRetainedValue() else {
            throw failure(L10n.text(.diagnostics,"cpuFrameConverter.makeConverter.text"), error)
        }
        return next
    }
    private func convert(_ converter: vImageConverter, input: inout vImage_Buffer, output: inout vImage_Buffer, workspace: ConverterWorkspacePool.ScratchBuffer) throws {
        let size = vImageConvert_AnyToAny(converter, &input, &output, nil, flags | vImage_Flags(kvImageGetTempBufferSize))
        guard size >= 0 else { throw failure(L10n.text(.diagnostics,"cpuFrameConverter.convert.text"), size) }
        try check(vImageConvert_AnyToAny(converter, &input, &output, try workspace.reserve(size), flags), L10n.text(.diagnostics,"cpuFrameConverter.convert.text.2"))
    }
    private func check<T: BinaryInteger>(_ error: T, _ operation: String) throws {
        if error != 0 { throw failure(operation, error) }
    }
    private func failure<T: BinaryInteger>(_ operation: String, _ error: T) -> PetFailure {
        PetFailure(message: L10n.format(.diagnostics,"cpuFrameConverter.failure.message",String(describing:operation),String(describing:error)))
    }
}
