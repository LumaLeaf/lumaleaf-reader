#ifndef RUNNER_WINDOW_OPEN_QUEUE_H_
#define RUNNER_WINDOW_OPEN_QUEUE_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>
#include <vector>

// Per-installation single-instance handoff. The protocol accepts only bounded
// file path lists between processes of the same installation copy; options and
// arbitrary command strings are never forwarded.
namespace window_open_queue {

enum class StartupAction {
  kPrimary,
  kForwarded,
  kFallback,
};

struct PendingRequest {
  std::string id;
  std::vector<std::string> paths;
};

// Applies the single-instance decision for this copy. On kPrimary this
// process owns the local pipe server; on kForwarded the request was accepted
// and the caller should exit; on kFallback the caller opens an independent
// window without starting a second server. `arguments` are the same UTF-8
// arguments passed to the Dart entrypoint.
StartupAction PrepareStartup(const std::vector<std::string>& arguments,
                             std::wstring* detail);

// Creates the fixed channel with only takePendingOpenRequests. Calling it
// acknowledges queued senders after the request batch has been handed to Dart.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger);

}  // namespace window_open_queue

#endif  // RUNNER_WINDOW_OPEN_QUEUE_H_
