//! SDK 客户端行为测试（从 client.zig 迁出以保持实现可审阅）。
const std = @import("std");
const zabi = @import("zlstack_abi");
const types = @import("types.zig");
const zlcore = @import("zlcore");
const linux = client.linux;
const client = @import("client.zig");

test "dns: terminal results remain readable and report required capacity" {
    var resolver: client.sock.dns_client.Resolver = .{ .query = .{}, .socket = undefined, .local_port = 0 };
    resolver.query.state = .succeeded;
    resolver.query.result.count = 1;
    resolver.query.result.addresses[0] = .{ 192, 0, 2, 1 };
    const handle: *anyopaque = @ptrCast(&resolver);
    var count: usize = 0;
    var status: u32 = 0;
    try std.testing.expectEqual(@as(i32, @intFromEnum(zabi.Error.INVALID)), client.zstack_dns_resolve_aaaa_poll(handle, null, 0, &count, &status));
    try std.testing.expectEqual(@as(usize, 0), count);
    try std.testing.expectEqual(@as(u32, 0), status);
    try std.testing.expectEqual(@as(i32, @intFromEnum(zabi.Error.BUFFER_TOO_SMALL)), client.zstack_dns_resolve_poll(handle, null, 0, &count, &status));
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqual(@as(u32, 1), status);
    var addresses: [1][4]u8 = undefined;
    try std.testing.expectEqual(@as(i32, 0), client.zstack_dns_resolve_cancel(handle));
    try std.testing.expectEqual(@as(i32, 0), client.zstack_dns_resolve_poll(handle, &addresses, 1, &count, &status));
    try std.testing.expectEqualSlices(u8, &.{ 192, 0, 2, 1 }, &addresses[0]);
    try std.testing.expectEqual(@as(u32, 1), status);
}

test "dns: poll clamps corrupted result count to address array capacity" {
    var resolver: client.sock.dns_client.Resolver = .{ .query = .{}, .socket = undefined, .local_port = 0 };
    resolver.query.state = .succeeded;
    resolver.query.result.count = resolver.query.result.addresses.len + 5;
    const handle: *anyopaque = @ptrCast(&resolver);
    var count: usize = 0;
    var status: u32 = 0;
    var addresses: [8][4]u8 = undefined;
    const rc = client.zstack_dns_resolve_poll(handle, &addresses, addresses.len, &count, &status);
    try std.testing.expectEqual(@as(i32, 0), rc);
    try std.testing.expectEqual(resolver.query.result.addresses.len, count);
    try std.testing.expectEqual(@as(u32, 1), status);
}

test "dns: AAAA terminal results remain readable and report required capacity" {
    var resolver: client.sock.dns_client.Resolver = .{ .query = .{}, .socket = undefined, .local_port = 0 };
    resolver.query.qtype = .aaaa;
    resolver.query.state = .succeeded;
    resolver.query.result6.count = 1;
    const ip6_expected = [_]u8{ 0x20, 0x01, 0x0d, 0xb8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x88 };
    resolver.query.result6.addresses[0] = ip6_expected;
    const handle: *anyopaque = @ptrCast(&resolver);
    var count: usize = 0;
    var status: u32 = 0;
    try std.testing.expectEqual(@as(i32, @intFromEnum(zabi.Error.INVALID)), client.zstack_dns_resolve_poll(handle, null, 0, &count, &status));
    try std.testing.expectEqual(@as(usize, 0), count);
    try std.testing.expectEqual(@as(u32, 0), status);
    try std.testing.expectEqual(@as(i32, @intFromEnum(zabi.Error.BUFFER_TOO_SMALL)), client.zstack_dns_resolve_aaaa_poll(handle, null, 0, &count, &status));
    try std.testing.expectEqual(@as(usize, 1), count);
    try std.testing.expectEqual(@as(u32, 1), status);
    var addresses: [1][16]u8 = undefined;
    try std.testing.expectEqual(@as(i32, 0), client.zstack_dns_resolve_aaaa_poll(handle, &addresses, 1, &count, &status));
    try std.testing.expectEqualSlices(u8, &ip6_expected, &addresses[0]);
    try std.testing.expectEqual(@as(u32, 1), status);
}

const SendLoopTestContext = struct {
    calls: usize = 0,
    flushes: usize = 0,

    pub fn partialThenWouldBlock(self: *SendLoopTestContext, _: u64, _: []const u8) anyerror!usize {
        self.calls += 1;
        if (self.calls == 1) return 3;
        return error.WouldBlock;
    }

    pub fn flush(self: *SendLoopTestContext) void {
        self.flushes += 1;
    }
};

test "client: client.zstack_send flushes an enqueued prefix before returning partial on backpressure" {
    var context = SendLoopTestContext{};
    const result = client.sendWithFlush(&context, 1, "abcdef", SendLoopTestContext.partialThenWouldBlock, SendLoopTestContext.flush);
    try std.testing.expectEqual(@as(usize, 3), result.sent);
    try std.testing.expectEqual(@as(usize, 2), context.calls);
    try std.testing.expectEqual(@as(usize, 1), context.flushes);
}

test "client: SDK engine keeps listener handle and retries a failed bind" {
    const testing = std.testing;
    const FakeOps = struct {
        fail_once: bool = true,
        init_calls: usize = 0,
        listen_calls: usize = 0,
        close_calls: usize = 0,
        const listener_id: u64 = 0x1234_5678_9ABC_DEF0;

        pub fn initRuntime(self: *@This()) !void {
            self.init_calls += 1;
            return;
        }

        pub fn listen(self: *@This(), _: u16) !u64 {
            self.listen_calls += 1;
            if (self.fail_once) {
                self.fail_once = false;
                return error.WouldBlock;
            }
            return listener_id;
        }

        pub fn closeRuntime(self: *@This()) void {
            self.close_calls += 1;
        }
    };

    var engine = client.EngineLifecycle{};
    var fake = FakeOps{};
    defer {
        if (engine.beginShutdown()) engine.destroyRuntime(&fake);
    }
    const first_rc = engine.create(8080, &fake);
    try testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), first_rc);
    try testing.expect(!engine.isInitialized());
    try testing.expectEqual(@as(?u64, null), engine.listener_id);
    try testing.expectEqual(@as(u16, 0), engine.listen_port);

    const retry_rc = engine.create(8080, &fake);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), retry_rc);
    try testing.expect(engine.isInitialized());
    try testing.expectEqual(@as(?u64, FakeOps.listener_id), engine.listener_id);
    try testing.expectEqual(@as(u16, 8080), engine.listen_port);
    try testing.expectEqual(@as(usize, 1), fake.init_calls);
    try testing.expectEqual(@as(usize, 2), fake.listen_calls);

    try testing.expect(engine.beginShutdown());
    engine.destroyRuntime(&fake);
    engine.finishShutdown();
    try testing.expect(!engine.isInitialized());
    try testing.expectEqual(@as(usize, 1), fake.close_calls);
}

