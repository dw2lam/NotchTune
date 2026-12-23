import Foundation

/// A connection to DotStudio that stays open: lines out, lines in. All of it
/// happens on one background queue, and nothing runs while nobody speaks.
final class DotStudioLine: @unchecked Sendable {
    private let descriptor: Int32
    private let queue = DispatchQueue(label: "app.notchtune.dotstudio", qos: .userInitiated)
    // Only on `queue`.
    private var source: (any DispatchSourceRead)?
    private var pending = Data()
    private var isOver = false
    private let onLine: @Sendable (Data) -> Void
    private let onEnd: @Sendable () -> Void

    /// Nil when nobody listens at `path`. `onEnd` is called once, whoever
    /// hangs up; neither is called before `listen()`.
    init?(path: String, onLine: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable () -> Void) {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }

        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return nil }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, size) }
        }
        guard connected == 0 else {
            close(descriptor)
            return nil
        }
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        // A DotStudio that has stopped reading isn't waited for.
        var patience = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        self.descriptor = descriptor
        self.onLine = onLine
        self.onEnd = onEnd
    }

    func listen() {
        queue.async { [self] in
            guard source == nil, !isOver else { return }
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.read() }
            let descriptor = descriptor
            source.setCancelHandler { close(descriptor) }
            self.source = source
            source.resume()
        }
    }

    func send(_ line: Data) {
        queue.async { [self] in
            guard !isOver, source != nil else { return }
            let sent = line.withUnsafeBytes { buffer -> Bool in
                var offset = 0
                while offset < buffer.count {
                    let count = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                    if count < 0, errno == EINTR { continue }
                    guard count > 0 else { return false }
                    offset += count
                }
                return true
            }
            if !sent { finish() }
        }
    }

    func hangUp() {
        queue.async { [self] in finish() }
    }

    private func read() {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count < 0, errno == EINTR || errno == EAGAIN { return }
        guard count > 0 else { return finish() }
        pending.append(contentsOf: buffer[0..<count])
        while let end = pending.firstIndex(of: 0x0A) {
            let line = Data(pending[pending.startIndex..<end])
            pending.removeSubrange(pending.startIndex...end)
            if !line.isEmpty { onLine(line) }
        }
        if pending.count > DotStudioWire.longestLine { finish() }
    }

    private func finish() {
        guard !isOver else { return }
        isOver = true
        pending = Data()
        if let source {
            source.cancel()
            self.source = nil
        } else {
            close(descriptor)
        }
        onEnd()
    }
}
