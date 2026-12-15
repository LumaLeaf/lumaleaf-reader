#include "window_open_queue.h"

#include <flutter/standard_method_codec.h>
#include <objbase.h>
#include <sddl.h>
#include <windows.h>

#include <algorithm>
#include <array>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstring>
#include <cwctype>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <utility>
#include <vector>

namespace window_open_queue {
namespace {

constexpr uint32_t kMagic = 0x4E504F57;  // "WOPN" little-endian
constexpr uint32_t kVersion = 1;
constexpr size_t kMaxPaths = 64;
constexpr size_t kMaxPathBytes = 65536;
constexpr size_t kMaxPayloadBytes = 1024 * 1024;
constexpr DWORD kHandoffTimeoutMs = 12000;
constexpr DWORD kAckWaitMs = 60000;
using GuidBytes = std::array<uint8_t, 16>;

struct ParsedRequest {
  GuidBytes id{};
  uint64_t timestamp = 0;
  std::vector<std::string> paths;
};

struct Waiter {
  std::mutex mutex;
  std::condition_variable cv;
  bool delivered = false;
};

struct Pending {
  GuidBytes id{};
  uint64_t timestamp = 0;
  std::vector<std::string> paths;
  std::shared_ptr<Waiter> waiter;
};

std::mutex g_queue_mutex;
std::vector<Pending> g_pending;
HANDLE g_instance_mutex = nullptr;

bool IsAbsolutePath(const std::wstring& path) {
  if (path.size() >= 3 && ::iswalpha(path[0]) && path[1] == L':' &&
      (path[2] == L'\\' || path[2] == L'/')) {
    return true;
  }
  return path.size() >= 2 &&
         (path[0] == L'\\' || path[0] == L'/') &&
         (path[1] == L'\\' || path[1] == L'/');
}

std::wstring ModulePath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    const DWORD length = ::GetModuleFileNameW(
        nullptr, path.data(), static_cast<DWORD>(path.size()));
    if (length == 0) return std::wstring();
    if (length < path.size()) {
      path.resize(length);
      return path;
    }
    if (path.size() >= 32768) return std::wstring();
    path.resize(path.size() * 2);
  }
}

std::wstring Lower(std::wstring text) {
  for (auto& ch : text) ch = static_cast<wchar_t>(::towlower(ch));
  return text;
}

std::wstring ExeDirectory() {
  const std::wstring module = ModulePath();
  if (module.empty()) return std::wstring();
  const auto slash = module.find_last_of(L"\\/");
  if (slash == std::wstring::npos) return std::wstring();
  return Lower(module.substr(0, slash));
}

uint64_t Fnv1a64(const std::wstring& text) {
  uint64_t hash = 1469598103934665603ULL;
  for (const wchar_t ch : text) {
    hash ^= static_cast<uint16_t>(ch);
    hash *= 1099511628211ULL;
  }
  return hash;
}

std::wstring Hex64(uint64_t value) {
  static constexpr wchar_t kDigits[] = L"0123456789abcdef";
  std::wstring result(16, L'0');
  for (int index = 15; index >= 0; --index) {
    result[static_cast<size_t>(index)] = kDigits[value & 0xF];
    value >>= 4;
  }
  return result;
}

std::wstring CurrentUserSidString() {
  HANDLE token = nullptr;
  if (!::OpenProcessToken(::GetCurrentProcess(), TOKEN_QUERY, &token)) {
    return std::wstring();
  }
  DWORD size = 0;
  ::GetTokenInformation(token, TokenUser, nullptr, 0, &size);
  if (size == 0) {
    ::CloseHandle(token);
    return std::wstring();
  }
  std::vector<BYTE> buffer(size);
  if (!::GetTokenInformation(token, TokenUser, buffer.data(), size, &size)) {
    ::CloseHandle(token);
    return std::wstring();
  }
  const auto* user = reinterpret_cast<const TOKEN_USER*>(buffer.data());
  LPWSTR sid_text = nullptr;
  if (!::ConvertSidToStringSidW(user->User.Sid, &sid_text)) {
    ::CloseHandle(token);
    return std::wstring();
  }
  std::wstring result(sid_text);
  ::LocalFree(sid_text);
  ::CloseHandle(token);
  return result;
}

