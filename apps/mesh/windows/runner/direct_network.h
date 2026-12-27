#ifndef RUNNER_DIRECT_NETWORK_H_
#define RUNNER_DIRECT_NETWORK_H_

#include <functional>
#include <memory>
#include <string>

// Hosts a Wi-Fi Direct group that legacy WPA2 clients can join, or joins a
// network hosted by another Orchard Mesh device. Kept free of Flutter types
// because C++/WinRT needs exceptions, which the runner target disables.
class DirectNetwork {
 public:
  // An empty error means success. May be called on any thread, exactly once.
  using Reply = std::function<void(std::string error)>;

  DirectNetwork();
  ~DirectNetwork();
  void Create(const std::wstring& name, const std::wstring& password, Reply reply);
  void Join(const std::wstring& name, const std::wstring& password, Reply reply);
  void Leave();

 private:
  struct State;
  std::shared_ptr<State> state_;
};

#endif  // RUNNER_DIRECT_NETWORK_H_
