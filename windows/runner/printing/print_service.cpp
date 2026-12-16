#include "print_service.h"

#include "print_job.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <winspool.h>

#include <algorithm>
#include <atomic>
#include <climits>
#include <cstdint>
#include <iterator>
#include <map>
#include <memory>
#include <mutex>
#include <string>
#include <utility>
#include <vector>

namespace printing {
namespace {

constexpr double kMillimetersPerInch = 25.4;

struct PrinterEntry {
  std::wstring name;
  bool is_default = false;
};

struct CapabilityData {
  std::wstring printer_id;
  std::wstring printer_name;
  std::wstring configuration_version;
  std::wstring paper_id;
  std::wstring paper_name;
  double paper_width_mm = 0;
  double paper_height_mm = 0;
  double printable_left_mm = 0;
  double printable_top_mm = 0;
  double printable_width_mm = 0;
  double printable_height_mm = 0;
  double dpi_x = 0;
  double dpi_y = 0;
  bool landscape = false;
  bool duplex_supported = false;
  bool color_supported = false;
  bool duplex = false;
  bool color = false;
  double option_width_mm = 0;
  double option_height_mm = 0;
  std::vector<uint8_t> devmode;
  int offset_x = 0;
  int offset_y = 0;
  int printable_width = 0;
  int printable_height = 0;
};

struct StoredConfiguration {
  std::wstring version;
  std::wstring printer_id;
  std::vector<uint8_t> devmode;
  int offset_x = 0;
  int offset_y = 0;
  int printable_width = 0;
  int printable_height = 0;
  int dpi_x = 0;
  int dpi_y = 0;
  bool landscape = false;
};

std::mutex g_state_mutex;
std::map<std::wstring, StoredConfiguration> g_configurations;
std::map<std::string, std::shared_ptr<PrintJob>> g_jobs;
std::atomic<uint64_t> g_job_sequence{0};
constexpr size_t kMaxActiveJobs = 16;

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

std::string Utf16ToUtf8(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int length = ::WideCharToMultiByte(
      CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  if (length <= 0) return std::string();
  std::string result(static_cast<size_t>(length), '\0');
  if (::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                            static_cast<int>(text.size()), result.data(),
                            length, nullptr, nullptr) <= 0) {
    return std::string();
  }
  return result;
}

bool SameName(const std::wstring& left, const std::wstring& right) {
  return ::CompareStringOrdinal(left.c_str(), -1, right.c_str(), -1, TRUE) ==
         CSTR_EQUAL;
}

bool DefaultPrinterName(std::wstring* name) {
  DWORD size = 0;
  ::GetDefaultPrinterW(nullptr, &size);
  if (size == 0) return false;
  std::vector<wchar_t> buffer(size + 1, L'\0');
  if (!::GetDefaultPrinterW(buffer.data(), &size)) return false;
  *name = buffer.data();
  return true;
}

bool EnumeratePrinters(std::vector<PrinterEntry>* printers) {
  DWORD needed = 0;
  DWORD returned = 0;
  const DWORD flags = PRINTER_ENUM_LOCAL | PRINTER_ENUM_CONNECTIONS;
  ::EnumPrintersW(flags, nullptr, 2, nullptr, 0, &needed, &returned);
  if (needed == 0) return true;
  if (needed > 16 * 1024 * 1024) return false;
  std::vector<BYTE> buffer(needed);
  if (!::EnumPrintersW(flags, nullptr, 2, buffer.data(), needed, &needed,
                       &returned)) {
    return false;
  }
  std::wstring default_name;
  const bool have_default = DefaultPrinterName(&default_name);
  const auto* info =
      reinterpret_cast<const PRINTER_INFO_2W*>(buffer.data());
  printers->clear();
  printers->reserve(returned);
  for (DWORD index = 0; index < returned; ++index) {
    if (info[index].pPrinterName == nullptr ||
        info[index].pPrinterName[0] == L'\0') {
      continue;
    }
    PrinterEntry entry;
    entry.name = info[index].pPrinterName;
    entry.is_default =
        have_default && SameName(entry.name, default_name);
    printers->push_back(std::move(entry));
  }
  return true;
}

// Fills a default DEVMODE from the driver. A failure is not fatal: the mixed
// print dialog can still preview default capabilities from a plain device
// context, but explicit orientation changes are then reported as unchanged.
bool DefaultDevMode(const std::wstring& printer,
                    std::vector<uint8_t>* buffer) {
  std::wstring device = printer;
  const LONG size = ::DocumentPropertiesW(nullptr, nullptr, device.data(),
                                          nullptr, nullptr, 0);
  if (size <= 0) return false;
  buffer->assign(static_cast<size_t>(size), 0);
  auto* devmode = reinterpret_cast<DEVMODEW*>(buffer->data());
  const LONG result = ::DocumentPropertiesW(nullptr, nullptr, device.data(),
                                            devmode, nullptr, DM_OUT_BUFFER);
  return result >= 0;
}

// Uses ONLY the orientation field. Duplex and color are not claimed as
// supported until they can be verified against the driver.
bool MergeOrientation(const std::wstring& printer,
                      const std::vector<uint8_t>& input, bool landscape,
                      std::vector<uint8_t>* output) {
  *output = input;
  auto* devmode = reinterpret_cast<DEVMODEW*>(output->data());
  devmode->dmFields |= DM_ORIENTATION;
  devmode->dmOrientation =
      landscape ? DMORIENT_LANDSCAPE : DMORIENT_PORTRAIT;
  std::wstring device = printer;
  const LONG result = ::DocumentPropertiesW(
      nullptr, nullptr, device.data(), devmode, devmode,
      DM_IN_BUFFER | DM_OUT_BUFFER);
  return result >= 0;
}

bool QueryCapabilities(const std::wstring& printer_id, bool landscape,
                       CapabilityData* data) {
  std::wstring device = printer_id;
  std::vector<uint8_t> default_devmode;
  std::vector<uint8_t> effective_devmode;
  DEVMODEW* devmode = nullptr;
  bool have_devmode = DefaultDevMode(printer_id, &default_devmode);
  if (have_devmode) {
    if (!MergeOrientation(printer_id, default_devmode, landscape,
                          &effective_devmode)) {
      effective_devmode = default_devmode;
    }
    devmode = reinterpret_cast<DEVMODEW*>(effective_devmode.data());
  }

  HDC dc = ::CreateDCW(L"WINSPOOL", device.data(), nullptr, devmode);
  if (dc == nullptr && devmode != nullptr) {
    // Some drivers reject a merged DEVMODE; retry with their plain default.
    have_devmode = false;
    devmode = nullptr;
    dc = ::CreateDCW(L"WINSPOOL", device.data(), nullptr, nullptr);
  }
  if (dc == nullptr) return false;

  const int dpi_x = ::GetDeviceCaps(dc, LOGPIXELSX);
  const int dpi_y = ::GetDeviceCaps(dc, LOGPIXELSY);
  const int physical_width = ::GetDeviceCaps(dc, PHYSICALWIDTH);
  const int physical_height = ::GetDeviceCaps(dc, PHYSICALHEIGHT);
  const int printable_width = ::GetDeviceCaps(dc, HORZRES);
  const int printable_height = ::GetDeviceCaps(dc, VERTRES);
  const int offset_x = std::max(0, static_cast<int>(
                                      ::GetDeviceCaps(dc, PHYSICALOFFSETX)));
  const int offset_y = std::max(0, static_cast<int>(
                                      ::GetDeviceCaps(dc, PHYSICALOFFSETY)));
  ::DeleteDC(dc);

  if (dpi_x <= 0 || dpi_y <= 0 || physical_width <= 0 ||
      physical_height <= 0 || printable_width <= 0 ||
      printable_height <= 0) {
    return false;
  }

  data->printer_id = printer_id;
  data->printer_name = printer_id;
  static std::atomic<uint64_t> sequence{0};
  data->configuration_version =
      L"win-" + std::to_wstring(sequence.fetch_add(1) + 1) + L"-" +
      std::to_wstring(static_cast<uint64_t>(::GetTickCount64()));
  data->paper_id = L"default";
  data->paper_name = L"\u9ED8\u8BA4\u7EB8\u5F20";
  data->paper_width_mm =
      static_cast<double>(physical_width) / dpi_x * kMillimetersPerInch;
  data->paper_height_mm =
      static_cast<double>(physical_height) / dpi_y * kMillimetersPerInch;
  data->printable_left_mm =
      static_cast<double>(offset_x) / dpi_x * kMillimetersPerInch;
  data->printable_top_mm =
      static_cast<double>(offset_y) / dpi_y * kMillimetersPerInch;
  data->printable_width_mm =
      static_cast<double>(printable_width) / dpi_x * kMillimetersPerInch;
  data->printable_height_mm =
      static_cast<double>(printable_height) / dpi_y * kMillimetersPerInch;
  data->dpi_x = dpi_x;
  data->dpi_y = dpi_y;
  data->landscape =
      have_devmode && devmode != nullptr &&
      devmode->dmOrientation == DMORIENT_LANDSCAPE;
  data->duplex_supported = false;
  data->color_supported = false;
  data->duplex = false;
  data->color = false;
  data->option_width_mm = data->paper_width_mm;
  data->option_height_mm = data->paper_height_mm;
  if (have_devmode && devmode != nullptr) {
    data->devmode = effective_devmode;
  }
  data->offset_x = offset_x;
  data->offset_y = offset_y;
  data->printable_width = printable_width;
  data->printable_height = printable_height;
  return true;
}

const flutter::EncodableMap* Arguments(
    const flutter::MethodCall<flutter::EncodableValue>& call) {
  return std::get_if<flutter::EncodableMap>(call.arguments());
}

std::string StringArg(const flutter::EncodableMap& map, const char* key) {
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) return std::string();
  if (const auto* value = std::get_if<std::string>(&found->second)) {
    return *value;
  }
  return std::string();
}

bool BoolArg(const flutter::EncodableMap& map, const char* key) {
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) return false;
  if (const auto* value = std::get_if<bool>(&found->second)) return *value;
  return false;
}

