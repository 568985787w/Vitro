import Foundation
import Combine

/// VITRO_STALLTRACE=1 with --selftest: a watchdog thread that, whenever the main thread has not ticked for 45 ms,
/// interrupts it with a signal and prints its call stack (every 15 ms while the stall lasts). A debugging aid only.
enum StallWatch {
    nonisolated(unsafe) static var heartbeat = CFAbsoluteTimeGetCurrent()
    /// When the self-test started (times are printed from here); the watch is off while nil.
    nonisolated(unsafe) static var origin: Double?
    nonisolated(unsafe) static var keep: AnyCancellable?
    nonisolated(unsafe) private static var mainThread: pthread_t?
    nonisolated(unsafe) private static let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 128)
    nonisolated(unsafe) private static var count: Int32 = 0
    nonisolated(unsafe) private static var captured: Int32 = 0

    /// CPU time the calling thread has used, in ms.
    static func threadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) } }
        guard r == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds) * 1000 + Double(info.user_time.microseconds + info.system_time.microseconds) / 1000
    }

    /// Wall time (µs) of a fixed piece of arithmetic: on an efficiency core or a slow clock it takes several times longer.
    static func probe() -> Double {
        let t0 = CFAbsoluteTimeGetCurrent()
        var x: UInt64 = 88172645463325252
        for _ in 0..<20_000 { x ^= x << 13; x ^= x >> 7; x ^= x << 17 }
        let dt = (CFAbsoluteTimeGetCurrent() - t0) * 1e6
        sink = x
        return dt
    }
    nonisolated(unsafe) private static var sink: UInt64 = 0

    static var enabled: Bool { LaunchEnvironment.values["VITRO_STALLTRACE"] != nil }

    /// Call on the main thread.
    static func start() {
        guard enabled, mainThread == nil else { return }
        mainThread = pthread_self()
        signal(SIGUSR2) { _ in
            StallWatch.count = backtrace(StallWatch.frames, 128)
            StallWatch.captured = 1
        }
        let t = Thread {
            var lastShot = 0.0
            while true {
                usleep(5000)
                let now = CFAbsoluteTimeGetCurrent(), late = now - heartbeat
                guard let origin, now - origin > 0.5, late > 0.045, now - lastShot > 0.015, let main = mainThread else { continue }
                lastShot = now
                captured = 0
                pthread_kill(main, SIGUSR2)
                for _ in 0..<50 where captured == 0 { usleep(200) }
                guard captured == 1 else { print("stalltrace: main thread did not answer"); continue }
                var out = String(format: "stalltrace: main late %.0f ms at %.2f s\n", late * 1000, now - origin)
                if let symbols = backtrace_symbols(frames, count) {
                    for i in 2..<Int(count) { out += "    " + String(cString: symbols[i]!) + "\n" }   // skip the handler and _sigtramp
                    free(symbols)
                }
                print(out, terminator: "")
                fflush(stdout)
            }
        }
        t.qualityOfService = .userInteractive
        t.start()
    }
}
