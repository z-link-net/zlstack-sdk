#include "zlstack_filter.h"
#include <iostream>

namespace Envoy {
namespace Network {

// Implementation of factory or helper methods for ZlstackFilter
std::unique_ptr<ZlstackFilter> createZlstackFilter(
    uint64_t conn_id,
    int event_fd,
    std::shared_ptr<ZlstackFilterStats> stats) {
    auto io_handle = std::make_shared<ZlstackIoHandle>(conn_id, event_fd);
    auto transport_socket = std::make_shared<ZlstackTransportSocket>(std::move(io_handle));
    return std::make_unique<ZlstackFilter>(std::move(transport_socket), std::move(stats));
}

} // namespace Network
} // namespace Envoy
