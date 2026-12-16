#include "print_job.h"

#include <algorithm>
#include <thread>
#include <utility>

namespace printing {
namespace {

constexpr int kMaxDimension = 32768;
constexpr size_t kMaxPagePixels = 64ULL * 1024ULL * 1024ULL / 4ULL;
constexpr size_t kMaxPlacements = 10000;

bool IsTerminalState(PrintJobState state) {
  return state == PrintJobState::kCommitted ||
         state == PrintJobState::kCanceled ||
         state == PrintJobState::kFailed;
}

std::wstring ErrorCode(const wchar_t* prefix, DWORD code) {
  return std::wstring(prefix) + L":" + std::to_wstring(code);
}

std::wstring PageError(const wchar_t* prefix, int placement, DWORD code) {
  return std::wstring(prefix) + L":" + std::to_wstring(placement) + L":" +
         std::to_wstring(code);
}

uint8_t CompositeOverWhite(uint8_t channel, uint8_t alpha) {
  return static_cast<uint8_t>(
      (static_cast<unsigned>(channel) * alpha +
       255u * (255u - alpha) + 127u) /
      255u);
}

}  // namespace

PrintJob::PrintJob(PrintJobOptions options) : options_(std::move(options)) {}

PrintJob::~PrintJob() = default;

std::shared_ptr<PrintJob> PrintJob::Start(PrintJobOptions options,
                                          std::wstring* error) {
  auto fail = [&](const wchar_t* message) {
    if (error != nullptr) *error = message;
    return std::shared_ptr<PrintJob>();
  };
  if (options.printer_name.empty()) return fail(L"printer_required");
  if (options.placements.empty()) return fail(L"no_pages");
  if (options.copies < 1 || options.copies > 99) {
    return fail(L"invalid_copies");
  }
  if (options.placements.size() > kMaxPlacements) {
    return fail(L"too_many_pages");
  }
  for (size_t index = 0; index < options.placements.size(); ++index) {
    auto& page = options.placements[index];
    if (page.placement_index < 0 ||
        static_cast<size_t>(page.placement_index) != index) {
      return fail(L"invalid_placement_order");
    }
    if (page.width_px <= 0 || page.height_px <= 0 ||
        page.width_px > kMaxDimension || page.height_px > kMaxDimension) {
      return fail(L"invalid_page_size");
    }
    if (page.raster_width == 0 && page.raster_height == 0) {
      page.raster_width = page.width_px;
      page.raster_height = page.height_px;
    }
    if (page.raster_width <= 0 || page.raster_height <= 0 ||
        page.raster_width > page.width_px || page.raster_height > page.height_px) {
      return fail(L"invalid_page_size");
    }
    const size_t pixels = static_cast<size_t>(page.raster_width) *
                          static_cast<size_t>(page.raster_height);
    if (pixels > kMaxPagePixels) return fail(L"page_budget_exceeded");
  }
  auto job = std::shared_ptr<PrintJob>(new PrintJob(std::move(options)));
  try {
    std::thread([job]() { job->Run(); }).detach();
  } catch (...) {
    return fail(L"thread_unavailable");
  }
  return job;
}

void PrintJob::SetTerminal(PrintJobState state, std::wstring error,
                           int failed_placement) {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    status_.state = state;
    status_.error = std::move(error);
    if (failed_placement >= 0) status_.failed_placement = failed_placement;
    has_pending_page_ = false;
    pending_ = PendingPage();
  }
  cv_.notify_all();
}

