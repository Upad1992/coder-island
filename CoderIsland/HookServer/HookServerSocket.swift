// Unix-domain-socket server that replaces the previous HTTP-over-TCP
// HookServer transport. Listens at ~/.coder-island/hook.sock and accepts
// connections from the coder-island-hook helper binary shipped in
// Contents/Helpers/. Each connection carries one request:
//
//   "<ACTION>\n<JSON payload>"    (client shuts down write side = EOF)
//
// and gets back a single response payload (the helper prints it verbatim
// to its stdout, which is captured by Claude Code as the hook output).
//
// Advantages over the previous localhost:19876 HTTP server:
//   * no network stack, no port conflicts, no firewall prompts
//   * chmod 0600 on the socket file gives filesystem-level access control
//   * no HTTP parsing — first newline splits action from payload
//
// Concurrency model: the accept source runs on `queue` (a serial queue
// owned by HookServer). Each accepted connection is read on a concurrent
// background queue so slow/long-running permission requests don't block
// accepts. The user-supplied handler is then invoked back on `queue` so
// state mutations (pendingRequests dict) stay serialized.

import Foundation
import Darwin

final class HookServerSocket {
    typealias Handler = (_ action: String,
                         _ payload: Data,
                         _ peer: Peer,
                         _ reply: @escaping (Data) -> Void) -> Void

    /// What we can learn about the process on the other end of a connection.
    ///
    /// The helper blocks on our reply, so "is that process still there" is the
    /// only thing that tells us whether a pending request is still answerable.
    /// See docs/adr/0006-retire-cards-on-causal-evidence-only.md.
    struct Peer {
        /// pid of the helper process, when the kernel reports it.
        let pid: pid_t?
        /// False once the peer process is gone, or once we already replied
        /// (the fd is closed at that point, so there is nobody left to ask).
        let isAlive: () -> Bool
    }

    /// Darwin does not import these as Swift constants. Values from <sys/un.h>:
    ///   #define SOL_LOCAL      0
    ///   #define LOCAL_PEERPID  0x002
    private static let solLocal: Int32 = 0
    private static let localPeerPid: Int32 = 0x002

    static let defaultPath: String = NSString(string: "~/.coder-island/hook.sock").expandingTildeInPath

    private let path: String
    private let queue: DispatchQueue
    private var listenFd: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var handler: Handler?

    init(path: String = HookServerSocket.defaultPath, queue: DispatchQueue) {
        self.path = path
        self.queue = queue
    }

    func start(handler: @escaping Handler) throws {
        self.handler = handler

        let dir = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

        // Remove any stale socket file from a previous run — bind() fails
        // with EADDRINUSE if the path is still there.
        unlink(path)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw SocketError.socket(errno) }

