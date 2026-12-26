// Synthetic print-job verification program.
//
// Uses the same PrintJob engine as the Reader runner, but only builds its own
// in-memory pages and only prints to the local Microsoft Print to PDF device
// with a caller-supplied temporary output path. It never opens the user's
// print settings and never prints to a physical device.
//
// The probe also loads the Quirewise PDF DLL dynamically through its public C
// ABI 3 (no static SDK library): scalar qwv_abi_version() gate first, then
// gated ABI 3 structures and qwv_open_document / qwv_page_geometry /
// qwv_raster / qwv_raster_free / qwv_security_info / qwv_operation_* checks
// against the synthetic permission fixtures in fixtures/. The printed pages
// themselves remain the deterministic in-memory quadrants used by readback.py.
#include <windows.h>
#include <psapi.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <cwchar>
#include <filesystem>
#include <functional>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include "printing/print_job.h"
#include "qwv_probe.h"

#ifndef PRINT_PROBE_FIXTURE_DIR
#define PRINT_PROBE_FIXTURE_DIR "fixtures"
#endif

namespace {

using printing::PrintJob;
using printing::PrintJobOptions;
using printing::PrintJobState;
using printing::PrintJobStatus;
using printing::PrintPagePlacement;

constexpr int kDpi = 600;
constexpr int kCycles = 20;

struct DeviceGeometry {
  int dpi_x = 0;
  int dpi_y = 0;
  int printable_width = 0;
  int printable_height = 0;
  int offset_x = 0;
  int offset_y = 0;
};

struct ProcessSample {
  DWORD handles = 0;
  DWORD gdi = 0;
  SIZE_T working_set = 0;
  SIZE_T private_bytes = 0;
  SIZE_T peak_working_set = 0;
};

struct PrintSummary {
  bool main_ok = false;
  std::string main_state = "not_run";
  int main_placements = 0;
  int main_printed_pages = 0;
  int main_failed_placement = -1;
  std::string main_error;

  bool partial_ok = false;
  std::string partial_state = "not_run";
  int partial_placements = 0;
  int partial_printed_pages = 0;
  std::string partial_error;

  bool zero_before_exists = false;
  bool zero_after_exists = false;
  bool zero_ok = false;
  std::string zero_state = "not_run";
  int zero_placements = 0;
  std::string zero_error;

  bool missing_ok = false;
  std::string missing_state = "not_run";
  std::string missing_error;

  int cycles_success = 0;
  int cycles_expected = kCycles;
  DWORD cycles_handles_before = 0;
  DWORD cycles_handles_after = 0;
  DWORD cycles_max_handles = 0;
  DWORD cycles_max_gdi = 0;
  SIZE_T cycles_ws_before = 0;
  SIZE_T cycles_ws_after = 0;
  SIZE_T cycles_max_ws = 0;
  SIZE_T cycles_private_after = 0;
  SIZE_T cycles_max_private = 0;

