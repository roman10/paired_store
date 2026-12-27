#include "announcer.h"

#include <utility>

namespace {

constexpr char kAvahi[] = "org.freedesktop.Avahi";
constexpr char kServer[] = "org.freedesktop.Avahi.Server";
constexpr char kGroup[] = "org.freedesktop.Avahi.EntryGroup";
constexpr guint kTimeoutSeconds = 5;

// From avahi-common/defs.h.
constexpr gint32 kServerRunning = 2;
constexpr gint32 kGroupEstablished = 2, kGroupCollision = 3, kGroupFailure = 4;
constexpr gint32 kAnyInterface = -1, kAnyProtocol = -1;

}  // namespace

struct Announcer::Step {
  std::weak_ptr<Announcer> announcer;
  guint64 attempt;
  bool makes_group;
  std::function<void(GVariant*)> then;
};

Announcer::~Announcer() {
  if (timeout_ != 0) g_source_remove(timeout_);
  if (watch_ != 0) g_bus_unwatch_name(watch_);
  if (bus_ != nullptr) {
    DropGroup();
    if (signals_ != 0) g_dbus_connection_signal_unsubscribe(bus_, signals_);
    g_object_unref(bus_);
  }
}

void Announcer::Announce(const std::string& type, const std::string& name,
                         guint16 port, Done done) {
  if (is_announced_ && type == type_ && name == name_ && port == port_) {
    return done(nullptr);
  }
  Withdraw();
  type_ = type;
  name_ = name;
  port_ = port;
  done_ = std::move(done);
  timeout_ = g_timeout_add_seconds(
      kTimeoutSeconds,
      [](gpointer data) -> gboolean {
        auto* self = static_cast<Announcer*>(data);
        self->timeout_ = 0;
        self->Fail("lan_discovery_timeout");
        return G_SOURCE_REMOVE;
      },
      this);

  if (bus_ != nullptr) return Publish();
  auto* step = new Step{shared_from_this(), attempt_, false, nullptr};
  g_bus_get(
      G_BUS_TYPE_SYSTEM, nullptr,
      [](GObject*, GAsyncResult* result, gpointer data) {
        std::unique_ptr<Step> step(static_cast<Step*>(data));
        g_autoptr(GError) error = nullptr;
        g_autoptr(GDBusConnection) bus = g_bus_get_finish(result, &error);
        auto self = step->announcer.lock();
        if (self == nullptr) return;
        if (bus != nullptr && self->bus_ == nullptr) {
          self->bus_ = G_DBUS_CONNECTION(g_object_ref(bus));
          // Otherwise the app would end together with the bus.
          g_dbus_connection_set_exit_on_close(bus, FALSE);
          self->WatchAvahi();
        }
        if (step->attempt != self->attempt_) return;
        if (self->bus_ == nullptr) return self->Fail("lan_discovery_failed");
        self->Publish();
      },
      step);
}

void Announcer::Withdraw() {
  port_ = 0;
  attempt_++;
  DropGroup();
  if (done_) Answer("lan_discovery_cancelled");
}

void Announcer::Fail(const char* error) {
  port_ = 0;
  attempt_++;
  DropGroup();
  Answer(error);
}

void Announcer::Answer(const char* error) {
  if (timeout_ != 0) g_source_remove(timeout_);
  timeout_ = 0;
  // It may ask for something else at once.
  if (const Done done = std::exchange(done_, nullptr)) done(error);
}

void Announcer::DropGroup() {
  is_announced_ = false;
  if (group_.empty()) return;
  g_dbus_connection_call(bus_, kAvahi, group_.c_str(), kGroup, "Free", nullptr,
                         nullptr, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, nullptr,
                         nullptr, nullptr);
  group_.clear();
}

void Announcer::WatchAvahi() {
  signals_ = g_dbus_connection_signal_subscribe(
      bus_, kAvahi, nullptr, "StateChanged", nullptr, nullptr,
      G_DBUS_SIGNAL_FLAGS_NONE, OnSignal, this, nullptr);
  watch_ = g_bus_watch_name_on_connection(bus_, kAvahi,
                                          G_BUS_NAME_WATCHER_FLAGS_NONE,
                                          OnAvahi, OnAvahiGone, this, nullptr);
}

