import AppKit
import AVFoundation
import Darwin

struct PetFailure: LocalizedError { let message: String; var errorDescription: String? { message } }

enum Paths {
    static let isReleaseBuild = Bundle.main.object(forInfoDictionaryKey:"BailongReleaseBuild") as? Bool == true
    static let localBuildCommit = Bundle.main.object(forInfoDictionaryKey:"BailongLocalBuildCommit") as? String
    static var localBuildSource: String? {
        guard !isReleaseBuild, let commit = localBuildCommit else { return nil }
        let branch = Bundle.main.object(forInfoDictionaryKey:"BailongLocalBuildBranch") as? String
        let dirty = Bundle.main.object(forInfoDictionaryKey:"BailongLocalBuildDirty") as? Bool == true
        return [branch, String(commit.prefix(8)), dirty ? L10n.text(.about,"aboutPage.uncommitted") : nil]
            .compactMap { $0 }.joined(separator: " · ")
    }
    static let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let resources: URL = {
        if Bundle.main.bundleURL.pathExtension == "app" { return Bundle.main.resourceURL! }
        return project.appendingPathComponent("local-assets")
    }()
    static let assets = resources.appendingPathComponent(Bundle.main.bundleURL.pathExtension == "app" ? "outputs/白龙桌宠素材" : "native-hevc/catalog")
    static let data = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BAILONG_DATA_DIR"] ??
        NSHomeDirectory() + "/Library/Application Support/BailongPetAppKit")
    static func readVersion() throws -> String {
        let url = Bundle.main.bundleURL.pathExtension == "app" ? resources.appendingPathComponent("VERSION") : project.appendingPathComponent("VERSION")
        let version = try String(contentsOf:url,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
        guard SemanticVersion(version) != nil else {throw PetFailure(message:L10n.text(.diagnostics,"resources.readVersion.message"))}
        return version
    }
    static var version:String {
        switch Result(catching:readVersion) {
        case .success(let value): return value
        case .failure: return L10n.text(.diagnostics,"resources.failure")
        }
    }
}

struct Clip: Decodable {
    let id: String
    let name: String?
    let file: String
    let playbackFile: String?
    let durationMs: Double
    let renderScale: Double?
    let renderOffset: [Double]?
    let line: String?
    let number: String?
    let sourceFacing: String?
    let movementSpeed: Double?
    let movementAngleRange: [Double]?
    let moveStartMs: Double?
    let moveStopMs: Double?
    var title: String {
        L10n.assetText(.animations,"animation.\(id).title") ?? name ?? id
    }
    var localizedLine: String? {L10n.assetText(.dialogue,"animation.\(id).line") ?? line}
}
struct Catalog: Decodable {
    let idle: Clip
    let additionalIdleAnimations: [Clip]
    let variants: [Clip]
    let workAnimations: [Clip?]
    let movementAnimations: [Clip]
    let dragAnimation: Clip
    let landingAnimation: Clip
    let quotaAnimation: Clip
    var idles: [Clip] { [idle] + additionalIdleAnimations.prefix(1) }
    var extras: [Clip] { Array(additionalIdleAnimations.dropFirst()) }
    var work: [Clip] { workAnimations.compactMap { $0 } }
    var movementAnimationsForDisplay: [Clip] {
        guard let left = movementAnimations.firstIndex(where: {$0.id == "move02left"}),
              let right = movementAnimations.firstIndex(where: {$0.id == "move02"}),
              left > right else {return movementAnimations}
        var clips = movementAnimations
        let leftRun = clips.remove(at:left)
        clips.insert(leftRun,at:right)
        return clips
    }
    var all: [Clip] { idles + extras + variants + work + movementAnimations + [dragAnimation, landingAnimation, quotaAnimation] }
    static func load() throws -> Catalog {
        try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: Paths.assets.appendingPathComponent("素材清单.json")))
    }
}

final class FramePixelPool: @unchecked Sendable {
    static let shared = FramePixelPool()
    private static let maxCachedSlabs = 24
    private struct Slab {
        let address: vm_address_t
        let allocationSize: Int
    }
    private let lock = NSLock()
    private var slabByteCount = 0
    private var slabs = [Slab]()

    static func pageAlignedSize(_ size: Int) -> Int {
        let page = Int(vm_page_size)
        let clamped = max(1, size)
        return ((clamped + page - 1) / page) * page
    }

