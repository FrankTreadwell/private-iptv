#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/encodable_value.h>

#include <memory>
#include <string>

#include "win32_window.h"

#include <shellapi.h>

// Posted by a second launch of the exe to bring this one out of the tray.
constexpr const wchar_t kShowMessageName[] = L"PrivateIPTV.ShowWindow";

// A window that hosts the Flutter view and lives in the system tray: closing
// it only hides it, so the sync server keeps serving the phone and TV.
// "Quit" in the tray menu ends the program.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

  // Start in the tray instead of showing the window (--tray).
  void SetStartHidden(bool hidden) { start_hidden_ = hidden; }

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  void AddTrayIcon();
  void RemoveTrayIcon();
  void ShowFromTray();
  void HideToTray();
  void ShowTrayMenu();
  void Notify(const std::wstring& title, const std::wstring& text);
  void Quit();

  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;

  // private_iptv/window: tells Dart when the window goes to / comes back
  // from the tray (so video stops while hidden).
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> window_channel_;

  NOTIFYICONDATAW tray_ = {};
  bool tray_added_ = false;
  bool start_hidden_ = false;
  bool quitting_ = false;
  bool hint_shown_ = false;
  UINT taskbar_created_ = 0;
  UINT show_message_ = 0;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