void PrintJob::Run() {
  DEVMODEW* devmode = nullptr;
  if (options_.devmode.size() >= sizeof(DEVMODEW)) {
    devmode = reinterpret_cast<DEVMODEW*>(options_.devmode.data());
  }
  HDC dc = ::CreateDCW(L"WINSPOOL", options_.printer_name.c_str(), nullptr,
                       devmode);
  if (dc == nullptr) {
    const DWORD code = ::GetLastError();
    SetTerminal(PrintJobState::kFailed, ErrorCode(L"device_unavailable", code));
    return;
  }

  DOCINFOW info{};
  info.cbSize = sizeof(info);
  info.lpszDocName = options_.document_title.c_str();
  info.lpszOutput =
      options_.output_path.empty() ? nullptr : options_.output_path.c_str();
  if (::StartDocW(dc, &info) <= 0) {
    const DWORD code = ::GetLastError();
    ::DeleteDC(dc);
    SetTerminal(PrintJobState::kFailed, ErrorCode(L"start_doc_failed", code));
    return;
  }
  bool doc_open = true;
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (!status_.cancel_requested) status_.state = PrintJobState::kReady;
  }
  cv_.notify_all();

  for (;;) {
    PendingPage page;
    bool has_page = false;
    bool cancel = false;
    bool commit = false;
    int submitted = 0;
    {
      std::unique_lock<std::mutex> lock(mutex_);
      cv_.wait(lock, [&]() {
        return status_.cancel_requested || has_pending_page_ ||
               commit_requested_;
      });
      submitted = status_.placements_submitted;
      if (status_.cancel_requested) {
        cancel = true;
      } else if (has_pending_page_) {
        page = std::move(pending_);
        has_pending_page_ = false;
        status_.state = PrintJobState::kPrinting;
        has_page = true;
      } else if (commit_requested_) {
        commit = true;
      }
    }

    if (cancel) {
      bool ok = true;
      DWORD code = 0;
      if (submitted > 0) {
        if (::EndDoc(dc) <= 0) {
          ok = false;
          code = ::GetLastError();
        }
      } else {
        ::AbortDoc(dc);
      }
      doc_open = false;
      ::DeleteDC(dc);
      dc = nullptr;
      if (ok) {
        SetTerminal(PrintJobState::kCanceled, std::wstring());
      } else {
        SetTerminal(PrintJobState::kFailed,
                    ErrorCode(L"cancel_failed", code));
      }
      return;
    }

    if (has_page) {
      std::wstring error;
      if (!RenderPlacement(page, dc, &error)) {
        if (doc_open) ::AbortDoc(dc);
        doc_open = false;
        ::DeleteDC(dc);
        dc = nullptr;
        SetTerminal(PrintJobState::kFailed, std::move(error),
                    page.placement_index);
        return;
      }
      {
        std::lock_guard<std::mutex> lock(mutex_);
        status_.placements_submitted = page.placement_index + 1;
        status_.last_placement = page.placement_index;
        if (status_.state != PrintJobState::kFailed &&
            !status_.cancel_requested) {
          status_.state = PrintJobState::kReady;
        }
      }
      cv_.notify_all();
      continue;
    }

    if (commit) {
      if (::EndDoc(dc) <= 0) {
        const DWORD code = ::GetLastError();
        ::DeleteDC(dc);
        dc = nullptr;
        SetTerminal(PrintJobState::kFailed, ErrorCode(L"end_doc_failed", code));
        return;
      }
      doc_open = false;
      ::DeleteDC(dc);
      dc = nullptr;
      SetTerminal(PrintJobState::kCommitted, std::wstring());
      return;
    }
  }
}

