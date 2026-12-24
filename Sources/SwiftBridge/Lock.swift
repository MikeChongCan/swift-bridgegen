#if canImport(Darwin)
import Darwin
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif os(Windows)
import WinSDK
#endif

/// A plain mutex. `Synchronization.Mutex` needs macOS 15 and iOS 18, and Foundation is too large for Android.
final class Lock: @unchecked Sendable {
    #if os(Windows)
    private let mutex = UnsafeMutablePointer<SRWLOCK>.allocate(capacity: 1)

    init() { InitializeSRWLock(mutex) }
    deinit { mutex.deallocate() }

    private func lock() { AcquireSRWLockExclusive(mutex) }
    private func unlock() { ReleaseSRWLockExclusive(mutex) }
    #else
    private let mutex = UnsafeMutablePointer<pthread_mutex_t>.allocate(capacity: 1)

    init() {
        let status = pthread_mutex_init(mutex, nil)
        precondition(status == 0, "pthread_mutex_init failed: \(status)")
    }

    deinit {
        pthread_mutex_destroy(mutex)
        mutex.deallocate()
    }

    private func lock() { pthread_mutex_lock(mutex) }
    private func unlock() { pthread_mutex_unlock(mutex) }
    #endif

    func withLock<R>(_ body: () throws -> R) rethrows -> R {
        lock()
        defer { unlock() }
        return try body()
    }
}

/// A counter that more than one thread can change.
final class Counter: @unchecked Sendable {
    private let lock = Lock()
    private var count: Int64 = 0

    func add(_ delta: Int64) { lock.withLock { count += delta } }
    var value: Int64 { lock.withLock { count } }
}
