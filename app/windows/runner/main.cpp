#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

// Does what an update asks for, instead of opening a window. See
// crates/sharelink-bridge/src/tool.rs. Returns -1 to start as usual.
static int UpdateTool() {
  std::vector<std::string> arguments = GetCommandLineArguments();
  if (arguments.empty() || arguments[0].rfind("--sharelink-", 0) != 0) {
    return -1;
  }
  // Only from the folder of this program and from Windows itself.
  HMODULE library = ::LoadLibraryExW(
      L"sharelink_bridge.dll", nullptr,
      LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
  if (library == nullptr) {
    return 1;
  }
  using Tool = int32_t (*)();
  auto tool = reinterpret_cast<Tool>(
      ::GetProcAddress(library, "sharelink_update_tool"));
  return tool == nullptr ? 1 : tool();
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Before the console, which would replace the output that the update reads.
  int code = UpdateTool();
  if (code >= 0) {
    return code;
  }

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

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Sharelink", origin, size)) {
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
