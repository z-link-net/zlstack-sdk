#pragma once

#include "zlstack_envoy_common.h"
#include "zlstack_lease_holder.h"

namespace Envoy {
namespace Network {

class ZlstackIoHandle {
public:
    ZlstackIoHandle(uint64_t conn_id, int event_fd = -1)
        : conn_id_(conn_id), event_fd_(event_fd), closed_(false) {}

    virtual ~ZlstackIoHandle() {
        close();
    }

    uint64_t connId() const noexcept { return conn_id_; }
    int fdDoNotUse() const noexcept { return event_fd_; }
    bool isClosed() const noexcept { return closed_; }

    virtual IoResult readv(uint64_t max_slices, Buffer::RawSlice* slices) {
        if (closed_ || conn_id_ == 0) {
            return IoResult::createClosed();
        }
        if (max_slices == 0 || slices == nullptr) {
            return IoResult::createSuccess(0);
        }

        zlstack_buf_t buf;
        std::memset(&buf, 0, sizeof(buf));

        const int rc = zstack_recv_zerocopy(conn_id_, &buf);
        if (rc == ZLSTACK_SUCCESS) {
            if (buf.len == 0 && buf.ptr == nullptr) {
                // Connection closed by remote peer (FIN)
                return IoResult::createClosed();
            }

            slices[0].mem_ = buf.ptr;
            slices[0].len_ = buf.len;

            // Track lease for RAII safe return
            lease_holder_.track(buf);
            return IoResult::createSuccess(buf.len);
        } else if (rc == ZLSTACK_ERROR_WOULD_BLOCK) {
            return IoResult::createWouldBlock();
        } else {
            return IoResult::createError(rc);
        }
    }

    virtual IoResult writev(const Buffer::RawSlice* slices, uint64_t num_slices) {
        if (closed_ || conn_id_ == 0) {
            return IoResult::createClosed();
        }
        if (num_slices == 0 || slices == nullptr) {
            return IoResult::createSuccess(0);
        }

        uint64_t total_written = 0;
        for (uint64_t i = 0; i < num_slices; ++i) {
            const auto& slice = slices[i];
            if (slice.mem_ == nullptr || slice.len_ == 0) {
                continue;
            }

            zlstack_buf_t tx_buf;
            std::memset(&tx_buf, 0, sizeof(tx_buf));

            int alloc_rc = zstack_alloc_tx_buf(conn_id_, static_cast<uint32_t>(slice.len_), &tx_buf);
            if (alloc_rc != ZLSTACK_SUCCESS) {
                if (total_written > 0) {
                    return IoResult::createSuccess(total_written);
                }
                if (alloc_rc == ZLSTACK_ERROR_WOULD_BLOCK) {
                    return IoResult::createWouldBlock();
                }
                return IoResult::createError(alloc_rc);
            }

            std::memcpy(tx_buf.ptr, slice.mem_, slice.len_);
            tx_buf.len = static_cast<uint32_t>(slice.len_);

            int send_rc = zstack_send_commit(conn_id_, &tx_buf);
            if (send_rc != ZLSTACK_SUCCESS) {
                zstack_buf_release_slice(&tx_buf);
                if (total_written > 0) {
                    return IoResult::createSuccess(total_written);
                }
                return IoResult::createError(send_rc);
            }

            total_written += slice.len_;
        }

        return IoResult::createSuccess(total_written);
    }

    virtual void close() {
        if (!closed_) {
            lease_holder_.releaseAll();
            if (conn_id_ != 0) {
                zstack_conn_close(conn_id_);
                conn_id_ = 0;
            }
            closed_ = true;
        }
    }

    /// Explicitly return consumed RX slices back to HugePage pool
    size_t drainRxLeases() {
        return lease_holder_.releaseAll();
    }

    size_t activeLeases() const {
        return lease_holder_.activeCount();
    }

private:
    uint64_t conn_id_{0};
    int event_fd_{-1};
    bool closed_{false};
    ZlstackLeaseHolder lease_holder_;
};

} // namespace Network
} // namespace Envoy