        // Non-blocking so accept() can be called in a loop from the
        // DispatchSource event handler without risk of blocking the queue.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let sunPathCapacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < sunPathCapacity else {
            close(fd)
            throw SocketError.pathTooLong
        }
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: sunPathCapacity) { cstr in
                for i in 0..<bytes.count { cstr[i] = CChar(bitPattern: bytes[i]) }
                cstr[bytes.count] = 0
            }
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)

        let bindResult = withUnsafePointer(to: &addr) { aPtr -> Int32 in
            aPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.bind(fd, saPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            close(fd)
            throw SocketError.bind(err)
        }

        // Restrict to owner only so no other local user can connect.
        chmod(path, 0o600)

        // Backlog 128, not 16. Accept and handler share one serial queue, so a
        // queue that lags for a second fills the kernel accept queue and macOS
        // answers the next `connect()` with ECONNRESET / ECONNREFUSED. Measured
        // 2026-11-20: that is how ~375 CodeArts permission asks died in
        // transport and fell back to the CLI's own prompt instead of a card.
        guard Darwin.listen(fd, 128) == 0 else {
            let err = errno
            close(fd)
            unlink(path)
            throw SocketError.listen(err)
        }

        listenFd = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPending()
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.listenFd, fd >= 0 { close(fd) }
            self?.listenFd = -1
        }
        source.resume()
        acceptSource = source
    }

    func stop() {
        acceptSource?.cancel()
        acceptSource = nil
        unlink(path)
    }

    private func acceptPending() {
        while true {
            let clientFd = accept(listenFd, nil, nil)
            if clientFd < 0 {
                // Drained — EAGAIN/EWOULDBLOCK is expected on the last iteration.
                return
            }
            // Prevent SIGPIPE on writes to a closed peer — if the helper
            // exited early we want send() to return EPIPE, not crash the
            // whole app.
            var one: Int32 = 1
            _ = setsockopt(clientFd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            islandTrace("conn-accept", "fd=\(clientFd)")
            handleClient(fd: clientFd)
        }
    }

    private func handleClient(fd: Int32) {
        // Read + dispatch on a concurrent background queue so one slow
        // connection (e.g. a permission request waiting for the user)
        // doesn't starve new accepts.
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var data = Data()
            let bufSize = 4096
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: bufSize)
            defer { buf.deallocate() }
            while true {
                let n = recv(fd, buf, bufSize, 0)
                if n > 0 {
                    data.append(buf, count: n)
                    // One action is allowed to dispatch before EOF: CodeArts'
                    // plugin cannot read our reply after it half-closes
                    // (measured 0–2 times in 10), so it is invited to keep the
                    // connection open. Every other action keeps the original
                    // contract — wait for EOF — because that is what the Swift
                    // helpers depend on.
                    if HookServerSocket.hasCompletePermissionRequest(data) { break }
                } else {
                    break
                }
            }

            guard let newlineIdx = data.firstIndex(of: 0x0A) else {
                // A connection we accepted but never turned into an action
                // line. This path used to be silent, which is exactly why the
                // lost CodeArts asks could only be inferred from the plugin's
                // own log (AGENTS §7.1 item 28: an untraced handler is a
                // diagnosis blind spot, not a absence of evidence).
                islandTrace("conn-drop", "bytes=\(data.count) fd=\(fd)")
                close(fd)
                return
            }
            let actionData = data[data.startIndex..<newlineIdx]
            let payloadStart = data.index(after: newlineIdx)
            let payload = Data(data[payloadStart..<data.endIndex])
            let action = String(data: Data(actionData), encoding: .utf8) ?? ""

            // Reply closure: sends data, shuts down, closes fd.
            // Guarded so it can only fire once (defense against double
            // reply if business logic ever tries).
            var fired = false
            let reply: (Data) -> Void = { body in
                if fired { return }
                fired = true
                var sent = 0
                body.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    while sent < body.count {
                        let n = Darwin.send(fd, base.advanced(by: sent), body.count - sent, 0)
                        if n <= 0 {
                            // Previously silent. A failed reply is the one
                            // place a broken peer becomes visible to us, so
                            // name the errno and the descriptor kind.
                            let code = errno
                            islandTrace(
                                "send-failed",
                                "action=\(action) fd=\(fd) kind=\(HookServerSocket.kind(of: fd))"
                                + " errno=\(code) sent=\(sent)/\(body.count)"
                            )
                            break
                        }
                        sent += n
                    }
                }
                _ = shutdown(fd, SHUT_WR)
                close(fd)
            }

            // LOCAL_PEERPID answers "is the helper still there" without
            // touching the wire protocol or trusting a pid we were told
            // about: once the peer process is gone the kernel makes this
            // call fail with ENOTCONN. Note that recv() returning 0 cannot
            // tell us this — the helper always half-closes after sending.
            var peerPidValue: pid_t = 0
            var peerPidLen = socklen_t(MemoryLayout<pid_t>.size)
            let peerPidKnown = getsockopt(
                fd, HookServerSocket.solLocal, HookServerSocket.localPeerPid,
                &peerPidValue, &peerPidLen
            ) == 0
            let peer = Peer(pid: peerPidKnown ? peerPidValue : nil) {
                if fired { return false }
                var pid: pid_t = 0
                var len = socklen_t(MemoryLayout<pid_t>.size)
                return getsockopt(
                    fd, HookServerSocket.solLocal, HookServerSocket.localPeerPid,
                    &pid, &len
                ) == 0
            }

            // Back to server queue for the handler so pendingRequests
            // access stays serialized.
            self?.queue.async {
                self?.handler?(action, payload, peer, reply)
                islandTrace("conn-handled", "action=\(action) fd=\(fd)")
            }
        }
    }

    /// True when `data` already holds a `permission-ca` action line followed by
    /// a complete JSON body — the only action permitted to dispatch before EOF.
    ///
    /// Deliberately narrow: nothing else is allowed to change the shared
    /// "dispatch once the peer has finished writing" rule, because Claude Code
    /// and CodeBuddy helpers rely on it and neither needs a half-dead socket.
    private static func hasCompletePermissionRequest(_ data: Data) -> Bool {
        guard let newline = data.firstIndex(of: 0x0A) else { return false }
        let head = String(data: data[data.startIndex..<newline], encoding: .utf8) ?? ""
        let action = head.split(separator: " ", maxSplits: 1).first.map(String.init) ?? head
        guard action == "permission-ca" else { return false }
        let body = Data(data[data.index(after: newline)...])
        guard !body.isEmpty else { return false }
        return (try? JSONSerialization.jsonObject(with: body)) != nil
    }

    /// File type of a descriptor, for the `send-failed` trace line. When a
    /// write fails the errno alone does not say *what* we were writing to.
    private static func kind(of fd: Int32) -> String {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return "unknown" }
        let form = info.st_mode & mode_t(S_IFMT)
        if form == mode_t(S_IFSOCK) { return "socket" }
        if form == mode_t(S_IFIFO) { return "fifo" }
        if form == mode_t(S_IFREG) { return "file" }
        if form == mode_t(S_IFCHR) { return "char" }
        return "other"
    }

    enum SocketError: Error {
        case socket(Int32)
        case bind(Int32)
        case listen(Int32)
        case pathTooLong
    }
}
