import Foundation
/// Temporary: logs how long the main thread takes to get to a block.
enum TmpWatchdog {
    static func start() {
        Thread.detachNewThread {
            while true {
                let sent = Date(), done = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { done.signal() }
                done.wait()
                let ms = Int(Date().timeIntervalSince(sent) * 1000)
                if ms > 30, let f = fopen("/tmp/stall.log", "a") {
                    fputs("\(Int(sent.timeIntervalSince1970 * 1000)) stall \(ms) ms\n", f); fclose(f)
                }
                usleep(4000)
            }
        }
    }
}