bool IntArg(const flutter::EncodableMap& map, const char* key, int* value) {
  const auto found = map.find(flutter::EncodableValue(key));
  if (found == map.end()) return false;
  if (const auto* number = std::get_if<int32_t>(&found->second)) {
    *value = *number;
    return true;
  }
  if (const auto* number = std::get_if<int64_t>(&found->second)) {
    if (*number < INT32_MIN || *number > INT32_MAX) return false;
    *value = static_cast<int>(*number);
    return true;
  }
  return false;
}

bool ParsePlacements(const flutter::EncodableMap& arguments,
                     std::vector<PrintPagePlacement>* placements) {
  const auto found = arguments.find(flutter::EncodableValue("placements"));
  if (found == arguments.end()) return false;
  const auto* list = std::get_if<flutter::EncodableList>(&found->second);
  if (list == nullptr || list->size() > 10000) return false;
  placements->clear();
  placements->reserve(list->size());
  for (const auto& item : *list) {
    const auto* map = std::get_if<flutter::EncodableMap>(&item);
    if (map == nullptr) return false;
    PrintPagePlacement placement;
    if (!IntArg(*map, "placementIndex", &placement.placement_index) ||
        !IntArg(*map, "xPx", &placement.x_px) ||
        !IntArg(*map, "yPx", &placement.y_px) ||
        !IntArg(*map, "widthPx", &placement.width_px) ||
        !IntArg(*map, "heightPx", &placement.height_px) ||
        !IntArg(*map, "rasterWidth", &placement.raster_width) ||
        !IntArg(*map, "rasterHeight", &placement.raster_height) ||
        placement.raster_width < 1 || placement.raster_height < 1) {
      return false;
    }
    placements->push_back(placement);
  }
  return true;
}

