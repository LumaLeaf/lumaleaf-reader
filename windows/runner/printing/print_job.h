#ifndef RUNNER_PRINTING_PRINT_JOB_H_
#define RUNNER_PRINTING_PRINT_JOB_H_

#include <windows.h>

#include <condition_variable>
#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

// Background GDI print job used by the Windows printing channel and by the
// synthetic verification program. It owns a dedicated worker thread and never
// parses PDF; callers supply already-rasterized pages in plan order.
namespace printing {

struct PrintPagePlacement {
  int placement_index = 0;
  int x_px = 0;
  int y_px = 0;
  int width_px = 0;
  int height_px = 0;
  int raster_width = 0;
  int raster_height = 0;

  bool Accepts(int width, int height) const {
    return width > 0 && height > 0 && width <= raster_width &&
           height <= raster_height &&
           (width == raster_width || height == raster_height);
  }
};

// Page coordinates are physical-page device pixels (the same model the Dart
// layout produces). The job subtracts the device's printable offset before
// drawing into the printer DC.
struct PrintJobOptions {
  std::wstring printer_name;
  std::vector<uint8_t> devmode;
  std::wstring document_title = L"LumaLeaf Reader";
  std::wstring output_path;
  int copies = 1;
  int physical_offset_x = 0;
  int physical_offset_y = 0;
  int printable_width = 0;
  int printable_height = 0;
  std::vector<PrintPagePlacement> placements;
};

enum class PrintJobState {
  kStarting,
  kReady,
  kPrinting,
  kCommitted,
  kCanceled,
  kFailed,
};

struct PrintJobStatus {
  PrintJobState state = PrintJobState::kStarting;
  int placements_submitted = 0;
  int printed_pages = 0;
  int last_placement = -1;
  int failed_placement = -1;
  bool cancel_requested = false;
  std::wstring error;
};

class PrintJob {
 public:
  // Validates the plan and starts the worker. Driver calls happen on the
  // worker thread; callers poll Status() for readiness or failure.
  static std::shared_ptr<PrintJob> Start(PrintJobOptions options,
                                         std::wstring* error);
  ~PrintJob();

  PrintJob(const PrintJob&) = delete;
  PrintJob& operator=(const PrintJob&) = delete;

  // Copies one RGBA page into the worker's single pending slot. The caller
  // must wait for Status().placements_submitted to advance before sending the
  // next page, keeping peak memory bounded to one page.
  bool EnqueuePage(int placement_index, int width_px, int height_px,
                   const uint8_t* rgba, size_t rgba_size, std::wstring* error);
  void RequestCommit();
  void RequestCancel();
  PrintJobStatus Status() const;
  bool IsTerminal() const;

 private:
  struct PendingPage {
    int placement_index = 0;
    int width_px = 0;
    int height_px = 0;
    std::vector<uint8_t> rgba;
  };

  explicit PrintJob(PrintJobOptions options);
  void Run();
  bool RenderPlacement(const PendingPage& page, HDC dc, std::wstring* error);
  void SetTerminal(PrintJobState state, std::wstring error,
                   int failed_placement = -1);

  PrintJobOptions options_;
  mutable std::mutex mutex_;
  std::condition_variable cv_;
  PrintJobStatus status_;
  bool commit_requested_ = false;
  bool has_pending_page_ = false;
  PendingPage pending_;
};

}  // namespace printing

#endif  // RUNNER_PRINTING_PRINT_JOB_H_
