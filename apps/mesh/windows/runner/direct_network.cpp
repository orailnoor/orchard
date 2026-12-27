#include "direct_network.h"

#include <windows.h>
#include <wlanapi.h>
#include <winrt/Windows.Devices.Enumeration.h>
#include <winrt/Windows.Devices.WiFiDirect.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.h>

#include <atomic>
#include <chrono>
#include <mutex>
#include <thread>
#include <vector>

namespace wfd = winrt::Windows::Devices::WiFiDirect;

struct DirectNetwork::State {
  std::mutex mutex;
  // Incremented by Leave so work started earlier cannot take effect later.
  int generation = 0;
  bool active = false;
  wfd::WiFiDirectAdvertisementPublisher publisher{nullptr};
  wfd::WiFiDirectConnectionListener listener{nullptr};
  std::vector<wfd::WiFiDirectDevice> clients;
  std::wstring profile;
  std::wstring previous;
  // The network Leave is reconnecting to, which may take a few seconds.
  std::wstring restoring;
  GUID adapter{};
};

namespace {

using Reply = DirectNetwork::Reply;

constexpr char kLocationHelp[] =
    "Turn on Location for desktop apps in Windows Settings, then try again.";

// Wraps a reply that several asynchronous events may race to send.
Reply Once(Reply reply) {
  auto sent = std::make_shared<std::atomic<bool>>(false);
  return [sent, reply = std::move(reply)](std::string error) {
    if (!sent->exchange(true)) reply(std::move(error));
  };
}

struct Wlan {
  HANDLE handle = nullptr;
  Wlan() {
    DWORD version = 0;
    if (WlanOpenHandle(2, nullptr, &version, &handle) != ERROR_SUCCESS) handle = nullptr;
  }
  ~Wlan() {
    if (handle) WlanCloseHandle(handle, nullptr);
  }
};

std::wstring EscapeXml(const std::wstring& text) {
  std::wstring out;
  for (wchar_t c : text) {
    switch (c) {
      case L'&': out += L"&amp;"; break;
      case L'<': out += L"&lt;"; break;
      case L'>': out += L"&gt;"; break;
      case L'"': out += L"&quot;"; break;
      case L'\'': out += L"&apos;"; break;
      default: out += c;
    }
  }
  return out;
}

// Returns the connected profile name, or an empty string.
std::wstring ConnectedProfile(HANDLE wlan, const GUID& adapter, DWORD* status) {
  DWORD size = 0;
  WLAN_CONNECTION_ATTRIBUTES* info = nullptr;
  *status = WlanQueryInterface(wlan, &adapter, wlan_intf_opcode_current_connection, nullptr,
                               &size, reinterpret_cast<void**>(&info), nullptr);
  if (*status != ERROR_SUCCESS || !info) return {};
  std::wstring name =
      info->isState == wlan_interface_state_connected ? info->strProfileName : L"";
  WlanFreeMemory(info);
  return name;
}

}  // namespace

DirectNetwork::DirectNetwork() : state_(std::make_shared<State>()) {}
DirectNetwork::~DirectNetwork() { Leave(); }

void DirectNetwork::Create(const std::wstring& name, const std::wstring& password, Reply reply) {
  reply = Once(std::move(reply));
  try {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->active) return reply("A direct network is already in use.");
    std::weak_ptr<State> weak = state_;

    wfd::WiFiDirectConnectionListener listener;
    listener.ConnectionRequested([weak](auto const&, auto const& args) {
      try {
        // Windows drops a legacy client unless its device object stays alive.
        auto request = args.GetConnectionRequest();
        auto device = wfd::WiFiDirectDevice::FromIdAsync(request.DeviceInformation().Id()).get();
        auto state = weak.lock();
        if (!state || !device) return;
        std::lock_guard<std::mutex> guard(state->mutex);
        if (state->publisher) state->clients.push_back(device);
      } catch (...) {
        // Only this client fails to connect.
      }
    });

    wfd::WiFiDirectAdvertisementPublisher publisher;
    auto advertisement = publisher.Advertisement();
    advertisement.IsAutonomousGroupOwnerEnabled(true);
    auto legacy = advertisement.LegacySettings();
    legacy.IsEnabled(true);
    legacy.Ssid(winrt::hstring(name));
    winrt::Windows::Security::Credentials::PasswordCredential credential;
    credential.Password(winrt::hstring(password));
    legacy.Passphrase(credential);
    publisher.StatusChanged([reply](auto const&, auto const& args) {
      if (args.Status() == wfd::WiFiDirectAdvertisementPublisherStatus::Started) {
        reply("");
      } else if (args.Status() == wfd::WiFiDirectAdvertisementPublisherStatus::Aborted) {
        reply("Windows could not create the network. Turn on Wi-Fi, or create it on an Android device.");
      }
    });
    state_->listener = listener;
    state_->publisher = publisher;
    state_->active = true;
    publisher.Start();
  } catch (...) {
    reply("This Wi-Fi adapter cannot create a direct network. Create it on an Android device.");
    return;
  }
  std::thread([reply] {
    std::this_thread::sleep_for(std::chrono::seconds(15));
    reply("Creating the network timed out. Check that Wi-Fi is on.");
  }).detach();
}

