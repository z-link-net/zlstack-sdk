#pragma once

#include "zlstack_envoy_common.h"
#include <vector>
#include <mutex>

namespace Envoy {
namespace Network {

/// Thread-safe or connection-scoped RAII holder for zero-copy UMEM slice leases.
/// Ensures all lent slices are deterministically returned to zlstackd upon drain or destruction.
class ZlstackLeaseHolder {
public:
    ZlstackLeaseHolder() = default;

    ~ZlstackLeaseHolder() {
        releaseAll();
    }

    // Non-copyable
    ZlstackLeaseHolder(const ZlstackLeaseHolder&) = delete;
    ZlstackLeaseHolder& operator=(const ZlstackLeaseHolder&) = delete;

    // Moveable
    ZlstackLeaseHolder(ZlstackLeaseHolder&& other) noexcept {
        std::lock_guard<std::mutex> lock(other.mutex_);
        leases_ = std::move(other.leases_);
    }

    ZlstackLeaseHolder& operator=(ZlstackLeaseHolder&& other) noexcept {
        if (this != &other) {
            releaseAll();
            std::lock_guard<std::mutex> lock(other.mutex_);
            leases_ = std::move(other.leases_);
        }
        return *this;
    }

    /// Track a new borrowed buffer slice
    void track(zlstack_buf_t buf) {
        if (buf.lease_id != 0) {
            std::lock_guard<std::mutex> lock(mutex_);
            leases_.push_back(buf);
        }
    }

    /// Return all tracked leases back to the HugePage memory pool
    size_t releaseAll() {
        std::lock_guard<std::mutex> lock(mutex_);
        if (leases_.empty()) {
            return 0;
        }

        const size_t count = leases_.size();
        for (auto& buf : leases_) {
            if (buf.lease_id != 0) {
                zstack_buf_release_slice(&buf);
                buf.lease_id = 0;
            }
        }
        leases_.clear();
        return count;
    }

    /// Number of active leases held
    size_t activeCount() const {
        std::lock_guard<std::mutex> lock(mutex_);
        return leases_.size();
    }

private:
    mutable std::mutex mutex_;
    std::vector<zlstack_buf_t> leases_;
};

} // namespace Network
} // namespace Envoy