bool IsSyntheticVirtualPrinter(const std::wstring& name) {
  HANDLE printer = nullptr;
  if (!::OpenPrinterW(const_cast<LPWSTR>(name.c_str()), &printer, nullptr)) {
    return false;
  }
  DWORD needed = 0;
  ::GetPrinterW(printer, 2, nullptr, 0, &needed);
  if (needed == 0 || needed > 1024 * 1024) {
    ::ClosePrinter(printer);
    return false;
  }
  std::vector<BYTE> buffer(needed);
  const BOOL read =
      ::GetPrinterW(printer, 2, buffer.data(), needed, &needed);
  ::ClosePrinter(printer);
  if (!read) return false;
  const auto* info =
      reinterpret_cast<const PRINTER_INFO_2W*>(buffer.data());
  if (info->pDriverName == nullptr || info->pPortName == nullptr) return false;
  const bool driver =
      ::CompareStringOrdinal(info->pDriverName, -1, L"Microsoft Print To PDF",
                             -1, TRUE) == CSTR_EQUAL;
  const bool port = ::CompareStringOrdinal(info->pPortName, -1, L"PORTPROMPT:",
                                          -1, TRUE) == CSTR_EQUAL;
  const bool shared = (info->Attributes & PRINTER_ATTRIBUTE_SHARED) != 0;
  return driver && port && !shared;
}