    static func deallocate(_ address: vm_address_t, size: Int) {
        guard address != 0, size > 0 else { return }
        vm_deallocate(mach_task_self_, address, vm_size_t(size))
    }

    deinit { drain() }

    func acquire(byteCount: Int) throws -> (address: vm_address_t, allocationSize: Int) {
        let allocationSize = Self.pageAlignedSize(byteCount)
        let (reused, stale) = lock.withLock { () -> (Slab?, [Slab]) in
            if slabByteCount != byteCount {
                let stale = slabs
                slabs.removeAll()
                slabByteCount = byteCount
                return (nil, stale)
            }
            return (slabs.popLast(), [])
        }
        for slab in stale { Self.deallocate(slab.address, size: slab.allocationSize) }
        if let reused { return (reused.address, reused.allocationSize) }
        var address: vm_address_t = 0
        let kr = vm_allocate(mach_task_self_, &address, vm_size_t(allocationSize), VM_FLAGS_ANYWHERE)
        guard kr == KERN_SUCCESS, address != 0 else {
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.4"))
        }
        return (address, allocationSize)
    }

    func release(address: vm_address_t, byteCount: Int, allocationSize: Int) {
        let keep = lock.withLock { () -> Bool in
            guard byteCount > 0, slabByteCount == byteCount, slabs.count < Self.maxCachedSlabs else { return false }
            slabs.append(Slab(address: address, allocationSize: allocationSize))
            return true
        }
        if !keep {
            Self.deallocate(address, size: allocationSize)
        }
    }

    func drain() {
        let stale = lock.withLock { () -> [Slab] in
            let stale = slabs
            slabs.removeAll()
            slabByteCount = 0
            return stale
        }
        for slab in stale { Self.deallocate(slab.address, size: slab.allocationSize) }
    }
}

final class FramePixelBuffer: @unchecked Sendable {
    let byteCount: Int
    let allocationSize: Int
    let pointer: UnsafeMutableRawPointer
    private let alphaLock = NSLock()
    private var cachedAlpha: Data?
    var bytes: UnsafeMutablePointer<UInt8> { pointer.assumingMemoryBound(to: UInt8.self) }

    init(byteCount: Int) throws {
        precondition(byteCount > 0)
        let (address, allocationSize) = try FramePixelPool.shared.acquire(byteCount: byteCount)
        guard let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) else {
            FramePixelPool.shared.release(address: address, byteCount: byteCount, allocationSize: allocationSize)
            throw PetFailure(message: L10n.text(.diagnostics,"cpuFrameConverter.frame.message.4"))
        }
        self.byteCount = byteCount
        self.allocationSize = allocationSize
        self.pointer = pointer
    }

    func alphaData(width: Int, height: Int, rowBytes: Int) -> Data {
        alphaLock.withLock {
            if let cachedAlpha { return cachedAlpha }
            var data = Data(count: width * height)
            let source = bytes
            data.withUnsafeMutableBytes { destination in
                for y in 0..<height {
                    for x in 0..<width {
                        destination[y * width + x] = source[y * rowBytes + x * 4 + 3]
                    }
                }
            }
            cachedAlpha = data
            return data
        }
    }

    deinit {
        FramePixelPool.shared.release(
            address: vm_address_t(UInt(bitPattern: pointer)),
            byteCount: byteCount,
            allocationSize: allocationSize
        )
    }
}

struct Frame {
    let image: CGImage
    let storage: FramePixelBuffer
    let bounds: CGRect
    var cost: Int { image.bytesPerRow * image.height }
    func alpha(x: Int, y: Int) -> UInt8 {
        guard (0..<512).contains(x), (0..<512).contains(y) else { return 0 }
        let px = min(image.width - 1, x * image.width / 512)
        let py = min(image.height - 1, y * image.height / 512)
        return storage.bytes[py * image.bytesPerRow + px * 4 + 3]
    }
    var pixels: Data {
        storage.alphaData(width: image.width, height: image.height, rowBytes: image.bytesPerRow)
    }
}
struct AnimationLoadTiming {
    let requestedAt: Double
    let firstFrameAt: Double
    let readyAt: Double
    var handedAt: Double?
    var submittedAt: Double?
    // 本段首次提交后清除，只在监视运行中保存交接前的动作及等帧汇总。
    var monitorTransition:String?
}

