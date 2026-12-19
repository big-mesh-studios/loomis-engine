//! Native worker-thread job pool with a synchronous fallback for wasm/single-threaded builds.
//!
//! Streams can submit generation-tagged chunk mesh tasks and collect completed results on the
//! main thread without blocking. On the browser/freestanding target the pool executes each task
//! inline (the surrounding streams already cooperate through per-frame job/upload budgets), so
//! the same call sites work natively and on the web.

const std = @import("std");
const builtin = @import("builtin");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

pub const worker_threads_supported = !builtin.single_threaded and
    builtin.target.os.tag != .freestanding and
    builtin.target.cpu.arch != .wasm32 and
    builtin.target.cpu.arch != .wasm64;

const SpinLock = struct {
    locked: std.atomic.Value(bool) = .init(false),

    fn lock(self: *SpinLock) void {
        var spins: u32 = 0;
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) {
            spins += 1;
            if (spins > 64) {
                spins = 0;
                std.Thread.yield() catch {};
            } else {
                std.atomic.spinLoopHint();
            }
        }
    }

    fn unlock(self: *SpinLock) void {
        self.locked.store(false, .release);
    }
};

fn CooperativePool(comptime Task: type, comptime Result: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        runFn: *const fn (Task) Result,
        completed: ArrayList(Result) = .empty,

        pub fn init(allocator: Allocator, runFn: *const fn (Task) Result, worker_count: u32) !*Self {
            _ = worker_count;
            const self = try allocator.create(Self);
            errdefer allocator.destroy(self);
            self.* = .{ .allocator = allocator, .runFn = runFn };
            return self;
        }

        pub fn submit(self: *Self, task: Task) !void {
            const result = self.runFn(task);
            try self.completed.append(self.allocator, result);
        }

        pub fn takeCompleted(self: *Self, allocator: Allocator, out: *ArrayList(Result)) void {
            if (self.completed.items.len == 0) return;
            out.appendSlice(allocator, self.completed.items) catch return;
            self.completed.clearRetainingCapacity();
        }

        pub fn hasOutstanding(self: *Self) bool {
            return self.completed.items.len > 0;
        }

        pub fn waitIdle(self: *Self) void {
            _ = self;
        }

        pub fn shutdownAndJoin(self: *Self) void {
            _ = self;
        }

        pub fn deinit(self: *Self) void {
            const allocator = self.allocator;
            self.completed.deinit(allocator);
            allocator.destroy(self);
        }
    };
}

pub fn ThreadPool(comptime Task: type, comptime Result: type) type {
    if (comptime !worker_threads_supported) return CooperativePool(Task, Result);
    return NativePool(Task, Result);
}

