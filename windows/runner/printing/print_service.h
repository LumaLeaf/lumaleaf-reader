#ifndef RUNNER_PRINTING_PRINT_SERVICE_H_
#define RUNNER_PRINTING_PRINT_SERVICE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>

// Windows printer enumeration and confirmed printable geometry. Page output is
// intentionally not exposed: the SDK cannot yet establish print permissions.
namespace printing {

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger);

}  // namespace printing

#endif  // RUNNER_PRINTING_PRINT_SERVICE_H_
