import Foundation

public extension Data {
    /// Makes data by filling zeroed memory. Large sizes get pages of their own, which go back to the system
    /// as soon as the data is released; the allocator would keep hundreds of megabytes after a scene has loaded.
    static func filling(_ count: Int, _ fill: (UnsafeMutableRawBufferPointer) throws -> Void) rethrows -> Data {
        guard count >= 1 << 20, let pages = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), pages != MAP_FAILED else {
            var data = Data(count: count)
            try data.withUnsafeMutableBytes(fill)
            return data
        }
        do { try fill(UnsafeMutableRawBufferPointer(start: pages, count: count)) } catch {
            munmap(pages, count)
            throw error
        }
        return Data(bytesNoCopy: pages, count: count, deallocator: .unmap)
    }

    /// Reads a whole file the same way. A file that shrinks meanwhile is an error rather than a gap of zeros.
    static func reading(_ url: URL, maximumBytes: UInt64) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let size = try file.seekToEnd()
        try file.seek(toOffset: 0)
        guard size <= maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        return try filling(Int(size)) { target in
            var offset = 0
            while offset < target.count {
                let count = Darwin.read(file.fileDescriptor, target.baseAddress! + offset, target.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CocoaError(.fileReadCorruptFile) }
                offset += count
            }
        }
    }
}