bool IsSyntheticOutputPath(const std::wstring& path) {
  if (path.empty() || path.size() > 32000) return false;
  wchar_t full[32768];
  const DWORD length = ::GetFullPathNameW(
      path.c_str(), static_cast<DWORD>(std::size(full)), full, nullptr);
  if (length == 0 || length >= std::size(full)) return false;
  std::wstring normalized(full, length);
  if (normalized.find(L':', 2) != std::wstring::npos) return false;
  const auto slash = normalized.find_last_of(L"\\/");
  if (slash == std::wstring::npos || slash == 0) return false;
  const std::wstring extension = normalized.substr(slash);
  if (extension.size() < 4 ||
      ::CompareStringOrdinal(extension.c_str() + extension.size() - 4, 4,
                             L".pdf", 4, TRUE) != CSTR_EQUAL) {
    return false;
  }
  const DWORD attributes = ::GetFileAttributesW(normalized.c_str());
  if (attributes != INVALID_FILE_ATTRIBUTES) return false;
  const std::wstring parent = normalized.substr(0, slash);
  const DWORD parent_attributes = ::GetFileAttributesW(parent.c_str());
  if (parent_attributes == INVALID_FILE_ATTRIBUTES ||
      (parent_attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
    return false;
  }
  wchar_t temp[32768];
  const DWORD temp_length =
      ::GetTempPathW(static_cast<DWORD>(std::size(temp)), temp);
  if (temp_length == 0 || temp_length >= std::size(temp)) return false;
  wchar_t temp_full[32768];
  const DWORD temp_full_length = ::GetFullPathNameW(
      temp, static_cast<DWORD>(std::size(temp_full)), temp_full, nullptr);
  if (temp_full_length == 0 || temp_full_length >= std::size(temp_full)) {
    return false;
  }
  std::wstring temp_root(temp_full, temp_full_length);
  if (!temp_root.empty() && temp_root.back() != L'\\' &&
      temp_root.back() != L'/') {
    temp_root.push_back(L'\\');
  }
  if (normalized.size() <= temp_root.size()) return false;
  return ::CompareStringOrdinal(normalized.c_str(),
                                static_cast<int>(temp_root.size()),
                                temp_root.c_str(),
                                static_cast<int>(temp_root.size()), TRUE) ==
         CSTR_EQUAL;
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
  return "failed";
}

flutter::EncodableValue ListPrintersResult() {
  std::vector<PrinterEntry> printers;
  if (!EnumeratePrinters(&printers)) {
    return flutter::EncodableValue(flutter::EncodableList());
  }
  flutter::EncodableList list;
  for (const auto& printer : printers) {
    flutter::EncodableMap item;
    const std::string name = [&]() {
      const int length = ::WideCharToMultiByte(
          CP_UTF8, WC_ERR_INVALID_CHARS, printer.name.data(),
          static_cast<int>(printer.name.size()), nullptr, 0, nullptr, nullptr);
      if (length <= 0) return std::string();
      std::string utf8(static_cast<size_t>(length), '\0');
      if (::WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS,
                                printer.name.data(),
                                static_cast<int>(printer.name.size()),
                                utf8.data(), length, nullptr, nullptr) <= 0) {
        return std::string();
      }
      return utf8;
    }();
    item[flutter::EncodableValue("id")] = flutter::EncodableValue(name);
    item[flutter::EncodableValue("name")] = flutter::EncodableValue(name);
    item[flutter::EncodableValue("isDefault")] =
        flutter::EncodableValue(printer.is_default);
    item[flutter::EncodableValue("isSimulated")] =
        flutter::EncodableValue(false);
    list.emplace_back(flutter::EncodableValue(std::move(item)));
  }
  return flutter::EncodableValue(std::move(list));
}

