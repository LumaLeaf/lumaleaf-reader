#include "pdf_association.h"

#include <flutter/standard_method_codec.h>
#include <shobjidl.h>
#include <windows.h>

#include <algorithm>
#include <cstdlib>
#include <cwchar>
#include <string>
#include <utility>

namespace pdf_association {
namespace {

constexpr wchar_t kCommandPath[] =
    L"Software\\Classes\\LumaLeaf.Reader.PDF\\shell\\open\\command";

std::wstring ModulePath() {
  std::wstring path(MAX_PATH, L'\0');
  for (;;) {
    const DWORD length =
        ::GetModuleFileNameW(nullptr, path.data(),
                            static_cast<DWORD>(path.size()));
    if (length == 0) {
      return std::wstring();
    }
    if (length < path.size()) {
      path.resize(length);
      return path;
    }
    if (path.size() >= 32768) {
      return std::wstring();
    }
    path.resize(path.size() * 2);
  }
}

std::wstring Trim(std::wstring text) {
  const auto first = text.find_first_not_of(L" \t\r\n");
  if (first == std::wstring::npos) {
    return std::wstring();
  }
  const auto last = text.find_last_not_of(L" \t\r\n");
  return text.substr(first, last - first + 1);
}

// Reads the executable from a shell command such as
// "C:\Program Files\LumaLeaf Reader\lumaleaf_reader.exe" "%1".
std::wstring ExecutableFromCommand(const std::wstring& command) {
  const std::wstring trimmed = Trim(command);
  if (trimmed.empty()) {
    return std::wstring();
  }
  if (trimmed.front() == L'"') {
    const auto end = trimmed.find(L'"', 1);
    if (end == std::wstring::npos) {
      return std::wstring();
    }
    return trimmed.substr(1, end - 1);
  }
  const auto end = trimmed.find_first_of(L" \t");
  return end == std::wstring::npos ? trimmed : trimmed.substr(0, end);
}

bool SamePath(const std::wstring& left, const std::wstring& right) {
  if (left.empty() || right.empty()) {
    return false;
  }
  wchar_t left_full[32768];
  wchar_t right_full[32768];
  const DWORD left_length =
      ::GetFullPathNameW(left.c_str(), 32768, left_full, nullptr);
  const DWORD right_length =
      ::GetFullPathNameW(right.c_str(), 32768, right_full, nullptr);
  if (left_length == 0 || left_length >= 32768 || right_length == 0 ||
      right_length >= 32768) {
    return false;
  }
  return ::CompareStringOrdinal(left_full, -1, right_full, -1, TRUE) ==
         CSTR_EQUAL;
}

std::wstring ReadString(HKEY root, const wchar_t* subkey,
                        const wchar_t* value_name) {
  DWORD bytes = 0;
  if (::RegGetValueW(root, subkey, value_name,
                     RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr, nullptr,
                     &bytes) != ERROR_SUCCESS ||
      bytes < sizeof(wchar_t)) {
    return std::wstring();
  }
  std::wstring value(bytes / sizeof(wchar_t), L'\0');
  if (::RegGetValueW(root, subkey, value_name,
                     RRF_RT_REG_SZ | RRF_SUBKEY_WOW6464KEY, nullptr,
                     value.data(), &bytes) != ERROR_SUCCESS) {
    return std::wstring();
  }
  const auto end = value.find(L'\0');
  if (end != std::wstring::npos) {
    value.resize(end);
  }
  return value;
}

bool ThisCopyOwnsRegisteredCommand(const std::wstring& exe) {
  const std::wstring command =
      ReadString(HKEY_CURRENT_USER, kCommandPath, nullptr);
  if (command.empty()) {
    return false;
  }
  const std::wstring registered = ExecutableFromCommand(command);
  return SamePath(registered, exe);
}

int WindowsBuild() {
  const std::wstring build = ReadString(
      HKEY_LOCAL_MACHINE,
      L"SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion",
      L"CurrentBuildNumber");
  if (build.empty()) {
    return 0;
  }
  return _wtoi(build.c_str());
}

bool OpenSettingsUri(const wchar_t* uri) {
  const HINSTANCE result =
      ::ShellExecuteW(nullptr, L"open", uri, nullptr, nullptr, SW_SHOWNORMAL);
  return reinterpret_cast<INT_PTR>(result) > 32;
}

}  // namespace

const char kChannelName[] = "lumaleaf/windows_pdf_association";

// Keep the wire value in sync with the installer template.
const wchar_t kProgId[] = L"LumaLeaf.Reader.PDF";
const wchar_t kRegisteredName[] = L"LumaLeaf Reader";

const char* StatusWireValue(Status status) {
  switch (status) {
    case Status::kCurrent:
      return "current";
    case Status::kOther:
      return "other";
    case Status::kUnknown:
      return "unknown";
    case Status::kUnregistered:
      return "unregistered";
  }
  return "unknown";
}

const char* LaunchWireValue(Launch launch) {
  switch (launch) {
    case Launch::kAppPageRequested:
      return "appPageRequested";
    case Launch::kGeneralPageRequested:
      return "generalPageRequested";
    case Launch::kFailed:
      return "failed";
  }
  return "failed";
}

Status QueryCurrentDefault() {
  const std::wstring exe = ModulePath();
  if (exe.empty()) {
    return Status::kUnknown;
  }
  // A copy that does not own the registered command must never claim the
  // default simply because another installation registered the same ProgID.
  if (!ThisCopyOwnsRegisteredCommand(exe)) {
    return Status::kUnregistered;
  }

  IApplicationAssociationRegistration* registration = nullptr;
  const HRESULT created = ::CoCreateInstance(
      CLSID_ApplicationAssociationRegistration, nullptr, CLSCTX_INPROC_SERVER,
      IID_PPV_ARGS(&registration));
  if (FAILED(created) || registration == nullptr) {
    return Status::kUnknown;
  }
  LPWSTR current = nullptr;
  const HRESULT queried = registration->QueryCurrentDefault(
      L".pdf", AT_FILEEXTENSION, AL_EFFECTIVE, &current);
  registration->Release();
  if (FAILED(queried)) {
    if (current != nullptr) {
      ::CoTaskMemFree(current);
    }
    return Status::kUnknown;
  }
  if (current == nullptr || current[0] == L'\0') {
    if (current != nullptr) {
      ::CoTaskMemFree(current);
    }
    return Status::kOther;
  }
  const bool ours = _wcsicmp(current, kProgId) == 0;
  ::CoTaskMemFree(current);
  return ours ? Status::kCurrent : Status::kOther;
}

Launch OpenDefaultApps() {
  // Windows 11 builds from 22000 can accept the per-app deep link. Older
  // systems get the general page directly, never a guessed application path.
  if (WindowsBuild() >= 22000) {
    if (OpenSettingsUri(
            L"ms-settings:defaultapps?registeredAppUser=LumaLeaf%20Reader")) {
      return Launch::kAppPageRequested;
    }
  }
  if (OpenSettingsUri(L"ms-settings:defaultapps")) {
    return Launch::kGeneralPageRequested;
  }
  return Launch::kFailed;
}

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, kChannelName, &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "queryPdfAssociation") {
          result->Success(flutter::EncodableValue(
              StatusWireValue(QueryCurrentDefault())));
          return;
        }
        if (call.method_name() == "openDefaultApps") {
          result->Success(
              flutter::EncodableValue(LaunchWireValue(OpenDefaultApps())));
          return;
        }
        result->NotImplemented();
      });
  return channel;
}

}  // namespace pdf_association