void DirectNetwork::Join(const std::wstring& name, const std::wstring& password, Reply reply) {
  reply = Once(std::move(reply));
  int generation;
  {
    std::lock_guard<std::mutex> lock(state_->mutex);
    if (state_->active) return reply("A direct network is already in use.");
    state_->active = true;
    generation = state_->generation;
  }
  std::thread([state = state_, name, password, reply, generation] {
    Wlan wlan;
    WLAN_INTERFACE_INFO_LIST* list = nullptr;
    if (!wlan.handle || WlanEnumInterfaces(wlan.handle, nullptr, &list) != ERROR_SUCCESS ||
        !list || list->dwNumberOfItems == 0) {
      if (list) WlanFreeMemory(list);
      return reply("No Wi-Fi adapter was found.");
    }
    // Prefer the adapter in use, then any that is ready.
    DWORD chosen = 0;
    bool ready = false;
    for (DWORD i = 0; i < list->dwNumberOfItems; ++i) {
      const auto status = list->InterfaceInfo[i].isState;
      if (status == wlan_interface_state_connected) {
        chosen = i;
        break;
      }
      if (!ready && status != wlan_interface_state_not_ready) {
        chosen = i;
        ready = true;
      }
    }
    const GUID adapter = list->InterfaceInfo[chosen].InterfaceGuid;
    WlanFreeMemory(list);

    // A separate name avoids clashing with a profile the person saved themselves.
    const std::wstring profile = L"Orchard Mesh " + name;
    const auto ssid = EscapeXml(name);
    const std::wstring xml =
        L"<?xml version=\"1.0\"?><WLANProfile "
        L"xmlns=\"http://www.microsoft.com/networking/WLAN/profile/v1\"><name>" + EscapeXml(profile) +
        L"</name><SSIDConfig><SSID><name>" + ssid +
        L"</name></SSID></SSIDConfig><connectionType>ESS</connectionType>"
        L"<connectionMode>manual</connectionMode><MSM><security><authEncryption>"
        L"<authentication>WPA2PSK</authentication><encryption>AES</encryption>"
        L"<useOneX>false</useOneX></authEncryption><sharedKey><keyType>passPhrase</keyType>"
        L"<protected>false</protected><keyMaterial>" + EscapeXml(password) +
        L"</keyMaterial></sharedKey></security></MSM></WLANProfile>";
    DWORD status = 0;
    {
      std::lock_guard<std::mutex> lock(state->mutex);
      if (state->generation != generation) return reply("Joining was cancelled.");
      state->previous = ConnectedProfile(wlan.handle, adapter, &status);
      // Stop before changing Wi-Fi if the current network cannot be restored.
      if (status == ERROR_ACCESS_DENIED) return reply(kLocationHelp);
      if (state->previous.empty()) state->previous = state->restoring;
      state->restoring.clear();
      state->adapter = adapter;
      DWORD reason = 0;
      if (WlanSetProfile(wlan.handle, &adapter, WLAN_PROFILE_USER, xml.c_str(), nullptr, TRUE,
                         nullptr, &reason) != ERROR_SUCCESS) {
        return reply("Windows rejected the network name or password.");
      }
      state->profile = profile;
    }

    WLAN_CONNECTION_PARAMETERS connect{};
    connect.wlanConnectionMode = wlan_connection_mode_profile;
    connect.strProfile = profile.c_str();
    connect.dot11BssType = dot11_BSS_type_infrastructure;
    // A new network can take a few scans to appear, so ask more than once.
    for (int i = 0; i < 60; ++i) {
      {
        std::lock_guard<std::mutex> lock(state->mutex);
        if (state->generation != generation) return reply("Joining was cancelled.");
        if (i % 16 == 0) {
          WlanScan(wlan.handle, &adapter, nullptr, nullptr, nullptr);
          if (WlanConnect(wlan.handle, &adapter, &connect, nullptr) != ERROR_SUCCESS && i > 0) {
            return reply("Windows could not use this Wi-Fi adapter. Check that Wi-Fi is on.");
          }
        }
      }
      std::this_thread::sleep_for(std::chrono::milliseconds(500));
      if (ConnectedProfile(wlan.handle, adapter, &status) == profile) return reply("");
      if (status == ERROR_ACCESS_DENIED) {
        return reply(kLocationHelp);
      }
    }
    reply("Could not join. Check the name and password, and keep the devices close.");
  }).detach();
}

void DirectNetwork::Leave() {
  std::lock_guard<std::mutex> lock(state_->mutex);
  ++state_->generation;
  try {
    if (state_->publisher) state_->publisher.Stop();
  } catch (...) {
    // The adapter may already be gone.
  }
  state_->clients.clear();
  state_->publisher = nullptr;
  state_->listener = nullptr;
  if (!state_->profile.empty()) {
    Wlan wlan;
    if (wlan.handle) {
      WlanDeleteProfile(wlan.handle, &state_->adapter, state_->profile.c_str(), nullptr);
      if (!state_->previous.empty() && state_->previous != state_->profile) {
        WLAN_CONNECTION_PARAMETERS back{};
        back.wlanConnectionMode = wlan_connection_mode_profile;
        back.strProfile = state_->previous.c_str();
        back.dot11BssType = dot11_BSS_type_infrastructure;
        WlanConnect(wlan.handle, &state_->adapter, &back, nullptr);
      }
    }
  }
  state_->profile.clear();
  if (!state_->previous.empty()) state_->restoring = state_->previous;
  state_->previous.clear();
  state_->active = false;
}