// 帧数组构造后不再改变，CGImage 与 Data 均以只读方式跨队列使用。
final class Animation: NSObject, @unchecked Sendable {
    let frames: [Frame]
    let stream: StreamingAnimation?
    let fps: Double
    // 发布后仅在主线程记录交接和首次图层更新，不保留历史帧或逐帧日志。
    var loadTiming: AnimationLoadTiming?
    init(_ frames: [Frame], stream: StreamingAnimation? = nil, fps: Double = 24, loadTiming: AnimationLoadTiming? = nil) {
        self.frames = frames; self.stream = stream; self.fps = fps; self.loadTiming = loadTiming
    }
    var frameCount: Int { stream?.frameCount ?? frames.count }
    var retainedFrames: [Frame] { stream?.retainedFrames(first:frames.first) ?? frames }
}

private final class WeakAnimation {
    weak var value: Animation?
    init(_ value: Animation) { self.value = value }
}

// 可变解码状态由 lock 保护；默认流式读取，CPU 工作区随当前动画复用，整段预加载按偏好启用。
final class Decoder: @unchecked Sendable {
    static let openingCacheLimit = 24 * 1024 * 1024
    private static let openingFrameLimit = 6
    private struct OpeningKey: Equatable {
        let file: String
        let resolution: Int
        let fpsLimit: Double?
        let cappedPlaybackRate: Double?
        let cleanIsolatedPixels: Bool
    }
    private struct Opening {
        let key: OpeningKey
        let entries: [StreamingAnimation.Entry]
        let bytes: Int
    }
    private let lock = NSLock()
    private let group = DispatchGroup()
    private var worker: Task<Void, Never>?
    private var stream: StreamingAnimation?
    private var generation = 0
    private var bufferCapacity = 12
    private var preloadWhole = false
    private var openingCacheEnabled = false
    private var openingCacheRevision = 0
    private var openings = [Opening]() // 从最近最少使用到最近使用。
    private var openingBytes = 0, openingHits = 0
    private var preloadProgress: (id: String, frames: Int, total: Int)?
    func preloadingStatistics() -> (id: String, frames: Int, total: Int)? { lock.withLock { preloadProgress } }
    private var resident = [String: WeakAnimation]()
    func residentFrameStatistics(additionalImages: [CGImage] = []) -> (clips: Int, frames: Int, bytes: Int, openingClips: Int, openingBytes: Int, hits: Int) {
        lock.withLock {
            let live = resident.values.compactMap { $0.value }
            var unique = [ObjectIdentifier:Int]()
            for animation in live { for frame in animation.retainedFrames { unique[ObjectIdentifier(frame.image)] = frame.cost } }
            for opening in openings { for entry in opening.entries { unique[ObjectIdentifier(entry.frame.image)] = entry.frame.cost } }
            for image in additionalImages {
                let key = ObjectIdentifier(image)
                unique[key] = max(unique[key] ?? 0, image.bytesPerRow * image.height)
            }
            return (live.count,unique.count,unique.values.reduce(0,+),openings.count,openingBytes,openingHits)
        }
    }
    func setOpeningCacheEnabled(_ enabled: Bool) {
        lock.withLock {
            guard openingCacheEnabled != enabled else { return }
            openingCacheEnabled = enabled; clearOpenings()
        }
    }
    func discardOpeningCache() {
        lock.withLock { clearOpenings() }
        FramePixelPool.shared.drain()
    }
    private func clearOpenings() {
        openingCacheRevision += 1; openings.removeAll(); openingBytes = 0
    }
    private func rememberOpening(key: OpeningKey, entries: [StreamingAnimation.Entry]) {
        let bytes = entries.reduce(0) { $0 + $1.frame.cost }
        guard !entries.isEmpty, bytes <= Self.openingCacheLimit else { return }
        if let index = openings.firstIndex(where:{$0.key == key}) { openingBytes -= openings.remove(at:index).bytes }
        while openingBytes + bytes > Self.openingCacheLimit { openingBytes -= openings.removeFirst().bytes }
        openings.append(Opening(key:key,entries:entries,bytes:bytes)); openingBytes += bytes
    }
    func configure(bufferCapacity: Int, preloadWhole: Bool) {
        cancel()
        lock.withLock {
            self.bufferCapacity = bufferCapacity; self.preloadWhole = preloadWhole
            resident.removeAll(); clearOpenings()
        }
        FramePixelPool.shared.drain()
        ConverterWorkspacePool.shared.markIdle()
    }
    func cancel() {
        cancelLoad(keepingStream: false)
    }
    private func cancelLoad(keepingStream: Bool) {
        let (pending, streaming) = lock.withLock { () -> (Task<Void, Never>?, StreamingAnimation?) in
            generation += 1; preloadProgress = nil
            let oldStream = keepingStream ? nil : stream
            if !keepingStream { stream = nil }
            let pending = worker; worker = nil
            return (pending, oldStream)
        }
        streaming?.stop(); pending?.cancel()
    }
    func close() {
        let activeStream = lock.withLock { stream }
        cancel(); activeStream?.waitUntilStopped(); group.wait()
        lock.withLock { resident.removeAll(); clearOpenings() }
        FramePixelPool.shared.drain()
        ConverterWorkspacePool.shared.markIdle()
    }
    private func current(_ token: Int) -> Bool { lock.withLock { generation == token } }
    func load(_ clip: Clip, resolution: Int, fpsLimit: Double?, playbackRate: Double, cacheOpening: Bool, cleanIsolatedPixels: Bool = false,
              framesReady: @escaping () -> Void, first: @escaping (Frame) -> Void, completion: @escaping (Result<Animation, Error>) -> Void) {
        let requestedAt = ProcessInfo.processInfo.systemUptime
        // 新片段准备期间继续供应当前片段的帧；只取消上一份尚未完成的加载。
        cancelLoad(keepingStream: true)
        let (token, capacity, preload, cacheRevision) = lock.withLock { (generation, bufferCapacity, preloadWhole, openingCacheRevision) }
        let file = clip.playbackFile ?? clip.file
        let key = OpeningKey(file:file,resolution:resolution,fpsLimit:fpsLimit,cappedPlaybackRate:fpsLimit == nil ? nil : playbackRate,
                             cleanIsolatedPixels:cleanIsolatedPixels)
        group.enter()
        lock.withLock { worker = Task.detached(priority: .userInitiated) { [self] in
            defer { group.leave() }
            do {
                let asset = AVURLAsset(url: Paths.assets.appendingPathComponent(file))
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw PetFailure(message: L10n.format(.diagnostics,"resources.load.message",String(describing:clip.title)))
                }
                guard current(token) else { return }
                let rate = try await track.load(.nominalFrameRate)
                guard rate.isFinite && rate > 0 else {throw PetFailure(message:L10n.format(.diagnostics,"resources.load.message.2",String(describing:clip.title)))}
                let range = try await track.load(.timeRange)
                guard current(token) else { return }
                let streaming = StreamingAnimation(asset: asset, track: track, capacity: capacity, resolution: resolution,
                    frameCount: max(1, Int((range.duration.seconds * Double(rate)).rounded())),
                    startTime: range.start.seconds, sourceFPS: Double(rate), fpsLimit: fpsLimit, playbackRate: playbackRate,
                    cleanIsolatedPixels:cleanIsolatedPixels,
                    onFramesReady: { [weak self] source in
                        guard let self, self.lock.withLock({ self.stream === source }) else { return }
                        framesReady()
                    },
                    onFailure: { [weak self] error in
                        if self?.current(token) == true { completion(.failure(error)) }
                    })
                if preload {
                    lock.withLock { if generation == token { preloadProgress = (clip.id, 0, streaming.frameCount) } }
                    defer { lock.withLock { if generation == token { preloadProgress = nil } } }
                    guard let frames = try streaming.preload(isCurrent: { self.current(token) }, progress: { count in
                        self.lock.withLock { if self.generation == token { self.preloadProgress = (clip.id, count, streaming.frameCount) } }
                    }), current(token) else { return }
                    guard !frames.isEmpty else { throw PetFailure(message: L10n.format(.diagnostics,"resources.load.message.3",String(describing:clip.title))) }
                    let readyAt = ProcessInfo.processInfo.systemUptime
                    let timing = AnimationLoadTiming(requestedAt:requestedAt,firstFrameAt:streaming.firstFramePreparedAt!,readyAt:readyAt)
                    let animation = Animation(frames,fps:Double(rate),loadTiming:timing)
                    publish(animation, clip: clip, token: token, first: first, completion: completion)
                    return
                }
                let (canCache, opening) = lock.withLock { () -> (Bool,[StreamingAnimation.Entry]) in
                    guard cacheOpening, openingCacheEnabled, cacheRevision == openingCacheRevision, generation == token else { return (false,[]) }
                    guard let index = openings.firstIndex(where:{$0.key == key}) else { return (true,[]) }
                    let hit = openings.remove(at:index); openings.append(hit)
                    return (true,hit.entries)
                }
                guard let firstFrame = try streaming.prepareForPlayback(playbackRate:playbackRate,opening:opening,isCurrent: { self.current(token) }) else { return }
                let timing = AnimationLoadTiming(requestedAt:requestedAt,firstFrameAt:streaming.firstFramePreparedAt!,readyAt:ProcessInfo.processInfo.systemUptime)
                let animation = Animation([firstFrame], stream: streaming,fps:Double(rate),loadTiming:timing)
                let entries = canCache ? streaming.openingFrames(limit:Self.openingFrameLimit) : []
                publish(animation,clip:clip,token:token,cache:(key,entries,cacheRevision,!opening.isEmpty),first:first,completion:completion)
            } catch {
                DispatchQueue.main.async { if self.current(token) { completion(.failure(error)) } }
            }
        } }
    }
    private func publish(_ animation: Animation, clip: Clip, token: Int,
                         cache: (key: OpeningKey, entries: [StreamingAnimation.Entry], revision: Int, hit: Bool)? = nil,
                         first: @escaping (Frame) -> Void, completion: @escaping (Result<Animation, Error>) -> Void) {
        DispatchQueue.main.async {
            guard self.current(token) else { animation.stream?.stop(); return }
            animation.loadTiming?.handedAt = ProcessInfo.processInfo.systemUptime
            let previous = self.lock.withLock { () -> StreamingAnimation? in
                let previous = self.stream
                self.stream = animation.stream
                self.resident[clip.id] = WeakAnimation(animation)
                if let cache, self.openingCacheEnabled, cache.revision == self.openingCacheRevision {
                    self.rememberOpening(key:cache.key,entries:cache.entries)
                    if cache.hit { self.openingHits += 1 }
                }
                return previous
            }
            first(animation.frames[0])
            // 首次显示的回调能触发新动作；已被替换时不再发布旧加载结果。
            guard self.current(token) else { previous?.stop(); return }
            completion(.success(animation))
            previous?.stop()
            animation.stream?.request(0)
        }
    }
}