bool QueryResult(const flutter::EncodableMap& arguments,
                 flutter::EncodableValue* value) {
  const std::wstring printer_id =
      Utf16FromUtf8(StringArg(arguments, "printerId"));
  if (printer_id.empty()) return false;
  const bool landscape = BoolArg(arguments, "landscape");
  CapabilityData data;
  if (!QueryCapabilities(printer_id, landscape, &data)) return false;

  flutter::EncodableMap map;
  map[flutter::EncodableValue("printerId")] =
      flutter::EncodableValue(Utf16ToUtf8(data.printer_id));
  map[flutter::EncodableValue("printerName")] =
      flutter::EncodableValue(Utf16ToUtf8(data.printer_name));
  map[flutter::EncodableValue("configurationVersion")] =
      flutter::EncodableValue(Utf16ToUtf8(data.configuration_version));
  map[flutter::EncodableValue("paperId")] =
      flutter::EncodableValue(Utf16ToUtf8(data.paper_id));
  map[flutter::EncodableValue("paperName")] =
      flutter::EncodableValue(Utf16ToUtf8(data.paper_name));
  map[flutter::EncodableValue("paperWidthMm")] =
      flutter::EncodableValue(data.paper_width_mm);
  map[flutter::EncodableValue("paperHeightMm")] =
      flutter::EncodableValue(data.paper_height_mm);
  map[flutter::EncodableValue("printableLeftMm")] =
      flutter::EncodableValue(data.printable_left_mm);
  map[flutter::EncodableValue("printableTopMm")] =
      flutter::EncodableValue(data.printable_top_mm);
  map[flutter::EncodableValue("printableWidthMm")] =
      flutter::EncodableValue(data.printable_width_mm);
  map[flutter::EncodableValue("printableHeightMm")] =
      flutter::EncodableValue(data.printable_height_mm);
  map[flutter::EncodableValue("dpiX")] =
      flutter::EncodableValue(data.dpi_x);
  map[flutter::EncodableValue("dpiY")] =
      flutter::EncodableValue(data.dpi_y);
  map[flutter::EncodableValue("landscape")] =
      flutter::EncodableValue(data.landscape);
  map[flutter::EncodableValue("duplexSupported")] =
      flutter::EncodableValue(data.duplex_supported);
  map[flutter::EncodableValue("colorSupported")] =
      flutter::EncodableValue(data.color_supported);
  map[flutter::EncodableValue("duplex")] =
      flutter::EncodableValue(data.duplex);
  map[flutter::EncodableValue("color")] =
      flutter::EncodableValue(data.color);

  flutter::EncodableMap paper;
  paper[flutter::EncodableValue("id")] =
      flutter::EncodableValue(Utf16ToUtf8(data.paper_id));
  paper[flutter::EncodableValue("name")] =
      flutter::EncodableValue(Utf16ToUtf8(data.paper_name));
  paper[flutter::EncodableValue("widthMm")] =
      flutter::EncodableValue(data.option_width_mm);
  paper[flutter::EncodableValue("heightMm")] =
      flutter::EncodableValue(data.option_height_mm);
  paper[flutter::EncodableValue("isDefault")] =
      flutter::EncodableValue(true);
  flutter::EncodableList papers;
  papers.emplace_back(flutter::EncodableValue(std::move(paper)));
  map[flutter::EncodableValue("paperOptions")] =
      flutter::EncodableValue(std::move(papers));
  {
    StoredConfiguration configuration;
    configuration.version = data.configuration_version;
    configuration.printer_id = data.printer_id;
    configuration.devmode = data.devmode;
    configuration.offset_x = data.offset_x;
    configuration.offset_y = data.offset_y;
    configuration.printable_width = data.printable_width;
    configuration.printable_height = data.printable_height;
    configuration.dpi_x = static_cast<int>(data.dpi_x);
    configuration.dpi_y = static_cast<int>(data.dpi_y);
    configuration.landscape = data.landscape;
    std::lock_guard<std::mutex> lock(g_state_mutex);
    g_configurations[printer_id] = std::move(configuration);
  }
  *value = flutter::EncodableValue(std::move(map));
  return true;
}

