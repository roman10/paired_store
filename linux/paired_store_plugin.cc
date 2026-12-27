#include "include/paired_store/paired_store_plugin.h"

#include <cerrno>
#include <cstring>
#include <memory>

#include "announcer.h"
#include "local_addresses.h"

static void respond(FlMethodCall* call, FlMethodResponse* response) {
  g_autoptr(FlMethodResponse) owned = response;
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond(call, owned, &error)) {
    g_warning("paired_store couldn't answer: %s", error->message);
  }
}

static FlMethodResponse* success(FlValue* value = nullptr) {
  return FL_METHOD_RESPONSE(fl_method_success_response_new(value));
}

static FlMethodResponse* failure(const char* code,
                                 const char* message = nullptr) {
  return FL_METHOD_RESPONSE(
      fl_method_error_response_new(code, message, nullptr));
}

// Null if it isn't there or doesn't match.
static const gchar* text_argument(FlValue* arguments, const char* key,
                                  const char* pattern) {
  FlValue* value = fl_value_lookup_string(arguments, key);
  if (value == nullptr || fl_value_get_type(value) != FL_VALUE_TYPE_STRING) {
    return nullptr;
  }
  const gchar* text = fl_value_get_string(value);
  return g_regex_match_simple(pattern, text, G_REGEX_DOLLAR_ENDONLY,
                              static_cast<GRegexMatchFlags>(0))
             ? text
             : nullptr;
}

static void advertise(Announcer& announcer, FlMethodCall* call) {
  FlValue* arguments = fl_method_call_get_args(call);
  if (fl_value_get_type(arguments) != FL_VALUE_TYPE_MAP) {
    return respond(call, failure("invalid_argument"));
  }
  const gchar* type =
      text_argument(arguments, "type", "^_[A-Za-z0-9-]{1,15}\\._tcp$");
  const gchar* name = text_argument(arguments, "name", "^[A-Za-z0-9_-]{1,63}$");
  FlValue* port = fl_value_lookup_string(arguments, "port");
  if (type == nullptr || name == nullptr || port == nullptr ||
      fl_value_get_type(port) != FL_VALUE_TYPE_INT ||
      fl_value_get_int(port) < 1 || fl_value_get_int(port) > 65535) {
    return respond(call, failure("invalid_argument"));
  }
  std::shared_ptr<FlMethodCall> kept(FL_METHOD_CALL(g_object_ref(call)),
                                     g_object_unref);
  announcer.Announce(type, name, static_cast<guint16>(fl_value_get_int(port)),
                     [kept](const char* error) {
                       respond(kept.get(),
                               error == nullptr ? success() : failure(error));
                     });
}

static void on_call(FlMethodChannel*, FlMethodCall* call, gpointer data) {
  Announcer& announcer = **static_cast<std::shared_ptr<Announcer>*>(data);
  const gchar* method = fl_method_call_get_name(call);
  if (strcmp(method, "advertise") == 0) {
    advertise(announcer, call);
  } else if (strcmp(method, "stop") == 0) {
    announcer.Withdraw();
    respond(call, success());
  } else if (strcmp(method, "localAddresses") == 0) {
    g_autoptr(FlValue) addresses = local_addresses();
    respond(call, addresses == nullptr
                      ? failure("lan_addresses_failed", g_strerror(errno))
                      : success(addresses));
  } else {
    respond(call,
            FL_METHOD_RESPONSE(fl_method_not_implemented_response_new()));
  }
}

void paired_store_plugin_register_with_registrar(FlPluginRegistrar* registrar) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel =
      fl_method_channel_new(fl_plugin_registrar_get_messenger(registrar),
                            "paired_store", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      channel, on_call,
      new std::shared_ptr<Announcer>(std::make_shared<Announcer>()),
      [](gpointer data) {
        delete static_cast<std::shared_ptr<Announcer>*>(data);
      });
}
