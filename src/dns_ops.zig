//! zlstack SDK 客户端的 DNS 解析 start/poll/cancel ABI 操作。
//!
//! 从 client.zig 原样迁出；进行中查询计数器在此处作为进程级唯一实例维护。

const std = @import("std");
const zabi = @import("zlstack_abi");
const zlcore = @import("zlcore");
const client = @import("client.zig");

const sock = zlcore.impl.socket;

var active_dns_queries: std.atomic.Value(usize) = .init(0);

/// 用于关闭诊断的进行中 DNS 解析器快照。
pub fn activeQueryCount() usize {
    return active_dns_queries.load(.acquire);
}

/// 调用方需串行化访问，并在销毁引擎前关闭查询。
pub export fn zstack_dns_resolve_start(name: ?[*]const u8, name_len: usize, timeout_ms: u32, out_query: ?*?*anyopaque) callconv(.c) i32 {
    const out = out_query orelse return @intFromEnum(zabi.Error.INVALID);
    out.* = null;
    const ptr = name orelse return @intFromEnum(zabi.Error.INVALID);
    if (name_len == 0 or name_len > 253 or timeout_ms == 0 or timeout_ms > 60000) return @intFromEnum(zabi.Error.INVALID);
    if (!client.g_engine.isInitialized()) return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
    const resolver = std.heap.c_allocator.create(sock.dns_client.Resolver) catch return @intFromEnum(zabi.Error.NO_MEMORY);
    resolver.* = sock.dns_client.Resolver.start(ptr[0..name_len], timeout_ms) catch |err| {
        std.heap.c_allocator.destroy(resolver);
        return switch (err) {
            error.Unsupported, error.NotSupported => @intFromEnum(zabi.Error.NOT_SUPPORTED),
            error.DnsNotConfigured => @intFromEnum(zabi.Error.DNS_NOT_CONFIGURED),
            error.InvalidName, error.InvalidArgument => @intFromEnum(zabi.Error.INVALID),
            error.IpcTimeout, error.TimedOut => @intFromEnum(zabi.Error.TIMED_OUT),
            else => @intFromEnum(zabi.Error.fromZigError(err)),
        };
    };
    _ = active_dns_queries.fetchAdd(1, .monotonic);
    out.* = @ptrCast(resolver);
    return 0;
}

pub export fn zstack_dns_resolve_poll(query: ?*anyopaque, addresses: ?[*][4]u8, capacity: usize, out_count: ?*usize, out_status: ?*u32) callconv(.c) i32 {
    const raw = query orelse return @intFromEnum(zabi.Error.BAD_FD);
    const count = out_count orelse return @intFromEnum(zabi.Error.INVALID);
    const status = out_status orelse return @intFromEnum(zabi.Error.INVALID);
    if (capacity != 0 and addresses == null) return @intFromEnum(zabi.Error.INVALID);
    const resolver: *sock.dns_client.Resolver = @ptrCast(@alignCast(raw));
    if (resolver.query.qtype != .a) return @intFromEnum(zabi.Error.INVALID);
    _ = resolver.poll() catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
    const state = resolver.query.state;
    status.* = switch (state) {
        .active => 0,
        .succeeded => 1,
        .name_not_found => 2,
        .no_data => 3,
        .timed_out => 4,
        .truncated => 5,
        .server_failure => 6,
        .failed => 7,
        .cancelled => 8,
    };
    const result_count = @min(resolver.query.result.count, resolver.query.result.addresses.len);
    count.* = result_count;
    if (capacity < result_count) return @intFromEnum(zabi.Error.BUFFER_TOO_SMALL);
    if (result_count != 0) @memcpy(addresses.?[0..result_count], resolver.query.result.addresses[0..result_count]);
    return 0;
}

pub export fn zstack_dns_resolve_cancel(query: ?*anyopaque) callconv(.c) i32 {
    const raw = query orelse return @intFromEnum(zabi.Error.BAD_FD);
    const resolver: *sock.dns_client.Resolver = @ptrCast(@alignCast(raw));
    resolver.cancel();
    return 0;
}

pub export fn zstack_dns_resolve_aaaa_start(name: ?[*]const u8, name_len: usize, timeout_ms: u32, out_query: ?*?*anyopaque) callconv(.c) i32 {
    const out = out_query orelse return @intFromEnum(zabi.Error.INVALID);
    out.* = null;
    const ptr = name orelse return @intFromEnum(zabi.Error.INVALID);
    if (name_len == 0 or name_len > 253 or timeout_ms == 0 or timeout_ms > 60000) return @intFromEnum(zabi.Error.INVALID);
    if (!client.g_engine.isInitialized()) return @intFromEnum(zabi.Error.BACKEND_UNAVAILABLE);
    const resolver = std.heap.c_allocator.create(sock.dns_client.Resolver) catch return @intFromEnum(zabi.Error.NO_MEMORY);
    resolver.* = sock.dns_client.Resolver.startAaaa(ptr[0..name_len], timeout_ms) catch |err| {
        std.heap.c_allocator.destroy(resolver);
        return switch (err) {
            error.Unsupported, error.NotSupported => @intFromEnum(zabi.Error.NOT_SUPPORTED),
            error.DnsNotConfigured => @intFromEnum(zabi.Error.DNS_NOT_CONFIGURED),
            error.InvalidName, error.InvalidArgument => @intFromEnum(zabi.Error.INVALID),
            error.IpcTimeout, error.TimedOut => @intFromEnum(zabi.Error.TIMED_OUT),
            else => @intFromEnum(zabi.Error.fromZigError(err)),
        };
    };
    _ = active_dns_queries.fetchAdd(1, .monotonic);
    out.* = @ptrCast(resolver);
    return 0;
}

pub export fn zstack_dns_resolve_aaaa_poll(query: ?*anyopaque, addresses: ?[*][16]u8, capacity: usize, out_count: ?*usize, out_status: ?*u32) callconv(.c) i32 {
    const raw = query orelse return @intFromEnum(zabi.Error.BAD_FD);
    const count = out_count orelse return @intFromEnum(zabi.Error.INVALID);
    const status = out_status orelse return @intFromEnum(zabi.Error.INVALID);
    if (capacity != 0 and addresses == null) return @intFromEnum(zabi.Error.INVALID);
    const resolver: *sock.dns_client.Resolver = @ptrCast(@alignCast(raw));
    if (resolver.query.qtype != .aaaa) return @intFromEnum(zabi.Error.INVALID);
    _ = resolver.poll() catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
    const state = resolver.query.state;
    status.* = switch (state) {
        .active => 0,
        .succeeded => 1,
        .name_not_found => 2,
        .no_data => 3,
        .timed_out => 4,
        .truncated => 5,
        .server_failure => 6,
        .failed => 7,
        .cancelled => 8,
    };
    const result_count = @min(resolver.query.result6.count, resolver.query.result6.addresses.len);
    count.* = result_count;
    if (capacity < result_count) return @intFromEnum(zabi.Error.BUFFER_TOO_SMALL);
    if (result_count != 0) @memcpy(addresses.?[0..result_count], resolver.query.result6.addresses[0..result_count]);
    return 0;
}

pub export fn zstack_dns_resolve_close(query: ?*anyopaque) callconv(.c) i32 {
    const raw = query orelse return @intFromEnum(zabi.Error.BAD_FD);
    const resolver: *sock.dns_client.Resolver = @ptrCast(@alignCast(raw));
    resolver.close() catch |err| return @intFromEnum(zabi.Error.fromZigError(err));
    std.heap.c_allocator.destroy(resolver);
    _ = active_dns_queries.fetchSub(1, .monotonic);
    return 0;
}
