#include "instance.h"

#include <windows.h>

#include <string>

bool FocusRunningInstance(const std::vector<std::string>& links) {
  HWND window = ::FindWindowW(kWindowClassName, nullptr);
  if (window == nullptr) {
    return false;
  }
  for (const std::string& link : links) {
    COPYDATASTRUCT data{kOpenLink, static_cast<DWORD>(link.size()),
                        const_cast<char*>(link.data())};
    ::SendMessageW(window, WM_COPYDATA, 0, reinterpret_cast<LPARAM>(&data));
  }
  if (::IsIconic(window)) {
    ::ShowWindow(window, SW_RESTORE);
  } else if (!::IsWindowVisible(window)) {
    ::ShowWindow(window, SW_SHOW);
  }
  // The browser that opened the link is in the foreground and started this
  // process, which may therefore hand the foreground on.
  ::SetForegroundWindow(window);
  return true;
}

bool StartAgain() {
  // Longer than MAX_PATH where long paths are on.
  std::wstring path(32768, L'\0');
  DWORD length =
      ::GetModuleFileNameW(nullptr, path.data(), static_cast<DWORD>(path.size()));
  if (length == 0 || length == path.size()) {
    return false;
  }
  path.resize(length);
  // CreateProcessW may write to its command line.
  std::wstring command = L"\"" + path + L"\"";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!::CreateProcessW(path.c_str(), command.data(), nullptr, nullptr, FALSE, 0,
                        nullptr, nullptr, &startup, &process)) {
    return false;
  }
  ::CloseHandle(process.hThread);
  ::CloseHandle(process.hProcess);
  return true;
}

namespace {

bool SetValue(HKEY root, const std::wstring& key, const wchar_t* name,
              const std::wstring& value) {
  HKEY handle;
  if (::RegCreateKeyExW(root, key.c_str(), 0, nullptr, 0, KEY_SET_VALUE,
                        nullptr, &handle, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  LSTATUS status = ::RegSetValueExW(
      handle, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()),
      static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t)));
  ::RegCloseKey(handle);
  return status == ERROR_SUCCESS;
}

}  // namespace

void RegisterUrlScheme() {
  wchar_t path[MAX_PATH];
  DWORD length = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (length == 0 || length == MAX_PATH) {
    return;
  }
  const std::wstring key = std::wstring(L"Software\\Classes\\") + kUrlScheme;
  SetValue(HKEY_CURRENT_USER, key, nullptr, L"URL:Listenjar");
  SetValue(HKEY_CURRENT_USER, key, L"URL Protocol", L"");
  SetValue(HKEY_CURRENT_USER, key + L"\\shell\\open\\command", nullptr,
           L"\"" + std::wstring(path, length) + L"\" \"%1\"");
}

void RegisterNotifier() {
  wchar_t path[MAX_PATH];
  DWORD length = ::GetModuleFileNameW(nullptr, path, MAX_PATH);
  if (length == 0 || length == MAX_PATH) {
    return;
  }
  const std::wstring exe(path, length);
  const std::wstring key =
      std::wstring(L"Software\\Classes\\AppUserModelId\\") + kNotifierId;
  SetValue(HKEY_CURRENT_USER, key, L"DisplayName", L"Listenjar");
  // The icon CMake installed in data/.
  SetValue(HKEY_CURRENT_USER, key, L"IconUri",
           exe.substr(0, exe.find_last_of(L'\\')) + L"\\data\\app_icon.png");
}