std::wstring InstanceBase() {
  static std::wstring base;
  static std::once_flag once;
  std::call_once(once, []() {
    const std::wstring directory = ExeDirectory();
    if (directory.empty()) return;
    const std::wstring sid = CurrentUserSidString();
    base = L"LumaLeaf.Reader." + Hex64(Fnv1a64(directory)) + L"." +
           Hex64(Fnv1a64(sid));
  });
  return base;
}

std::wstring MutexName() {
  return L"Local\\" + InstanceBase() + L".Instance";
}

std::wstring PipeName() {
  return L"\\\\.\\pipe\\" + InstanceBase() + L".Open";
}

SECURITY_ATTRIBUTES* PipeSecurityAttributes() {
  struct State {
    PSECURITY_DESCRIPTOR descriptor = nullptr;
    SECURITY_ATTRIBUTES attributes{};
  };
  static State state;
  static std::once_flag once;
  std::call_once(once, []() {
    const std::wstring sid = CurrentUserSidString();
    if (!sid.empty()) {
      const std::wstring sddl =
          L"D:P(A;;GA;;;" + sid + L")(A;;GA;;;SY)";
      if (!::ConvertStringSecurityDescriptorToSecurityDescriptorW(
              sddl.c_str(), SDDL_REVISION_1, &state.descriptor, nullptr)) {
        state.descriptor = nullptr;
      }
    }
    state.attributes.nLength = sizeof(SECURITY_ATTRIBUTES);
    state.attributes.lpSecurityDescriptor = state.descriptor;
    state.attributes.bInheritHandle = FALSE;
  });
  return &state.attributes;
}

std::wstring Utf16FromUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int length = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                           text.data(),
                                           static_cast<int>(text.size()),
                                           nullptr, 0);
  if (length <= 0) return std::wstring();
  std::wstring result(static_cast<size_t>(length), L'\0');
  if (::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
                            static_cast<int>(text.size()), result.data(),
                            length) <= 0) {
    return std::wstring();
  }
  return result;
}

std::string Utf8FromUtf16(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int length = ::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                           text.data(),
                                           static_cast<int>(text.size()),
                                           nullptr, 0, nullptr, nullptr);
  if (length <= 0) return std::string();
  std::string result(static_cast<size_t>(length), '\0');
  if (::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                            static_cast<int>(text.size()), result.data(),
                            length, nullptr, nullptr) <= 0) {
    return std::string();
  }
  return result;
}

std::wstring FullPath(const std::wstring& path) {
  std::wstring buffer(32768, L'\0');
  const DWORD length = ::GetFullPathNameW(path.c_str(),
                                          static_cast<DWORD>(buffer.size()),
                                          buffer.data(), nullptr);
  if (length == 0 || length >= buffer.size()) return std::wstring();
  buffer.resize(length);
  return buffer;
}

// Returns false if an argument cannot be represented or would exceed the
// protocol limits, forcing an independent window instead of dropping data.
bool BuildForwardPaths(const std::vector<std::string>& arguments,
                       std::vector<std::string>* paths) {
  paths->clear();
  for (const std::string& argument : arguments) {
    if (argument.empty() || argument.rfind("--", 0) == 0) continue;
    std::wstring wide = Utf16FromUtf8(argument);
    if (wide.empty()) return false;
    if (!IsAbsolutePath(wide)) {
      wide = FullPath(wide);
      if (wide.empty()) return false;
    }
    std::string utf8 = Utf8FromUtf16(wide);
    if (utf8.empty() || utf8.size() > kMaxPathBytes ||
        paths->size() >= kMaxPaths) {
      return false;
    }
    if (utf8.find('\0') != std::string::npos) return false;
    paths->push_back(std::move(utf8));
  }
  return true;
}

void AppendU32(std::vector<uint8_t>* out, uint32_t value) {
  for (int shift = 0; shift < 32; shift += 8) {
    out->push_back(static_cast<uint8_t>((value >> shift) & 0xFF));
  }
}

void AppendU64(std::vector<uint8_t>* out, uint64_t value) {
  for (int shift = 0; shift < 64; shift += 8) {
    out->push_back(static_cast<uint8_t>((value >> shift) & 0xFF));
  }
}

uint32_t ReadU32(const uint8_t* data) {
  return static_cast<uint32_t>(data[0]) |
         (static_cast<uint32_t>(data[1]) << 8) |
         (static_cast<uint32_t>(data[2]) << 16) |
         (static_cast<uint32_t>(data[3]) << 24);
}

