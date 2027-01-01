#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // The app run again as the virtual e-stim box's window (lib/ui/virtual_estim_window.dart)
  const bool coyote = !command_line_arguments.empty() && command_line_arguments[0] == "--virtual-coyote";

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  // Phone-shaped, as the app's laid out for a phone (the same as on Linux), but no bigger than the work area of
  // the screen it opens on. Sizes here are logical; Create scales them by the monitor's DPI.
  unsigned int width = 480, height = 900;
  {
    POINT target = {(LONG)origin.x, (LONG)origin.y};
    HMONITOR monitor = ::MonitorFromPoint(target, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info = {sizeof(MONITORINFO)};
    if (monitor != nullptr && ::GetMonitorInfo(monitor, &info)) {
      double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
      unsigned int room_w = (unsigned int)((info.rcWork.right - info.rcWork.left) / scale);
      unsigned int room_h = (unsigned int)((info.rcWork.bottom - info.rcWork.top) / scale);
      if (room_h > 80 && room_h - 80 < height) height = room_h - 80;
      if (room_w > 20 && room_w - 20 < width) width = room_w - 20;
    }
  }
  if (coyote) {
    width = 360;
    height = 400;
  }
  Win32Window::Size size(width, height);
  if (!window.Create(coyote ? L"DroneLab: Virtual Coyote" : L"DroneLab", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
