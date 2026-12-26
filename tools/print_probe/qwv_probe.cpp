// ABI 3 contract checks for the print probe (dynamically loaded DLL only).
//
// The probe never links the Quirewise SDK: it resolves the public C ABI with
// LoadLibraryW/GetProcAddress after the scalar qwv_abi_version() gate, passes
// only full-gate ABI 3 structures, and frees every owned object through the
// ABI 3 release entry (qwv_raster_free / qwv_operation_release / qwv_close).
#include "qwv_probe.h"

#include "qwv_abi3.h"

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

#include <bcrypt.h>

#include <cmath>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <filesystem>
#include <fstream>
#include <limits>
#include <string>
#include <vector>

namespace probe {
namespace {

struct Checker {
  int checks = 0;
  int failures = 0;

  void Check(bool condition, const std::string& label) {
    ++checks;
    if (!condition) {
      ++failures;
      std::fprintf(stderr, "qwv_check_failed: %s\n", label.c_str());
    }
  }
};

struct QwvApi {
  HMODULE module = nullptr;
  std::wstring requested_path;
  std::wstring loaded_path;
  uint64_t file_size = 0;
  std::string sha256;
  int abi_version = 0;
  std::string library_version;
  unsigned capabilities = 0;

  qwv_abi_version_fn abi_version_fn = nullptr;
  qwv_version_string_fn version_string_fn = nullptr;
  qwv_abi_check_fn abi_check_fn = nullptr;
  qwv_status_name_fn status_name_fn = nullptr;
  qwv_capabilities_fn capabilities_fn = nullptr;
  qwv_open_document_fn open_document_fn = nullptr;
  qwv_close_fn close_fn = nullptr;
  qwv_page_count_fn page_count_fn = nullptr;
  qwv_page_geometry_fn page_geometry_fn = nullptr;
  qwv_security_info_fn security_info_fn = nullptr;
  qwv_unlock_fn unlock_fn = nullptr;
  qwv_view_preferences_fn view_preferences_fn = nullptr;
  qwv_raster_fn raster_fn = nullptr;
  qwv_raster_free_fn raster_free_fn = nullptr;
  qwv_operation_open_fn operation_open_fn = nullptr;
  qwv_operation_cancel_fn operation_cancel_fn = nullptr;
  qwv_operation_state_fn operation_state_fn = nullptr;
  qwv_operation_release_fn operation_release_fn = nullptr;

  int required_exports = 0;
  int missing_exports = 0;
  int removed_exports_present = 0;
};

template <typename T>
void InitGate(T* value) {
  std::memset(value, 0, sizeof(*value));
  value->struct_size = sizeof(*value);
  value->abi_version = QWV_ABI_VERSION;
  value->reserved = 0;
}

void InitRequest(QwvRasterRequest* request) {
  InitGate(request);
  request->purpose = QWV_RASTER_PURPOSE_VIEW;
  request->flags = 0;
  request->scale = 1.0;
  request->max_pixels = 1u << 26;
  request->has_region = 0;
  request->reserved2 = 0;
  request->operation_id = 0;
}

void InitReport(QwvRasterReport* report) {
  InitGate(report);
  report->reserved2 = 0;
  report->reserved3 = 0;
}

std::string WideToUtf8(const std::wstring& text) {
  if (text.empty()) return {};
  const int length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
      nullptr, 0, nullptr, nullptr);
  if (length <= 0) return {};
  std::string result(static_cast<size_t>(length), '\0');
  ::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                        static_cast<int>(text.size()), result.data(), length,
                        nullptr, nullptr);
  return result;
}

std::string Sha256File(const std::wstring& path, uint64_t* size_out) {
  std::error_code ec;
  const auto file_size = std::filesystem::file_size(path, ec);
  if (ec) return {};
  *size_out = static_cast<uint64_t>(file_size);
  std::ifstream stream(std::filesystem::path(path), std::ios::binary);
  if (!stream) return {};
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  BCRYPT_HASH_HANDLE hash = nullptr;
  if (::BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr,
                                    0) < 0) {
    return {};
  }
  if (::BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) < 0) {
    ::BCryptCloseAlgorithmProvider(algorithm, 0);
    return {};
  }
  std::vector<unsigned char> buffer(64 * 1024);
  bool ok = true;
  while (stream) {
    stream.read(reinterpret_cast<char*>(buffer.data()),
                static_cast<std::streamsize>(buffer.size()));
    const std::streamsize got = stream.gcount();
    if (got > 0 && ::BCryptHashData(hash, buffer.data(),
                                    static_cast<ULONG>(got), 0) < 0) {
      ok = false;
      break;
    }
  }
  if (stream.bad()) ok = false;
  unsigned char digest[32];
  if (ok && ::BCryptFinishHash(hash, digest, sizeof(digest), 0) < 0) ok = false;
  ::BCryptDestroyHash(hash);
  ::BCryptCloseAlgorithmProvider(algorithm, 0);
  if (!ok) return {};
  static const char kHex[] = "0123456789abcdef";
  std::string hex;
  hex.reserve(64);
  for (unsigned char byte : digest) {
    hex.push_back(kHex[byte >> 4]);
    hex.push_back(kHex[byte & 0x0f]);
  }
  return hex;
}

template <typename T>
bool Resolve(HMODULE module, const char* symbol, T* out) {
  const FARPROC found = ::GetProcAddress(module, symbol);
  if (found == nullptr) return false;
  *out = reinterpret_cast<T>(found);
  return true;
}

