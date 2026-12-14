#ifndef RUNNER_PDF_ASSOCIATION_H_
#define RUNNER_PDF_ASSOCIATION_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>

#include <memory>
#include <string>

// The only registration identity the runner ever queries or opens. The
// channel deliberately exposes no paths, commands, or arbitrary URIs.
namespace pdf_association {

extern const char kChannelName[];
extern const wchar_t kProgId[];
extern const wchar_t kRegisteredName[];

enum class Status {
  kCurrent,
  kOther,
  kUnknown,
  kUnregistered,
};

enum class Launch {
  kAppPageRequested,
  kGeneralPageRequested,
  kFailed,
};

// Queries the effective .pdf handler and checks that this copy owns the
// registered ProgID. Only an enum leaves the native layer.
Status QueryCurrentDefault();

// Opens the per-app default page when supported, otherwise the general page.
// At most one fallback is attempted.
Launch OpenDefaultApps();

// Returns the JSON-friendly wire value used by the fixed method channel.
const char* StatusWireValue(Status status);
const char* LaunchWireValue(Launch launch);

// Keeps the channel alive for the lifetime of the Flutter window. The handler
// only accepts the two fixed methods.
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger);

}  // namespace pdf_association

#endif  // RUNNER_PDF_ASSOCIATION_H_
