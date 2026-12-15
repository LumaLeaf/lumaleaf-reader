#include "print_service.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>
#include <winspool.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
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
  bool print_permission_known = false;
  double option_width_mm = 0;
  double option_height_mm = 0;
};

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
  data->print_permission_known = false;
  data->option_width_mm = data->paper_width_mm;
  data->option_height_mm = data->paper_height_mm;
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
  map[flutter::EncodableValue("printPermissionKnown")] =
      flutter::EncodableValue(data.print_permission_known);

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
  *value = flutter::EncodableValue(std::move(map));
  return true;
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
        result->NotImplemented();
      });
  return channel;
}

}  // namespace printing
