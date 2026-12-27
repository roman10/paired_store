#ifndef PAIRED_STORE_ANNOUNCER_H_
#define PAIRED_STORE_ANNOUNCER_H_

#include <gio/gio.h>

#include <functional>
#include <memory>
#include <string>

// Announces the listener that Dart runs, through Avahi over D-Bus. Avahi never
// receives a pairing code or any device's credentials.
//
// Everything happens on the main thread.
class Announcer : public std::enable_shared_from_this<Announcer> {
 public:
  // Hears null when the service is announced, or else a code for what failed.
  using Done = std::function<void(const char* error)>;

  ~Announcer();

  // Announces only this. What was announced before is withdrawn.
  void Announce(const std::string& type, const std::string& name, guint16 port,
                Done done);
  void Withdraw();

 private:
  struct Step;

  void WatchAvahi();
  void Publish();
  void Add();
  void OnGroupState(gint32 state);
  void DropGroup();
  void OnFailure();
  void Fail(const char* error);
  void Answer(const char* error);

  // Calls Avahi and gives [then] the answer, or null if it failed. If
  // something else was asked for meanwhile, [then] isn't called.
  void Call(const std::string& path, const char* interface, const char* method,
            GVariant* arguments, std::function<void(GVariant* answer)> then);
  static void OnAnswer(GObject* source, GAsyncResult* result, gpointer data);

  static void OnAvahi(GDBusConnection* connection, const gchar* name,
                      const gchar* owner, gpointer data);
  static void OnAvahiGone(GDBusConnection* connection, const gchar* name,
                          gpointer data);
  static void OnSignal(GDBusConnection* connection, const gchar* sender,
                       const gchar* path, const gchar* interface,
                       const gchar* signal, GVariant* arguments, gpointer data);

  GDBusConnection* bus_ = nullptr;
  guint watch_ = 0, signals_ = 0, timeout_ = 0;
  std::string type_, name_;
  guint16 port_ = 0;  // 0 if nothing is to be announced.

  // Avahi's object for what is announced, or empty.
  std::string group_;
  bool is_announced_ = false;

  // Rises whenever an answer that is still to come doesn't count any more.
  guint64 attempt_ = 0;
  Done done_;
};

#endif  // PAIRED_STORE_ANNOUNCER_H_
