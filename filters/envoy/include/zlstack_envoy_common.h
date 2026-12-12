#pragma once

#include <cstdint>
#include <cstddef>
#include <memory>
#include <vector>
#include <string>
#include <cstring>
#include <system_error>

#ifdef __cplusplus
extern "C" {
#endif

#include <zlstack.h>

#ifdef __cplusplus
}
#endif

namespace Envoy {
namespace Network {

// ----------------------------------------------------------------------------
// RAII Smart Pointer for zlstack_buf_t Zero-Copy Leases
// ----------------------------------------------------------------------------

struct ZlstackBufDeleter {
    void operator()(zlstack_buf_t* buf) const noexcept {
        if (buf != nullptr) {
            if (buf->lease_id != 0) {
                zstack_buf_release_slice(buf);
                buf->lease_id = 0;
            }
            delete buf;
        }
    }
};

using ScopedZlstackBuf = std::unique_ptr<zlstack_buf_t, ZlstackBufDeleter>;

inline ScopedZlstackBuf makeScopedBuf() {
    auto b = new zlstack_buf_t();
    std::memset(b, 0, sizeof(zlstack_buf_t));
    return ScopedZlstackBuf(b);
}

// ----------------------------------------------------------------------------
// Minimal Envoy Abstractions for Standalone & In-Tree Compatibility
// ----------------------------------------------------------------------------

#ifndef ENVOY_CORE_TYPES_DEFINED
#define ENVOY_CORE_TYPES_DEFINED

namespace Buffer {

struct RawSlice {
    void* mem_{nullptr};
    size_t len_{0};
};

class Instance {
public:
    virtual ~Instance() = default;
    virtual size_t length() const = 0;
    virtual void add(const void* data, size_t size) = 0;
    virtual void drain(size_t size) = 0;
    virtual RawSlice frontSlice() const = 0;
};

class OwnedImpl : public Instance {
public:
    OwnedImpl() = default;
    OwnedImpl(const void* data, size_t size) {
        add(data, size);
    }

    size_t length() const override {
        return storage_.size();
    }

    void add(const void* data, size_t size) override {
        if (data && size > 0) {
            const auto* ptr = static_cast<const uint8_t*>(data);
            storage_.insert(storage_.end(), ptr, ptr + size);
        }
    }

    void drain(size_t size) override {
        if (size >= storage_.size()) {
            storage_.clear();
        } else {
            storage_.erase(storage_.begin(), storage_.begin() + size);
        }
    }

    RawSlice frontSlice() const override {
        RawSlice slice;
        if (!storage_.empty()) {
            slice.mem_ = const_cast<uint8_t*>(storage_.data());
            slice.len_ = storage_.size();
        }
        return slice;
    }

private:
    std::vector<uint8_t> storage_;
};

} // namespace Buffer

enum class FilterStatus {
    Continue,
    StopIteration,
};

enum class PostIoAction {
    KeepOpen,
    Close,
};

struct IoResult {
    enum class Action {
        Success,
        WouldBlock,
        Closed,
        Error,
    };

    Action action_{Action::Success};
    uint64_t bytes_processed_{0};
    int err_{0};

    static IoResult createSuccess(uint64_t bytes) {
        IoResult r;
        r.action_ = Action::Success;
        r.bytes_processed_ = bytes;
        return r;
    }

    static IoResult createWouldBlock() {
        IoResult r;
        r.action_ = Action::WouldBlock;
        return r;
    }

    static IoResult createClosed() {
        IoResult r;
        r.action_ = Action::Closed;
        return r;
    }

    static IoResult createError(int err) {
        IoResult r;
        r.action_ = Action::Error;
        r.err_ = err;
        return r;
    }

    bool ok() const { return action_ == Action::Success; }
    bool wouldBlock() const { return action_ == Action::WouldBlock; }
};

#endif // ENVOY_CORE_TYPES_DEFINED

} // namespace Network
} // namespace Envoy