test "client: SDK engine does not publish runtime started when initialization fails" {
    const testing = std.testing;
    const FakeOps = struct {
        fail_init_once: bool = true,
        init_calls: usize = 0,
        listen_calls: usize = 0,

        pub fn initRuntime(self: *@This()) !void {
            self.init_calls += 1;
            if (self.fail_init_once) {
                self.fail_init_once = false;
                return error.ConnectionRefused;
            }
        }

        pub fn listen(self: *@This(), _: u16) !u64 {
            self.listen_calls += 1;
            return 0xCAFE;
        }

        pub fn closeRuntime(_: *@This()) void {}
    };

    var engine = client.EngineLifecycle{};
    var fake = FakeOps{};
    defer {
        if (engine.beginShutdown()) engine.destroyRuntime(&fake);
    }
    const first_rc = engine.create(8080, &fake);
    try testing.expectEqual(@intFromEnum(zabi.Error.CONN_REFUSED), first_rc);
    try testing.expect(!engine.runtime_started);
    try testing.expect(!engine.isInitialized());

    const retry_rc = engine.create(8080, &fake);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), retry_rc);
    try testing.expect(engine.runtime_started);
    try testing.expect(engine.isInitialized());
    try testing.expectEqual(@as(usize, 2), fake.init_calls);
    try testing.expectEqual(@as(usize, 1), fake.listen_calls);
}

test "client: graceful core close maps to the public CLOSED error" {
    const saved_state = client.sock.runtime.default_runtime.init_state.load(.acquire);
    defer client.sock.runtime.default_runtime.init_state.store(saved_state, .release);
    client.sock.runtime.default_runtime.init_state.store(@intFromEnum(client.sock.runtime.InitState.closed), .release);
    try std.testing.expectError(error.BrokenPipe, (client.SocketLifecycleOps{}).initRuntime());
    try std.testing.expectEqual(zabi.Error.CLOSED, zabi.Error.fromZigError(error.BrokenPipe));
}

test "client: SDK TCP listen returns the listener handle from the backend" {
    const testing = std.testing;
    const FakeOps = struct {
        init_calls: usize = 0,
        pub fn initRuntime(self: *@This()) !void {
            self.init_calls += 1;
            return;
        }
        pub fn listen(_: *@This(), _: u16) !u64 {
            return 0xFEDC_BA98_7654_3210;
        }
        pub fn closeRuntime(_: *@This()) void {}
    };

    var engine = client.EngineLifecycle{};
    var fake = FakeOps{};
    defer {
        if (engine.beginShutdown()) engine.destroyRuntime(&fake);
    }
    var out_listener: u64 = 0;
    const rc = client.tcpListen(&engine, 8081, &out_listener, &fake);
    try testing.expectEqual(@as(i32, 0), rc);
    const listener_id = out_listener;
    try testing.expectEqual(@as(u64, 0xFEDC_BA98_7654_3210), listener_id);
    try testing.expectEqual(listener_id, engine.listener_id.?);
    try testing.expectEqual(@as(u16, 8081), engine.listen_port);
    try testing.expect(engine.isInitialized());
}

test "client: poll accept batches never consume more entries than output capacity" {
    const testing = std.testing;
    const FakeAcceptQueue = struct {
        ids: [33]u64 = undefined,
        len: usize = 33,
        offset: usize = 0,
        last_requested: usize = 0,

        pub fn acceptBatch(self: *@This(), _: u64, max_count: usize, out: []u64) !usize {
            const capacity = @min(max_count, out.len);
            self.last_requested = capacity;
            const count = @min(capacity, self.len - self.offset);
            for (0..count) |i| out[i] = self.ids[self.offset + i];
            self.offset += count;
            return count;
        }

        pub fn accept(_: *@This(), _: u64) !u64 {
            return error.WouldBlock;
        }
    };

    var fake = FakeAcceptQueue{};
    for (&fake.ids, 0..) |*id, i| id.* = @as(u64, @intCast(i + 100));
    var observed: [33]u64 = undefined;

    // max_events=1 是回归触发条件：后端必须收到仅一个条目的输出切片，
    // 因此不能消费额外的已接受 id。
    for (0..observed.len) |i| {
        var event: [1]types.zlstack_event_t = undefined;
        const produced = (try client.acceptReadyIntoEvents(&event, 77, &fake)) orelse 0;
        try testing.expectEqual(@as(usize, 1), produced);
        try testing.expectEqual(@as(usize, 1), fake.last_requested);
        observed[i] = event[0].conn_id;
    }
    try testing.expectEqual(@as(usize, 33), fake.offset);
    for (observed, 0..) |conn_id, i| {
        try testing.expectEqual(@as(u64, @intCast(i + 100)), conn_id);
    }
}

test "client: poll accept falls back to a single accept when batch is unsupported" {
    const Ops = struct {
        batch_calls: usize = 0,
        single_calls: usize = 0,
        pub fn acceptBatch(self: *@This(), _: u64, _: usize, _: []u64) !usize {
            self.batch_calls += 1;
            return error.NotSupported;
        }
        pub fn accept(self: *@This(), _: u64) !u64 {
            self.single_calls += 1;
            return 0xABCDEF;
        }
    };
    var ops = Ops{};
    var events: [1]types.zlstack_event_t = undefined;
    try std.testing.expectEqual(@as(?usize, 1), try client.acceptReadyIntoEvents(&events, 7, &ops));
    try std.testing.expectEqual(@as(u64, 0xABCDEF), events[0].conn_id);
    try std.testing.expectEqual(@as(usize, 1), ops.batch_calls);
    try std.testing.expectEqual(@as(usize, 1), ops.single_calls);
    try std.testing.expectEqual(@as(?usize, 0), try client.acceptReadyIntoEvents(events[0..0], 7, &ops));
    try std.testing.expectEqual(@as(usize, 1), ops.batch_calls);
    try std.testing.expectEqual(@as(usize, 1), ops.single_calls);
}

test "client: SDK poll queue preserves listener fairness across batch re-notify" {
    const Event = @TypeOf(client.sock.reapOn(0).?);
    const Ops = struct {
        queue: [8]Event = undefined,
        queue_len: usize = 0,
        queue_head: usize = 0,
        a_remaining: usize = 3,
        b_remaining: usize = 1,
        a_delivered: usize = 0,
        b_delivered: usize = 0,

        pub fn push(self: *@This(), listener: u64) void {
            self.queue[self.queue_len] = .{ .typ = .accept_ready, .listener_id = listener };
            self.queue_len += 1;
        }
        pub fn reap(self: *@This()) ?Event {
            if (self.queue_head >= self.queue_len) return null;
            const event = self.queue[self.queue_head];
            self.queue_head += 1;
            return event;
        }
        pub fn acceptBatch(self: *@This(), listener: u64, max_count: usize, out: []u64) !usize {
            const remaining = if (listener == 10) &self.a_remaining else &self.b_remaining;
            const count = @min(@min(max_count, out.len), remaining.*);
            const delivered = if (listener == 10) &self.a_delivered else &self.b_delivered;
            for (0..count) |i| out[i] = listener * 100 + delivered.* + i;
            delivered.* += count;
            remaining.* -= count;
            if (remaining.* > 0) self.push(listener); // daemon 在队列尾部重新通知
            return count;
        }
        pub fn accept(_: *@This(), _: u64) !u64 {
            return error.WouldBlock;
        }
    };

    var ops = Ops{};
    ops.push(10);
    ops.push(20);

    var first: [2]types.zlstack_event_t = undefined;
    try std.testing.expectEqual(@as(usize, 2), client.pollQueuedEvents(&first, &ops));
    try std.testing.expectEqual(@as(u64, 1000), first[0].conn_id);
    try std.testing.expectEqual(@as(u64, 1001), first[1].conn_id);
    // 路由子字段契约：交付连接的 ACCEPT_READY 携带 listener_id 低 32 位
    try std.testing.expectEqual(@as(u32, 10), first[0].listener_id_lo32);
    try std.testing.expectEqual(@as(u32, 10), first[1].listener_id_lo32);

    // Listener 20 在 listener 10 重新通知之前就已排队。
    var second: [2]types.zlstack_event_t = undefined;
    try std.testing.expectEqual(@as(usize, 2), client.pollQueuedEvents(&second, &ops));
    try std.testing.expectEqual(@as(u64, 2000), second[0].conn_id);
    try std.testing.expectEqual(@as(u64, 1002), second[1].conn_id);
    try std.testing.expectEqual(@as(u32, 20), second[0].listener_id_lo32);
    try std.testing.expectEqual(@as(u32, 10), second[1].listener_id_lo32);
    try std.testing.expectEqual(@as(usize, 0), ops.a_remaining);
    try std.testing.expectEqual(@as(usize, 0), ops.b_remaining);
}

