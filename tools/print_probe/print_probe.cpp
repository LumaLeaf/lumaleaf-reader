// Synthetic print-job verification program.
//
// Uses the same PrintJob engine as the Reader runner, but only builds its own
// in-memory pages and only prints to the local Microsoft Print to PDF device
// with a caller-supplied temporary output path. It never opens a document or
// touches the user's print settings.
#include <windows.h>
#include <psapi.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <cwchar>
#include <functional>
#include <iterator>
#include <string>
#include <thread>
#include <vector>

#include "printing/print_job.h"

namespace {

using printing::PrintJob;
using printing::PrintJobOptions;
using printing::PrintJobState;
using printing::PrintJobStatus;
using printing::PrintPagePlacement;

constexpr int kDpi = 600;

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

bool WriteManifest(const std::wstring& path, const DeviceGeometry& geometry,
                   const std::vector<PrintPagePlacement>& placements) {
  std::string text;
  text += "{\n";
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

int PrintTwoPageJob(const DeviceGeometry& geometry,
                    const std::wstring& output,
                    const std::vector<PrintPagePlacement>& placements,
                    const std::vector<std::vector<uint8_t>>& pages) {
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
    std::printf("main_job_start=false error=%ls\n", error.c_str());
    return 1;
  }
  PrintJobStatus status;
  if (!WaitFor(job.get(), IsReady, &status)) {
    std::printf("main_job_ready=false state=%s error=%ls\n",
                StateName(status.state), status.error.c_str());
    return 1;
  }
  for (size_t index = 0; index < pages.size(); ++index) {
    std::wstring enqueue_error;
    if (!PrintOneSpecificPage(job.get(), pages[index], placements[index],
                              &enqueue_error)) {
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
      std::printf("main_page_%zu_wait=false state=%s error=%ls\n", index,
                  StateName(status.state), status.error.c_str());
      return 1;
    }
    status = job->Status();
    if (status.state == PrintJobState::kFailed ||
        status.state == PrintJobState::kCanceled) {
      std::printf("main_page_%zu_state=%s error=%ls\n", index,
                  StateName(status.state), status.error.c_str());
      return 1;
    }
  }
  job->RequestCommit();
  if (!WaitFor(job.get(), IsTerminal, &status)) {
    std::printf("main_commit_timeout\n");
    return 1;
  }
  std::printf(
      "main_job state=%s placements=%d printed_pages=%d failed_placement=%d "
      "error=%ls\n",
      StateName(status.state), status.placements_submitted,
      status.printed_pages, status.failed_placement, status.error.c_str());
  return status.state == PrintJobState::kCommitted &&
                 status.placements_submitted ==
                     static_cast<int>(placements.size())
             ? 0
             : 1;
}

}  // namespace

int wmain(int argc, wchar_t** argv) {
  if (argc < 2) {
    std::fwprintf(stderr, L"usage: print_probe <output.pdf>\n");
    return 2;
  }
  const std::wstring output = argv[1];
  if (output.size() < 4 ||
      _wcsicmp(output.c_str() + output.size() - 4, L".pdf") != 0) {
    std::fwprintf(stderr, L"output must end in .pdf\n");
    return 2;
  }
  if (::GetFileAttributesW(output.c_str()) != INVALID_FILE_ATTRIBUTES) {
    std::fwprintf(stderr, L"output already exists\n");
    return 2;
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
  if (!WriteManifest(output + L".json", geometry, placements)) {
    std::printf("manifest=false\n");
    return 1;
  }
  const int main_result = PrintTwoPageJob(geometry, output, placements, pages);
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
  const std::wstring cancel_partial = output + L".cancel-partial.pdf";
  if (::GetFileAttributesW(cancel_partial.c_str()) != INVALID_FILE_ATTRIBUTES) {
    std::printf("cancel_partial_output_exists=true\n");
  } else {
    cancel_options.output_path = cancel_partial;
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
          std::printf(
              "cancel_partial state=%s placements=%d printed_pages=%d "
              "error=%ls\n",
              StateName(status.state), status.placements_submitted,
              status.printed_pages, status.error.c_str());
        } else {
          std::printf("cancel_partial_timeout=true\n");
        }
      } else {
        std::printf("cancel_partial_page=false\n");
      }
    } else {
      std::printf("cancel_partial_start=false\n");
    }
  }

  // Zero-output cancellation before any page.
  const std::wstring cancel_zero = output + L".cancel-zero.pdf";
  cancel_options.output_path = cancel_zero;
  std::printf(
      "cancel_zero_before_exists=%d\n",
      ::GetFileAttributesW(cancel_zero.c_str()) != INVALID_FILE_ATTRIBUTES);
  {
    std::wstring error;
    auto job = PrintJob::Start(cancel_options, &error);
    PrintJobStatus status;
    if (job && WaitFor(job.get(), IsReady, &status)) {
      job->RequestCancel();
      if (WaitFor(job.get(), IsTerminal, &status)) {
        std::printf("cancel_zero state=%s placements=%d error=%ls\n",
                    StateName(status.state), status.placements_submitted,
                    status.error.c_str());
      }
    }
    std::printf(
        "cancel_zero_after_exists=%d\n",
        ::GetFileAttributesW(cancel_zero.c_str()) != INVALID_FILE_ATTRIBUTES);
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
      std::printf("missing_device state=%s error=%ls\n",
                  StateName(status.state), status.error.c_str());
    } else {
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
      for (int cycle = 0; cycle < 20; ++cycle) {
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

  return main_result == 0 ? 0 : 1;
}