bool InitApi(const std::wstring& dll_path, QwvApi* api, std::string* error) {
  std::error_code ec;
  std::filesystem::path resolved =
      std::filesystem::weakly_canonical(std::filesystem::path(dll_path), ec);
  if (ec) resolved = std::filesystem::absolute(std::filesystem::path(dll_path), ec);
  if (ec || !std::filesystem::is_regular_file(resolved, ec)) {
    *error = "DLL not found: " + WideToUtf8(dll_path);
    return false;
  }
  api->requested_path = resolved.wstring();
  api->sha256 = Sha256File(api->requested_path, &api->file_size);
  if (api->sha256.empty()) {
    *error = "cannot read/SHA-256 the DLL: " + WideToUtf8(api->requested_path);
    return false;
  }
  api->module = ::LoadLibraryW(api->requested_path.c_str());
  if (api->module == nullptr) {
    *error = "LoadLibraryW failed (" + std::to_string(::GetLastError()) +
             ") for " + WideToUtf8(api->requested_path);
    return false;
  }
  wchar_t module_path[32768];
  const DWORD module_length =
      ::GetModuleFileNameW(api->module, module_path, 32768);
  if (module_length == 0 || module_length >= 32768) {
    *error = "GetModuleFileNameW failed for the loaded module";
    return false;
  }
  api->loaded_path.assign(module_path, module_length);
  if (_wcsicmp(api->loaded_path.c_str(), api->requested_path.c_str()) != 0) {
    *error = "loaded module path does not match the requested DLL";
    return false;
  }

  // Scalar-only version gate. Nothing else is resolved until it passes.
  if (!Resolve(api->module, "qwv_abi_version", &api->abi_version_fn)) {
    *error = "qwv_abi_version is not exported; refusing this library";
    return false;
  }
  api->abi_version = api->abi_version_fn();
  if (api->abi_version != QWV_ABI_VERSION) {
    *error = "ABI mismatch: qwv_abi_version()=" +
             std::to_string(api->abi_version) + ", required " +
             std::to_string(QWV_ABI_VERSION);
    return false;
  }
  if (!Resolve(api->module, "qwv_abi_check", &api->abi_check_fn) ||
      api->abi_check_fn(QWV_ABI_VERSION) != QWV_STATUS_OK) {
    *error = "qwv_abi_check(3) failed";
    return false;
  }
  if (!Resolve(api->module, "qwv_version_string", &api->version_string_fn) ||
      !Resolve(api->module, "qwv_status_name", &api->status_name_fn) ||
      !Resolve(api->module, "qwv_capabilities", &api->capabilities_fn)) {
    *error = "required scalar ABI 3 exports are missing";
    return false;
  }
  const char* version = api->version_string_fn();
  if (version == nullptr || *version == '\0') {
    *error = "qwv_version_string() returned empty";
    return false;
  }
  api->library_version = version;
  api->capabilities = api->capabilities_fn();

  // Everything below is resolved only after the gate above accepted ABI 3.
  struct Required {
    const char* symbol;
    void* slot;
  };
  Required required[] = {
      {"qwv_abi_version", &api->abi_version_fn},
      {"qwv_abi_check", &api->abi_check_fn},
      {"qwv_version_string", &api->version_string_fn},
      {"qwv_status_name", &api->status_name_fn},
      {"qwv_capabilities", &api->capabilities_fn},
      {"qwv_open_document", &api->open_document_fn},
      {"qwv_close", &api->close_fn},
      {"qwv_page_count", &api->page_count_fn},
      {"qwv_page_geometry", &api->page_geometry_fn},
      {"qwv_security_info", &api->security_info_fn},
      {"qwv_unlock", &api->unlock_fn},
      {"qwv_view_preferences", &api->view_preferences_fn},
      {"qwv_raster", &api->raster_fn},
      {"qwv_raster_free", &api->raster_free_fn},
      {"qwv_operation_open", &api->operation_open_fn},
      {"qwv_operation_cancel", &api->operation_cancel_fn},
      {"qwv_operation_state", &api->operation_state_fn},
      {"qwv_operation_release", &api->operation_release_fn},
  };
  auto resolve_generic = [&api](const char* symbol, void* slot) {
    const FARPROC found = ::GetProcAddress(api->module, symbol);
    if (found == nullptr) return false;
    std::memcpy(slot, &found, sizeof(found));
    return true;
  };
  for (const Required& entry : required) {
    ++api->required_exports;
    if (!resolve_generic(entry.symbol, entry.slot)) {
      ++api->missing_exports;
      *error = std::string("missing ABI 3 export: ") + entry.symbol;
      return false;
    }
  }

  // Removed ABI 2 entries must not be exported by an ABI 3 library.
  static const char* const kRemovedAbi2[] = {
      "qwv_open_file",
      "qwv_open_file_with_repair",
      "qwv_page_info",
      "qwv_page_info_ex",
      "qwv_page_text",
      "qwv_page_text_free",
      "qwv_raster_page",
      "qwv_raster_page_for_purpose",
      "qwv_raster_page_ex",
      "qwv_raster_page_report",
      "qwv_raster_page_cancellable",
      "qwv_raster_purpose_mask",
      "qwv_raster_abi_version",
      "qwv_raster_diagnostic_coverage",
      "qwv_free_pixels",
      "qwv_raster_report_free",
      "qwv_cancel_capabilities",
  };
  for (const char* symbol : kRemovedAbi2) {
    if (::GetProcAddress(api->module, symbol) != nullptr) {
      ++api->removed_exports_present;
    }
  }

  if ((api->capabilities & QWV_CAPABILITIES_ABI3) != QWV_CAPABILITIES_ABI3) {
    *error = "ABI 3 capability mask is incomplete";
    return false;
  }
  if (api->removed_exports_present != 0) {
    *error = "removed ABI 2 symbols are still exported";
    return false;
  }
  return true;
}