test "client: SDK poll re-arms residual SHM accepts before RX-fast-path waits with exact listener routes" {
    const testing = std.testing;
    const Event = @TypeOf(client.sock.reapOn(0).?);
    const FakeShmPollOps = struct {
        ctrl: *zabi.AppControlShm,
        notifications: [1]Event = undefined,
        notification_count: usize = 0,
        notification_head: usize = 0,
        rx_events_remaining: usize = 0,
        wait_calls: usize = 0,

        pub fn reap(self: *@This()) ?Event {
            if (self.notification_head < self.notification_count) {
                const event = self.notifications[self.notification_head];
                self.notification_head += 1;
                return event;
            }
            if (self.rx_events_remaining > 0) {
                self.rx_events_remaining -= 1;
                return .{ .typ = .recv_ready, .conn_id = 90001 };
            }
            return null;
        }

        pub fn peekPendingAcceptListenerId(self: *const @This()) ?u64 {
            return self.ctrl.peekAcceptListenerId();
        }

        pub fn acceptBatch(self: *@This(), listener_id: u64, max_count: usize, out: []u64) !usize {
            var entries: [32]zabi.AppAcceptEntry = undefined;
            const want = @min(@min(max_count, out.len), entries.len);
            const count = self.ctrl.popAcceptBatchForListener(listener_id, entries[0..want]);
            for (entries[0..count], 0..) |entry, i| out[i] = entry.conn_id;
            return count;
        }

        pub fn accept(_: *@This(), _: u64) !u64 {
            return error.WouldBlock;
        }

        // 表示 waitOn 持续就绪的 RX 快速路径。导出的 poll 必须先在 SHM accept
        // 层级完成收割，才能反复走此返回路径。
        pub fn waitOnFastRx(self: *@This()) usize {
            self.wait_calls += 1;
            return 1;
        }
    };

    const allocator = std.testing.allocator;
    const ctrl = try allocator.create(zabi.AppControlShm);
    defer allocator.destroy(ctrl);
    ctrl.init();

    var entries: [50]zabi.AppAcceptEntry = undefined;
    for (&entries, 0..) |*entry, i| {
        entry.* = std.mem.zeroes(zabi.AppAcceptEntry);
        entry.conn_id = 50000 + i;
        entry.listener_id = if (i < 25) 77 else 88;
    }
    try testing.expectEqual(@as(usize, 50), ctrl.pushAcceptBatch(&entries));

    var ops = FakeShmPollOps{ .ctrl = ctrl, .rx_events_remaining = 100 };
    // 全部 50 个条目仅产生一条合并通知；该通知被消费后，
    // daemon 不会再生成重新通知。
    ops.notifications[0] = .{ .typ = .accept_ready, .listener_id = 77 };
    ops.notification_count = 1;

    var seen: [50]types.zlstack_event_t = undefined;
    var seen_count: usize = 0;
    var rx_seen: usize = 0;
    var poll_ordinal: u64 = 0;
    const accept_event_type: @TypeOf(seen[0].event_type) = @enumFromInt(1);
    const poll_sizes = [_]usize{ 1, 32 };
    for (poll_sizes) |poll_size| {
        while (ctrl.getAcceptDepth() > 0) {
            var out: [32]types.zlstack_event_t = undefined;
            const target = out[0..poll_size];
            var count: usize = 0;
            if (client.shouldHarvestAcceptBeforeWait(target.len, poll_ordinal)) {
                count = client.harvestPendingAcceptEvents(target, &ops, client.acceptHarvestQuantum(target.len));
            }
            // 与生产顺序一致：在可能阻塞的等待之前检查环形队列残留，
            // 此时 RX 保持持续就绪。
            if (count < target.len) {
                _ = ops.waitOnFastRx();
                count += client.pollQueuedEvents(target[count..], &ops);
            }
            if (count < target.len and ctrl.getAcceptDepth() > 0) {
                count += client.harvestPendingAcceptEvents(target[count..], &ops, client.acceptHarvestQuantum(target.len - count));
            }
            poll_ordinal += 1;
            try testing.expect(count > 0);
            for (target[0..count]) |event| {
                if (event.event_type == accept_event_type) {
                    seen[seen_count] = event;
                    seen_count += 1;
                } else if (event.event_type == .recv_ready) {
                    rx_seen += 1;
                }
            }
        }
        // 在不改变 ABI 布局的前提下为下一个输出容量变体重新填充，
        // 并确保只运行了上一次调用产生的那一条通知。
        if (poll_size == 1) {
            try testing.expectEqual(@as(usize, 50), seen_count);
            try testing.expectEqual(@as(usize, 1), ops.notification_count);
            try testing.expectEqual(@as(usize, 0), ctrl.getAcceptDepth());
            for (&entries) |*entry| entry.listener_id = if (entry.conn_id < 50025) 77 else 88;
            try testing.expectEqual(@as(usize, 50), ctrl.pushAcceptBatch(&entries));
            seen_count = 0;
            ops.notification_head = 0;
        }
    }

    try testing.expectEqual(@as(usize, 50), seen_count);
    try testing.expectEqual(@as(usize, 0), ctrl.getAcceptDepth());
    try testing.expect(ops.wait_calls > 0);
    try testing.expect(rx_seen > 0);
    for (seen[0..seen_count], 0..) |event, i| {
        try testing.expectEqual(@as(u64, 50000 + i), event.conn_id);
        try testing.expectEqual(@as(u32, if (i < 25) 77 else 88), event.listener_id_lo32);
    }
}

