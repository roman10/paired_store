#include "local_addresses.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>

#include <climits>
#include <fstream>
#include <sstream>
#include <string>

// The interface that leads to the rest of the world, or empty.
static std::string default_interface() {
  std::ifstream routes("/proc/net/route");
  std::string line, best;
  long best_metric = LONG_MAX;
  std::getline(routes, line);  // The names of the columns.
  while (std::getline(routes, line)) {
    std::istringstream columns(line);
    std::string name, destination, gateway, flags, references, uses, mask;
    long metric = 0;
    if (columns >> name >> destination >> gateway >> flags >> references >>
            uses >> metric >> mask &&
        destination == "00000000" && mask == "00000000" &&
        metric < best_metric) {
      best = name;
      best_metric = metric;
    }
  }
  return best;
}

// Whether it is a network card, and not made by software, as those of
// containers and virtual machines are.
static bool is_card(const std::string& name) {
  const std::string device = "/sys/class/net/" + name + "/device";
  return g_file_test(device.c_str(), G_FILE_TEST_EXISTS);
}

FlValue* local_addresses() {
  ifaddrs* interfaces = nullptr;
  if (getifaddrs(&interfaces) != 0) return nullptr;
  const std::string first = default_interface();

  FlValue* found = fl_value_new_list();
  for (const bool is_first : {true, false}) {
    for (ifaddrs* it = interfaces; it != nullptr; it = it->ifa_next) {
      const std::string name = it->ifa_name;
      const unsigned up = IFF_UP | IFF_RUNNING;
      if (it->ifa_addr == nullptr || it->ifa_addr->sa_family != AF_INET ||
          (it->ifa_flags & up) != up || (it->ifa_flags & IFF_LOOPBACK) != 0 ||
          (name == first) != is_first) {
        continue;
      }
      char address[INET_ADDRSTRLEN];
      const auto* ipv4 = reinterpret_cast<sockaddr_in*>(it->ifa_addr);
      if (inet_ntop(AF_INET, &ipv4->sin_addr, address, sizeof(address)) ==
          nullptr) {
        continue;
      }
      const bool has_card = is_card(name);
      FlValue* entry = fl_value_new_map();
      fl_value_set_string_take(entry, "address", fl_value_new_string(address));
      fl_value_set_string_take(entry, "interface",
                               fl_value_new_string(name.c_str()));
      fl_value_set_string_take(entry, "wifi", fl_value_new_bool(has_card));
      fl_value_set_string_take(
          entry, "broadcast",
          fl_value_new_bool((it->ifa_flags & IFF_BROADCAST) != 0));
      fl_value_set_string_take(
          entry, "pointToPoint",
          fl_value_new_bool((it->ifa_flags & IFF_POINTOPOINT) != 0));
      // A bridge that a card is part of has the default route. Those that lead
      // only to containers and virtual machines don't.
      fl_value_set_string_take(entry, "excluded",
                               fl_value_new_bool(!has_card && !is_first));
      fl_value_append_take(found, entry);
    }
  }
  freeifaddrs(interfaces);
  return found;
}