std::string StatusText(const QwvApi& api, int status) {
  const char* name = api.status_name_fn ? api.status_name_fn(status) : "unknown";
  return std::to_string(status) + " (" + (name ? name : "unknown") + ")";
}

struct RasterResult {
  int status = 0;
  QwvRasterReport report{};
};

RasterResult Raster(const QwvApi& api, void* doc, size_t page, int purpose,
                    double scale, size_t max_pixels, uint64_t operation_id) {
  QwvRasterRequest request;
  InitRequest(&request);
  request.purpose = purpose;
  request.scale = scale;
  request.max_pixels = max_pixels;
  request.operation_id = operation_id;
  RasterResult result;
  InitReport(&result.report);
  result.status = api.raster_fn(doc, page, &request, &result.report);
  return result;
}

bool OpaqueRgba(const QwvRasterReport& report) {
  if (report.width <= 0 || report.height <= 0 || report.pixels == nullptr) {
    return false;
  }
  const size_t pixel_count =
      static_cast<size_t>(report.width) * static_cast<size_t>(report.height);
  const size_t expected = pixel_count * 4u;
  if (report.bytes != expected) return false;
  size_t opaque = 0;
  uint64_t hash = 1469598103934665603ULL;
  for (size_t i = 0; i < report.bytes; ++i) {
    hash ^= report.pixels[i];
    hash *= 1099511628211ULL;
  }
  for (size_t i = 3; i < report.bytes; i += 4) {
    if (report.pixels[i] == 255) ++opaque;
  }
  return opaque == pixel_count && hash != 0;
}

void CheckReportCleared(const QwvRasterReport& report, Checker* check,
                        const std::string& label) {
  check->Check(report.pixels == nullptr && report.bytes == 0 &&
                   report.width == 0 && report.height == 0,
               label + ": failure leaves no pixels or size");
  check->Check(report.struct_size == sizeof(QwvRasterReport) &&
                   report.abi_version == QWV_ABI_VERSION &&
                   report.reserved == 0,
               label + ": report gate preserved after failure");
}

std::wstring FixturePath(const std::wstring& fixtures_dir,
                         const wchar_t* name) {
  return (std::filesystem::path(fixtures_dir) / name).wstring();
}

bool OpenFixture(const QwvApi& api, const std::wstring& fixtures_dir,
                 const wchar_t* name, const char* password, void** out_doc,
                 Checker* check) {
  *out_doc = nullptr;
  const std::wstring path = FixturePath(fixtures_dir, name);
  std::error_code ec;
  if (!std::filesystem::is_regular_file(std::filesystem::path(path), ec)) {
    check->Check(false, "missing fixture: " + WideToUtf8(path));
    return false;
  }
  const std::string utf8 = WideToUtf8(path);
  QwvOpenOptions options;
  InitGate(&options);
  options.password = password;
  options.repair_level = 0;
  options.flags = 0;
  options.fonts = nullptr;
  void* doc = nullptr;
  const int status = api.open_document_fn(utf8.c_str(), &options, &doc);
  check->Check(status == QWV_STATUS_OK && doc != nullptr,
               std::string("qwv_open_document(") + WideToUtf8(name) +
                   ") opens with repair_level 0");
  if (status != QWV_STATUS_OK || doc == nullptr) return false;
  *out_doc = doc;
  return true;
}

bool ReadSecurity(const QwvApi& api, void* doc, QwvSecurityInfo* info) {
  InitGate(info);
  return api.security_info_fn(doc, info) == QWV_STATUS_OK;
}

// ---------------------------------------------------------------------------
// Structure gates: old ABI 2 sizes, wrong version and non-zero reserved must
// be rejected before any payload is read or written.

struct Abi2RasterRequest {
  size_t struct_size;
  double scale;
  size_t max_pixels;
  int allow_truncated;
  int purpose;
  int has_region;
  double region_x;
  double region_y;
  double region_width;
  double region_height;
  unsigned long long operation_id;
};

struct Abi2RasterReport {
  size_t struct_size;
  unsigned char* pixels;
  int width;
  int height;
  size_t bytes;
  size_t ops_applied;
  size_t ops_skipped;
  int truncated;
  uint32_t coverage;
  size_t annotations_missing_appearance;
  size_t widgets_missing_appearance;
  int needs_appearances;
};

static_assert(sizeof(Abi2RasterRequest) == 80, "ABI 2 request shape");
static_assert(sizeof(Abi2RasterReport) == 80, "ABI 2 report shape");