  bool artifact_out_exists = false;
  uint64_t artifact_out_size = 0;
  std::string artifact_out_sha256;
  bool artifact_partial_exists = false;
  uint64_t artifact_partial_size = 0;
  std::string artifact_partial_sha256;
  bool artifact_zero_exists = false;
  uint64_t artifact_zero_size = 0;
  std::string artifact_zero_sha256;
};

uint64_t UnixNow() {
  FILETIME file_time{};
  ::GetSystemTimeAsFileTime(&file_time);
  ULARGE_INTEGER value{};
  value.LowPart = file_time.dwLowDateTime;
  value.HighPart = file_time.dwHighDateTime;
  return (value.QuadPart - 116444736000000000ULL) / 10000000ULL;
}

std::string IsoUtc(uint64_t unix_seconds) {
  const std::time_t value = static_cast<std::time_t>(unix_seconds);
  std::tm utc{};
  gmtime_s(&utc, &value);
  char buffer[32];
  std::strftime(buffer, sizeof(buffer), "%Y-%m-%dT%H:%M:%SZ", &utc);
  return buffer;
}

std::string Utf8String(const std::wstring& text) {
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

std::string JsonEscape(const std::string& text) {
  std::string out;
  for (unsigned char ch : text) {
    switch (ch) {
      case '"':
        out += "\\\"";
        break;
      case '\\':
        out += "\\\\";
        break;
      case '\b':
        out += "\\b";
        break;
      case '\f':
        out += "\\f";
        break;
      case '\n':
        out += "\\n";
        break;
      case '\r':
        out += "\\r";
        break;
      case '\t':
        out += "\\t";
        break;
      default:
        if (ch < 0x20) {
          char buffer[8];
          std::snprintf(buffer, sizeof(buffer), "\\u%04x", ch);
          out += buffer;
        } else {
          out.push_back(static_cast<char>(ch));
        }
    }
  }
  return out;
}

std::string JsonText(const std::string& text) {
  return "\"" + JsonEscape(text) + "\"";
}

std::string JsonBool(bool value) { return value ? "true" : "false"; }

ProcessSample SampleProcess() {
  ProcessSample sample;
  ::GetProcessHandleCount(::GetCurrentProcess(), &sample.handles);
  sample.gdi = ::GetGuiResources(::GetCurrentProcess(), GR_GDIOBJECTS);
  PROCESS_MEMORY_COUNTERS_EX counters{};
  counters.cb = sizeof(counters);
  if (::GetProcessMemoryInfo(
          ::GetCurrentProcess(),
          reinterpret_cast<PROCESS_MEMORY_COUNTERS*>(&counters),
          sizeof(counters))) {
    sample.working_set = counters.WorkingSetSize;
    sample.peak_working_set = counters.PeakWorkingSetSize;
    sample.private_bytes = counters.PrivateUsage;
  }
  return sample;
}

bool QueryGeometry(DeviceGeometry* geometry) {
  HDC dc = ::CreateDCW(L"WINSPOOL", L"Microsoft Print to PDF", nullptr, nullptr);
  if (dc == nullptr) return false;
  geometry->dpi_x = ::GetDeviceCaps(dc, LOGPIXELSX);
  geometry->dpi_y = ::GetDeviceCaps(dc, LOGPIXELSY);
  geometry->printable_width = ::GetDeviceCaps(dc, HORZRES);
  geometry->printable_height = ::GetDeviceCaps(dc, VERTRES);
  geometry->offset_x = ::GetDeviceCaps(dc, PHYSICALOFFSETX);
  geometry->offset_y = ::GetDeviceCaps(dc, PHYSICALOFFSETY);
  ::DeleteDC(dc);
  return geometry->dpi_x > 0 && geometry->dpi_y > 0 &&
         geometry->printable_width > 0 && geometry->printable_height > 0;
}

PrintPagePlacement CenteredPlacement(const DeviceGeometry& geometry,
                                     int placement_index, int width,
                                     int height) {
  PrintPagePlacement placement;
  placement.placement_index = placement_index;
  placement.width_px = width;
  placement.height_px = height;
  placement.x_px =
      geometry.offset_x + (geometry.printable_width - width) / 2;
  placement.y_px =
      geometry.offset_y + (geometry.printable_height - height) / 2;
  return placement;
}

void FillPixel(std::vector<uint8_t>* pixels, int width, int x, int y,
               uint8_t r, uint8_t g, uint8_t b, uint8_t a) {
  const size_t offset =
      (static_cast<size_t>(y) * static_cast<size_t>(width) + x) * 4;
  (*pixels)[offset] = r;
  (*pixels)[offset + 1] = g;
  (*pixels)[offset + 2] = b;
  (*pixels)[offset + 3] = a;
}

// Page 1: four solid quadrants plus a translucent red band across the middle.
std::vector<uint8_t> PageOne(int width, int height) {
  std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
  for (int y = 0; y < height; ++y) {
    for (int x = 0; x < width; ++x) {
      uint8_t r = 0, g = 0, b = 0;
      if (y < height / 2) {
        if (x < width / 2) {
          r = 255;
        } else {
          g = 255;
        }
      } else {
        if (x < width / 2) {
          b = 255;
        } else {
          r = 255;
          g = 255;
        }
      }
      FillPixel(&pixels, width, x, y, r, g, b, 255);
    }
  }
  const int band_top = height * 46 / 100;
  const int band_bottom = height * 54 / 100;
  for (int y = band_top; y < band_bottom; ++y) {
    for (int x = 0; x < width; ++x) {
      FillPixel(&pixels, width, x, y, 255, 0, 0, 128);
    }
  }
  return pixels;
}

// Page 2: different size and colors so page order and centering are visible.
std::vector<uint8_t> PageTwo(int width, int height) {
  std::vector<uint8_t> pixels(static_cast<size_t>(width) * height * 4);
  for (int y = 0; y < height; ++y) {
    for (int x = 0; x < width; ++x) {
      uint8_t r = 0, g = 0, b = 0;
      if (y < height / 2) {
        if (x < width / 2) {
          g = 255;
          b = 255;
        } else {
          r = 255;
          b = 255;
        }
      } else {
        if (x < width / 2) {
          // Solid black.
        } else {
          r = 255;
          g = 128;
        }
      }
      FillPixel(&pixels, width, x, y, r, g, b, 255);
    }
  }
  return pixels;
}

bool WaitFor(PrintJob* job,
             const std::function<bool(const PrintJobStatus&)>& ready,
             PrintJobStatus* final_status, int timeout_ms = 120000) {
  const ULONGLONG deadline = ::GetTickCount64() + timeout_ms;
  for (;;) {
    const PrintJobStatus status = job->Status();
    if (ready(status)) {
      if (final_status != nullptr) *final_status = status;
      return true;
    }
    if (::GetTickCount64() >= deadline) {
      if (final_status != nullptr) *final_status = status;
      return false;
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(5));
  }
}

bool IsTerminal(const PrintJobStatus& status) {
  return status.state == PrintJobState::kCommitted ||
         status.state == PrintJobState::kCanceled ||
         status.state == PrintJobState::kFailed;
}

bool IsReady(const PrintJobStatus& status) {
  return status.state == PrintJobState::kReady;
}

const char* StateName(PrintJobState state) {
  switch (state) {
    case PrintJobState::kStarting:
      return "starting";
    case PrintJobState::kReady:
      return "ready";
    case PrintJobState::kPrinting:
      return "printing";
    case PrintJobState::kCommitted:
      return "committed";
    case PrintJobState::kCanceled:
      return "canceled";
    case PrintJobState::kFailed:
      return "failed";
  }
  return "unknown";
}

bool PrintOneSpecificPage(PrintJob* job, const std::vector<uint8_t>& pixels,
                          const PrintPagePlacement& placement,
                          std::wstring* error) {
  return job->EnqueuePage(placement.placement_index, placement.raster_width,
                          placement.raster_height, pixels.data(), pixels.size(),
                          error);
}

bool DeleteWithRetry(const std::wstring& path) {
  for (int attempt = 0; attempt < 100; ++attempt) {
    if (::DeleteFileW(path.c_str())) return true;
    if (::GetLastError() == ERROR_FILE_NOT_FOUND) return true;
    std::this_thread::sleep_for(std::chrono::milliseconds(20));
  }
  return false;
}

int PrintTwoPageJob(const DeviceGeometry& geometry,
                    const std::wstring& output,
                    const std::vector<PrintPagePlacement>& placements,
                    const std::vector<std::vector<uint8_t>>& pages,
                    PrintSummary* summary) {
  PrintJobOptions options;
  options.printer_name = L"Microsoft Print to PDF";
  options.document_title = L"LumaLeaf synthetic print probe";
  options.output_path = output;
  options.copies = 1;
  options.physical_offset_x = geometry.offset_x;
  options.physical_offset_y = geometry.offset_y;
  options.printable_width = geometry.printable_width;
  options.printable_height = geometry.printable_height;
  options.placements = placements;
  std::wstring error;
  auto job = PrintJob::Start(std::move(options), &error);
  if (!job) {
    summary->main_state = "start_failed";
    summary->main_error = Utf8String(error);
    std::printf("main_job_start=false error=%ls\n", error.c_str());
    return 1;
  }
  PrintJobStatus status;
  if (!WaitFor(job.get(), IsReady, &status)) {
    summary->main_state = StateName(status.state);
    summary->main_error = Utf8String(status.error);
    std::printf("main_job_ready=false state=%s error=%ls\n",
                StateName(status.state), status.error.c_str());
    return 1;
  }
  for (size_t index = 0; index < pages.size(); ++index) {
    std::wstring enqueue_error;
    if (!PrintOneSpecificPage(job.get(), pages[index], placements[index],
                              &enqueue_error)) {
      summary->main_state = "enqueue_failed";
      summary->main_error = Utf8String(enqueue_error);
      std::printf("main_add_page_%zu=false\n", index);
      return 1;
    }
    const int expected = static_cast<int>(index);
    if (!WaitFor(
            job.get(),
            [expected](const PrintJobStatus& value) {
              return value.placements_submitted > expected;
            },
            &status)) {
      summary->main_state = StateName(status.state);
      summary->main_error = Utf8String(status.error);
      std::printf("main_page_%zu_wait=false state=%s error=%ls\n", index,
                  StateName(status.state), status.error.c_str());
      return 1;
    }
    status = job->Status();
    if (status.state == PrintJobState::kFailed ||
        status.state == PrintJobState::kCanceled) {
      summary->main_state = StateName(status.state);
      summary->main_error = Utf8String(status.error);
      summary->main_placements = status.placements_submitted;
      summary->main_printed_pages = status.printed_pages;
      summary->main_failed_placement = status.failed_placement;
      std::printf("main_page_%zu_state=%s error=%ls\n", index,
                  StateName(status.state), status.error.c_str());
      return 1;
    }
  }
  job->RequestCommit();
  if (!WaitFor(job.get(), IsTerminal, &status)) {
    summary->main_state = "commit_timeout";
    std::printf("main_commit_timeout\n");
    return 1;
  }
  summary->main_state = StateName(status.state);
  summary->main_placements = status.placements_submitted;
  summary->main_printed_pages = status.printed_pages;
  summary->main_failed_placement = status.failed_placement;
  summary->main_error = Utf8String(status.error);
  summary->main_ok = status.state == PrintJobState::kCommitted &&
                     status.placements_submitted ==
                         static_cast<int>(placements.size());
  std::printf(
      "main_job state=%s placements=%d printed_pages=%d failed_placement=%d "
      "error=%ls\n",
      StateName(status.state), status.placements_submitted,
      status.printed_pages, status.failed_placement, status.error.c_str());
  return summary->main_ok ? 0 : 1;
}

bool WriteManifest(const std::wstring& path, const DeviceGeometry& geometry,
                   const std::vector<PrintPagePlacement>& placements,
                   const PrintSummary& summary,
                   const probe::QwvProbeResult& abi, const std::string& run_id,
                   uint64_t started_unix, uint64_t finished_unix,
                   int exit_code) {
  std::string text;
  text += "{\n";
  text += "  \"schema\": 2,\n";
  text += "  \"run_id\": " + JsonText(run_id) + ",\n";
  text += "  \"started_unix\": " + std::to_string(started_unix) + ",\n";
  text += "  \"finished_unix\": " + std::to_string(finished_unix) + ",\n";
  text += "  \"started_utc\": " + JsonText(IsoUtc(started_unix)) + ",\n";
  text += "  \"finished_utc\": " + JsonText(IsoUtc(finished_unix)) + ",\n";
  text += "  \"dll\": {\n";
  text += "    \"path\": " + JsonText(abi.dll_path) + ",\n";
  text += "    \"loaded_path\": " + JsonText(abi.loaded_path) + ",\n";
  text += "    \"size\": " + std::to_string(abi.dll_size) + ",\n";
  text += "    \"sha256\": " + JsonText(abi.dll_sha256) + ",\n";
  text += "    \"abi\": " + std::to_string(abi.abi_version) + ",\n";
  text += "    \"library_version\": " + JsonText(abi.library_version) + ",\n";
  text += "    \"capabilities\": " + std::to_string(abi.capabilities) + "\n";
  text += "  },\n";
  text += "  \"abi\": {\n";
  text += "    \"ok\": " + JsonBool(abi.ok) + ",\n";
  text += "    \"checks\": " + std::to_string(abi.checks) + ",\n";
  text += "    \"failures\": " + std::to_string(abi.failures) + ",\n";
  text += "    \"required_exports\": " +
          std::to_string(abi.required_exports) + ",\n";
  text += "    \"missing_exports\": " +
          std::to_string(abi.missing_exports) + ",\n";
  text += "    \"removed_exports_present\": " +
          std::to_string(abi.removed_exports_present) + ",\n";
  text += "    \"gate_ok\": " + JsonBool(abi.gate_ok) + ",\n";
  text += "    \"document_ok\": " + JsonBool(abi.document_ok) + ",\n";
  text += "    \"permission_ok\": " + JsonBool(abi.permission_ok) + ",\n";
  text += "    \"cancel_ok\": " + JsonBool(abi.cancel_ok) + ",\n";
  text += "    \"raster_ok\": " + JsonBool(abi.raster_ok) + "\n";
  text += "  },\n";
  text += "  \"artifacts\": {\n";
  text += "    \"out_pdf\": {\"exists\": " +
          JsonBool(summary.artifact_out_exists) +
          ", \"size\": " + std::to_string(summary.artifact_out_size) +
          ", \"sha256\": " + JsonText(summary.artifact_out_sha256) + "},\n";
  text += "    \"cancel_partial_pdf\": {\"exists\": " +
          JsonBool(summary.artifact_partial_exists) +
          ", \"size\": " + std::to_string(summary.artifact_partial_size) +
          ", \"sha256\": " + JsonText(summary.artifact_partial_sha256) +
          "},\n";
  text += "    \"cancel_zero_pdf\": {\"exists\": " +
          JsonBool(summary.artifact_zero_exists) +
          ", \"size\": " + std::to_string(summary.artifact_zero_size) +
          ", \"sha256\": " + JsonText(summary.artifact_zero_sha256) + "}\n";
  text += "  },\n";
  text += "  \"exit_code\": " + std::to_string(exit_code) + ",\n";
  text += "  \"results\": {\n";
  text += "    \"main\": {\"ok\": " + JsonBool(summary.main_ok) +
          ", \"state\": " + JsonText(summary.main_state) +
          ", \"placements\": " + std::to_string(summary.main_placements) +
          ", \"printed_pages\": " +
          std::to_string(summary.main_printed_pages) +
          ", \"failed_placement\": " +
          std::to_string(summary.main_failed_placement) +
          ", \"error\": " + JsonText(summary.main_error) + "},\n";
  text += "    \"cancel_partial\": {\"ok\": " + JsonBool(summary.partial_ok) +
          ", \"state\": " + JsonText(summary.partial_state) +
          ", \"placements\": " + std::to_string(summary.partial_placements) +
          ", \"printed_pages\": " +
          std::to_string(summary.partial_printed_pages) +
          ", \"error\": " + JsonText(summary.partial_error) + "},\n";
  text += "    \"cancel_zero\": {\"ok\": " + JsonBool(summary.zero_ok) +
          ", \"before_exists\": " + JsonBool(summary.zero_before_exists) +
          ", \"after_exists\": " + JsonBool(summary.zero_after_exists) +
          ", \"state\": " + JsonText(summary.zero_state) +
          ", \"placements\": " + std::to_string(summary.zero_placements) +
          ", \"error\": " + JsonText(summary.zero_error) + "},\n";
  text += "    \"missing_device\": {\"ok\": " + JsonBool(summary.missing_ok) +
          ", \"state\": " + JsonText(summary.missing_state) +
          ", \"error\": " + JsonText(summary.missing_error) + "},\n";
  text += "    \"cycles\": {\"success\": " +
          std::to_string(summary.cycles_success) +
          ", \"expected\": " + std::to_string(summary.cycles_expected) +
          ", \"handles_before\": " +
          std::to_string(summary.cycles_handles_before) +
          ", \"handles_after\": " +
          std::to_string(summary.cycles_handles_after) +
          ", \"max_handles\": " +
          std::to_string(summary.cycles_max_handles) +
          ", \"max_gdi\": " + std::to_string(summary.cycles_max_gdi) +
          ", \"working_set_before\": " +
          std::to_string(summary.cycles_ws_before) +
          ", \"working_set_after\": " +
          std::to_string(summary.cycles_ws_after) +
          ", \"max_working_set\": " +
          std::to_string(summary.cycles_max_ws) +
          ", \"private_after\": " +
          std::to_string(summary.cycles_private_after) +
          ", \"max_private\": " +
          std::to_string(summary.cycles_max_private) + "}\n";
  text += "  },\n";
  text += "  \"dpi_x\": " + std::to_string(geometry.dpi_x) + ",\n";
  text += "  \"dpi_y\": " + std::to_string(geometry.dpi_y) + ",\n";
  text += "  \"offset_x\": " + std::to_string(geometry.offset_x) + ",\n";
  text += "  \"offset_y\": " + std::to_string(geometry.offset_y) + ",\n";
  text += "  \"printable_width\": " +
          std::to_string(geometry.printable_width) + ",\n";
  text += "  \"printable_height\": " +
          std::to_string(geometry.printable_height) + ",\n";
  text += "  \"pages\": [\n";
  for (size_t index = 0; index < placements.size(); ++index) {
    const auto& page = placements[index];
    text += "    {\"index\": " + std::to_string(page.placement_index) +
            ", \"x_px\": " + std::to_string(page.x_px) +
            ", \"y_px\": " + std::to_string(page.y_px) +
            ", \"width_px\": " + std::to_string(page.width_px) +
            ", \"height_px\": " + std::to_string(page.height_px) + "}";
    text += index + 1 == placements.size() ? "\n" : ",\n";
  }
  text += "  ]\n}\n";
  HANDLE file = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                              CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (file == INVALID_HANDLE_VALUE) return false;
  DWORD written = 0;
  const bool ok = ::WriteFile(file, text.data(),
                              static_cast<DWORD>(text.size()), &written,
                              nullptr) &&
                  written == text.size();
  ::CloseHandle(file);
  return ok;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  std::wstring output;
  std::wstring dll_argument;
  std::wstring fixtures_argument;
  for (int index = 1; index < argc; ++index) {
    const std::wstring argument = argv[index];
    if (argument == L"--dll") {
      if (index + 1 >= argc) {
        std::fwprintf(stderr, L"--dll needs a path\n");
        return 2;
      }
      dll_argument = argv[++index];
    } else if (argument == L"--fixtures") {
      if (index + 1 >= argc) {
        std::fwprintf(stderr, L"--fixtures needs a directory\n");
        return 2;
      }
      fixtures_argument = argv[++index];
    } else if (argument == L"--help" || argument == L"-h") {
      std::fwprintf(stderr,
                    L"usage: print_probe <output.pdf> [--dll <quirewise.dll>] "
                    L"[--fixtures <dir>]\n");
      return 0;
    } else if (!argument.empty() && argument[0] == L'-') {
      std::fwprintf(stderr, L"unknown option: %ls\n", argument.c_str());
      return 2;
    } else if (output.empty()) {
      output = argument;
    } else {
      std::fwprintf(stderr, L"unexpected argument: %ls\n", argument.c_str());
      return 2;
    }
  }
  if (output.empty()) {
    std::fwprintf(stderr,
                  L"usage: print_probe <output.pdf> [--dll <quirewise.dll>] "
                  L"[--fixtures <dir>]\n");
    return 2;
  }
  if (output.size() < 4 ||
      _wcsicmp(output.c_str() + output.size() - 4, L".pdf") != 0) {
    std::fwprintf(stderr, L"output must end in .pdf\n");
    return 2;
  }
  const std::wstring manifest_path = output + L".json";
  const std::wstring partial_path = output + L".cancel-partial.pdf";
  const std::wstring zero_path = output + L".cancel-zero.pdf";
  for (const std::wstring& artifact :
       {output, manifest_path, partial_path, zero_path}) {
    if (::GetFileAttributesW(artifact.c_str()) != INVALID_FILE_ATTRIBUTES) {
      std::fwprintf(stderr,
                    L"output or probe artifact already exists; use a fresh "
                    L"output directory: %ls\n",
                    artifact.c_str());
      return 2;
    }
  }

  std::wstring dll_path = dll_argument;
  if (dll_path.empty()) {
    wchar_t env_dll[32768];
    const DWORD length = ::GetEnvironmentVariableW(
        L"QUIREWISE_DLL", env_dll, static_cast<DWORD>(std::size(env_dll)));
    if (length > 0 && length < std::size(env_dll)) {
      dll_path.assign(env_dll, length);
    }
  }
  if (dll_path.empty()) {
    dll_path = L"third_party/quirewise/quirewise.dll";
  }
  std::wstring fixtures_dir = fixtures_argument;
  if (fixtures_dir.empty()) {
    wchar_t env_fixtures[32768];
    const DWORD length = ::GetEnvironmentVariableW(
        L"PRINT_PROBE_FIXTURES", env_fixtures,
        static_cast<DWORD>(std::size(env_fixtures)));
    if (length > 0 && length < std::size(env_fixtures)) {
      fixtures_dir.assign(env_fixtures, length);
    }
  }
  if (fixtures_dir.empty()) {
    fixtures_dir = std::filesystem::u8path(PRINT_PROBE_FIXTURE_DIR).wstring();
  }

  const uint64_t started_unix = UnixNow();
  const std::string run_id =
      std::to_string(started_unix) + "-" +
      std::to_string(static_cast<unsigned long>(::GetCurrentProcessId())) +
      "-" +
      std::to_string(static_cast<unsigned long long>(::GetTickCount64()));

  // ABI 3 gate, export surface and C ABI contract checks on the real DLL.
  const probe::QwvProbeResult abi = probe::RunQwvProbe(dll_path, fixtures_dir);
  std::printf("abi_result=%s checks=%d failures=%d\n",
              abi.ok ? "ok" : "failed", abi.checks, abi.failures);
  if (!abi.ok) {
    std::printf("probe_result=failed_abi\n");
    return 1;
  }

  DeviceGeometry geometry;
  if (!QueryGeometry(&geometry)) {
    std::printf("device_query=false\n");
    return 1;
  }
  std::printf(
      "device printer=\"Microsoft Print to PDF\" dpi=%d x %d printable=%d x "
      "%d offset=%d,%d\n",
      geometry.dpi_x, geometry.dpi_y, geometry.printable_width,
      geometry.printable_height, geometry.offset_x, geometry.offset_y);

  const int width_one = 1200;
  const int height_one = 900;
  const int width_two = 900;
  const int height_two = 600;
  std::vector<PrintPagePlacement> placements = {
      CenteredPlacement(geometry, 0, width_one, height_one),
      CenteredPlacement(geometry, 1, width_two, height_two),
  };
  // Verify 300 and 150 dpi sources at the printer's 600 dpi placement.
  placements[0].raster_width = width_one / 2;
  placements[0].raster_height = height_one / 2;
  placements[1].raster_width = width_two / 4;
  placements[1].raster_height = height_two / 4;
  std::vector<std::vector<uint8_t>> pages = {
      PageOne(placements[0].raster_width, placements[0].raster_height),
      PageTwo(placements[1].raster_width, placements[1].raster_height),
  };

  PrintSummary summary;
  const int main_result =
      PrintTwoPageJob(geometry, output, placements, pages, &summary);
  std::printf("main_result=%d\n", main_result);

  // Partial cancellation: one submitted page is finalized, the second never
  // starts.
  PrintJobOptions cancel_options;
  cancel_options.printer_name = L"Microsoft Print to PDF";
  cancel_options.document_title = L"LumaLeaf synthetic cancel probe";
  cancel_options.physical_offset_x = geometry.offset_x;
  cancel_options.physical_offset_y = geometry.offset_y;
  cancel_options.printable_width = geometry.printable_width;
  cancel_options.printable_height = geometry.printable_height;
  cancel_options.placements = placements;
  if (::GetFileAttributesW(partial_path.c_str()) != INVALID_FILE_ATTRIBUTES) {
    summary.partial_state = "pre_existing";
    std::printf("cancel_partial_output_exists=true\n");
  } else {
    cancel_options.output_path = partial_path;
    std::wstring error;
    auto job = PrintJob::Start(cancel_options, &error);
    PrintJobStatus status;
    if (job && WaitFor(job.get(), IsReady, &status)) {
      std::wstring page_error;
      if (PrintOneSpecificPage(job.get(), pages[0], placements[0],
                               &page_error) &&
          WaitFor(
              job.get(),
              [](const PrintJobStatus& value) {
                return value.placements_submitted == 1;
              },
              &status)) {
        job->RequestCancel();
        job->RequestCancel();
        if (WaitFor(job.get(), IsTerminal, &status)) {
          summary.partial_state = StateName(status.state);
          summary.partial_placements = status.placements_submitted;
          summary.partial_printed_pages = status.printed_pages;
          summary.partial_error = Utf8String(status.error);
          summary.partial_ok =
              status.state == PrintJobState::kCanceled &&
              status.placements_submitted == 1;
          std::printf(
              "cancel_partial state=%s placements=%d printed_pages=%d "
              "error=%ls\n",
              StateName(status.state), status.placements_submitted,
              status.printed_pages, status.error.c_str());
        } else {
          summary.partial_state = "timeout";
          std::printf("cancel_partial_timeout=true\n");
        }
      } else {
        summary.partial_state = "enqueue_failed";
        summary.partial_error = Utf8String(page_error);
        std::printf("cancel_partial_page=false\n");
      }
    } else {
      summary.partial_state = "start_failed";
      summary.partial_error = Utf8String(error);
      std::printf("cancel_partial_start=false\n");
    }
  }

  // Zero-output cancellation before any page.
  cancel_options.output_path = zero_path;
  summary.zero_before_exists =
      ::GetFileAttributesW(zero_path.c_str()) != INVALID_FILE_ATTRIBUTES;
  std::printf("cancel_zero_before_exists=%d\n", summary.zero_before_exists);
  {
    std::wstring error;
    auto job = PrintJob::Start(cancel_options, &error);
    PrintJobStatus status;
    if (job && WaitFor(job.get(), IsReady, &status)) {
      job->RequestCancel();
      if (WaitFor(job.get(), IsTerminal, &status)) {
        summary.zero_state = StateName(status.state);
        summary.zero_placements = status.placements_submitted;
        summary.zero_error = Utf8String(status.error);
        std::printf("cancel_zero state=%s placements=%d error=%ls\n",
                    StateName(status.state), status.placements_submitted,
                    status.error.c_str());
      } else {
        summary.zero_state = "timeout";
      }
    } else {
      summary.zero_state = "start_failed";
      summary.zero_error = Utf8String(error);
    }
    summary.zero_after_exists =
        ::GetFileAttributesW(zero_path.c_str()) != INVALID_FILE_ATTRIBUTES;
    std::printf("cancel_zero_after_exists=%d\n", summary.zero_after_exists);
    summary.zero_ok = !summary.zero_before_exists &&
                      summary.zero_state == "canceled" &&
                      summary.zero_placements == 0 &&
                      !summary.zero_after_exists;
  }

  // Missing device: Start succeeds, the worker reports a failed state.
  {
    PrintJobOptions bad_options = cancel_options;
    bad_options.printer_name = L"LumaLeaf Missing Printer";
    bad_options.output_path.clear();
    std::wstring error;
    auto job = PrintJob::Start(bad_options, &error);
    PrintJobStatus status;
    if (job && WaitFor(job.get(), IsTerminal, &status)) {
      summary.missing_state = StateName(status.state);
      summary.missing_error = Utf8String(status.error);
      summary.missing_ok = status.state == PrintJobState::kFailed;
      std::printf("missing_device state=%s error=%ls\n",
                  StateName(status.state), status.error.c_str());
    } else {
      summary.missing_state = "start_failed";
      summary.missing_error = Utf8String(error);
      std::printf("missing_device start=false\n");
    }
  }

  // 20 cycles: verify handle, GDI object and private-byte trends while each
  // job opens, prints one small page, finishes and is disposed. Output files
  // are removed after every cycle.
  {
    wchar_t temp[32768];
    const DWORD temp_length =
        ::GetTempPathW(static_cast<DWORD>(std::size(temp)), temp);
    if (temp_length == 0 || temp_length >= std::size(temp)) {
      std::printf("cycle_temp_unavailable=true\n");
    } else {
      const int width = 300;
      const int height = 200;
      const auto placement = CenteredPlacement(geometry, 0, width, height);
      const auto pixels = PageTwo(width, height);
      const ProcessSample before = SampleProcess();
      summary.cycles_handles_before = before.handles;
      summary.cycles_ws_before = before.working_set;
      std::printf(
          "cycles_before handles=%lu gdi=%lu working_set=%llu "
          "private=%llu\n",
          static_cast<unsigned long>(before.handles),
          static_cast<unsigned long>(before.gdi),
          static_cast<unsigned long long>(before.working_set),
          static_cast<unsigned long long>(before.private_bytes));
      int success = 0;
      SIZE_T max_working = 0;
      SIZE_T max_private = 0;
      DWORD max_handles = 0;
      DWORD max_gdi = 0;
      for (int cycle = 0; cycle < kCycles; ++cycle) {
        wchar_t file_name[512];
        std::swprintf(
            file_name, std::size(file_name),
            L"%slumaleaf-print-probe-%lu-%d.pdf", temp,
            static_cast<unsigned long>(::GetCurrentProcessId()), cycle);
        const std::wstring path(file_name);
        if (::GetFileAttributesW(path.c_str()) != INVALID_FILE_ATTRIBUTES) {
          DeleteWithRetry(path);
        }
        PrintJobOptions options;
        options.printer_name = L"Microsoft Print to PDF";
        options.document_title = L"LumaLeaf synthetic cycle probe";
        options.output_path = path;
        options.physical_offset_x = geometry.offset_x;
        options.physical_offset_y = geometry.offset_y;
        options.printable_width = geometry.printable_width;
        options.printable_height = geometry.printable_height;
        options.placements = {placement};
        std::wstring error;
        bool ok = false;
        if (auto job = PrintJob::Start(options, &error)) {
          PrintJobStatus status;
          if (WaitFor(job.get(), IsReady, &status)) {
            std::wstring page_error;
            if (job->EnqueuePage(0, width, height, pixels.data(),
                                 pixels.size(), &page_error) &&
                WaitFor(
                    job.get(),
                    [](const PrintJobStatus& value) {
                      return value.placements_submitted == 1;
                    },
                    &status)) {
              job->RequestCommit();
              if (WaitFor(job.get(), IsTerminal, &status)) {
                ok = status.state == PrintJobState::kCommitted;
              }
            }
          }
        }
        if (ok) success++;
        DeleteWithRetry(path);
        const ProcessSample sample = SampleProcess();
        if (sample.handles > max_handles) max_handles = sample.handles;
        if (sample.gdi > max_gdi) max_gdi = sample.gdi;
        if (sample.working_set > max_working) max_working = sample.working_set;
        if (sample.private_bytes > max_private) {
          max_private = sample.private_bytes;
        }
      }
      const ProcessSample after = SampleProcess();
      summary.cycles_success = success;
      summary.cycles_handles_after = after.handles;
      summary.cycles_ws_after = after.working_set;
      summary.cycles_private_after = after.private_bytes;
      summary.cycles_max_handles = max_handles;
      summary.cycles_max_gdi = max_gdi;
      summary.cycles_max_ws = max_working;
      summary.cycles_max_private = max_private;
      std::printf(
          "cycles_result success=%d max_handles=%lu max_gdi=%lu "
          "max_working_set=%llu max_private=%llu\n",
          success, static_cast<unsigned long>(max_handles),
          static_cast<unsigned long>(max_gdi),
          static_cast<unsigned long long>(max_working),
          static_cast<unsigned long long>(max_private));
      std::printf(
          "cycles_after handles=%lu gdi=%lu working_set=%llu private=%llu\n",
          static_cast<unsigned long>(after.handles),
          static_cast<unsigned long>(after.gdi),
          static_cast<unsigned long long>(after.working_set),
          static_cast<unsigned long long>(after.private_bytes));
    }
  }

  const int exit_code =
      (main_result == 0 && summary.main_ok && summary.partial_ok &&
       summary.zero_ok && summary.missing_ok &&
       summary.cycles_success == summary.cycles_expected)
          ? 0
          : 1;

  // Bind the manifest to the exact artifact bytes produced by this run.
  summary.artifact_out_exists =
      ::GetFileAttributesW(output.c_str()) != INVALID_FILE_ATTRIBUTES;
  if (summary.artifact_out_exists) {
    summary.artifact_out_sha256 =
        probe::Sha256FileHex(output, &summary.artifact_out_size);
  }
  summary.artifact_partial_exists =
      ::GetFileAttributesW(partial_path.c_str()) != INVALID_FILE_ATTRIBUTES;
  if (summary.artifact_partial_exists) {
    summary.artifact_partial_sha256 =
        probe::Sha256FileHex(partial_path, &summary.artifact_partial_size);
  }
  summary.artifact_zero_exists =
      ::GetFileAttributesW(zero_path.c_str()) != INVALID_FILE_ATTRIBUTES;
  if (summary.artifact_zero_exists) {
    summary.artifact_zero_sha256 =
        probe::Sha256FileHex(zero_path, &summary.artifact_zero_size);
  }
  const uint64_t finished_unix = UnixNow();
  if (!WriteManifest(manifest_path, geometry, placements, summary, abi, run_id,
                     started_unix, finished_unix, exit_code)) {
    std::printf("manifest=false\n");
    return 1;
  }
  std::printf("manifest=%ls run_id=%s exit_code=%d\n", manifest_path.c_str(),
              run_id.c_str(), exit_code);
  std::printf("probe_result=%s\n", exit_code == 0 ? "ok" : "failed");
  return exit_code;
}