test "client: SDK poll preserves an empty accept notification and accepts after re-notify" {
    const Event = @TypeOf(client.sock.reapOn(0).?);
    const Ops = struct {
        queued: bool = true,
        acceptable: bool = false,
        pub fn reap(self: *@This()) ?Event {
            if (!self.queued) return null;
            self.queued = false;
            return .{ .typ = .accept_ready, .listener_id = 77 };
        }
        pub fn acceptBatch(_: *@This(), _: u64, _: usize, _: []u64) !usize {
            return 0;
        }
        pub fn accept(self: *@This(), _: u64) !u64 {
            if (!self.acceptable) return error.WouldBlock;
            self.acceptable = false;
            return 77001;
        }
    };

    var ops = Ops{};
    var out: [1]types.zlstack_event_t = undefined;
    try std.testing.expectEqual(@as(usize, 1), client.pollQueuedEvents(&out, &ops));
    try std.testing.expectEqual(@as(c_int, 1), @intFromEnum(out[0].event_type));
    try std.testing.expectEqual(@as(u64, 77), out[0].conn_id);
    // 空通知回退事件不交付连接，不携带路由标记（契约：仅交付连接的
    // ACCEPT_READY 才写 listener_id 低 32 位）
    try std.testing.expectEqual(@as(u32, 0), out[0].listener_id_lo32);

    // daemon 稍后的 accept_ready 通知由同一导出 poll 路径消费，
    // 并在连接可用时交付该连接。
    ops.queued = true;
    ops.acceptable = true;
    try std.testing.expectEqual(@as(usize, 1), client.pollQueuedEvents(&out, &ops));
    try std.testing.expectEqual(@as(u64, 77001), out[0].conn_id);
    try std.testing.expectEqual(@as(u32, 77), out[0].listener_id_lo32);
}

test "client: SDK listen rejects null before initialization and keeps negative C errors" {
    const Ops = struct {
        calls: usize = 0,
        pub fn initRuntime(self: *@This()) !void {
            self.calls += 1;
            return;
        }
        pub fn listen(self: *@This(), _: u16) !u64 {
            self.calls += 1;
            return error.BadFd;
        }
        pub fn closeRuntime(_: *@This()) void {}
    };
    var engine = client.EngineLifecycle{};
    var ops = Ops{};
    defer {
        if (engine.beginShutdown()) engine.destroyRuntime(&ops);
    }
    try std.testing.expectEqual(@as(i32, -4), client.tcpListen(&engine, 12345, null, &ops));
    try std.testing.expectEqual(@as(usize, 0), ops.calls);
    try std.testing.expect(!engine.runtime_started);
    var listener: u64 = 99;
    try std.testing.expectEqual(@as(i32, -2), client.tcpListen(&engine, 12345, &listener, &ops));
    try std.testing.expectEqual(@as(usize, 2), ops.calls);
    try std.testing.expectEqual(@as(u64, 99), listener);
    try std.testing.expect(!engine.initialized);
}

test "client: SDK connect validates null out parameter" {
    try std.testing.expectEqual(@as(i32, -4), client.zstack_tcp_connect("127.0.0.1", 8080, null));
}

test "client: SDK send commit rejects null, empty buffers, and bad handles" {
    try std.testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(1, null));
    var empty_buf = types.zlstack_buf_t{
        .ptr = null,
        .len = 0,
        .capacity = 0,
        .lease_id = 0,
        .flags = 0,
        .reserved = 0,
    };
    try std.testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(1, &empty_buf));

    var valid_fake = [_]u8{ 1, 2, 3 };
    var fake_buf = types.zlstack_buf_t{
        .ptr = &valid_fake[0],
        .len = 3,
        .capacity = 2048,
        .lease_id = zabi.lease.LeaseId.encode(0, 0, 5),
        .flags = 0,
        .reserved = 0,
    };
    // 未注册的租约必须在触碰 SHM 槽位之前被拒绝。
    try std.testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(999999, &fake_buf));
}

test "client: lease registration rejects out-of-range and occupied slots" {
    const testing = std.testing;
    const slot: u32 = 65535;
    const gen = client.registerLeaseBorrow(slot, 42, .lent_tx) orelse return error.TestUnexpectedResult;
    defer _ = client.g_leases.markReturned(slot);
    try testing.expect(client.registerLeaseBorrow(slot, 43, .lent_tx) == null);
    try testing.expect(client.registerLeaseBorrow(slot + 1, 43, .lent_tx) == null);
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    try testing.expect(client.g_leases.markReturnedFor(slot, 42, gen));
    try testing.expectEqual(@as(usize, 0), client.g_leases.active_count.load(.monotonic));
}

test "client: RX lease registration failure releases the popped slot exactly once" {
    const FakeRx = struct {
        slot: u32,
        payload: [3]u8 = .{ 1, 2, 3 },
        recv_calls: usize = 0,
        releases: usize = 0,
        released_slot: ?u32 = null,

        pub fn recv(self: *@This(), _: u64) !client.sock.ZcBuffer {
            self.recv_calls += 1;
            if (self.recv_calls != 1) return error.WouldBlock;
            return .{ .data = &self.payload, .handle = @ptrFromInt(@as(usize, self.slot) + 2) };
        }

        pub fn release(self: *@This(), handle: *anyopaque) void {
            self.releases += 1;
            self.released_slot = @intCast(@intFromPtr(handle) - 2);
        }
    };
    const before = client.g_leases.active_count.load(.monotonic);
    const rejected_before = client.g_lease_borrow_rejected.load(.monotonic);
    var out = types.zlstack_buf_t{ .ptr = null, .len = 99, .capacity = 0, .lease_id = 0, .flags = 0, .reserved = 0 };
    var fake = FakeRx{ .slot = 65536 };
    try std.testing.expectEqual(@intFromEnum(zabi.Error.NO_MEMORY), client.recvZeroCopyWith(42, &out, &fake));
    try std.testing.expectEqual(@as(usize, 1), fake.recv_calls);
    try std.testing.expectEqual(@as(usize, 1), fake.releases);
    try std.testing.expectEqual(@as(?u32, 65536), fake.released_slot);
    try std.testing.expectEqual(@as(u32, 99), out.len);
    try std.testing.expectEqual(@as(u64, 0), out.lease_id);
    try std.testing.expectEqual(before, client.g_leases.active_count.load(.monotonic));
    try std.testing.expectEqual(rejected_before + 1, client.g_lease_borrow_rejected.load(.monotonic));
    try std.testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), client.recvZeroCopyWith(42, &out, &fake));
    try std.testing.expectEqual(@as(usize, 1), fake.releases);

    const slot: u32 = 400;
    const pid = @as(i32, @bitCast(std.os.linux.getpid()));
    const gen = client.g_leases.markBorrowed(slot, 7, pid, .lent_rx, 1).?;
    defer _ = client.g_leases.markReturnedFor(slot, 7, gen);
    fake = .{ .slot = slot };
    try std.testing.expectEqual(@intFromEnum(zabi.Error.NO_MEMORY), client.recvZeroCopyWith(42, &out, &fake));
    try std.testing.expectEqual(@as(usize, 1), fake.releases);
    try std.testing.expectEqual(@as(?u32, slot), fake.released_slot);
    try std.testing.expectEqual(before + 1, client.g_leases.active_count.load(.monotonic));
}