bool PrintJob::RenderPlacement(const PendingPage& page, HDC dc,
                               std::wstring* error) {
  if (page.placement_index < 0 ||
      static_cast<size_t>(page.placement_index) >=
          options_.placements.size()) {
    *error = L"invalid_placement";
    return false;
  }
  const auto& placement = options_.placements[page.placement_index];
  if (!placement.Accepts(page.width_px, page.height_px)) {
    *error = L"page_size_mismatch";
    return false;
  }
  const size_t pixels =
      static_cast<size_t>(page.width_px) * static_cast<size_t>(page.height_px);
  if (page.rgba.size() != pixels * 4 || pixels > kMaxPagePixels) {
    *error = L"page_buffer_invalid";
    return false;
  }

  std::vector<uint8_t> bgra(pixels * 4);
  for (size_t index = 0; index < pixels; ++index) {
    const size_t source = index * 4;
    const uint8_t red = page.rgba[source];
    const uint8_t green = page.rgba[source + 1];
    const uint8_t blue = page.rgba[source + 2];
    const uint8_t alpha = page.rgba[source + 3];
    bgra[source] = CompositeOverWhite(blue, alpha);
    bgra[source + 1] = CompositeOverWhite(green, alpha);
    bgra[source + 2] = CompositeOverWhite(red, alpha);
    bgra[source + 3] = 255;
  }

  BITMAPINFO bitmap{};
  bitmap.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap.bmiHeader.biWidth = page.width_px;
  bitmap.bmiHeader.biHeight = -page.height_px;
  bitmap.bmiHeader.biPlanes = 1;
  bitmap.bmiHeader.biBitCount = 32;
  bitmap.bmiHeader.biCompression = BI_RGB;

  const int x = placement.x_px - options_.physical_offset_x;
  const int y = placement.y_px - options_.physical_offset_y;
  ::SetMapMode(dc, MM_TEXT);
  ::SetStretchBltMode(dc, COLORONCOLOR);
  for (int copy = 0; copy < options_.copies; ++copy) {
    if (::StartPage(dc) <= 0) {
      *error = PageError(L"start_page_failed", page.placement_index,
                         ::GetLastError());
      return false;
    }
    const int drawn =
        ::StretchDIBits(dc, x, y, placement.width_px, placement.height_px, 0,
                        0, page.width_px, page.height_px, bgra.data(), &bitmap,
                        DIB_RGB_COLORS, SRCCOPY);
    if (drawn <= 0) {
      *error =
          PageError(L"draw_failed", page.placement_index, ::GetLastError());
      return false;
    }
    if (::EndPage(dc) <= 0) {
      *error =
          PageError(L"end_page_failed", page.placement_index, ::GetLastError());
      return false;
    }
    {
      std::lock_guard<std::mutex> lock(mutex_);
      status_.printed_pages++;
    }
  }
  return true;
}

bool PrintJob::EnqueuePage(int placement_index, int width_px, int height_px,
                           const uint8_t* rgba, size_t rgba_size,
                           std::wstring* error) {
  auto fail = [&](const wchar_t* message) {
    if (error != nullptr) *error = message;
    return false;
  };
  if (rgba == nullptr) return fail(L"page_buffer_invalid");
  std::lock_guard<std::mutex> lock(mutex_);
  if (IsTerminalState(status_.state)) return fail(L"job_terminal");
  if (has_pending_page_) return fail(L"job_busy");
  if (status_.state != PrintJobState::kReady) return fail(L"job_not_ready");
  if (placement_index < 0 ||
      static_cast<size_t>(placement_index) >= options_.placements.size()) {
    return fail(L"invalid_placement");
  }
  if (placement_index != status_.placements_submitted) {
    return fail(L"placement_order");
  }
  const auto& placement = options_.placements[placement_index];
  if (!placement.Accepts(width_px, height_px)) {
    return fail(L"page_size_mismatch");
  }
  const size_t pixels =
      static_cast<size_t>(width_px) * static_cast<size_t>(height_px);
  if (pixels > kMaxPagePixels || rgba_size != pixels * 4) {
    return fail(L"page_buffer_invalid");
  }
  pending_.placement_index = placement_index;
  pending_.width_px = width_px;
  pending_.height_px = height_px;
  pending_.rgba.assign(rgba, rgba + rgba_size);
  has_pending_page_ = true;
  status_.state = PrintJobState::kPrinting;
  cv_.notify_all();
  return true;
}

void PrintJob::RequestCommit() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (IsTerminalState(status_.state)) return;
    commit_requested_ = true;
  }
  cv_.notify_all();
}

void PrintJob::RequestCancel() {
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (IsTerminalState(status_.state)) return;
    status_.cancel_requested = true;
  }
  cv_.notify_all();
}

PrintJobStatus PrintJob::Status() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return status_;
}

bool PrintJob::IsTerminal() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return IsTerminalState(status_.state);
}

}  // namespace printing