void CheckStructGates(const QwvApi& api, Checker* check) {
  const char* kMissingPath = "Z:/lumaleaf-print-probe-missing.pdf";

  // QwvOpenOptions: size, version, reserved, flags, repair_level.
  {
    QwvOpenOptions options;
    InitGate(&options);
    options.struct_size = sizeof(options) - 8;
    void* doc = reinterpret_cast<void*>(0x1);
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_STRUCT_SIZE &&
                     doc == nullptr,
                 "OpenOptions wrong struct_size rejected before path/payload");
    InitGate(&options);
    options.abi_version = 2;
    doc = reinterpret_cast<void*>(0x1);
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_ABI_MISMATCH &&
                     doc == nullptr,
                 "OpenOptions abi_version 2 rejected");
    InitGate(&options);
    options.reserved = 1;
    doc = reinterpret_cast<void*>(0x1);
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     doc == nullptr,
                 "OpenOptions non-zero reserved rejected");
    InitGate(&options);
    options.flags = 1;
    doc = nullptr;
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     doc == nullptr,
                 "OpenOptions non-zero flags rejected");
    InitGate(&options);
    options.repair_level = 4;
    doc = nullptr;
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     doc == nullptr,
                 "OpenOptions repair_level 4 rejected");
    InitGate(&options);
    options.repair_level = -1;
    doc = nullptr;
    check->Check(api.open_document_fn(kMissingPath, &options, &doc) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     doc == nullptr,
                 "OpenOptions repair_level -1 rejected");
  }

  // QwvPageInfo gate with a NULL document: gate failures precede doc checks.
  {
    QwvPageInfo page;
    InitGate(&page);
    page.index = 0xDEADBEEFULL;
    page.width = 123.0;
    page.struct_size = sizeof(page) - 8;
    check->Check(api.page_geometry_fn(nullptr, 0, &page) ==
                     QWV_STATUS_ERR_STRUCT_SIZE &&
                     page.index == 0xDEADBEEFULL && page.width == 123.0,
                 "PageInfo old/wrong size rejected with payload untouched");
    InitGate(&page);
    page.index = 0xDEADBEEFULL;
    page.width = 123.0;
    page.abi_version = 2;
    check->Check(api.page_geometry_fn(nullptr, 0, &page) ==
                     QWV_STATUS_ERR_ABI_MISMATCH &&
                     page.index == 0xDEADBEEFULL && page.width == 123.0,
                 "PageInfo abi_version 2 rejected with payload untouched");
    InitGate(&page);
    page.index = 0xDEADBEEFULL;
    page.width = 123.0;
    page.reserved = 1;
    check->Check(api.page_geometry_fn(nullptr, 0, &page) ==
                     QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     page.index == 0xDEADBEEFULL && page.width == 123.0,
                 "PageInfo non-zero reserved rejected with payload untouched");
    InitGate(&page);
    check->Check(api.page_geometry_fn(nullptr, 0, &page) ==
                     QWV_STATUS_ERR_INVALID_ARGUMENT,
                 "PageInfo valid gate + NULL document rejected");
  }

  // QwvRasterRequest gate with a valid report and a NULL document.
  {
    Abi2RasterRequest old_request;
    std::memset(&old_request, 0x5A, sizeof(old_request));
    old_request.struct_size = sizeof(old_request);
    QwvRasterReport report;
    InitReport(&report);
    report.pixels = reinterpret_cast<unsigned char*>(0x1);
    report.width = 0x33333333;
    check->Check(api.raster_fn(nullptr, 0,
                               reinterpret_cast<const QwvRasterRequest*>(
                                   &old_request),
                               &report) == QWV_STATUS_ERR_STRUCT_SIZE,
                 "ABI 2 80-byte request rejected by struct_size gate");
    check->Check(report.pixels == nullptr && report.width == 0 &&
                     report.struct_size == sizeof(report) &&
                     report.abi_version == QWV_ABI_VERSION,
                 "report gate preserved and payload cleared after request gate");

    auto request_reject = [&](const QwvRasterRequest& request, int expected,
                              const char* label) {
      QwvRasterReport fresh;
      InitReport(&fresh);
      const int status = api.raster_fn(nullptr, 0, &request, &fresh);
      check->Check(status == expected && fresh.pixels == nullptr &&
                       fresh.width == 0 && fresh.height == 0 &&
                       fresh.struct_size == sizeof(fresh) &&
                       fresh.abi_version == QWV_ABI_VERSION,
                   label);
    };
    QwvRasterRequest request;
    InitRequest(&request);
    request.abi_version = 2;
    request_reject(request, QWV_STATUS_ERR_ABI_MISMATCH,
                   "RasterRequest abi_version 2 rejected");
    InitRequest(&request);
    request.reserved = 1;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest non-zero reserved rejected");
    InitRequest(&request);
    request.reserved2 = 1;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest non-zero reserved2 rejected");
    InitRequest(&request);
    request.purpose = 2;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest legacy purpose 2 rejected");
    InitRequest(&request);
    request.purpose = -1;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest purpose -1 rejected");
    InitRequest(&request);
    request.scale = 0.0;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest zero scale rejected");
    InitRequest(&request);
    request.scale = -1.0;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest negative scale rejected");
    InitRequest(&request);
    request.scale = std::numeric_limits<double>::quiet_NaN();
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest NaN scale rejected");
    InitRequest(&request);
    request.flags = 2;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest unknown flag rejected");
    InitRequest(&request);
    request.has_region = 2;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest invalid has_region rejected");
    InitRequest(&request);
    request.has_region = 0;
    request.region_x = 1.0;
    request_reject(request, QWV_STATUS_ERR_INVALID_ARGUMENT,
                   "RasterRequest region without has_region rejected");

    InitRequest(&request);
    QwvRasterReport report_valid;
    InitReport(&report_valid);
    report_valid.width = 0x33333333;
    check->Check(api.raster_fn(nullptr, 0, &request, &report_valid) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     report_valid.pixels == nullptr &&
                     report_valid.width == 0 &&
                     report_valid.struct_size == sizeof(report_valid) &&
                     report_valid.abi_version == QWV_ABI_VERSION,
                 "valid request + NULL document rejected after gate");
  }

  // QwvRasterReport gate.
  {
    QwvRasterRequest request;
    InitRequest(&request);
    Abi2RasterReport old_report;
    std::memset(&old_report, 0x33, sizeof(old_report));
    old_report.struct_size = sizeof(old_report);
    check->Check(api.raster_fn(nullptr, 0, &request,
                               reinterpret_cast<QwvRasterReport*>(
                                   &old_report)) == QWV_STATUS_ERR_STRUCT_SIZE &&
                     old_report.width == 0x33333333 &&
                     old_report.pixels == reinterpret_cast<unsigned char*>(
                                              0x3333333333333333ULL),
                 "ABI 2 80-byte report rejected with payload untouched");
    QwvRasterReport report;
    InitReport(&report);
    report.width = 0x33333333;
    report.abi_version = 2;
    check->Check(api.raster_fn(nullptr, 0, &request, &report) ==
                         QWV_STATUS_ERR_ABI_MISMATCH &&
                     report.width == 0x33333333,
                 "report abi_version 2 rejected with payload untouched");
    InitReport(&report);
    report.width = 0x33333333;
    report.reserved = 1;
    check->Check(api.raster_fn(nullptr, 0, &request, &report) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     report.width == 0x33333333,
                 "report non-zero reserved rejected with payload untouched");
  }

  // QwvSecurityInfo gate.
  {
    QwvSecurityInfo info;
    InitGate(&info);
    info.encryption = 0x5A5A5A5A;
    info.struct_size = sizeof(info) - 8;
    check->Check(api.security_info_fn(nullptr, &info) ==
                         QWV_STATUS_ERR_STRUCT_SIZE &&
                     info.encryption == 0x5A5A5A5A,
                 "SecurityInfo old/wrong size rejected with payload untouched");
    InitGate(&info);
    info.encryption = 0x5A5A5A5A;
    info.abi_version = 2;
    check->Check(api.security_info_fn(nullptr, &info) ==
                         QWV_STATUS_ERR_ABI_MISMATCH &&
                     info.encryption == 0x5A5A5A5A,
                 "SecurityInfo abi_version 2 rejected with payload untouched");
    InitGate(&info);
    info.encryption = 0x5A5A5A5A;
    info.reserved = 1;
    check->Check(api.security_info_fn(nullptr, &info) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     info.encryption == 0x5A5A5A5A,
                 "SecurityInfo non-zero reserved rejected with payload untouched");
  }

  // QwvViewPreferences gate.
  {
    QwvViewPreferences prefs;
    InitGate(&prefs);
    prefs.hide_toolbar = 0x5A5A5A5A;
    prefs.struct_size = sizeof(prefs) - 8;
    check->Check(api.view_preferences_fn(nullptr, &prefs) ==
                         QWV_STATUS_ERR_STRUCT_SIZE &&
                     prefs.hide_toolbar == 0x5A5A5A5A,
                 "ViewPreferences old/wrong size rejected with payload untouched");
    InitGate(&prefs);
    prefs.hide_toolbar = 0x5A5A5A5A;
    prefs.abi_version = 2;
    check->Check(api.view_preferences_fn(nullptr, &prefs) ==
                         QWV_STATUS_ERR_ABI_MISMATCH &&
                     prefs.hide_toolbar == 0x5A5A5A5A,
                 "ViewPreferences abi_version 2 rejected with payload untouched");
    InitGate(&prefs);
    prefs.hide_toolbar = 0x5A5A5A5A;
    prefs.reserved = 1;
    check->Check(api.view_preferences_fn(nullptr, &prefs) ==
                         QWV_STATUS_ERR_INVALID_ARGUMENT &&
                     prefs.hide_toolbar == 0x5A5A5A5A,
                 "ViewPreferences non-zero reserved rejected with payload untouched");
  }
}