test "client: RX registration rejection returns the SHM reference to the free stack" {
    const shm = client.sock.shm;
    try std.testing.expectEqual(@as(usize, 0), shm.localMagazineCount());
    const saved_header = shm.default_context.pool_header;
    const saved_stack = shm.default_context.free_stack;
    const saved_refs = shm.default_context.ref_counts;
    const saved_capacity = shm.g_magazine_capacity;
    var header = std.mem.zeroes(shm.ShmPoolHeader);
    var stack: [8]u32 = undefined;
    var refs: [8]std.atomic.Value(u32) = undefined;
    for (&refs) |*ref| ref.* = .init(0);
    refs[3].store(1, .release);
    header.buffer_count = 8;
    header.free_stack_top = 0;
    shm.default_context.pool_header = &header;
    shm.default_context.free_stack = &stack;
    shm.default_context.ref_counts = &refs;
    shm.g_magazine_capacity = 0;
    defer {
        shm.default_context.pool_header = saved_header;
        shm.default_context.free_stack = saved_stack;
        shm.default_context.ref_counts = saved_refs;
        shm.g_magazine_capacity = saved_capacity;
    }

    const FakeRx = struct {
        payload: [2]u8 = .{ 4, 5 },
        calls: usize = 0,
        pub fn recv(self: *@This(), _: u64) !client.sock.ZcBuffer {
            self.calls += 1;
            if (self.calls > 1) return error.WouldBlock;
            return .{ .data = &self.payload, .handle = @ptrFromInt(5) };
        }
        pub fn release(_: *@This(), handle: *anyopaque) void {
            client.sock.releaseZcBuffer(handle);
        }
    };
    const pid = @as(i32, @bitCast(std.os.linux.getpid()));
    const gen = client.g_leases.markBorrowed(3, 7, pid, .lent_rx, 1).?;
    defer _ = client.g_leases.markReturnedFor(3, 7, gen);
    var fake = FakeRx{};
    var out = types.zlstack_buf_t.initEmpty();
    try std.testing.expectEqual(@intFromEnum(zabi.Error.NO_MEMORY), client.recvZeroCopyWith(42, &out, &fake));
    try std.testing.expectEqual(@as(u32, 0), refs[3].load(.acquire));
    try std.testing.expectEqual(@as(u32, 1), header.free_stack_top);
    try std.testing.expectEqual(@as(u32, 3), stack[0]);
    try std.testing.expectEqual(@as(u64, 0), out.lease_id);
    try std.testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), client.recvZeroCopyWith(42, &out, &fake));
    try std.testing.expectEqual(@as(u32, 1), header.free_stack_top);
}

test "client: client.zstack_buf_release_slice rejects forged, double-returned and stale-generation leases" {
    const testing = std.testing;
    const pid = @as(i32, @bitCast(std.os.linux.getpid()));
    const slot: u32 = 301;
    var b = types.zlstack_buf_t{
        .ptr = null,
        .len = 5,
        .capacity = 2048,
        .lease_id = zabi.lease.LeaseId.encode(0, 0, slot),
        .flags = 0,
        .reserved = 0,
    };
    // 未注册（伪造 lease）：必须拒绝，不得触碰引用计数
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_buf_release_slice(&b));

    // 模拟合法借出登记；releaseZcBuffer 在 shm 未初始化时为安全 no-op
    const gen1 = client.g_leases.markBorrowed(slot, 42, pid, .lent_rx, 1).?;
    b.lease_id = zabi.lease.LeaseId.encode(gen1, 0, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_buf_release_slice(&b));
    try testing.expectEqual(@as(u64, 0), b.lease_id);

    // 同一 lease 重放（双归还）：槽位空闲，再次拒绝
    b.lease_id = zabi.lease.LeaseId.encode(gen1, 0, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_buf_release_slice(&b));

    // ABA 防护（R2）：槽位复用后，旧代迟到归还必须拒绝且新租约存活
    const gen2 = client.g_leases.markBorrowed(slot, 43, pid, .lent_rx, 2).?;
    b.lease_id = zabi.lease.LeaseId.encode(gen1, 0, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_buf_release_slice(&b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    b.lease_id = zabi.lease.LeaseId.encode(gen2, 0, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_buf_release_slice(&b));

    // 伪造 worker 标记不能绕开登记校验，且不得消费现有租约。
    const gen3 = client.g_leases.markBorrowed(slot, 44, pid, .lent_rx, 3).?;
    b.lease_id = zabi.lease.LeaseId.encode(gen3, 0xFFFF, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_buf_release_slice(&b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    b.lease_id = zabi.lease.LeaseId.encode(gen3, 0, slot);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_buf_release_slice(&b));
}

test "client: client.zstack_send_commit enforces authoritative capacity and atomic lease consumption" {
    const testing = std.testing;
    const pid = @as(i32, @bitCast(std.os.linux.getpid()));
    var payload = [_]u8{'a'} ** 8;

    // 1. R1 权威容量：b.capacity 被伪造为 0（旧实现可因此绕过长度校验），
    //    只要 shm 槽物理容量就绪就必须拒绝 oversized
    client.sock.shm.default_context.buffer_size = 64;
    defer client.sock.shm.default_context.buffer_size = 0;
    var oversized = types.zlstack_buf_t{
        .ptr = &payload[0],
        .len = 3000,
        .capacity = 0,
        .lease_id = zabi.lease.LeaseId.encode(0, 0, 302),
        .flags = 0,
        .reserved = 0,
    };
    try testing.expectEqual(@intFromEnum(zabi.Error.BUFFER_TOO_SMALL), client.zstack_send_commit(7777, &oversized));

    // shm 未初始化时回退自填容量（单测环境兼容旧契约）
    client.sock.shm.default_context.buffer_size = 0;
    oversized.capacity = 2048;
    try testing.expectEqual(@intFromEnum(zabi.Error.BUFFER_TOO_SMALL), client.zstack_send_commit(7777, &oversized));
    client.sock.shm.default_context.buffer_size = 64;

    // 2. 已跟踪但未注册的 lease（伪造）→ INVALID
    var b = oversized;
    b.len = 8;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(7777, &b));

    // 3. 跨连接冒用：租约属于 0x1111，用 0x2222 提交 → INVALID，租约保留
    const gen = client.g_leases.markBorrowed(302, 0x1111, pid, .lent_tx, 1).?;
    b.lease_id = zabi.lease.LeaseId.encode(gen, 0, 302);
    const owned = b.lease_id;
    b.lease_id = zabi.lease.LeaseId.encode(gen, 0xFFFF, 302);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(0x1111, &b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    b.lease_id = owned;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(0x2222, &b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));

    // 4. 连接不存在时提交失败，调用方仍持有租约，可正常归还。
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), client.zstack_send_commit(0x1111, &b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    var release = b;
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_buf_release_slice(&release));
    try testing.expectEqual(@as(usize, 0), client.g_leases.active_count.load(.monotonic));

    // 5. 已归还的租约不能提交。
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(0x1111, &b));

    // 6. R2 槽位复用：新借出后旧 lease 重放必须拒绝，新租约不受波及
    const gen2 = client.g_leases.markBorrowed(302, 0x3333, pid, .lent_tx, 2).?;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(0x1111, &b));
    try testing.expectEqual(@as(usize, 1), client.g_leases.active_count.load(.monotonic));
    _ = gen2;
    _ = client.g_leases.markReturned(302);
}

test "client: poller is a real instance with handle lifecycle and invalid-pointer rejection" {
    const testing = std.testing;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_poller_add(null, 1, 2, null));
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_poller_del(null, 1));

    const p = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    defer client.zstack_poller_destroy(p);
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_poller_add(p, 10, 2, null));
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_poller_mod(p, 10, 3, null));
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), client.zstack_poller_mod(p, 11, 3, null));
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_poller_del(p, 10));
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), client.zstack_poller_del(p, 10));

    // 非法 poller：poll_events 返回负错误码而非静默收割
    var ev: [1]types.zlstack_event_t = undefined;
    try testing.expectEqual(@as(c_int, @intCast(@intFromEnum(zabi.Error.INVALID))), client.zstack_poll_events(null, &ev, 1, 0));
}