std::shared_ptr<PrintJob> FindJob(const std::string& id) {
  std::lock_guard<std::mutex> lock(g_state_mutex);
  const auto found = g_jobs.find(id);
  if (found == g_jobs.end()) return nullptr;
  return found->second;
}

bool StartJobResult(const flutter::EncodableMap& arguments,
                    flutter::EncodableValue* value, std::string* error_code,
                    std::string* error_message) {
  const std::wstring printer =
      Utf16FromUtf8(StringArg(arguments, "printerId"));
  const std::wstring version =
      Utf16FromUtf8(StringArg(arguments, "configurationVersion"));
  if (printer.empty() || version.empty()) {
    *error_code = "print_invalid";
    *error_message = "invalid print job";
    return false;
  }
  std::vector<PrintPagePlacement> placements;
  if (!ParsePlacements(arguments, &placements)) {
    *error_code = "print_invalid";
    *error_message = "invalid placements";
    return false;
  }
  int copies = 1;
  if (arguments.find(flutter::EncodableValue("copies")) != arguments.end() &&
      !IntArg(arguments, "copies", &copies)) {
    *error_code = "print_invalid";
    *error_message = "invalid copies";
    return false;
  }
  const std::string output_utf8 = StringArg(arguments, "syntheticOutputPath");
  const std::wstring output_path = Utf16FromUtf8(output_utf8);
  if (!output_utf8.empty() && output_path.empty()) {
    *error_code = "print_test_device";
    *error_message = "invalid synthetic output path";
    return false;
  }
  if (!output_path.empty()) {
#ifdef LUMALEAF_PRINT_TEST
    if (!IsSyntheticVirtualPrinter(printer) ||
        !IsSyntheticOutputPath(output_path)) {
      *error_code = "print_test_device";
      *error_message = "synthetic device or output rejected";
      return false;
    }
#else
    *error_code = "print_test_device";
    *error_message = "synthetic output unavailable";
    return false;
#endif
  } else if (!BoolArg(arguments, "printPermissionKnown")) {
    *error_code = "print_permission";
    *error_message = "print permission unknown";
    return false;
  }

  StoredConfiguration configuration;
  {
    std::lock_guard<std::mutex> lock(g_state_mutex);
    const auto found = g_configurations.find(printer);
    if (found == g_configurations.end() ||
        found->second.version != version) {
      *error_code = "print_config";
      *error_message = "printer configuration changed";
      return false;
    }
    if (g_jobs.size() >= kMaxActiveJobs) {
      *error_code = "print_busy";
      *error_message = "too many print jobs";
      return false;
    }
    configuration = found->second;
  }

  PrintJobOptions options;
  options.printer_name = printer;
  options.devmode = configuration.devmode;
  options.output_path = output_path;
  options.copies = copies;
  options.physical_offset_x = configuration.offset_x;
  options.physical_offset_y = configuration.offset_y;
  options.printable_width = configuration.printable_width;
  options.printable_height = configuration.printable_height;
  options.placements = std::move(placements);
  const std::string title = StringArg(arguments, "title");
  if (!title.empty()) {
    const std::wstring wide_title = Utf16FromUtf8(title);
    if (!wide_title.empty()) options.document_title = wide_title;
  }

  std::wstring job_error;
  auto job = PrintJob::Start(std::move(options), &job_error);
  if (!job) {
    *error_code = "print_invalid";
    *error_message = Utf16ToUtf8(job_error);
    if (error_message->empty()) *error_message = "print job rejected";
    return false;
  }
  const std::string id =
      "job-" + std::to_string(++g_job_sequence);
  {
    std::lock_guard<std::mutex> lock(g_state_mutex);
    g_jobs[id] = job;
  }
  *value = flutter::EncodableValue(id);
  return true;
}