// ---------------------------------------------------------------------------
// Normal (print allowed) document: open, geometry, VIEW/PRINT raster with
// explicit and default requests, report ownership and raster release.

void CheckDocumentAndRaster(const QwvApi& api,
                            const std::wstring& fixtures_dir, Checker* check) {
  void* doc = nullptr;
  if (!OpenFixture(api, fixtures_dir, L"permissions-print-allowed.pdf", "user",
                   &doc, check)) {
    return;
  }
  QwvSecurityInfo security;
  check->Check(ReadSecurity(api, doc, &security) &&
                   security.encryption == QWV_ENCRYPTION_ENCRYPTED &&
                   security.lock_state == QWV_LOCK_UNLOCKED &&
                   security.print_permission == QWV_PRINT_ALLOWED &&
                   security.session == QWV_SESSION_USER,
               "allowed user security: encrypted/unlocked/ALLOWED/USER");
  size_t pages = 0;
  check->Check(api.page_count_fn(doc, &pages) == QWV_STATUS_OK && pages == 1,
               "allowed document has one page");
  QwvPageInfo page;
  InitGate(&page);
  const int geometry_status = api.page_geometry_fn(doc, 0, &page);
  check->Check(geometry_status == QWV_STATUS_OK && page.index == 0 &&
                   page.media_x0 == 0.0 && page.media_y0 == 0.0 &&
                   page.media_x1 == 200.0 && page.media_y1 == 300.0 &&
                   page.crop_x0 == 0.0 && page.crop_y0 == 0.0 &&
                   page.crop_x1 == 200.0 && page.crop_y1 == 300.0 &&
                   page.has_crop_box == 0 && page.rotation == 0 &&
                   page.width == 200.0 && page.height == 300.0 &&
                   page.user_unit == 1.0,
               "page geometry: 200x300 pt, no crop box, rotation 0, user_unit 1");
  check->Check(page.struct_size == sizeof(QwvPageInfo) &&
                   page.abi_version == QWV_ABI_VERSION && page.reserved == 0,
               "page geometry preserves the output gate");

  RasterResult view = Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0,
                             1u << 26, 0);
  check->Check(view.status == QWV_STATUS_OK &&
                   view.report.purpose == QWV_RASTER_PURPOSE_VIEW &&
                   view.report.width == 200 && view.report.height == 300 &&
                   view.report.bytes == 240000 && view.report.flags == 0 &&
                   view.report.ops_skipped == 0 && OpaqueRgba(view.report),
               "VIEW raster: status 0, 200x300, 240000 bytes, full opaque RGBA");
  api.raster_free_fn(&view.report);
  check->Check(view.report.pixels == nullptr && view.report.bytes == 0 &&
                   view.report.width == 0 && view.report.height == 0 &&
                   view.report.struct_size == sizeof(QwvRasterReport) &&
                   view.report.abi_version == QWV_ABI_VERSION &&
                   view.report.reserved == 0,
               "qwv_raster_free releases pixels and preserves the report gate");

  QwvRasterReport default_report;
  InitReport(&default_report);
  const int default_status = api.raster_fn(doc, 0, nullptr, &default_report);
  check->Check(default_status == QWV_STATUS_OK &&
                   default_report.purpose == QWV_RASTER_PURPOSE_VIEW &&
                   default_report.width == 200 && default_report.height == 300 &&
                   default_report.bytes == 240000 &&
                   OpaqueRgba(default_report),
               "NULL request uses ABI 3 defaults (VIEW, scale 1.0)");
  api.raster_free_fn(&default_report);

  RasterResult print = Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0,
                              1u << 26, 0);
  check->Check(print.status == QWV_STATUS_OK &&
                   print.report.purpose == QWV_RASTER_PURPOSE_PRINT &&
                   print.report.width == 200 && print.report.height == 300 &&
                   print.report.bytes == 240000 && print.report.flags == 0 &&
                   print.report.ops_skipped == 0 && OpaqueRgba(print.report),
               "PRINT raster on print-allowed document: status 0, full RGBA");
  api.raster_free_fn(&print.report);

  api.close_fn(doc);
}

