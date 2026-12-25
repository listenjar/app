#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "instance.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Opened again, say by the sign-in page's link or a shared one: hand it to
  // the window there is.
  if (FocusRunningInstance(command_line_arguments)) {
    return EXIT_SUCCESS;
  }
  RegisterUrlScheme();
  RegisterNotifier();
  // Released by Windows when the process exits, however it exits.
  ::CreateMutexW(nullptr, FALSE, kAppMutex);

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  // A link that opened the app reaches main() (lib/shared_links.dart).
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Listenjar", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  // "Restart to update" (lib/patch_notice.dart): the window and its engine
  // are gone, so the new process finds no window to hand over to, and starts
  // on the patch this one downloaded.
  if (window.restart()) {
    StartAgain();
  }
  return EXIT_SUCCESS;
}