flutter::EncodableValue StatusMap(const PrintJobStatus& status) {
  flutter::EncodableMap map;
  map[flutter::EncodableValue("state")] =
      flutter::EncodableValue(StateName(status.state));
  map[flutter::EncodableValue("placementsSubmitted")] =
      flutter::EncodableValue(status.placements_submitted);
  map[flutter::EncodableValue("printedPages")] =
      flutter::EncodableValue(status.printed_pages);
  map[flutter::EncodableValue("lastPlacement")] =
      flutter::EncodableValue(status.last_placement);
  map[flutter::EncodableValue("failedPlacement")] =
      flutter::EncodableValue(status.failed_placement);
  map[flutter::EncodableValue("cancelRequested")] =
      flutter::EncodableValue(status.cancel_requested);
  map[flutter::EncodableValue("error")] =
      flutter::EncodableValue(Utf16ToUtf8(status.error));
  return flutter::EncodableValue(std::move(map));
}

}  // namespace

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> CreateChannel(
    flutter::BinaryMessenger* messenger) {
  auto channel =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          messenger, "lumaleaf/windows_printing",
          &flutter::StandardMethodCodec::GetInstance());
  channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result) {
        if (call.method_name() == "listPrinters") {
          result->Success(ListPrintersResult());
          return;
        }
        if (call.method_name() == "queryCapabilities") {
          const flutter::EncodableMap* arguments = Arguments(call);
          flutter::EncodableValue value;
          if (arguments == nullptr || !QueryResult(*arguments, &value)) {
            result->Error("print_backend", "printer unavailable");
            return;
          }
          result->Success(value);
          return;
        }
        if (call.method_name() == "startJob") {
          const flutter::EncodableMap* arguments = Arguments(call);
          flutter::EncodableValue value;
          std::string code;
          std::string message;
          if (arguments == nullptr ||
              !StartJobResult(*arguments, &value, &code, &message)) {
            result->Error(code.empty() ? "print_backend" : code,
                          message.empty() ? "printer unavailable" : message);
            return;
          }
          result->Success(value);
          return;
        }
        if (call.method_name() == "jobStatus") {
          const flutter::EncodableMap* arguments = Arguments(call);
          if (arguments == nullptr) {
            result->Error("print_invalid", "invalid job status request");
            return;
          }
          const auto job = FindJob(StringArg(*arguments, "jobId"));
          if (job == nullptr) {
            result->Error("print_job_missing", "print job not found");
            return;
          }
          result->Success(StatusMap(job->Status()));
          return;
        }
        if (call.method_name() == "addPage") {
          const flutter::EncodableMap* arguments = Arguments(call);
          if (arguments == nullptr) {
            result->Error("print_invalid", "invalid page request");
            return;
          }
          const auto job = FindJob(StringArg(*arguments, "jobId"));
          if (job == nullptr) {
            result->Error("print_job_missing", "print job not found");
            return;
          }
          int placement = 0;
          int width = 0;
          int height = 0;
          const auto bytes_it =
              arguments->find(flutter::EncodableValue("rgba"));
          const auto* bytes =
              bytes_it == arguments->end()
                  ? nullptr
                  : std::get_if<std::vector<uint8_t>>(&bytes_it->second);
          if (bytes == nullptr ||
              !IntArg(*arguments, "placementIndex", &placement) ||
              !IntArg(*arguments, "widthPx", &width) ||
              !IntArg(*arguments, "heightPx", &height)) {
            result->Error("print_invalid", "invalid page data");
            return;
          }
          std::wstring error;
          if (!job->EnqueuePage(placement, width, height, bytes->data(),
                                bytes->size(), &error)) {
            result->Error("print_page", Utf16ToUtf8(error));
            return;
          }
          result->Success();
          return;
        }
        if (call.method_name() == "commitJob" ||
            call.method_name() == "cancelJob" ||
            call.method_name() == "disposeJob") {
          const flutter::EncodableMap* arguments = Arguments(call);
          if (arguments == nullptr) {
            result->Error("print_invalid", "invalid job request");
            return;
          }
          const std::string id = StringArg(*arguments, "jobId");
          const auto job = FindJob(id);
          if (job == nullptr) {
            result->Error("print_job_missing", "print job not found");
            return;
          }
          if (call.method_name() == "commitJob") {
            job->RequestCommit();
          } else if (call.method_name() == "cancelJob") {
            job->RequestCancel();
          } else {
            job->RequestCancel();
            std::lock_guard<std::mutex> lock(g_state_mutex);
            g_jobs.erase(id);
          }
          result->Success();
          return;
        }
        result->NotImplemented();
      });
  return channel;
}

}  // namespace printing