fn NativePool(comptime Task: type, comptime Result: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        runFn: *const fn (Task) Result,
        mutex: SpinLock = .{},
        tasks: ArrayList(Task) = .empty,
        completed: ArrayList(Result) = .empty,
        outstanding: usize = 0,
        shutdown: bool = false,
        workers: []std.Thread = &.{},
        joined: bool = false,

        pub fn init(allocator: Allocator, runFn: *const fn (Task) Result, worker_count: u32) !*Self {
            const self = try allocator.create(Self);
            errdefer allocator.destroy(self);
            self.* = .{ .allocator = allocator, .runFn = runFn };
            if (worker_count > 0) {
                const count: usize = @min(@as(usize, worker_count), 8);
                const workers = try allocator.alloc(std.Thread, count);
                errdefer allocator.free(workers);
                var spawned: usize = 0;
                errdefer {
                    self.mutex.lock();
                    self.shutdown = true;
                    self.mutex.unlock();
                    for (workers[0..spawned]) |thread| thread.join();
                    self.joined = true;
                }
                for (workers) |*thread| {
                    thread.* = try std.Thread.spawn(.{}, workerMain, .{self});
                    spawned += 1;
                }
                self.workers = workers;
            }
            return self;
        }

        fn workerMain(self: *Self) void {
            while (true) {
                self.mutex.lock();
                if (self.tasks.items.len == 0) {
                    const stop = self.shutdown;
                    self.mutex.unlock();
                    if (stop) return;
                    std.Thread.yield() catch {};
                    continue;
                }
                const task = self.tasks.orderedRemove(0);
                self.mutex.unlock();

                const result = self.runFn(task);

                self.mutex.lock();
                self.completed.append(self.allocator, result) catch {};
                if (self.outstanding > 0) self.outstanding -= 1;
                self.mutex.unlock();
            }
        }

        pub fn submit(self: *Self, task: Task) !void {
            if (self.workers.len == 0) {
                const result = self.runFn(task);
                self.mutex.lock();
                defer self.mutex.unlock();
                try self.completed.append(self.allocator, result);
                return;
            }
            self.mutex.lock();
            defer self.mutex.unlock();
            try self.tasks.append(self.allocator, task);
            self.outstanding += 1;
        }

        pub fn takeCompleted(self: *Self, allocator: Allocator, out: *ArrayList(Result)) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.completed.items.len == 0) return;
            out.appendSlice(allocator, self.completed.items) catch return;
            self.completed.clearRetainingCapacity();
        }

        pub fn hasOutstanding(self: *Self) bool {
            self.mutex.lock();
            defer self.mutex.unlock();
            return self.outstanding > 0 or self.completed.items.len > 0;
        }

        pub fn waitIdle(self: *Self) void {
            while (true) {
                self.mutex.lock();
                const done = self.outstanding == 0;
                self.mutex.unlock();
                if (done) return;
                std.Thread.yield() catch {};
            }
        }

        /// Stop and join worker threads, processing any already-submitted tasks. Completed
        /// results remain available via `takeCompleted` until `deinit`.
        pub fn shutdownAndJoin(self: *Self) void {
            if (self.joined or self.workers.len == 0) return;
            self.mutex.lock();
            self.shutdown = true;
            self.mutex.unlock();
            for (self.workers) |thread| thread.join();
            self.joined = true;
        }

        pub fn deinit(self: *Self) void {
            self.shutdownAndJoin();
            const allocator = self.allocator;
            if (self.workers.len > 0) allocator.free(self.workers);
            self.tasks.deinit(allocator);
            self.completed.deinit(allocator);
            allocator.destroy(self);
        }
    };
}

const testing = std.testing;

fn squareTask(value: u32) u32 {
    return value * value;
}

test "worker pool runs tasks off-thread and returns every result" {
    const Pool = ThreadPool(u32, u32);
    const pool = try Pool.init(std.heap.page_allocator, squareTask, 2);
    defer pool.deinit();
    for (1..17) |value| try pool.submit(@intCast(value));
    pool.waitIdle();
    var results: ArrayList(u32) = .empty;
    defer results.deinit(testing.allocator);
    pool.takeCompleted(testing.allocator, &results);
    try testing.expectEqual(@as(usize, 16), results.items.len);
    var seen: [17]bool = @splat(false);
    for (results.items) |value| {
        var root: u32 = 1;
        while (root <= 16 and root * root != value) root += 1;
        try testing.expect(root <= 16);
        seen[root] = true;
    }
    for (1..17) |index| try testing.expect(seen[index]);
}

test "worker pool synchronous fallback still produces completed results" {
    const Pool = ThreadPool(u32, u32);
    const pool = try Pool.init(std.heap.page_allocator, squareTask, 0);
    defer pool.deinit();
    try pool.submit(5);
    try pool.submit(9);
    var results: ArrayList(u32) = .empty;
    defer results.deinit(testing.allocator);
    pool.takeCompleted(testing.allocator, &results);
    try testing.expectEqual(@as(usize, 2), results.items.len);
    const total = results.items[0] + results.items[1];
    try testing.expectEqual(@as(u32, 106), total);
}