uint64_t ReadU64(const uint8_t* data) {
  uint64_t value = 0;
  for (int index = 0; index < 8; ++index) {
    value |= static_cast<uint64_t>(data[index]) << (index * 8);
  }
  return value;
}

std::string HexGuid(const GuidBytes& id) {
  static constexpr char kDigits[] = "0123456789abcdef";
  std::string result;
  result.resize(32);
  for (size_t index = 0; index < id.size(); ++index) {
    result[index * 2] = kDigits[(id[index] >> 4) & 0xF];
    result[index * 2 + 1] = kDigits[id[index] & 0xF];
  }
  return result;
}

bool NewGuid(GuidBytes* id) {
  GUID guid{};
  if (FAILED(::CoCreateGuid(&guid))) {
    ::GetSystemTimeAsFileTime(reinterpret_cast<FILETIME*>(id->data()));
    return false;
  }
  static_assert(sizeof(guid) == 16, "GUID must be 16 bytes");
  std::memcpy(id->data(), &guid, sizeof(guid));
  return true;
}

uint64_t LaunchTimestamp() {
  // Use the client process's creation time, not the time it managed to reach
  // the pipe. Rapid consecutive launches can be scheduled in a different order
  // from their actual creation order, which would otherwise change which tab
  // ends up focused.
  FILETIME creation{};
  FILETIME exit{};
  FILETIME kernel{};
  FILETIME user{};
  if (::GetProcessTimes(::GetCurrentProcess(), &creation, &exit, &kernel,
                        &user)) {
    return (static_cast<uint64_t>(creation.dwHighDateTime) << 32) |
           static_cast<uint64_t>(creation.dwLowDateTime);
  }
  FILETIME now{};
  ::GetSystemTimeAsFileTime(&now);
  return (static_cast<uint64_t>(now.dwHighDateTime) << 32) |
         static_cast<uint64_t>(now.dwLowDateTime);
}

bool BuildRequest(const std::vector<std::string>& paths,
                  const GuidBytes& id,
                  uint64_t timestamp,
                  std::vector<uint8_t>* payload) {
  if (paths.size() > kMaxPaths) return false;
  payload->clear();
  AppendU32(payload, kMagic);
  AppendU32(payload, kVersion);
  payload->insert(payload->end(), id.begin(), id.end());
  AppendU64(payload, timestamp);
  AppendU32(payload, static_cast<uint32_t>(paths.size()));
  for (const auto& path : paths) {
    if (path.size() > kMaxPathBytes) return false;
    AppendU32(payload, static_cast<uint32_t>(path.size()));
    payload->insert(payload->end(), path.begin(), path.end());
  }
  return payload->size() <= kMaxPayloadBytes;
}

bool ParseRequest(const std::vector<uint8_t>& payload, ParsedRequest* request) {
  size_t cursor = 0;
  auto need = [&](size_t count) { return cursor + count <= payload.size(); };
  if (!need(8 + 16 + 8 + 4)) return false;
  if (ReadU32(payload.data()) != kMagic) return false;
  if (ReadU32(payload.data() + 4) != kVersion) return false;
  std::memcpy(request->id.data(), payload.data() + 8, request->id.size());
  cursor = 8 + request->id.size();
  request->timestamp = ReadU64(payload.data() + cursor);
  cursor += 8;
  const uint32_t count = ReadU32(payload.data() + cursor);
  cursor += 4;
  if (count > kMaxPaths) return false;
  request->paths.clear();
  for (uint32_t index = 0; index < count; ++index) {
    if (!need(4)) return false;
    const uint32_t length = ReadU32(payload.data() + cursor);
    cursor += 4;
    if (length > kMaxPathBytes || !need(length)) return false;
    std::string path(reinterpret_cast<const char*>(payload.data() + cursor),
                     length);
    if (path.find('\0') != std::string::npos) return false;
    // Reject invalid UTF-8 before it can reach the Dart channel.
    if (Utf16FromUtf8(path).empty()) return false;
    cursor += length;
    request->paths.push_back(std::move(path));
  }
  return cursor == payload.size();
}

