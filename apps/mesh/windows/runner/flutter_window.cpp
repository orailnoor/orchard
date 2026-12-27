#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <functional>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"

namespace {

// Carries a heap-allocated std::function to the platform thread.
constexpr UINT kRunOnPlatformThread = WM_APP + 47;

std::wstring Wide(const flutter::EncodableMap& map, const char* key) {
  const auto entry = map.find(flutter::EncodableValue(key));
  if (entry == map.end()) return {};
  const auto text = std::get_if<std::string>(&entry->second);
  if (!text || text->empty()) return {};
  const int size = static_cast<int>(text->size());
  std::wstring wide(
      MultiByteToWideChar(CP_UTF8, 0, text->data(), size, nullptr, 0), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text->data(), size, wide.data(),
                      static_cast<int>(wide.size()));
  return wide;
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
  RegisterDirectNetwork();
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

void FlutterWindow::RegisterDirectNetwork() {
  using flutter::EncodableMap;
  using flutter::EncodableValue;
  direct_network_ = std::make_unique<DirectNetwork>();
  direct_channel_ = std::make_unique<flutter::MethodChannel<EncodableValue>>(
      flutter_controller_->engine()->messenger(), "orchard_mesh/direct_network",
      &flutter::StandardMethodCodec::GetInstance());
  direct_channel_->SetMethodCallHandler(
      [this](const auto& call,
             std::unique_ptr<flutter::MethodResult<EncodableValue>> result) {
        const auto& method = call.method_name();
        if (method == "leave") {
          direct_network_->Leave();
          result->Success();
          return;
        }
        const auto args = std::get_if<EncodableMap>(call.arguments());
        if (!args || (method != "create" && method != "join")) {
          result->NotImplemented();
          return;
        }
        std::shared_ptr<flutter::MethodResult<EncodableValue>> reply =
            std::move(result);
        const EncodableMap network = *args;
        const HWND window = GetHandle();
        // Replies arrive on worker threads. Flutter needs the platform thread.
        auto done = [reply, network, window](std::string error) {
          auto task = new std::function<void()>([reply, network, error] {
            if (error.empty()) {
              reply->Success(EncodableValue(network));
            } else {
              reply->Error("direct_network", error);
            }
          });
          if (!PostMessage(window, kRunOnPlatformThread, 0,
                           reinterpret_cast<LPARAM>(task))) {
            delete task;
          }
        };
        const auto name = Wide(network, "name");
        const auto password = Wide(network, "password");
        if (method == "create") {
          direct_network_->Create(name, password, done);
        } else {
          direct_network_->Join(name, password, done);
        }
      });
}

void FlutterWindow::OnDestroy() {
  direct_channel_ = nullptr;
  direct_network_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (message == kRunOnPlatformThread) {
    std::unique_ptr<std::function<void()>> task(
        reinterpret_cast<std::function<void()>*>(lparam));
    if (flutter_controller_) (*task)();
    return 0;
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