// ---------------------------------------------------------------------------
// Print permissions: locked, wrong password, denied, owner override, reduced
// quality and /PrintScaling /None. PRINT must fail closed with security;
// VIEW stays available where the document is unlocked.

void CheckPermissions(const QwvApi& api, const std::wstring& fixtures_dir,
                      Checker* check) {
  const wchar_t* denied_name = L"permissions-print-denied.pdf";

  // Locked document: queries and rasterization are denied.
  {
    void* doc = nullptr;
    if (OpenFixture(api, fixtures_dir, denied_name, nullptr, &doc, check)) {
      QwvSecurityInfo security;
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.encryption == QWV_ENCRYPTION_ENCRYPTED &&
                       security.lock_state == QWV_LOCK_LOCKED &&
                       security.print_permission == QWV_PRINT_UNKNOWN &&
                       security.session == QWV_SESSION_NONE,
                   "locked document: UNKNOWN print permission and NONE session");
      QwvPageInfo page;
      InitGate(&page);
      check->Check(api.page_geometry_fn(doc, 0, &page) ==
                       QWV_STATUS_ERR_SECURITY,
                   "locked document geometry fails with security");
      RasterResult locked =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0, 1u << 26, 0);
      check->Check(locked.status == QWV_STATUS_ERR_SECURITY,
                   "locked document VIEW raster fails with security");
      CheckReportCleared(locked.report, check, "locked VIEW");
      api.raster_free_fn(&locked.report);

      check->Check(api.unlock_fn(doc, "wrong") == QWV_STATUS_ERR_SECURITY,
                   "wrong password rejected");
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.lock_state == QWV_LOCK_WRONG_PASSWORD &&
                       security.print_permission == QWV_PRINT_UNKNOWN &&
                       security.session == QWV_SESSION_NONE,
                   "wrong password leaves print permission UNKNOWN");
      check->Check(api.unlock_fn(doc, "user") == QWV_STATUS_OK,
                   "user unlock succeeds after a wrong password");
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.lock_state == QWV_LOCK_UNLOCKED &&
                       security.print_permission == QWV_PRINT_DENIED &&
                       security.session == QWV_SESSION_USER,
                   "denied user: unlocked, print DENIED, USER session");

      RasterResult user_view =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0, 1u << 26, 0);
      check->Check(user_view.status == QWV_STATUS_OK &&
                       user_view.report.purpose == QWV_RASTER_PURPOSE_VIEW &&
                       OpaqueRgba(user_view.report),
                   "VIEW is allowed when print is denied");
      api.raster_free_fn(&user_view.report);

      RasterResult user_print =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, 0);
      check->Check(user_print.status == QWV_STATUS_ERR_SECURITY,
                   "PRINT denied for user (security)");
      CheckReportCleared(user_print.report, check, "denied PRINT");
      api.raster_free_fn(&user_print.report);
      api.close_fn(doc);
    }
  }

  // Owner password grants printing.
  {
    void* doc = nullptr;
    if (OpenFixture(api, fixtures_dir, denied_name, "owner", &doc, check)) {
      QwvSecurityInfo security;
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.print_permission == QWV_PRINT_ALLOWED &&
                       security.session == QWV_SESSION_OWNER,
                   "owner session: print ALLOWED");
      RasterResult owner_print =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, 0);
      check->Check(owner_print.status == QWV_STATUS_OK &&
                       owner_print.report.purpose ==
                           QWV_RASTER_PURPOSE_PRINT &&
                       OpaqueRgba(owner_print.report),
                   "PRINT allowed for owner");
      api.raster_free_fn(&owner_print.report);
      api.close_fn(doc);
    }
  }

  // Wrong user password followed by the owner password still unlocks.
  {
    void* doc = nullptr;
    if (OpenFixture(api, fixtures_dir, denied_name, nullptr, &doc, check)) {
      QwvSecurityInfo security;
      check->Check(api.unlock_fn(doc, "wrong") == QWV_STATUS_ERR_SECURITY,
                   "owner-after-wrong: wrong password rejected");
      check->Check(api.unlock_fn(doc, "owner") == QWV_STATUS_OK &&
                       ReadSecurity(api, doc, &security) &&
                       security.print_permission == QWV_PRINT_ALLOWED &&
                       security.session == QWV_SESSION_OWNER,
                   "owner unlock after wrong password: print ALLOWED");
      RasterResult owner_print =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, 0);
      check->Check(owner_print.status == QWV_STATUS_OK,
                   "PRINT allowed after owner unlock");
      api.raster_free_fn(&owner_print.report);
      api.close_fn(doc);
    }
  }

  // Reduced quality still allows PRINT at the shared-library layer; the 150
  // dpi reduced-quality ceiling is a binding/UI policy, not a DLL refusal.
  {
    void* doc = nullptr;
    if (OpenFixture(api, fixtures_dir, L"permissions-print-reduced.pdf", "user",
                    &doc, check)) {
      QwvSecurityInfo security;
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.print_permission ==
                           QWV_PRINT_REDUCED_QUALITY &&
                       security.session == QWV_SESSION_USER,
                   "reduced-quality user: print REDUCED_QUALITY");
      RasterResult reduced_print =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, 0);
      check->Check(reduced_print.status == QWV_STATUS_OK &&
                       reduced_print.report.purpose ==
                           QWV_RASTER_PURPOSE_PRINT &&
                       OpaqueRgba(reduced_print.report),
                   "PRINT allowed at reduced quality");
      api.raster_free_fn(&reduced_print.report);
      RasterResult reduced_view =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0, 1u << 26, 0);
      check->Check(reduced_view.status == QWV_STATUS_OK &&
                       OpaqueRgba(reduced_view.report),
                   "VIEW allowed on reduced-quality document");
      api.raster_free_fn(&reduced_view.report);
      api.close_fn(doc);
    }
  }

  // /PrintScaling /None is a viewer preference and never grants print access.
  {
    void* doc = nullptr;
    if (OpenFixture(api, fixtures_dir,
                    L"permissions-print-denied-scaling-none.pdf", "user", &doc,
                    check)) {
      QwvSecurityInfo security;
      check->Check(ReadSecurity(api, doc, &security) &&
                       security.print_permission == QWV_PRINT_DENIED,
                   "scaling-none document: print DENIED");
      QwvViewPreferences prefs;
      InitGate(&prefs);
      check->Check(api.view_preferences_fn(doc, &prefs) == QWV_STATUS_OK &&
                       prefs.print_scaling_none == 1,
                   "view preferences report /PrintScaling /None");
      RasterResult scaling_view =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0, 1u << 26, 0);
      check->Check(scaling_view.status == QWV_STATUS_OK &&
                       OpaqueRgba(scaling_view.report),
                   "VIEW allowed on scaling-none document");
      api.raster_free_fn(&scaling_view.report);
      RasterResult scaling_print =
          Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, 0);
      check->Check(scaling_print.status == QWV_STATUS_ERR_SECURITY,
                   "PrintScaling preference does not grant PRINT");
      CheckReportCleared(scaling_print.report, check, "scaling-none PRINT");
      api.raster_free_fn(&scaling_print.report);
      api.close_fn(doc);
    }
  }
}

