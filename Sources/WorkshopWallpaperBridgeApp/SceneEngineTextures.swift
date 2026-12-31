import Accelerate
import AVFoundation
import CoreText
import ImageIO
import OpenGL.GL3
import WorkshopWallpaperCore

/// A picture on the graphics card. Row 0 is the top of the picture.
final class SceneEngineTexture {
    private(set) var sheets: [GLuint] = []
    fileprivate(set) var width: Int, height: Int
    /// The size the scene thinks this has; smaller render sizes keep reporting it so effects look the same.
    var logicalWidth: Double, logicalHeight: Double
    let format: Int
    let animation: SceneTextureAnimation?
    /// Which of the four channels hold a mask of their own.
    var channels: [Bool] = []
    private(set) var storage: Storage?
    /// How many ever smaller copies of it there are.
    var levels = 1
    /// Whether its dots run into each other when it is shown larger.
    var isSmooth = true
    private var edges = (across: true, down: true, smooth: true)

    /// Whether what is asked for beyond its sides is the last dot there or the picture once more, and whether dots are smoothed.
    func setEdges(_ wanted: (across: Bool, down: Bool, smooth: Bool)) {
        guard wanted != edges else { return }
        edges = wanted
        glBindTexture(GLenum(GL_TEXTURE_2D), id)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_S), wanted.across ? GL_CLAMP_TO_EDGE : GL_REPEAT)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_T), wanted.down ? GL_CLAMP_TO_EDGE : GL_REPEAT)
        for name in [GL_TEXTURE_MIN_FILTER, GL_TEXTURE_MAG_FILTER] { glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(name), wanted.smooth ? GL_LINEAR : GL_NEAREST) }
    }
    private let duration: Double
    fileprivate var video: SceneEngineVideo?

    init(sheets: [GLuint], width: Int, height: Int, format: Int = 0, animation: SceneTextureAnimation? = nil) {
        self.sheets = sheets; self.width = width; self.height = height; self.format = format; self.animation = animation
        logicalWidth = Double(width); logicalHeight = Double(height)
        duration = animation?.frames.reduce(0) { $0 + max(0.001, $1.duration) } ?? 0
    }

    var id: GLuint { sheets.first ?? 0 }

    /// The sheet and the part of it that shows at `time`.
    func frame(at time: Double) -> (sheet: GLuint, translation: [Float], rotation: [Float])? {
        guard let animation, !animation.frames.isEmpty else { return nil }
        var left = max(0, time).truncatingRemainder(dividingBy: max(0.001, duration))
        let frame = animation.frames.first { frame in
            left -= max(0.001, frame.duration)
            return left < 0
        } ?? animation.frames[animation.frames.count - 1]
        let sheet = sheets.indices.contains(frame.imageIndex) ? sheets[frame.imageIndex] : id
        let w = Double(width), h = Double(height)
        return (sheet, [Float(frame.x / w), Float(frame.y / h)],
                [Float(frame.width / w), Float(frame.widthY / h), Float(frame.heightX / w), Float(frame.height / h)])
    }

    func delete() {
        glDeleteTextures(GLsizei(sheets.count), sheets)
        sheets = []
        video?.close()
        video = nil
    }

    // MARK: Making

    /// `isDeep` keeps light that is brighter than white.
    static func empty(width: Int, height: Int, isDeep: Bool = false) -> SceneEngineTexture { empty(width: width, height: height, storage: isDeep ? .deep : .plain) }

    /// How the numbers of a picture that is drawn on are kept.
    enum Storage: String {
        case plain = "rgba8888", deep = "rgba16161616f", red = "r8", redGreen = "rg88", deepRed = "r16f", deepRedGreen = "rg1616f"
        fileprivate var inner: Int32 {
            switch self { case .plain: GL_RGBA8; case .deep: GL_RGBA16F; case .red: GL_R8; case .redGreen: GL_RG8; case .deepRed: GL_R16F; case .deepRedGreen: GL_RG16F }
        }
    }

    static func empty(width: Int, height: Int, storage: Storage, repeats: Bool = false) -> SceneEngineTexture {
        let id = upload(nil, width: 1, height: 1, repeats: repeats, smooth: true)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, storage.inner, GLsizei(width), GLsizei(height), 0, GLenum(GL_RGBA), GLenum(GL_FLOAT), nil)
        let texture = SceneEngineTexture(sheets: [id], width: width, height: height)
        texture.storage = storage
        return texture
    }

    static func upload(_ bytes: UnsafeRawPointer?, width: Int, height: Int, repeats: Bool, smooth: Bool, mipmaps: Bool = false, isDeep: Bool = false, isExact: Bool = false) -> GLuint {
        var id: GLuint = 0
        glGenTextures(1, &id)
        glBindTexture(GLenum(GL_TEXTURE_2D), id)
        let wrap = repeats ? GL_REPEAT : GL_CLAMP_TO_EDGE
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_S), wrap)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_WRAP_T), wrap)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MAG_FILTER), smooth ? GL_LINEAR : GL_NEAREST)
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), smooth ? (mipmaps ? GL_LINEAR_MIPMAP_LINEAR : GL_LINEAR) : GL_NEAREST)
        glTexImage2D(GLenum(GL_TEXTURE_2D), 0, isExact ? GL_RGBA32F : isDeep ? GL_RGBA16F : GL_RGBA8, GLsizei(width), GLsizei(height), 0, GLenum(GL_RGBA), GLenum(isDeep ? GL_FLOAT : GL_UNSIGNED_BYTE), bytes)
        if mipmaps { glGenerateMipmap(GLenum(GL_TEXTURE_2D)) }
        return id
    }

    /// All other shapes of a mesh as a picture, one dot after another. Pictures keep a colour and how much is there; models only the numbers in a row.
    static func morphs(_ morphs: SceneModel.Morphs, isStream: Bool) -> SceneEngineTexture {
        let hasNormals = isStream && morphs.targets.contains { !$0.normals.isEmpty }, count = morphs.count
        var numbers: [Float] = []
        if isStream {
            for target in morphs.targets {
                for index in 0..<count {
                    let place = target.positions.indices.contains(index) ? target.positions[index] : .zero
                    numbers += [place.x, place.y, place.z]
                    if hasNormals { let normal = target.normals.indices.contains(index) ? target.normals[index] : .zero; numbers += [normal.x, normal.y, normal.z] }
                }
            }
        } else {
            numbers = [0, 0, 0, 1]
            for target in morphs.targets {
                for index in 0..<count {
                    // Without a word on how much is there, nothing is.
                    guard target.alphas.indices.contains(index), target.positions.indices.contains(index) else { numbers += [0, 0, 0, 0]; continue }
                    let place = target.positions[index]
                    numbers += [place.x, place.y, place.z, target.alphas[index]]
                }
            }
        }
        let side = max(1, Int(Double((numbers.count + 3) / 4 + (isStream ? 1 : 0)).squareRoot().rounded(.up)))
        numbers += [Float](repeating: 0, count: side * side * 4 - numbers.count)
        let id = numbers.withUnsafeBytes { upload($0.baseAddress, width: side, height: side, repeats: false, smooth: false, isDeep: true, isExact: true) }
        return SceneEngineTexture(sheets: [id], width: side, height: side)
    }

    /// `TEXI` starts right after two fixed-length names; its flags say how the picture is sampled.
    static func header(_ data: Data) -> (format: Int, flags: Int)? {
        guard data.count >= 26, data.prefix(4) == Data("TEXV".utf8) else { return nil }
        func number(_ offset: Int) -> Int {
            (0..<4).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << ($1 * 8) }
        }
        return (number(18), number(22))
    }

    /// How large the picture in a file is for a scene, without loading it.
    static func size(of data: Data) -> SIMD2<Double>? {
        guard data.count >= 42, let header = header(data) else { return nil }
        func number(_ offset: Int) -> Double { Double((0..<4).reduce(0) { $0 | Int(data[data.startIndex + offset + $1]) << ($1 * 8) }) }
        let whole = SIMD2(number(34), number(38))
        // The file of an animation tells the size of the sheet with all its frames.
        guard header.flags & 0x4 != 0, let frames = try? SceneTextureDecoder(maximumDisplayDimension: 16_384).graphicsTexture(data: data).animation else { return whole }
        return SIMD2(frames.width, frames.height)
    }

    static func load(_ data: Data, maximumDimension: Int) throws -> SceneEngineTexture {
        guard let header = header(data) else { throw SceneEngineError.unsupported("A picture of this scene is damaged.") }
        if header.flags & 0x20 != 0 {
            guard let start = data.prefix(512).range(of: Data("ftyp".utf8))?.lowerBound, start >= data.startIndex + 4 else {
                throw SceneEngineError.unsupported("The video in this scene is damaged.")
            }
            let video = SceneEngineVideo(data: data.subdata(in: (start - 4)..<data.endIndex))
            let texture = empty(width: 2, height: 2)
            texture.video = video
            return texture
        }
        let texture = try SceneTextureDecoder(maximumDisplayDimension: maximumDimension).graphicsTexture(data: data)
        let smooth = texture.flags & 1 == 0, repeats = texture.flags & 2 == 0
        var size = (0, 0)
        let sheets = try texture.sheets.map { sheet in
            // Sheets of frames stay as they are: frames would bleed into each other. So does a picture that came without smaller copies.
            let id = try upload(sheet, repeats: repeats && texture.animation == nil, smooth: smooth, mipmaps: smooth && sheet.isReduced && texture.animation == nil)
            size = (sheet.width, sheet.height)
            return id
        }
        let made = SceneEngineTexture(sheets: sheets, width: size.0, height: size.1, format: texture.format, animation: texture.animation)
        // Smaller copies stand for the picture as it was made.
        if made.animation == nil, let whole = Self.size(of: data), whole.x > 0, whole.y > 0 { made.logicalWidth = whole.x; made.logicalHeight = whole.y }
        if smooth, made.animation == nil, texture.sheets.first?.isReduced == true { made.levels = 1 + Int(log2(Double(max(1, max(size.0, size.1))))) }
        made.isSmooth = smooth
        made.channels = (20..<24).map { texture.flags >> $0 & 1 != 0 }
        return made
    }

    private static func upload(_ sheet: SceneGraphicsTexture.Sheet, repeats: Bool, smooth: Bool, mipmaps: Bool) throws -> GLuint {
        var maximum: GLint = 0
        glGetIntegerv(GLenum(GL_MAX_TEXTURE_SIZE), &maximum)
        guard sheet.width <= Int(maximum), sheet.height <= Int(maximum) else { throw SceneEngineError.unsupported("A picture of this scene is too large.") }
        func send(_ call: (UnsafeRawPointer?) -> Void) -> GLuint {
            let id = upload(nil, width: 1, height: 1, repeats: repeats, smooth: smooth, mipmaps: false)
            sheet.data.withUnsafeBytes { call($0.baseAddress) }
            return id
        }
        func blocks(_ format: Int32) -> GLuint {
            send { glCompressedTexImage2D(GLenum(GL_TEXTURE_2D), 0, GLenum(format), GLsizei(sheet.width), GLsizei(sheet.height), 0, GLsizei(sheet.data.count), $0) }
        }
        func plain(_ inner: Int32, _ outer: Int32, _ swizzle: [GLint]) -> GLuint {
            let id = send { glTexImage2D(GLenum(GL_TEXTURE_2D), 0, inner, GLsizei(sheet.width), GLsizei(sheet.height), 0, GLenum(outer), GLenum(GL_UNSIGNED_BYTE), $0) }
            glTexParameteriv(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_SWIZZLE_RGBA), swizzle)
            return id
        }
        let id: GLuint
        switch sheet.layout {
        case .encodedImage:
            guard let source = CGImageSourceCreateWithData(sheet.data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                throw SceneEngineError.unsupported("A picture of this scene is damaged.")
            }
            let pixels = try pixels(image)
            return pixels.data.withUnsafeBytes { upload($0.baseAddress, width: pixels.width, height: pixels.height, repeats: repeats, smooth: smooth, mipmaps: mipmaps) }
        case .rgba:
            return sheet.data.withUnsafeBytes { upload($0.baseAddress, width: sheet.width, height: sheet.height, repeats: repeats, smooth: smooth, mipmaps: mipmaps) }
        // The S3TC formats of EXT_texture_compression_s3tc, which the Swift headers leave out.
        case .dxt1: id = blocks(0x83F1)
        case .dxt3: id = blocks(0x83F2)
        case .dxt5: id = blocks(0x83F3)
        case .redGreen: id = plain(GL_RG8, GL_RG, [GL_RED, GL_GREEN, GL_ZERO, GL_ONE])
        case .red: id = plain(GL_R8, GL_RED, [GL_RED, GL_RED, GL_RED, GL_ONE])
        }
        guard mipmaps else { return id }
        // Smaller copies can only be made from plain pixels; the graphics card unpacks the blocks for that.
        if [.dxt1, .dxt3, .dxt5].contains(sheet.layout) {
            let pixels = Data.filling(sheet.width * sheet.height * 4) { glGetTexImage(GLenum(GL_TEXTURE_2D), 0, GLenum(GL_RGBA), GLenum(GL_UNSIGNED_BYTE), $0.baseAddress) }
            var old = id
            glDeleteTextures(1, &old)
            return pixels.withUnsafeBytes { upload($0.baseAddress, width: sheet.width, height: sheet.height, repeats: repeats, smooth: smooth, mipmaps: true) }
        }
        glGenerateMipmap(GLenum(GL_TEXTURE_2D))
        glTexParameteri(GLenum(GL_TEXTURE_2D), GLenum(GL_TEXTURE_MIN_FILTER), GL_LINEAR_MIPMAP_LINEAR)
        return id
    }

    /// A picture or a film as the user has it on the disk.
    static func file(_ data: Data, maximumDimension: Int) throws -> SceneEngineTexture {
        if data.prefix(12).dropFirst(4).starts(with: Data("ftyp".utf8)) {
            let texture = empty(width: 2, height: 2)
            texture.video = SceneEngineVideo(data: data)
            return texture
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maximumDimension,
                                                                          kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { throw SceneEngineError.unsupported("The chosen picture cannot be read.") }
        let pixels = try pixels(image)
        let id = pixels.data.withUnsafeBytes { upload($0.baseAddress, width: pixels.width, height: pixels.height, repeats: false, smooth: true, mipmaps: true) }
        return SceneEngineTexture(sheets: [id], width: pixels.width, height: pixels.height)
    }

    static func image(_ image: CGImage) throws -> SceneEngineTexture {
        let pixels = try pixels(image)
        let id = pixels.data.withUnsafeBytes { upload($0.baseAddress, width: pixels.width, height: pixels.height, repeats: false, smooth: true) }
        return SceneEngineTexture(sheets: [id], width: pixels.width, height: pixels.height)
    }

    static func pixels(_ image: CGImage) throws -> (width: Int, height: Int, data: Data) {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width <= 16_384, height <= 16_384, width * height <= 67_108_864 else {
            throw SceneEngineError.unsupported("A picture of this scene is too large.")
        }
        // Masks keep numbers in see-through pixels too; drawing the picture would lose them.
        if image.alphaInfo == .last, image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.colorSpace?.model == .rgb,
           [.orderDefault, .order32Big].contains(image.byteOrderInfo), let bytes = image.dataProvider?.data as Data?, bytes.count >= image.bytesPerRow * (height - 1) + width * 4 {
            var data = Data(capacity: width * height * 4)
            for row in 0..<height { data += bytes[(row * image.bytesPerRow)..<(row * image.bytesPerRow + width * 4)] }
            return (width, height, data)
        }
        // The picture's own color space keeps its numbers as they are.
        let space = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpaceCreateDeviceRGB()
        let data = try Data.filling(width * height * 4) { storage in
            guard let context = CGContext(data: storage.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw SceneEngineError.graphics("Not enough memory for a picture of this scene.")
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            var buffer = vImage_Buffer(data: storage.baseAddress, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width * 4)
            vImageUnpremultiplyData_RGBA8888(&buffer, &buffer, vImage_Flags(kvImageNoFlags))
        }
        return (width, height, data)
    }

    // MARK: Video

    /// Takes over the newest decoded picture, if there is one.
    func updateVideo(rate: Double) {
        guard let video else { return }
        video.play(!video.isHeld, rate: rate * video.pace)
        guard let buffer = video.nextPicture() else { return }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        glBindTexture(GLenum(GL_TEXTURE_2D), id)
        glPixelStorei(GLenum(GL_UNPACK_ROW_LENGTH), GLint(CVPixelBufferGetBytesPerRow(buffer) / 4))
        if w != width || h != height {
            glTexImage2D(GLenum(GL_TEXTURE_2D), 0, GL_RGBA8, GLsizei(w), GLsizei(h), 0, GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT_8_8_8_8_REV), base)
            width = w; height = h; logicalWidth = Double(w); logicalHeight = Double(h)
        } else {
            glTexSubImage2D(GLenum(GL_TEXTURE_2D), 0, 0, 0, GLsizei(w), GLsizei(h), GLenum(GL_BGRA), GLenum(GL_UNSIGNED_INT_8_8_8_8_REV), base)
        }
        glPixelStorei(GLenum(GL_UNPACK_ROW_LENGTH), 0)
    }

    func suspendVideo() { video?.play(false, rate: 1) }

    var isVideo: Bool { video != nil }
    var film: SceneEngineVideo? { video }
    var isVideoReady: Bool { video == nil || width > 2 }
}