// Avahi was restarted, and knows nothing of what it announced before.
void Announcer::OnAvahi(GDBusConnection*, const gchar*, const gchar*,
                        gpointer data) {
  auto* self = static_cast<Announcer*>(data);
  // While somebody waits, a call that starts Avahi is on its way already.
  if (self->port_ != 0 && !self->done_ && self->group_.empty()) {
    self->Publish();
  }
}

void Announcer::OnAvahiGone(GDBusConnection*, const gchar*, gpointer data) {
  auto* self = static_cast<Announcer*>(data);
  // The first call starts it, so there is nothing to give up yet.
  if (self->group_.empty()) return;
  self->attempt_++;
  self->group_.clear();
  self->is_announced_ = false;
  if (self->done_) self->Fail("lan_discovery_failed");
}

void Announcer::Publish() {
  attempt_++;
  DropGroup();
  Call("/", kServer, "EntryGroupNew", nullptr, [this](GVariant* answer) {
    const gchar* path = nullptr;
    g_variant_get(answer, "(&o)", &path);
    group_ = path;
    Add();
  });
}

void Announcer::Add() {
  // Without a domain and a host, Avahi takes its own. Clients search for this
  // exact name, and Avahi never renames a service by itself.
  GVariant* service = g_variant_new(
      "(iiussssqaay)", kAnyInterface, kAnyProtocol, 0u, name_.c_str(),
      type_.c_str(), "", "", port_, nullptr);
  Call(group_, kGroup, "AddService", service, [this](GVariant*) {
    // [OnGroupState] hears how it went.
    Call(group_, kGroup, "Commit", nullptr, [](GVariant*) {});
  });
}

void Announcer::Call(const std::string& path, const char* interface,
                     const char* method, GVariant* arguments,
                     std::function<void(GVariant*)> then) {
  auto* step = new Step{shared_from_this(), attempt_,
                        g_str_equal(method, "EntryGroupNew") == TRUE,
                        std::move(then)};
  g_dbus_connection_call(bus_, kAvahi, path.c_str(), interface, method,
                         arguments, nullptr, G_DBUS_CALL_FLAGS_NONE,
                         kTimeoutSeconds * 1000, nullptr, OnAnswer, step);
}

void Announcer::OnAnswer(GObject* source, GAsyncResult* result, gpointer data) {
  std::unique_ptr<Step> step(static_cast<Step*>(data));
  auto* bus = G_DBUS_CONNECTION(source);
  g_autoptr(GError) error = nullptr;
  g_autoptr(GVariant) answer =
      g_dbus_connection_call_finish(bus, result, &error);
  auto self = step->announcer.lock();
  if (self == nullptr || step->attempt != self->attempt_) {
    if (answer != nullptr && step->makes_group) {
      // Nobody else knows of it, and Avahi keeps it for as long as the app runs.
      const gchar* path = nullptr;
      g_variant_get(answer, "(&o)", &path);
      g_dbus_connection_call(bus, kAvahi, path, kGroup, "Free", nullptr,
                             nullptr, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1,
                             nullptr, nullptr, nullptr);
    }
    return;
  }
  if (answer != nullptr) return step->then(answer);
  g_warning("Avahi can't announce this device: %s", error->message);
  self->OnFailure();
}

void Announcer::OnFailure() {
  if (done_) return Fail("lan_discovery_failed");
  // It was announced before, so Dart counts on it. It is again as soon as Avahi
  // says that it runs.
  attempt_++;
  DropGroup();
}

void Announcer::OnSignal(GDBusConnection*, const gchar*, const gchar* path,
                         const gchar* interface, const gchar*,
                         GVariant* arguments, gpointer data) {
  auto* self = static_cast<Announcer*>(data);
  if (!g_variant_is_of_type(arguments, G_VARIANT_TYPE("(is)"))) return;
  gint32 state = 0;
  g_variant_get(arguments, "(i&s)", &state, nullptr);
  if (g_str_equal(interface, kGroup)) {
    if (!self->group_.empty() && self->group_ == path) {
      self->OnGroupState(state);
    }
  } else if (g_str_equal(interface, kServer) && state == kServerRunning &&
             self->port_ != 0 && !self->done_) {
    // This computer has another name on the network now, and what is announced
    // still has the old one.
    self->Publish();
  }
}

void Announcer::OnGroupState(gint32 state) {
  switch (state) {
    case kGroupEstablished:
      is_announced_ = true;
      return Answer(nullptr);
    case kGroupCollision:
    case kGroupFailure:
      // Another device has this name. The host ID in it makes that unlikely.
      return OnFailure();
    default:
      return;
  }
}
