import Foundation
import OSLog

// mpv owns its Metal window. A private socket carries commands and property updates.
final class GPU {
    let process = Process()
    private let channel: FileHandle
    private var buffer = Data()
    var update: (([String:Any]) -> Void)?
    var finished: ((Int32) -> Void)?

    init(url: URL, volume: Double, start: Double) throws {
        var sockets = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw POSIXError(.EIO)
        }
        var yes: Int32 = 1
        setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        channel = FileHandle(fileDescriptor:sockets[0], closeOnDealloc:true)
        let child = FileHandle(fileDescriptor:sockets[1], closeOnDealloc:true)
        defer { try? child.close() }
        process.standardInput = child
        process.executableURL = URL(fileURLWithPath:"/opt/homebrew/bin/mpv")
        process.arguments = ["--no-config","--vo=gpu-next","--hwdec=no","--keep-open=yes",
                             "--start=\(start)","--volume=\(volume)","--input-ipc-client=fd://0","--",url.path]
        process.terminationHandler = { [weak self] task in
            let status = task.terminationStatus
            DispatchQueue.main.async { [weak self] in self?.finished?(status) }
        }
        try process.run()
        channel.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { [weak self] in self?.receive(data) }
        }
        for (index,key) in ["pause","time-pos","duration","volume","current-vo","hwdec-current","eof-reached","track-list"].enumerated() {
            send(["observe_property",index,key])
        }
    }
    private func receive(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of:10) {
            let line = buffer[..<end]
            buffer.removeSubrange(...end)
            if let event = try? JSONSerialization.jsonObject(with:line) as? [String:Any] {
                if let error = event["error"] as? String, error != "success" {
                    playbackLog.error("External mpv command failed")
                }
                update?(event)
            } else {
                playbackLog.error("Invalid JSON from mpv")
            }
        }
    }
    func send(_ args: [Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject:["command":args]) else { return }
        data.append(10)
        do { try channel.write(contentsOf:data) }
        catch { playbackLog.error("Could not send command to mpv") }
    }
    deinit {
        channel.readabilityHandler = nil
        try? channel.close()
    }
}