bool ReadAllBlocking(HANDLE pipe, void* buffer, size_t size) {
  auto* cursor = static_cast<uint8_t*>(buffer);
  while (size > 0) {
    DWORD received = 0;
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(size, static_cast<size_t>(0x7FFFFFFF)));
    if (!::ReadFile(pipe, cursor, chunk, &received, nullptr) ||
        received == 0) {
      return false;
    }
    cursor += received;
    size -= received;
  }
  return true;
}

bool WriteAllBlocking(HANDLE pipe, const void* buffer, size_t size) {
  const auto* cursor = static_cast<const uint8_t*>(buffer);
  while (size > 0) {
    DWORD sent = 0;
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(size, static_cast<size_t>(0x7FFFFFFF)));
    if (!::WriteFile(pipe, cursor, chunk, &sent, nullptr) || sent == 0) {
      return false;
    }
    cursor += sent;
    size -= sent;
  }
  return true;
}

bool ReadFrameBlocking(HANDLE pipe, std::vector<uint8_t>* payload) {
  uint8_t header[4];
  if (!ReadAllBlocking(pipe, header, sizeof(header))) return false;
  const uint32_t length = ReadU32(header);
  if (length > kMaxPayloadBytes) return false;
  payload->resize(length);
  if (length > 0 && !ReadAllBlocking(pipe, payload->data(), length)) {
    return false;
  }
  return true;
}

bool SendAckBlocking(HANDLE pipe, const GuidBytes& id, bool accepted) {
  std::vector<uint8_t> payload;
  AppendU32(&payload, kMagic);
  AppendU32(&payload, kVersion);
  payload.insert(payload.end(), id.begin(), id.end());
  AppendU32(&payload, accepted ? 0 : 1);
  std::vector<uint8_t> frame;
  AppendU32(&frame, static_cast<uint32_t>(payload.size()));
  frame.insert(frame.end(), payload.begin(), payload.end());
  return WriteAllBlocking(pipe, frame.data(), frame.size());
}

DWORD RemainingMs(ULONGLONG deadline) {
  const ULONGLONG now = ::GetTickCount64();
  if (now >= deadline) return 0;
  const ULONGLONG remaining = deadline - now;
  return remaining > 0xFFFFFFFFULL ? 0xFFFFFFFF : static_cast<DWORD>(remaining);
}

// Overlapped client I/O so a hung primary cannot block the second process
// forever. The pipe handle is opened with FILE_FLAG_OVERLAPPED.
bool WriteAllOverlapped(HANDLE pipe, const uint8_t* data, size_t size,
                        ULONGLONG deadline) {
  HANDLE event = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (event == nullptr) return false;
  bool ok = true;
  while (size > 0) {
    OVERLAPPED overlapped{};
    overlapped.hEvent = event;
    DWORD transferred = 0;
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(size, static_cast<size_t>(0x7FFFFFFF)));
    const BOOL result =
        ::WriteFile(pipe, data, chunk, &transferred, &overlapped);
    if (!result) {
      if (::GetLastError() != ERROR_IO_PENDING) {
        ok = false;
        break;
      }
      const DWORD wait = RemainingMs(deadline);
      if (wait == 0 ||
          ::WaitForSingleObject(event, wait) != WAIT_OBJECT_0) {
        ::CancelIoEx(pipe, &overlapped);
        ok = false;
        break;
      }
      if (!::GetOverlappedResult(pipe, &overlapped, &transferred, FALSE)) {
        ok = false;
        break;
      }
    }
    if (transferred == 0) {
      ok = false;
      break;
    }
    data += transferred;
    size -= transferred;
  }
  ::CloseHandle(event);
  return ok;
}

bool ReadAllOverlapped(HANDLE pipe, uint8_t* data, size_t size,
                       ULONGLONG deadline) {
  HANDLE event = ::CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (event == nullptr) return false;
  bool ok = true;
  while (size > 0) {
    OVERLAPPED overlapped{};
    overlapped.hEvent = event;
    DWORD transferred = 0;
    const DWORD chunk = static_cast<DWORD>(
        std::min<size_t>(size, static_cast<size_t>(0x7FFFFFFF)));
    const BOOL result =
        ::ReadFile(pipe, data, chunk, &transferred, &overlapped);
    if (!result) {
      if (::GetLastError() != ERROR_IO_PENDING) {
        ok = false;
        break;
      }
      const DWORD wait = RemainingMs(deadline);
      if (wait == 0 ||
          ::WaitForSingleObject(event, wait) != WAIT_OBJECT_0) {
        ::CancelIoEx(pipe, &overlapped);
        ok = false;
        break;
      }
      if (!::GetOverlappedResult(pipe, &overlapped, &transferred, FALSE)) {
        ok = false;
        break;
      }
    }
    if (transferred == 0) {
      ok = false;
      break;
    }
    data += transferred;
    size -= transferred;
  }
  ::CloseHandle(event);
  return ok;
}

