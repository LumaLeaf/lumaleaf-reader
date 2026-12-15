#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "pdf_association.h"
#include "win32_window.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // Narrow channel for the .pdf association status and the settings jump.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      pdf_association_channel_;

  // Fixed queue channel for single-instance file handoff.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      window_open_queue_channel_;

  // Printer enumeration and confirmed printable geometry.
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      printing_channel_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
