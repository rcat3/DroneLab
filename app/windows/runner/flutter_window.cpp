#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dronelab/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        HWND hwnd = GetHandle();
        HMONITOR monitor = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
        if (call.method_name() == "info") {
          RECT rect = {0, 0, 0, 0};
          ::GetWindowRect(hwnd, &rect);
          MONITORINFO info = {sizeof(MONITORINFO)};
          ::GetMonitorInfo(monitor, &info);
          flutter::EncodableMap m;
          m[flutter::EncodableValue("width")] = flutter::EncodableValue((int)((rect.right - rect.left) / scale));
          m[flutter::EncodableValue("height")] = flutter::EncodableValue((int)((rect.bottom - rect.top) / scale));
          m[flutter::EncodableValue("roomWidth")] =
              flutter::EncodableValue((int)((info.rcWork.right - info.rcWork.left) / scale));
          m[flutter::EncodableValue("roomHeight")] =
              flutter::EncodableValue((int)((info.rcWork.bottom - info.rcWork.top) / scale));
          m[flutter::EncodableValue("maximized")] = flutter::EncodableValue(::IsZoomed(hwnd) != FALSE);
          result->Success(flutter::EncodableValue(m));
        } else if (call.method_name() == "resize") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (args != nullptr && !::IsZoomed(hwnd)) {
            auto w = args->find(flutter::EncodableValue("width"));
            auto h = args->find(flutter::EncodableValue("height"));
            if (w != args->end() && h != args->end() && std::holds_alternative<int32_t>(w->second) &&
                std::holds_alternative<int32_t>(h->second)) {
              ::SetWindowPos(hwnd, nullptr, 0, 0, (int)(std::get<int32_t>(w->second) * scale),
                             (int)(std::get<int32_t>(h->second) * scale), SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
            }
          }
          result->Success();
        } else {
          result->NotImplemented();
        }
      });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