bool SendRequest(const std::vector<std::string>& paths) {
  GuidBytes id{};
  if (!NewGuid(&id)) return false;
  std::vector<uint8_t> payload;
  if (!BuildRequest(paths, id, LaunchTimestamp(), &payload)) return false;
  std::vector<uint8_t> frame;
  AppendU32(&frame, static_cast<uint32_t>(payload.size()));
  frame.insert(frame.end(), payload.begin(), payload.end());

  const ULONGLONG deadline = ::GetTickCount64() + kHandoffTimeoutMs;
  const std::wstring name = PipeName();
  HANDLE pipe = INVALID_HANDLE_VALUE;
  while (::GetTickCount64() < deadline) {
    pipe = ::CreateFileW(name.c_str(), GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                         OPEN_EXISTING, FILE_FLAG_OVERLAPPED, nullptr);
    if (pipe != INVALID_HANDLE_VALUE) break;
    if (::GetLastError() == ERROR_PIPE_BUSY) {
      ::WaitNamedPipeW(name.c_str(), 250);
    } else {
      ::Sleep(100);
    }
  }
  if (pipe == INVALID_HANDLE_VALUE) return false;

  bool accepted = false;
  if (WriteAllOverlapped(pipe, frame.data(), frame.size(), deadline)) {
    uint8_t ack_header[4];
    if (ReadAllOverlapped(pipe, ack_header, sizeof(ack_header), deadline)) {
      const uint32_t ack_length = ReadU32(ack_header);
      if (ack_length >= 28 && ack_length <= 64) {
        std::vector<uint8_t> ack(ack_length);
        if (ReadAllOverlapped(pipe, ack.data(), ack.size(), deadline) &&
            ReadU32(ack.data()) == kMagic &&
            ReadU32(ack.data() + 4) == kVersion &&
            std::memcmp(ack.data() + 8, id.data(), id.size()) == 0 &&
            ReadU32(ack.data() + 8 + id.size()) == 0) {
          accepted = true;
        }
      }
    }
  }
  ::CloseHandle(pipe);
  return accepted;
}

void HandleClient(HANDLE pipe) {
  std::vector<uint8_t> payload;
  if (!ReadFrameBlocking(pipe, &payload)) {
    ::CloseHandle(pipe);
    return;
  }
  ParsedRequest request;
  if (!ParseRequest(payload, &request)) {
    GuidBytes empty{};
    SendAckBlocking(pipe, empty, false);
    ::CloseHandle(pipe);
    return;
  }
  auto waiter = std::make_shared<Waiter>();
  {
    std::lock_guard<std::mutex> lock(g_queue_mutex);
    Pending pending;
    pending.id = request.id;
    pending.timestamp = request.timestamp;
    pending.paths = request.paths;
    pending.waiter = waiter;
    g_pending.push_back(std::move(pending));
  }
  bool delivered = false;
  {
    std::unique_lock<std::mutex> lock(waiter->mutex);
    delivered = waiter->cv.wait_for(
        lock, std::chrono::milliseconds(kAckWaitMs),
        [&]() { return waiter->delivered; });
  }
  if (!delivered) {
    std::lock_guard<std::mutex> lock(g_queue_mutex);
    g_pending.erase(
        std::remove_if(g_pending.begin(), g_pending.end(),
                       [&](const Pending& pending) {
                         return pending.waiter == waiter;
                       }),
        g_pending.end());
  }
  SendAckBlocking(pipe, request.id, delivered);
  ::CloseHandle(pipe);
}

