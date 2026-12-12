#include "zlstack_envoy_common.h"
#include "zlstack_lease_holder.h"
#include "zlstack_io_handle.h"
#include "zlstack_transport_socket.h"
#include "zlstack_filter.h"

#include <cassert>
#include <iostream>
#include <vector>
#include <string>

using namespace Envoy;
using namespace Envoy::Network;

void testScopedZlstackBuf() {
    std::cout << "[RUN] testScopedZlstackBuf..." << std::endl;
    {
        auto scoped = makeScopedBuf();
        assert(scoped != nullptr);
        assert(scoped->lease_id == 0);
        assert(scoped->ptr == nullptr);
        assert(scoped->len == 0);
    }
    std::cout << "[PASS] testScopedZlstackBuf" << std::endl;
}

void testLeaseHolder() {
    std::cout << "[RUN] testLeaseHolder..." << std::endl;
    ZlstackLeaseHolder holder;
    assert(holder.activeCount() == 0);

    zlstack_buf_t b1{};
    b1.lease_id = 0x1001;
    b1.len = 128;
    holder.track(b1);
    assert(holder.activeCount() == 1);

    zlstack_buf_t b2{};
    b2.lease_id = 0x1002;
    b2.len = 256;
    holder.track(b2);
    assert(holder.activeCount() == 2);

    // b3 with lease_id == 0 should not be tracked
    zlstack_buf_t b3{};
    b3.lease_id = 0;
    holder.track(b3);
    assert(holder.activeCount() == 2);

    // Release all
    size_t released = holder.releaseAll();
    assert(released == 2);
    assert(holder.activeCount() == 0);

    std::cout << "[PASS] testLeaseHolder" << std::endl;
}

void testBufferInstance() {
    std::cout << "[RUN] testBufferInstance..." << std::endl;
    Buffer::OwnedImpl buf;
    assert(buf.length() == 0);

    const std::string msg = "GET /index.html HTTP/1.1\r\nHost: localhost\r\n\r\n";
    buf.add(msg.data(), msg.size());
    assert(buf.length() == msg.size());

    Buffer::RawSlice slice = buf.frontSlice();
    assert(slice.len_ == msg.size());
    assert(std::memcmp(slice.mem_, msg.data(), msg.size()) == 0);

    buf.drain(10);
    assert(buf.length() == msg.size() - 10);
    Buffer::RawSlice remaining = buf.frontSlice();
    assert(remaining.len_ == msg.size() - 10);
    assert(std::memcmp(remaining.mem_, msg.data() + 10, remaining.len_) == 0);

    buf.drain(buf.length());
    assert(buf.length() == 0);

    std::cout << "[PASS] testBufferInstance" << std::endl;
}

void testIoHandleLifecycle() {
    std::cout << "[RUN] testIoHandleLifecycle..." << std::endl;
    {
        ZlstackIoHandle handle(99999, 12);
        assert(handle.connId() == 99999);
        assert(handle.fdDoNotUse() == 12);
        assert(!handle.isClosed());
        handle.close();
        assert(handle.isClosed());
        assert(handle.connId() == 0);
    }
    std::cout << "[PASS] testIoHandleLifecycle" << std::endl;
}

void testTransportSocketAndFilter() {
    std::cout << "[RUN] testTransportSocketAndFilter..." << std::endl;
    auto io_handle = std::make_shared<ZlstackIoHandle>(0, -1); // closed handle
    auto transport = std::make_shared<ZlstackTransportSocket>(io_handle);
    auto stats = std::make_shared<ZlstackFilterStats>();
    ZlstackFilter filter(transport, stats);

    Buffer::OwnedImpl in_buf;
    const std::string req = "PING";
    in_buf.add(req.data(), req.size());

    FilterStatus status = filter.onData(in_buf, false);
    assert(status == FilterStatus::Continue);

    std::cout << "[PASS] testTransportSocketAndFilter" << std::endl;
}

int main() {
    std::cout << "=====================================================" << std::endl;
    std::cout << "  Running Envoy zlstack C++ Network Filter Test Suite" << std::endl;
    std::cout << "=====================================================" << std::endl;

    testScopedZlstackBuf();
    testLeaseHolder();
    testBufferInstance();
    testIoHandleLifecycle();
    testTransportSocketAndFilter();

    std::cout << "=====================================================" << std::endl;
    std::cout << "  ALL 5 ENVOY FILTER TESTS PASSED SUCCESSFULLY!" << std::endl;
    std::cout << "=====================================================" << std::endl;
    return 0;
}