// ---------------------------------------------------------------------------
// Operation cancellation: pre-start cancel (idempotent, release, unknown ids,
// handle reuse), pre-cancel priority over denied PRINT, and the completed
// operation lifecycle (late cancel).

void CheckCancellation(const QwvApi& api,
                       const std::wstring& fixtures_dir, Checker* check) {
  {
    void* doc = nullptr;
    if (!OpenFixture(api, fixtures_dir, L"permissions-print-denied.pdf", "user",
                     &doc, check)) {
      api.close_fn(doc);
      return;
    }
    uint64_t operation = 0;
    check->Check(api.operation_open_fn(&operation) == QWV_STATUS_OK &&
                     operation != 0,
                 "qwv_operation_open returns a non-zero id");
    check->Check(api.operation_cancel_fn(operation) == QWV_CANCEL_ACCEPTED,
                 "pre-start cancel accepted");
    check->Check(api.operation_cancel_fn(operation) ==
                     QWV_CANCEL_ALREADY_REQUESTED,
                 "repeat cancel is idempotent");
    int state = -1;
    int operation_status = -1;
    check->Check(api.operation_state_fn(operation, &state, &operation_status) ==
                         QWV_STATUS_OK &&
                     state == QWV_OPERATION_CANCELLED,
                 "pre-cancelled operation state is CANCELLED");
    RasterResult cancelled =
        Raster(api, doc, 0, QWV_RASTER_PURPOSE_PRINT, 1.0, 1u << 26, operation);
    check->Check(cancelled.status == QWV_STATUS_ERR_CANCELLED,
                 "pre-cancel outranks otherwise-denied PRINT permission");
    CheckReportCleared(cancelled.report, check, "pre-cancelled PRINT");
    api.raster_free_fn(&cancelled.report);
    check->Check(api.operation_release_fn(operation) == QWV_RELEASE_DONE,
                 "operation release returns DONE");
    check->Check(api.operation_release_fn(operation) == QWV_RELEASE_UNKNOWN,
                 "double operation release returns UNKNOWN");
    state = -1;
    operation_status = -1;
    check->Check(api.operation_state_fn(operation, &state, &operation_status) ==
                     QWV_RELEASE_UNKNOWN,
                 "released operation state is UNKNOWN");
    check->Check(api.operation_cancel_fn(0xFFFFFFFFFFFFFFFEULL) ==
                     QWV_CANCEL_UNKNOWN_OP,
                 "cancelling an unknown operation returns UNKNOWN_OP");
    QwvPageInfo page;
    InitGate(&page);
    check->Check(api.page_geometry_fn(doc, 0, &page) == QWV_STATUS_OK,
                 "document handle remains usable after cancellation");
    api.close_fn(doc);
  }

  {
    void* doc = nullptr;
    if (!OpenFixture(api, fixtures_dir, L"permissions-print-allowed.pdf", "user",
                     &doc, check)) {
      api.close_fn(doc);
      return;
    }
    uint64_t operation = 0;
    check->Check(api.operation_open_fn(&operation) == QWV_STATUS_OK &&
                     operation != 0,
                 "second qwv_operation_open returns a non-zero id");
    RasterResult done =
        Raster(api, doc, 0, QWV_RASTER_PURPOSE_VIEW, 1.0, 1u << 26, operation);
    check->Check(done.status == QWV_STATUS_OK && OpaqueRgba(done.report),
                 "raster with an operation id succeeds");
    api.raster_free_fn(&done.report);
    int state = -1;
    int operation_status = -1;
    check->Check(api.operation_state_fn(operation, &state, &operation_status) ==
                         QWV_STATUS_OK &&
                     state == QWV_OPERATION_COMPLETED &&
                     operation_status == QWV_STATUS_OK,
                 "completed operation state COMPLETED with status 0");
    check->Check(api.operation_cancel_fn(operation) == QWV_CANCEL_TOO_LATE,
                 "late cancel on completed operation returns TOO_LATE");
    check->Check(api.operation_release_fn(operation) == QWV_RELEASE_DONE,
                 "completed operation release returns DONE");
    api.close_fn(doc);
  }
}

}  // namespace