test "shutdown lifecycle: wait times out, signal fires callback and flips state" {
    const testing = std.testing;

    // 初始无关闭请求：非阻塞等待返回 1（超时）
    try testing.expectEqual(@as(i32, 1), client.zstack_wait_for_shutdown(0));

    var fired: usize = 0;
    const cb = struct {
        pub fn onShutdown(ud: ?*anyopaque) callconv(.c) void {
            const calls = @as(*usize, @ptrCast(@alignCast(ud.?)));
            calls.* += 1;
        }
    }.onShutdown;
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_on_shutdown(cb, &fired));
    defer _ = client.zstack_on_shutdown(null, null);

    const Waiter = struct {
        pub fn run(result: *i32) void {
            result.* = client.zstack_wait_for_shutdown(1000);
        }
    };
    var results: [2]i32 = undefined;
    const first = try std.Thread.spawn(.{}, Waiter.run, .{&results[0]});
    var first_joined = false;
    defer if (!first_joined) first.join();
    const second = try std.Thread.spawn(.{}, Waiter.run, .{&results[1]});
    // 同时覆盖预置关闭与并发关闭两条路径。
    var delay: linux.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
    _ = linux.nanosleep(&delay, null);
    client.zstack_signal_shutdown();
    client.zstack_engine_destroy();
    first.join();
    first_joined = true;
    second.join();
    try testing.expectEqualSlices(i32, &.{ 0, 0 }, &results);
    try testing.expectEqual(@as(usize, 1), fired);
    try testing.expectEqual(@as(i32, 0), client.zstack_wait_for_shutdown(0));
    try testing.expectEqual(@as(u32, 4), client.zstack_get_state()); // shutting_down
    try testing.expectEqual(@as(u8, 0), client.zstack_is_running());
}

test "client: SDK multi-worker poll drains events across distinct shard ops" {
    const Event = @TypeOf(client.sock.reapOn(0).?);
    const MultiShardOps = struct {
        shard0_event: bool = true,
        shard1_event: bool = true,

        pub fn reap(self: *@This(), worker: u16) ?Event {
            if (worker == 0 and self.shard0_event) {
                self.shard0_event = false;
                return .{ .typ = .recv_ready, .conn_id = 101, .data_len = 10 };
            }
            if (worker == 1 and self.shard1_event) {
                self.shard1_event = false;
                return .{ .typ = .recv_ready, .conn_id = 202, .data_len = 20 };
            }
            return null;
        }

        pub fn acceptBatch(_: *@This(), _: u64, _: usize, _: []u64) !usize {
            return 0;
        }
        pub fn accept(_: *@This(), _: u64) !u64 {
            return error.WouldBlock;
        }
    };

    var ops = MultiShardOps{};
    var events: [4]types.zlstack_event_t = undefined;

    const ShardAdapter = struct {
        parent: *MultiShardOps,
        worker_id: u16,
        pub fn reap(self: *const @This()) ?Event {
            return self.parent.reap(self.worker_id);
        }
        pub fn acceptBatch(self: *const @This(), l: u64, m: usize, out: []u64) !usize {
            return self.parent.acceptBatch(l, m, out);
        }
        pub fn accept(self: *const @This(), l: u64) !u64 {
            return self.parent.accept(l);
        }
    };

    var count: usize = 0;
    const a0 = ShardAdapter{ .parent = &ops, .worker_id = 0 };
    count += client.pollQueuedEvents(events[count..], &a0);
    const a1 = ShardAdapter{ .parent = &ops, .worker_id = 1 };
    count += client.pollQueuedEvents(events[count..], &a1);

    try std.testing.expectEqual(@as(usize, 2), count);
    try std.testing.expectEqual(@as(u64, 101), events[0].conn_id);
    try std.testing.expectEqual(@as(u64, 202), events[1].conn_id);
}

test "P3-11: concurrent poller add/del thread safety" {
    const testing = std.testing;
    const p = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    defer client.zstack_poller_destroy(p);

    const ThreadCtx = struct {
        poller: *anyopaque,
        base_handle: u64,
        pub fn run(self: *@This()) void {
            for (0..100) |i| {
                const h = self.base_handle + @as(u64, @intCast(i));
                _ = client.zstack_poller_add(self.poller, h, 2, null);
                _ = client.zstack_poller_del(self.poller, h);
            }
        }
    };

    var ctx1 = ThreadCtx{ .poller = @ptrCast(p), .base_handle = 1000 };
    var ctx2 = ThreadCtx{ .poller = @ptrCast(p), .base_handle = 2000 };

    const t1 = try std.Thread.spawn(.{}, ThreadCtx.run, .{&ctx1});
    const t2 = try std.Thread.spawn(.{}, ThreadCtx.run, .{&ctx2});
    t1.join();
    t2.join();

    // 所有 add/del 配对完成后 poller 应为空
    const poller_obj = client.retainPoller(p) orelse return error.TestUnexpectedResult;
    defer poller_obj.release();
    poller_obj.lockState();
    const entry_count = poller_obj.entries.items.len;
    poller_obj.lock.unlock();
    try testing.expectEqual(@as(usize, 0), entry_count);

    var ev: [1]types.zlstack_event_t = undefined;
    try testing.expectEqual(@as(c_int, 0), client.zstack_poll_events(p, &ev, 1, 0));
}

test "P3-12: udp_bind/recvfrom/sendto parameter validation" {
    const testing = std.testing;

    // udp_bind 传 null out_handle
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_bind(0, null));
    // udp_bind 端口为 0
    var handle: u64 = 0;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_bind(0, &handle));

    // udp_close 传非法 handle（0）
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), client.zstack_udp_close(0));

    // udp_sendto 传 null data
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_sendto(1, 0x7F000001, 8080, null, 0));
    // udp_sendto 端口为 0
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_sendto(1, 0x7F000001, 0, "test", 4));
    // udp_sendto handle 为 0
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_sendto(0, 0x7F000001, 8080, "test", 4));

    // udp_recvfrom 传 null buf
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_udp_recvfrom(1, null, 0, null, null, null));
    // udp_recvfrom handle 为 0
    var buf: [16]u8 = undefined;
    var out_len: usize = 0;
    try testing.expectEqual(@intFromEnum(zabi.Error.BAD_FD), client.zstack_udp_recvfrom(0, &buf, buf.len, &out_len, null, null));
}

test "P1-6: tcp_connect rejects empty and oversized host" {
    const testing = std.testing;
    var conn: u64 = 0;

    // 空字符串（仅有 NUL 终止符）→ INVALID
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_tcp_connect("", 80, &conn));

    // 主机名超过 253 字符 → INVALID
    var long_host: [260]u8 = undefined;
    @memset(&long_host, 'a');
    long_host[259] = 0; // 在位置 259 写入 NUL 终止符（259 字符 > 253 上限）
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_tcp_connect(@ptrCast(&long_host[0]), 80, &conn));

    // 端口 0 → INVALID
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_tcp_connect("127.0.0.1", 0, &conn));
}

test "P0-2: engine_destroy cleans up leaked pollers" {
    const testing = std.testing;
    // 创建一个 poller 但不销毁它——模拟泄漏
    _ = client.zstack_poller_create() orelse return error.TestUnexpectedResult;

    // signal_shutdown → engine_destroy → client.destroyAllPollers 应将其清理
    client.zstack_signal_shutdown();

    // 销毁后 poller 内存已释放。无法在不崩溃的前提下轻易验证指针失效，
    // 但全局表应为空。通过创建一个新 poller 验证（表已清空，应成功）
    const p2 = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    defer client.zstack_poller_destroy(p2);

    // 验证 wait_for_shutdown 立即返回 0（已关闭）
    try testing.expectEqual(@as(i32, 0), client.zstack_wait_for_shutdown(0));
}