/// Plays an MP4 that lies inside a scene, straight from memory.
final class SceneEngineVideo: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    private let data: Data
    private let player = AVPlayer()
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    private let queue = DispatchQueue(label: "scene-engine-video")
    private var observer: NSObjectProtocol?
    private var isPlaying = false, rate = 1.0
    /// How often it has come to its end, and what scripts have asked for.
    private(set) var ends = 0, isHeld = false, pace = 1.0
    private var loops = true, seeks = 0

    init(data: Data) {
        self.data = data
        super.init()
        let asset = AVURLAsset(url: URL(string: "wwb-scene-video://movie.mp4")!)
        asset.resourceLoader.setDelegate(self, queue: queue)
        let item = AVPlayerItem(asset: asset)
        item.add(output)
        player.isMuted = true
        player.actionAtItemEnd = .none
        player.automaticallyWaitsToMinimizeStalling = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.replaceCurrentItem(with: item)
        observer = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: nil) { [weak self, weak player] _ in
            guard let self else { return }
            ends += 1
            if loops { player?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero) } else { isHeld = true }
        }
    }

    var time: Double { player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0 }
    var duration: Double { player.currentItem.map { $0.duration.seconds.isFinite ? $0.duration.seconds : 0 } ?? 0 }

    /// What a script wants of it.
    func obey(_ wanted: [String: Any]) {
        loops = wanted["loop"] as? Bool ?? true; pace = min(16, max(0, SceneEngineValue.number(wanted["rate"]) ?? 1)); let seeks = wanted["seeks"] as? Int ?? 0
        if seeks != self.seeks {
            self.seeks = seeks
            player.seek(to: CMTime(seconds: SceneEngineValue.number(wanted["seek"]) ?? 0, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
        isHeld = wanted["playing"] as? Bool == false
    }

    func play(_ value: Bool, rate: Double) {
        guard value != isPlaying || rate != self.rate else { return }
        isPlaying = value; self.rate = rate
        player.rate = value ? Float(rate) : 0
    }

    func nextPicture() -> CVPixelBuffer? {
        let time = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: time) else { return nil }
        return output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil)
    }

    func close() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
    }

    func resourceLoader(_ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest) -> Bool {
        if let information = request.contentInformationRequest {
            information.contentType = AVFileType.mp4.rawValue
            information.contentLength = Int64(data.count)
            information.isByteRangeAccessSupported = true
        }
        if let wanted = request.dataRequest {
            let start = min(data.count, max(0, Int(wanted.currentOffset)))
            let end = wanted.requestsAllDataToEndOfResource ? data.count : min(data.count, start + max(0, wanted.requestedLength))
            var position = start
            while position < end {
                let next = min(end, position + 4 * 1024 * 1024)
                wanted.respond(with: data.subdata(in: position..<next))
                position = next
            }
        }
        request.finishLoading()
        return true
    }
}


extension SceneTextureAnimation {
    /// The share of the sheet one frame takes. The size of the whole animation has lost its fractions, which would shift
    /// the frames more and more until one per row lies outside the sheet.
    func cell(inWidth sheetWidth: Double, height sheetHeight: Double) -> (width: Double, height: Double) {
        func share(_ exact: Double?, _ rounded: Double, of whole: Double) -> Double {
            let size = exact.flatMap { $0 > 0 ? $0 : nil } ?? rounded
            guard size > 0, whole > 0 else { return 1 }
            let count = (whole / size).rounded()
            // Whole rows: a hair above, as the shader finds the row by rounding down.
            return count >= 1 && abs(count * size - whole) < min(size / 4, 2) ? (1 / count) * (1 + 1e-6) : size / whole
        }
        return (share(frames.first?.width, width, of: sheetWidth), share(frames.first?.height, height, of: sheetHeight))
    }
}