std::string Sha256FileHex(const std::wstring& path, uint64_t* size_out) {
  return Sha256File(path, size_out);
}

QwvProbeResult RunQwvProbe(const std::wstring& dll_path,
                           const std::wstring& fixtures_dir) {
  QwvProbeResult result;
  QwvApi api;
  std::string error;
  if (!InitApi(dll_path, &api, &error)) {
    result.abi_version = api.abi_version;
    result.library_version = api.library_version;
    result.capabilities = api.capabilities;
    result.dll_path = WideToUtf8(api.requested_path);
    result.loaded_path = WideToUtf8(api.loaded_path);
    result.dll_size = api.file_size;
    result.dll_sha256 = api.sha256;
    result.required_exports = api.required_exports;
    result.missing_exports = api.missing_exports;
    result.removed_exports_present = api.removed_exports_present;
    std::fprintf(stderr, "qwv_probe: %s\n", error.c_str());
    if (api.module != nullptr) ::FreeLibrary(api.module);
    return result;
  }

  result.abi_version = api.abi_version;
  result.library_version = api.library_version;
  result.capabilities = api.capabilities;
  result.dll_path = WideToUtf8(api.requested_path);
  result.loaded_path = WideToUtf8(api.loaded_path);
  result.dll_size = api.file_size;
  result.dll_sha256 = api.sha256;
  result.required_exports = api.required_exports;
  result.missing_exports = api.missing_exports;
  result.removed_exports_present = api.removed_exports_present;

  std::printf("abi version=%d library_version=%s capabilities=0x%X\n",
              api.abi_version, api.library_version.c_str(),
              api.capabilities);
  std::printf("dll path=\"%s\" loaded=\"%s\" size=%llu sha256=%s\n",
              result.dll_path.c_str(), result.loaded_path.c_str(),
              static_cast<unsigned long long>(result.dll_size),
              result.dll_sha256.c_str());
  std::printf("abi_exports required=%d missing=%d removed_present=%d\n",
              result.required_exports, result.missing_exports,
              result.removed_exports_present);

  Checker check;
  int before = check.failures;
  CheckStructGates(api, &check);
  result.gate_ok = check.failures == before;
  std::printf("abi_struct_gate=%s\n", result.gate_ok ? "ok" : "failed");

  before = check.failures;
  CheckDocumentAndRaster(api, fixtures_dir, &check);
  result.document_ok = check.failures == before;
  result.raster_ok = result.document_ok;
  std::printf("abi_document_raster=%s\n",
              result.document_ok ? "ok" : "failed");

  before = check.failures;
  CheckPermissions(api, fixtures_dir, &check);
  result.permission_ok = check.failures == before;
  std::printf("abi_permissions=%s\n", result.permission_ok ? "ok" : "failed");

  before = check.failures;
  CheckCancellation(api, fixtures_dir, &check);
  result.cancel_ok = check.failures == before;
  std::printf("abi_cancellation=%s\n", result.cancel_ok ? "ok" : "failed");

  result.checks = check.checks;
  result.failures = check.failures;
  result.ok = result.gate_ok && result.document_ok && result.permission_ok &&
              result.cancel_ok && result.missing_exports == 0 &&
              result.removed_exports_present == 0 && result.failures == 0;
  std::printf("abi_checks checks=%d failures=%d result=%s\n", result.checks,
              result.failures, result.ok ? "ok" : "failed");
  ::FreeLibrary(api.module);
  return result;
}

}  // namespace probe
