//! zlstack SDK 客户端的 UDP ABI 操作。
//!
//! 从 client.zig 原样迁出。

const zabi = @import("zlstack_abi");
const zlcore = @import("zlcore");

const sock = zlcore.impl.socket;

pub export fn zstack_udp_bind(port: u16, out_handle: ?*u64) callconv(.c) i32 {
    const out = out_handle orelse return @intFromEnum(zabi.Error.INVALID);
    if (port == 0) return @intFromEnum(zabi.Error.INVALID);
    const handle = sock.udpOpen(port) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    out.* = handle;
    return 0;
}

pub export fn zstack_udp_close(handle: u64) callconv(.c) i32 {
    if (handle == 0) return @intFromEnum(zabi.Error.BAD_FD);
    sock.udpClose(handle) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    return 0;
}

pub export fn zstack_udp_sendto(handle: u64, dst_ip: u32, dst_port: u16, data: ?[*]const u8, len: usize) callconv(.c) i32 {
    if (handle == 0 or dst_port == 0) return @intFromEnum(zabi.Error.INVALID);
    const ptr = data orelse return @intFromEnum(zabi.Error.INVALID);
    if (len == 0) return 0;
    _ = sock.udpSendTo(handle, dst_ip, dst_port, ptr[0..len]) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    sock.flushPendingTxNotify();
    return 0;
}

pub export fn zstack_udp_recvfrom(handle: u64, buf: ?[*]u8, max_len: usize, out_len: ?*usize, out_src_ip: ?*u32, out_src_port: ?*u16) callconv(.c) i32 {
    if (handle == 0) return @intFromEnum(zabi.Error.BAD_FD);
    const ptr = buf orelse return @intFromEnum(zabi.Error.INVALID);
    const o_len = out_len orelse return @intFromEnum(zabi.Error.INVALID);
    const res = sock.udpRecv(handle, ptr[0..max_len]) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    o_len.* = res.n;
    if (out_src_ip) |sip| sip.* = res.remote_ip;
    if (out_src_port) |sport| sport.* = res.remote_port;
    return 0;
}

pub export fn zstack_udp_sendto6(handle: u64, dst_ip6: ?[*]const u8, dst_port: u16, data: ?[*]const u8, len: usize) callconv(.c) i32 {
    if (handle == 0 or dst_port == 0) return @intFromEnum(zabi.Error.INVALID);
    const ip_ptr = dst_ip6 orelse return @intFromEnum(zabi.Error.INVALID);
    const ptr = data orelse return @intFromEnum(zabi.Error.INVALID);
    if (len == 0) return 0;
    var ip6_bytes: [16]u8 = undefined;
    @memcpy(&ip6_bytes, ip_ptr[0..16]);
    _ = sock.udpSendTo6(handle, ip6_bytes, dst_port, ptr[0..len]) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    sock.flushPendingTxNotify();
    return 0;
}

pub export fn zstack_udp_recvfrom6(handle: u64, buf: ?[*]u8, max_len: usize, out_len: ?*usize, out_src_ip6: ?[*]u8, out_src_port: ?*u16) callconv(.c) i32 {
    if (handle == 0) return @intFromEnum(zabi.Error.BAD_FD);
    const ptr = buf orelse return @intFromEnum(zabi.Error.INVALID);
    const o_len = out_len orelse return @intFromEnum(zabi.Error.INVALID);
    const res = sock.udpRecv6(handle, ptr[0..max_len]) catch |err| {
        return @intFromEnum(zabi.Error.fromZigError(err));
    };
    o_len.* = res.n;
    if (out_src_ip6) |sip6| @memcpy(sip6[0..16], &res.remote_ip6);
    if (out_src_port) |sport| sport.* = res.remote_port;
    return 0;
}