void ServerLoop() {
  const std::wstring name = PipeName();
  SECURITY_ATTRIBUTES* security = PipeSecurityAttributes();
  for (;;) {
    HANDLE pipe = ::CreateNamedPipeW(
        name.c_str(), PIPE_ACCESS_DUPLEX,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
        PIPE_UNLIMITED_INSTANCES, 65536, 65536, 0, security);
    if (pipe == INVALID_HANDLE_VALUE) {
      ::Sleep(250);
      continue;
    }
    const BOOL connected =
        ::ConnectNamedPipe(pipe, nullptr)
            ? TRUE
            : (::GetLastError() == ERROR_PIPE_CONNECTED);
    if (!connected) {
      ::CloseHandle(pipe);
      continue;
    }
    std::thread(HandleClient, pipe).detach();
  }
}

void StartServer() {
  static std::once_flag once;
  std::call_once(once, []() { std::thread(ServerLoop).detach(); });
}

}  // namespace

StartupAction PrepareStartup(const std::vector<std::string>& arguments,
                             std::wstring* detail) {
  const std::wstring base = InstanceBase();
  if (base.empty()) {
    if (detail != nullptr) *detail = L"instance identity unavailable";
    return StartupAction::kFallback;
  }
  bool has_switch = false;
  for (const auto& argument : arguments) {
    if (argument.rfind("--", 0) == 0) {
      has_switch = true;
      break;
    }
  }
  const std::wstring mutex_name = MutexName();
  ::SetLastError(0);
  HANDLE mutex = ::CreateMutexW(nullptr, FALSE, mutex_name.c_str());
  const DWORD created_error = ::GetLastError();
  if (mutex == nullptr) {
    if (detail != nullptr) *detail = L"instance mutex unavailable";
    return StartupAction::kFallback;
  }
  if (created_error != ERROR_ALREADY_EXISTS) {
    g_instance_mutex = mutex;
    StartServer();
    return StartupAction::kPrimary;
  }
  ::CloseHandle(mutex);

  if (!has_switch) {
    std::vector<std::string> paths;
    if (BuildForwardPaths(arguments, &paths) && SendRequest(paths)) {
      return StartupAction::kForwarded;
    }
    if (detail != nullptr) *detail = L"primary did not accept the handoff";
  } else if (detail != nullptr) {
    *detail = L"launch options are not forwarded";
  }

  // The previous primary may have exited between the mutex check and the
  // handoff. Try once to become the primary; otherwise this launch becomes an
  // independent fallback window.
  ::SetLastError(0);
  HANDLE retry = ::CreateMutexW(nullptr, FALSE, mutex_name.c_str());
  if (retry != nullptr && ::GetLastError() != ERROR_ALREADY_EXISTS) {
    g_instance_mutex = retry;
    StartServer();
    return StartupAction::kPrimary;
  }
  if (retry != nullptr) ::CloseHandle(retry);
  return StartupAction::kFallback;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "lumaleaf/window_open_queue",
          &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() != "takePendingOpenRequests") {
          result->NotImplemented();
          return;
        }
        std::vector<PendingRequest> requests;
        std::vector<std::shared_ptr<Waiter>> waiters;
        {
          std::lock_guard<std::mutex> lock(g_queue_mutex);
          std::stable_sort(
              g_pending.begin(), g_pending.end(),
              [](const Pending& left, const Pending& right) {
                return left.timestamp < right.timestamp;
              });
          requests.reserve(g_pending.size());
          waiters.reserve(g_pending.size());
          for (const Pending& pending : g_pending) {
            PendingRequest request;
            request.id = HexGuid(pending.id);
            request.paths = pending.paths;
            requests.push_back(std::move(request));
            {
              std::lock_guard<std::mutex> waiter_lock(pending.waiter->mutex);
              pending.waiter->delivered = true;
            }
            waiters.push_back(pending.waiter);
          }
          g_pending.clear();
        }
        for (const auto& waiter : waiters) waiter->cv.notify_all();

        flutter::EncodableList list;
        for (const PendingRequest& request : requests) {
          flutter::EncodableMap item;
          item[flutter::EncodableValue("id")] =
              flutter::EncodableValue(request.id);
          flutter::EncodableList paths;
          for (const auto& path : request.paths) {
            paths.emplace_back(flutter::EncodableValue(path));
          }
          item[flutter::EncodableValue("paths")] =
              flutter::EncodableValue(std::move(paths));
          list.emplace_back(flutter::EncodableValue(std::move(item)));
        }
        result->Success(flutter::EncodableValue(std::move(list)));
      });
  return channel;
}

}  // namespace window_open_queue
