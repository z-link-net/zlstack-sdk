#pragma once

#include "zlstack_io_handle.h"
#include <memory>

namespace Envoy {
namespace Network {

class ZlstackTransportSocket {
public:
    explicit ZlstackTransportSocket(std::shared_ptr<ZlstackIoHandle> io_handle)
        : io_handle_(std::move(io_handle)) {}

    virtual ~ZlstackTransportSocket() = default;

    /// Read from zlstack zero-copy memory and append to Envoy's Buffer::Instance
    IoResult doRead(Buffer::Instance& buffer) {
        if (!io_handle_ || io_handle_->isClosed()) {
            return IoResult::createClosed();
        }

        Buffer::RawSlice slice;
        IoResult result = io_handle_->readv(1, &slice);

        if (result.ok() && result.bytes_processed_ > 0) {
            // Append data to Envoy's buffer
            buffer.add(slice.mem_, result.bytes_processed_);
            // After data is consumed into buffer, release the lease back to pool
            io_handle_->drainRxLeases();
        }

        return result;
    }

    /// Read data from Envoy's buffer and transmit via zlstack zero-copy write
    IoResult doWrite(Buffer::Instance& buffer, bool end_stream) {
        if (!io_handle_ || io_handle_->isClosed()) {
            return IoResult::createClosed();
        }

        if (buffer.length() == 0) {
            if (end_stream) {
                io_handle_->close();
            }
            return IoResult::createSuccess(0);
        }

        Buffer::RawSlice slice = buffer.frontSlice();
        if (slice.len_ == 0) {
            return IoResult::createSuccess(0);
        }

        IoResult result = io_handle_->writev(&slice, 1);
        if (result.ok() && result.bytes_processed_ > 0) {
            buffer.drain(result.bytes_processed_);
        }

        if (end_stream && buffer.length() == 0) {
            io_handle_->close();
        }

        return result;
    }

    std::shared_ptr<ZlstackIoHandle> ioHandle() const {
        return io_handle_;
    }

    void closeSocket() {
        if (io_handle_) {
            io_handle_->close();
        }
    }

private:
    std::shared_ptr<ZlstackIoHandle> io_handle_;
};

} // namespace Network
} // namespace Envoy
