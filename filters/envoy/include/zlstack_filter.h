#pragma once

#include "zlstack_transport_socket.h"
#include <string>
#include <atomic>

namespace Envoy {
namespace Network {

struct ZlstackFilterStats {
    std::atomic<uint64_t> rx_bytes{0};
    std::atomic<uint64_t> tx_bytes{0};
    std::atomic<uint64_t> rx_packets{0};
    std::atomic<uint64_t> tx_packets{0};
    std::atomic<uint64_t> errors{0};
};

class ZlstackFilter {
public:
    ZlstackFilter(std::shared_ptr<ZlstackTransportSocket> transport_socket,
                  std::shared_ptr<ZlstackFilterStats> stats = nullptr)
        : transport_socket_(std::move(transport_socket)),
          stats_(stats ? std::move(stats) : std::make_shared<ZlstackFilterStats>()) {}

    virtual ~ZlstackFilter() = default;

    /// Invoked when downstream data is available from Envoy's connection
    FilterStatus onData(Buffer::Instance& data, bool end_stream) {
        if (!transport_socket_) {
            return FilterStatus::StopIteration;
        }

        const size_t len = data.length();
        if (len > 0) {
            IoResult res = transport_socket_->doWrite(data, end_stream);
            if (res.ok()) {
                stats_->tx_bytes.fetch_add(res.bytes_processed_, std::memory_order_relaxed);
                stats_->tx_packets.fetch_add(1, std::memory_order_relaxed);
            } else if (!res.wouldBlock()) {
                stats_->errors.fetch_add(1, std::memory_order_relaxed);
            }
        }

        return FilterStatus::Continue;
    }

    /// Invoked when write event is triggered
    FilterStatus onWrite(Buffer::Instance& data, bool end_stream) {
        return onData(data, end_stream);
    }

    /// Drive inbound read from zlstack directly into the provided buffer
    FilterStatus onNewConnection(Buffer::Instance& buffer) {
        if (!transport_socket_) {
            return FilterStatus::StopIteration;
        }

        IoResult res = transport_socket_->doRead(buffer);
        if (res.ok() && res.bytes_processed_ > 0) {
            stats_->rx_bytes.fetch_add(res.bytes_processed_, std::memory_order_relaxed);
            stats_->rx_packets.fetch_add(1, std::memory_order_relaxed);
        } else if (!res.wouldBlock() && !res.ok()) {
            stats_->errors.fetch_add(1, std::memory_order_relaxed);
        }

        return FilterStatus::Continue;
    }

    std::shared_ptr<ZlstackFilterStats> stats() const {
        return stats_;
    }

private:
    std::shared_ptr<ZlstackTransportSocket> transport_socket_;
    std::shared_ptr<ZlstackFilterStats> stats_;
};

} // namespace Network
} // namespace Envoy