test "P4-17: API version negotiation returns correct version" {
    const testing = std.testing;

    // API 版本应为 1（v1 ABI）
    try testing.expectEqual(@as(u32, 1), client.zstack_get_api_version());

    // SDK 版本应为 200（v0.2.0）
    try testing.expectEqual(@as(u32, 200), client.zstack_get_sdk_version());
}

test "client: TX commits retain SHM and UMEM leases under ring pressure" {
    const testing = std.testing;
    const shm = client.sock.shm;
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "/tmp/zlstack_sdk_tx_commit_{d}", .{std.os.linux.getpid()});
    var pool = try zabi.shm_pool.ShmPool.createOrOpen(path, 16, 64, 16, true);
    defer {
        pool.unlink();
        pool.close();
    }
    var umem: [4096]u8 = undefined;
    pool.header.umem_chunk_size = umem.len;
    pool.header.umem_size = umem.len;
    pool.header.lend_queue_count = 1;
    pool.header.lend_queues[0].chunk_count = 1;
    pool.lendInitStackForQueue(0);

    const saved = shm.default_context;
    defer shm.default_context = saved;
    shm.default_context = .{
        .pool_header = pool.header,
        .tx_ring = pool.tx_ring.ptr,
        .buffers = pool.buffers.ptr,
        .buffer_size = 64,
        .buffer_count = 16,
        .free_stack = pool.free_stack.ptr,
        .ref_counts = pool.ref_counts.ptr,
        .lend_stack = pool.lend_stack,
    };
    shm.default_context.umem_maps[0] = &umem;
    const magazine_capacity = shm.g_magazine_capacity;
    shm.g_magazine_capacity = 0;
    defer shm.g_magazine_capacity = magazine_capacity;
    defer {
        client.g_lend_owned.deinit(std.heap.c_allocator);
        client.g_lend_owned = .empty;
    }

    const id = 0x1200;
    var c: client.sock.conn.Connection = .{ .conn_id = id, .state = .connected, .rx_eventfd = -1, .tx_eventfd = -1, .rx_descs = .empty, .mutex = .{} };
    try client.sock.conn.putConnCached(id, &c);
    defer _ = client.sock.conn.removeConnCached(id);
    const filler: zabi.ipc.ShmDescriptor = .{ .conn_id = 1, .buf_index = 0, .offset = 0, .len = 0, .flags = 0 };
    var desc: zabi.ipc.ShmDescriptor = undefined;

    var copied: [65]u8 = undefined;
    for (&copied, 0..) |*byte, i| byte.* = @intCast(i);
    const external: types.zlstack_buf_t = .{ .ptr = &copied, .len = copied.len, .capacity = copied.len, .lease_id = 0, .flags = 0, .reserved = 0 };
    try testing.expectEqual(@intFromEnum(zabi.Error.BUFFER_TOO_SMALL), client.zstack_send_commit(id, &external));
    try testing.expect(!pool.txPop(&desc));

    for (0..pool.header.ring_capacity - 1) |_| try testing.expect(pool.txPush(filler));
    try testing.expectEqual(@as(i32, 64), client.zstack_send(id, &copied, copied.len));
    for (0..pool.header.ring_capacity - 1) |_| try testing.expect(pool.txPop(&desc));
    try testing.expect(pool.txPop(&desc));
    try testing.expectEqual(@as(u32, 64), desc.len);
    try testing.expectEqualSlices(u8, copied[0..64], shm.shmGetBufferSlice(desc.buf_index).?[0..64]);
    shm.shmReleaseBuffer(desc.buf_index);
    try testing.expectEqual(@as(i32, 1), client.zstack_send(id, copied[64..].ptr, 1));
    try testing.expect(pool.txPop(&desc));
    try testing.expectEqual(@as(u32, 1), desc.len);
    try testing.expectEqual(copied[64], shm.shmGetBufferSlice(desc.buf_index).?[0]);
    shm.shmReleaseBuffer(desc.buf_index);

    var tx = types.zlstack_buf_t.initEmpty();
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_alloc_tx_buf(id, 8, &tx));
    defer if (tx.lease_id != 0) {
        _ = client.zstack_buf_release_slice(&tx);
    };
    tx.len = 8;
    const slot = zabi.lease.LeaseId.getSlotIndex(tx.lease_id);
    const rx_generation = client.g_leases.markBorrowed(15, id, 1, .lent_rx, 1).?;
    defer _ = client.g_leases.markReturnedG(15, rx_generation);
    var rx = tx;
    rx.lease_id = zabi.lease.LeaseId.encode(rx_generation, 0, 15);
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(id, &rx));

    var lent = types.zlstack_buf_t.initEmpty();
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_lend_acquire(0, &lent));
    try testing.expectEqual(@as(u32, umem.len - zabi.ipc.UMEM_HEADROOM), lent.capacity);
    lent.len = 8;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_buf_release_slice(&lent));
    for (0..pool.header.ring_capacity) |_| try testing.expect(pool.txPush(filler));
    try testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), client.zstack_send_commit(id, &tx));
    try testing.expectEqual(@intFromEnum(zabi.Error.WOULD_BLOCK), client.zstack_send_commit(id, &lent));
    try testing.expectEqual(@as(u32, 0), pool.header.lend_queues[0].free_count.load(.acquire));
    for (0..pool.header.ring_capacity) |_| try testing.expect(pool.txPop(&desc));

    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_send_commit(id, &tx));
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(id, &tx));
    tx.lease_id = 0;
    try testing.expect(pool.txPop(&desc));
    try testing.expectEqual(slot, desc.buf_index);
    try testing.expectEqual(@as(u32, 0), desc.flags);
    shm.shmReleaseBuffer(slot);

    c.queue_id = 1;
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(id, &lent));
    c.queue_id = 0;
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_send_commit(id, &lent));
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_send_commit(id, &lent));
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_lend_return(&lent));
    try testing.expect(pool.txPop(&desc));
    const token = zabi.shm_pool.LendToken.unpack(lent.lease_id);
    try testing.expectEqual(token.chunk_idx, desc.buf_index);
    try testing.expectEqual(zabi.ipc.ShmDescriptor.packLendFlags(token.generation), desc.flags);
    try testing.expect(!pool.txPop(&desc));
    try testing.expect(shm.lendReturnChunkForQueueWithGen(&shm.default_context, 0, token.chunk_idx, token.generation));

    var again = types.zlstack_buf_t.initEmpty();
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_lend_acquire(0, &again));
    try testing.expectEqual(@intFromEnum(zabi.Error.INVALID), client.zstack_lend_return(&lent));
    try testing.expectEqual(@intFromEnum(zabi.Error.SUCCESS), client.zstack_lend_return(&again));
    try testing.expectEqual(@as(u32, 1), pool.header.lend_queues[0].free_count.load(.acquire));
}

