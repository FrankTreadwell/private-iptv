#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

constexpr UINT kTrayCallback = WM_APP + 1;
// Dart asked to exit (an update is about to replace the app's files).
constexpr UINT kQuitRequest = WM_APP + 2;
constexpr UINT kTrayId = 1;
constexpr UINT kMenuOpen = 1001;
constexpr UINT kMenuQuit = 1002;

std::wstring Utf16FromUtf8(const std::string& s) {
  if (s.empty()) return std::wstring();
  int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(n > 0 ? n : 0, L'\0');
  if (n > 0) MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), n);
  return out;
}

}  // namespace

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
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  window_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "private_iptv/window",
      &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "quit") {
          result->Success();
          // Not from inside the channel callback: that would tear down the
          // engine while it is still dispatching this call.
          PostMessage(GetHandle(), kQuitRequest, 0, 0);
          return;
        }
        if (call.method_name() != "notify") {
          result->NotImplemented();
          return;
        }
        std::string title, text;
        if (const auto* m = std::get_if<flutter::EncodableMap>(call.arguments())) {
          auto get = [m](const char* k) {
            auto it = m->find(flutter::EncodableValue(k));
            if (it == m->end()) return std::string();
            const auto* s = std::get_if<std::string>(&it->second);
            return s ? *s : std::string();
          };
          title = get("title");
          text = get("text");
        }
        Notify(Utf16FromUtf8(title), Utf16FromUtf8(text));
        result->Success();
      });

  taskbar_created_ = RegisterWindowMessageW(L"TaskbarCreated");
  show_message_ = RegisterWindowMessageW(kShowMessageName);
  AddTrayIcon();

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (!start_hidden_) this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  RemoveTrayIcon();
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::AddTrayIcon() {
  tray_.cbSize = sizeof(tray_);
  tray_.hWnd = GetHandle();
  tray_.uID = kTrayId;
  tray_.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
  tray_.uCallbackMessage = kTrayCallback;
  tray_.hIcon = static_cast<HICON>(LoadImageW(
      GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON), IMAGE_ICON,
      GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0));
  wcscpy_s(tray_.szTip, L"Private IPTV (syncing your phone and TV)");
  tray_added_ = Shell_NotifyIconW(NIM_ADD, &tray_) != FALSE;
}

void FlutterWindow::RemoveTrayIcon() {
  if (!tray_added_) return;
  tray_.uFlags = 0;
  Shell_NotifyIconW(NIM_DELETE, &tray_);
  tray_added_ = false;
}

void FlutterWindow::ShowFromTray() {
  HWND hwnd = GetHandle();
  ShowWindow(hwnd, IsIconic(hwnd) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(hwnd);
  if (window_channel_) window_channel_->InvokeMethod("shown", nullptr);
}

void FlutterWindow::HideToTray() {
  if (!tray_added_) AddTrayIcon();
  if (!tray_added_) {
    // No tray (Explorer not running): minimizing is the closest we can get
    // without stopping sync.
    ShowWindow(GetHandle(), SW_MINIMIZE);
    return;
  }
  ShowWindow(GetHandle(), SW_HIDE);
  if (window_channel_) window_channel_->InvokeMethod("hidden", nullptr);
  if (!hint_shown_) {
    hint_shown_ = true;
    Notify(L"Private IPTV is still running",
           L"Your phone and TV keep syncing. Click the tray icon to open it, "
           L"or right-click it and choose Quit.");
  }
}

void FlutterWindow::Notify(const std::wstring& title, const std::wstring& text) {
  if (!tray_added_) return;
  NOTIFYICONDATAW n = tray_;
  n.uFlags = NIF_INFO;
  n.dwInfoFlags = NIIF_INFO | NIIF_NOSOUND;
  wcsncpy_s(n.szInfoTitle, title.c_str(), _TRUNCATE);
  wcsncpy_s(n.szInfo, text.c_str(), _TRUNCATE);
  Shell_NotifyIconW(NIM_MODIFY, &n);
}

void FlutterWindow::ShowTrayMenu() {
  HMENU menu = CreatePopupMenu();
  AppendMenuW(menu, MF_STRING, kMenuOpen, L"Open Private IPTV");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kMenuQuit, L"Quit (stops syncing)");
  SetMenuDefaultItem(menu, kMenuOpen, FALSE);
  POINT pt;
  GetCursorPos(&pt);
  HWND hwnd = GetHandle();
  SetForegroundWindow(hwnd);  // so the menu closes when clicking elsewhere
  UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTBUTTON,
                            pt.x, pt.y, 0, hwnd, nullptr);
  PostMessage(hwnd, WM_NULL, 0, 0);
  DestroyMenu(menu);
  if (cmd == kMenuOpen) ShowFromTray();
  if (cmd == kMenuQuit) Quit();
}

void FlutterWindow::Quit() {
  quitting_ = true;
  RemoveTrayIcon();
  DestroyWindow(GetHandle());  // WM_DESTROY ends the message loop
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Tray handling comes first so plugins can't swallow the close.
  if (message == WM_CLOSE && !quitting_) {
    HideToTray();
    return 0;
  }
  if (message == kQuitRequest) {
    Quit();
    return 0;
  }
  if (message == kTrayCallback) {
    switch (LOWORD(lparam)) {
      case WM_LBUTTONUP:
      case WM_LBUTTONDBLCLK:
      case NIN_BALLOONUSERCLICK:
        ShowFromTray();
        break;
      case WM_RBUTTONUP:
      case WM_CONTEXTMENU:
        ShowTrayMenu();
        break;
    }
    return 0;
  }
  if (taskbar_created_ != 0 && message == taskbar_created_) {
    // Explorer restarted: the old icon is gone.
    tray_added_ = false;
    AddTrayIcon();
    return 0;
  }
  if (show_message_ != 0 && message == show_message_) {
    ShowFromTray();
    return 0;
  }
  if (message == WM_ENDSESSION && wparam) {
    // Logging off / shutting down: leave no ghost icon behind.
    RemoveTrayIcon();
  }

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
