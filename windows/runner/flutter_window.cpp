#include "flutter_window.h"

#include <optional>

#include <dwmapi.h>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  const COLORREF caption = RGB(47, 25, 53);
  const COLORREF caption_text = RGB(250, 238, 251);
  DwmSetWindowAttribute(GetHandle(), DWMWA_CAPTION_COLOR, &caption,
                        sizeof(caption));
  DwmSetWindowAttribute(GetHandle(), DWMWA_TEXT_COLOR, &caption_text,
                        sizeof(caption_text));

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
  reader_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "shelf/reader",
          &flutter::StandardMethodCodec::GetInstance());
  reader_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "setVisible" &&
        call.method_name() != "setFullscreen") {
      result->NotImplemented();
      return;
    }
    const auto* visible = std::get_if<bool>(call.arguments());
    if (!visible) {
      result->Error("argument", "Expected a visibility flag");
      return;
    }
    if (call.method_name() == "setFullscreen") {
      SetFullscreen(*visible);
      result->Success();
      return;
    }
    const HWND window = GetHandle();
    const LONG_PTR style = GetWindowLongPtr(window, GWL_STYLE);
    const LONG_PTR next_style = *visible ? style | WS_CAPTION : style & ~WS_CAPTION;
    if (next_style != style) {
      SetWindowLongPtr(window, GWL_STYLE, next_style);
      SetWindowPos(window, nullptr, 0, 0, 0, 0,
                   SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER |
                       SWP_NOACTIVATE);
    }
    result->Success();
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

void FlutterWindow::SetFullscreen(bool fullscreen) {
  const HWND window = GetHandle();
  if (fullscreen && windowed_style_ == 0) {
    MONITORINFO monitor = {};
    monitor.cbSize = sizeof(monitor);
    windowed_placement_.length = sizeof(windowed_placement_);
    if (!GetWindowPlacement(window, &windowed_placement_) ||
        !GetMonitorInfo(MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST),
                        &monitor)) {
      return;
    }
    windowed_style_ = GetWindowLongPtr(window, GWL_STYLE);
    SetWindowLongPtr(window, GWL_STYLE,
                     windowed_style_ & ~WS_OVERLAPPEDWINDOW);
    const RECT& bounds = monitor.rcMonitor;
    SetWindowPos(window, HWND_TOP, bounds.left, bounds.top,
                 bounds.right - bounds.left, bounds.bottom - bounds.top,
                 SWP_FRAMECHANGED | SWP_NOOWNERZORDER);
  } else if (!fullscreen && windowed_style_ != 0) {
    SetWindowLongPtr(window, GWL_STYLE, windowed_style_);
    windowed_style_ = 0;
    SetWindowPlacement(window, &windowed_placement_);
    SetWindowPos(window, nullptr, 0, 0, 0, 0,
                 SWP_FRAMECHANGED | SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER);
  }
}

void FlutterWindow::OnDestroy() {
  reader_channel_.reset();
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