test "client: Poller wakes for non-first worker and has a single wait budget" {
    const testing = std.testing;
    const runtime = client.sock.runtime;
    const state = runtime.default_runtime.init_state.load(.acquire);
    defer runtime.default_runtime.init_state.store(state, .release);
    const many_to_many = runtime.default_runtime.is_many_to_many;
    defer runtime.default_runtime.is_many_to_many = many_to_many;
    runtime.default_runtime.is_many_to_many = false;
    runtime.default_runtime.init_state.store(@intFromEnum(runtime.InitState.ready), .release);
    client.sock.worker_epoll.initTestWorkers();

    const workers = client.sock.worker_epoll.g_worker_states[0..4];
    defer for (workers) |*worker| {
        if (worker.epoll_fd >= 0) _ = linux.close(worker.epoll_fd);
        if (worker.queue_eventfd >= 0) _ = linux.close(worker.queue_eventfd);
        worker.event_queue.deinit(std.heap.c_allocator);
        worker.epoll_fd = -1;
        worker.queue_eventfd = -1;
    };
    for (workers) |*worker| {
        const ep = linux.epoll_create1(linux.EPOLL.CLOEXEC);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(ep));
        worker.epoll_fd = @intCast(ep);
        worker.queue_eventfd = try client.createWakeFd();
        var event: linux.epoll_event = .{ .events = linux.EPOLL.IN, .data = .{ .fd = worker.queue_eventfd } };
        const ctl = linux.epoll_ctl(worker.epoll_fd, linux.EPOLL.CTL_ADD, worker.queue_eventfd, &event);
        try testing.expectEqual(linux.E.SUCCESS, linux.errno(ctl));
    }

    const handle = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    defer client.zstack_poller_destroy(handle);
    const poller = client.retainPoller(handle) orelse return error.TestUnexpectedResult;
    defer poller.release();
    const stop = try client.createWakeFd();
    defer _ = linux.close(stop);
    const session: client.EngineLifecycle.PollSession = .{ .shutdown_fd = stop, .worker_count = workers.len };

    var events: [4]types.zlstack_event_t = undefined;
    const idle_start = client.monoNowNs();
    try testing.expectEqual(@as(usize, 0), try client.pollEvents(poller, &events, 50_000, session));
    const idle_elapsed = client.monoNowNs() - idle_start;
    try testing.expect(idle_elapsed >= 45 * std.time.ns_per_ms);
    try testing.expect(idle_elapsed < 180 * std.time.ns_per_ms);

    const Emit = struct {
        pub fn run(result: *?anyerror) void {
            const delay: linux.timespec = .{ .sec = 0, .nsec = 10 * std.time.ns_per_ms };
            _ = linux.nanosleep(&delay, null);
            client.sock.event_queue.enqueueLocalEvent(3, .{ .typ = .send_ready, .conn_id = 11 }) catch |err| {
                result.* = err;
            };
        }
    };
    var emit_error: ?anyerror = null;
    const sender = try std.Thread.spawn(.{}, Emit.run, .{&emit_error});
    const harvest = client.pollEvents(poller, &events, 200_000, session);
    sender.join();
    try testing.expect(emit_error == null);
    try testing.expectEqual(@as(usize, 1), try harvest);
    try testing.expectEqual(@as(u64, 11), events[0].conn_id);

    // worker 0 上的积压不得独占仅一个事件的输出缓冲区。
    poller.next_source.store(0, .monotonic);
    for (0..6) |_| try client.sock.event_queue.enqueueLocalEvent(0, .{ .typ = .send_ready, .conn_id = 100 });
    try client.sock.event_queue.enqueueLocalEvent(1, .{ .typ = .recv_ready, .conn_id = 101 });
    try testing.expectEqual(@as(usize, 1), try client.pollEvents(poller, events[0..1], 0, session));
    try testing.expectEqual(@as(u64, 100), events[0].conn_id);
    try testing.expectEqual(@as(usize, 1), try client.pollEvents(poller, events[0..1], 0, session));
    try testing.expectEqual(@as(u64, 101), events[0].conn_id);

    for (0..40) |_| try client.sock.event_queue.enqueueLocalEvent(0, .{ .typ = .send_ready, .conn_id = 100 });
    var batch: [64]types.zlstack_event_t = undefined;
    try testing.expectEqual(@as(usize, 45), try client.pollEvents(poller, &batch, 0, session));

    runtime.default_runtime.init_state.store(@intFromEnum(runtime.InitState.session_lost), .release);
    try testing.expectError(error.ConnectionResetByPeer, client.pollEvents(poller, &events, 0, session));
}

test "client: destroying a Poller wakes retained waiters and invalidates its token" {
    const testing = std.testing;
    const handle = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    const pinned = client.retainPoller(handle) orelse return error.TestUnexpectedResult;
    defer pinned.release();

    const Destroy = struct {
        pub fn run(token: *anyopaque) void {
            client.zstack_poller_destroy(token);
        }
    };
    const destroyer = std.Thread.spawn(.{}, Destroy.run, .{handle}) catch |err| {
        client.zstack_poller_destroy(handle);
        return err;
    };
    defer destroyer.join();
    var fds = [_]linux.pollfd{.{ .fd = pinned.wake_fd, .events = linux.POLL.IN, .revents = 0 }};
    try testing.expect(try client.waitForPollFds(&fds, client.monoNowNs() + std.time.ns_per_s, false));
    try testing.expect(pinned.cancelled.load(.acquire));
    try testing.expect(client.retainPoller(handle) == null);
    const replacement = client.zstack_poller_create() orelse return error.TestUnexpectedResult;
    defer client.zstack_poller_destroy(replacement);
    try testing.expect(handle != replacement);
}

test "config: daemon-owned setters are not silently accepted" {
    try std.testing.expectEqual(zabi.contract.config.not_supported, client.zstack_set_max_connections(1024));
    try std.testing.expectEqual(zabi.contract.config.not_supported, client.zstack_set_close_timeout(1234));
    try std.testing.expectEqual(@as(c_int, -5), client.zstack_set_numa_node(0));
}

test "config: log level, logger, and poll timeout are SDK-local" {
    const Counter = struct {
        var calls: u32 = 0;
        pub fn cb(_: u32, _: ?[*:0]const u8, user_data: ?*anyopaque) callconv(.c) void {
            const ptr: *u32 = @ptrCast(@alignCast(user_data.?));
            ptr.* += 1;
        }
    };
    var calls: u32 = 0;
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_logger(Counter.cb, &calls));
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_log_level(2));
    try std.testing.expect(calls >= 1);
    try std.testing.expectEqual(@as(c_int, -4), client.zstack_set_log_level(9));
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_set_logger(null, null));

    const old = client.zstack_set_poll_timeout(25);
    _ = old;
    try std.testing.expectEqual(@as(u32, 25), client.zstack_set_poll_timeout(-1));
    _ = client.zstack_set_log_level(2);
}

test "stats: socket stats snapshot reports accept layers and partial writes" {
    var stats: types.zstack_socket_stats_t = undefined;
    try std.testing.expectEqual(@as(c_int, 0), client.zstack_get_socket_stats(&stats));
    try std.testing.expectEqual(@as(u32, @sizeOf(types.zstack_socket_stats_t)), stats.struct_size);
    try std.testing.expectEqual(@as(u32, 1), stats.version);
    _ = stats.tx_partial_writes;
    _ = stats.accept_from_control_ring;
    _ = stats.accept_from_shm_ring;
    _ = stats.accept_from_uds;
    try std.testing.expectEqual(@as(c_int, -4), client.zstack_get_socket_stats(null));
}