// 依据作者 app/movement.py，使用整条射线裁短距离，不分别裁剪横纵轴。
func movementTarget(origin: CGPoint, bounds: CGRect, size: Double, clip: Clip) -> CGPoint? {
    let left = bounds.minX, right = bounds.maxX, top = bounds.minY, bottom = bounds.maxY
    let run = (clip.moveStopMs ?? clip.durationMs) - (clip.moveStartMs ?? 0)
    let speed = clip.movementSpeed ?? (clip.number == "01" ? 0.5 : 1)
    let desired = Double.random(in: size * 0.65...size * 1.25) * max(0.25, run / 2583) * speed
    var directions = [-1.0, 1.0]
    let margin = size * 0.65
    if origin.x - left < margin && right - origin.x > origin.x - left { directions = [1] }
    else if right - origin.x < margin && origin.x - left > right - origin.x { directions = [-1] }
    let facing = clip.sourceFacing == "left" ? -1.0 : 1.0
    guard directions.contains(facing) else { return nil }
    var candidates = [CGPoint]()
    for _ in 0..<48 {
        var sign = Bool.random() ? 1.0 : -1.0
        if origin.y - top < margin && bottom - origin.y > origin.y - top { sign = 1 }
        else if bottom - origin.y < margin && origin.y - top > bottom - origin.y { sign = -1 }
        let angle: Double
        if let range = clip.movementAngleRange {
            let limits = sign > 0 ? [45.0, 65.0] : range
            angle = sign * Double.random(in: limits[0] + 1...limits[1] - 1) * .pi / 180
        } else {
            angle = sign * Double.random(in: 0...45) * .pi / 180
        }
        let dx = facing * cos(angle), dy = sin(angle)
        var length = desired
        length = min(length, dx > 0 ? (right - origin.x) / dx : (left - origin.x) / dx)
        if dy != 0 { length = min(length, dy > 0 ? (bottom - origin.y) / dy : (top - origin.y) / dy) }
        if length >= min(48, size * 0.2) { candidates.append(CGPoint(x: origin.x + dx * length, y: origin.y + dy * length)) }
    }
    return candidates.randomElement()
}
