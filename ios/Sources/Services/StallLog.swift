import Foundation

/// Only on the branch that looks for the freeze. Notes each time the main thread answers late, and how much of that time it was
/// really working. Little work in a long wait means the machine was too busy to run the app.
nonisolated enum StallLog {
    static func start() {
        let main = mach_thread_self()   // called on the main thread
        let out = "/tmp/mixdeck-stalls.txt"
        if !FileManager.default.fileExists(atPath: out) { _ = FileManager.default.createFile(atPath: out, contents: nil) }
        guard let file = FileHandle(forWritingAtPath: out) else { return }
        _ = try? file.seekToEnd()
        let write: @Sendable (String) -> Void = { text in try? file.write(contentsOf: Data((text + "\n").utf8)) }
        write("--- app started \(Date())")
        Thread.detachNewThread {
            while true {
                let began = Date(), work = seconds(of: main), all = clock()
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                var told = 0
                while done.wait(timeout: .now() + 15) == .timedOut {
                    told += 15
                    write("\(Date()) still waiting after \(told) s, main thread worked \(seconds(of: main) - work) s")
                }
                let wait = Date().timeIntervalSince(began)
                if wait > 1 { write("\(began) waited \(wait) s, main thread worked \(seconds(of: main) - work) s, whole app \(Double(clock() - all) / Double(CLOCKS_PER_SEC)) s") }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
    }

    private static func seconds(of thread: thread_act_t) -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(thread, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard result == KERN_SUCCESS else { return -1 }
        return Double(info.user_time.seconds + info.system_time.seconds) + Double(info.user_time.microseconds + info.system_time.microseconds) / 1_000_000
    }
}
