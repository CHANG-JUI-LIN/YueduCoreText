import Foundation

/// Where the engine lays out: threads whose stack holds a chapter nested as deeply as
/// `HTMLNestingLimit.maximumDepth` lets markup reach.
///
/// Styling, the box tree and layout recurse once per level of a chapter's markup, and in a
/// release build a level costs tens of KB of stack: an unclosed `<font>` per paragraph
/// measured 33 KB a level. A Swift concurrency thread has 512 KB, so about twelve such
/// levels overflowed it, and markup that never closes an element nests one level deeper per
/// paragraph. These threads have 8 MB; the nesting limit bounds what they have to hold.
///
/// A task that awaits work here keeps its cancellation and its task-local values: the work
/// runs as that task's own job on an executor of this kind, not on a thread the task waits
/// for. The engine's asynchronous entry points and its layout owners already run here;
/// `run(_:_:)` is for its synchronous ones.
public enum LayoutStack {
    /// The stack each layout thread gets.
    static let stackSize = 8 << 20

    /// Runs `body` on `input` on a layout thread of its own and hands the result back to
    /// the caller. `input` moves to that thread: what the result keeps of it comes back with
    /// the result.
    ///
    /// For the synchronous entry points that lay a chapter out: `HTMLLayoutDocument`'s
    /// initializer and `prepareContinuous`, a `BrowserViewportLayoutOwner`'s creation,
    /// `BrowserChapterDocument(input:)` and `evaluate(configuration:)`. Called anywhere
    /// else, they recurse on the caller's stack.
    public static func run<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) throws -> sending Output
    ) async throws -> sending Output {
        try await LayoutStackWorker().run(input, body)
    }

    /// `run(_:_:)` for work that cannot fail, such as painting a laid-out chapter
    /// (`BrowserContinuousLayout.makeDocument`).
    public static func perform<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) -> sending Output
    ) async -> sending Output {
        await LayoutStackWorker().perform(input, body)
    }
}

/// An actor whose work runs on a layout thread of its own (`LayoutStack`).
actor LayoutStackWorker {
    private let executor = LayoutStackExecutor()

    nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

    deinit { executor.stop() }

    func run<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) throws -> sending Output
    ) throws -> sending Output {
        try body(input)
    }

    func perform<Input, Output>(
        _ input: sending Input, _ body: sending (sending Input) -> sending Output
    ) -> sending Output {
        body(input)
    }
}

/// One layout thread as a serial executor: an actor that names it as its executor runs on it.
///
/// The thread starts with the first job, runs the jobs enqueued, one at a time, in order, at
/// each job's own priority, and ends once `stop()` is called and the jobs enqueued before
/// have run. The actor that owns the executor calls `stop()` from its `deinit`; no job of that
/// actor can arrive after. An actor whose initializer throws runs no `deinit`, but it has
/// enqueued nothing either, so no thread was started and the executor goes with it.
final class LayoutStackExecutor: SerialExecutor, @unchecked Sendable {
    private let stackSize: Int
    private let condition = NSCondition()
    // Guarded by `condition`.
    private var jobs: [UnownedJob] = []
    private var stopping = false
    private var started = false

    init(stackSize: Int = LayoutStack.stackSize) {
        self.stackSize = stackSize
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        condition.lock()
        jobs.append(job)
        let starts = !started
        started = true
        condition.signal()
        condition.unlock()
        if starts {
            // The thread holds the executor until it ends.
            let thread = Thread { [self] in drain() }
            thread.name = "YueduCoreText.layout"
            thread.stackSize = stackSize
            thread.qualityOfService = .userInitiated
            thread.start()
        }
    }

    func stop() {
        condition.lock()
        stopping = true
        condition.signal()
        condition.unlock()
    }

    private func drain() {
        var runningClass = QOS_CLASS_USER_INITIATED
        while true {
            condition.lock()
            while jobs.isEmpty, !stopping { condition.wait() }
            guard !jobs.isEmpty else {
                condition.unlock()
                return
            }
            let job = jobs.removeFirst()
            condition.unlock()
            // A chapter a host lays out ahead of the reader asks for less than the one on
            // screen; on the shared concurrency threads its priority said so.
            let jobClass = Self.qosClass(for: job.priority)
            if jobClass != runningClass, pthread_set_qos_class_self_np(jobClass, 0) == 0 {
                runningClass = jobClass
            }
            job.runSynchronously(on: asUnownedSerialExecutor())
        }
    }

    private static func qosClass(for priority: JobPriority) -> qos_class_t {
        switch priority.rawValue {
        case 0: QOS_CLASS_DEFAULT
        case TaskPriority.userInitiated.rawValue...: QOS_CLASS_USER_INITIATED
        case TaskPriority.medium.rawValue...: QOS_CLASS_DEFAULT
        case TaskPriority.utility.rawValue...: QOS_CLASS_UTILITY
        default: QOS_CLASS_BACKGROUND
        }
    }
}
