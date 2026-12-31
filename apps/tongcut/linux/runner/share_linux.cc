// Linux share/reveal via D-Bus (see share_linux.h).

#include "share_linux.h"

#include <gio/gfiledescriptorbased.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>

#include <cstring>

namespace {

constexpr int kDbusTimeoutMs = 3000;

FlValue* ResultMap(const char* outcome, const char* message) {
  FlValue* map = fl_value_new_map();
  fl_value_set_string_take(map, "outcome", fl_value_new_string(outcome));
  fl_value_set_string_take(map, "message", fl_value_new_string(message));
  return map;
}

// org.freedesktop.FileManager1.ShowItems(as uris, s startup_id)
bool TryFileManagerShowItems(GDBusConnection* bus, const char* uri,
                             GError** error) {
  g_autoptr(GVariantBuilder) builder =
      g_variant_builder_new(G_VARIANT_TYPE("as"));
  g_variant_builder_add(builder, "s", uri);
  g_autoptr(GVariant) result = g_dbus_connection_call_sync(
      bus, "org.freedesktop.FileManager1",
      "/org/freedesktop/FileManager1", "org.freedesktop.FileManager1",
      "ShowItems", g_variant_new("(ass)", builder, ""),
      nullptr, G_DBUS_CALL_FLAGS_NONE, kDbusTimeoutMs, nullptr, error);
  return result != nullptr;
}

// org.freedesktop.portal.OpenURI.OpenFile(s parent_window,
//   h fd, a{sv} options) -> o handle. ask=true shows the
// application chooser instead of silently opening the
// default app — the closest portal equivalent of sharing.
bool TryPortalOpenFile(GDBusConnection* bus, const char* path,
                       GError** error) {
  g_autoptr(GFile) file = g_file_new_for_path(path);
  g_autoptr(GFileInputStream) stream = g_file_read(file, nullptr, error);
  if (stream == nullptr) return false;
  int fd = g_file_descriptor_based_get_fd(G_FILE_DESCRIPTOR_BASED(stream));
  if (fd < 0) {
    g_set_error(error, G_IO_ERROR, G_IO_ERROR_FAILED,
                "could not get a file descriptor for the portal");
    return false;
  }
  g_autoptr(GUnixFDList) fd_list = g_unix_fd_list_new();
  int fd_index = g_unix_fd_list_append(fd_list, fd, error);
  if (fd_index < 0) return false;
  g_autoptr(GVariantBuilder) options =
      g_variant_builder_new(G_VARIANT_TYPE("a{sv}"));
  g_variant_builder_add(options, "{sv}", "ask",
                        g_variant_new_boolean(TRUE));
  g_autoptr(GVariant) result = g_dbus_connection_call_with_unix_fd_list_sync(
      bus, "org.freedesktop.portal.Desktop",
      "/org/freedesktop/portal/desktop",
      "org.freedesktop.portal.OpenURI", "OpenFile",
      g_variant_new("(sha{sv})", "", fd_index, options),
      G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, kDbusTimeoutMs,
      fd_list, nullptr, nullptr, error);
  return result != nullptr;
}

void ShareMethodCall(FlMethodChannel* /*channel*/, FlMethodCall* call,
                     gpointer /*user_data*/) {
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "shareFile") != 0) {
    response =
        FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
    fl_method_call_respond(call, response, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  const char* path = nullptr;
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* path_value = fl_value_lookup_string(args, "path");
    if (path_value != nullptr &&
        fl_value_get_type(path_value) == FL_VALUE_TYPE_STRING) {
      path = fl_value_get_string(path_value);
    }
  }
  if (path == nullptr || path[0] == '\0') {
    g_autoptr(FlValue) map = ResultMap("failed", "no file path given");
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  g_autoptr(GError) error = nullptr;
  g_autoptr(GDBusConnection) bus =
      g_bus_get_sync(G_BUS_TYPE_SESSION, nullptr, &error);
  if (bus == nullptr) {
    g_autoptr(FlValue) map = ResultMap(
        "failed", error != nullptr ? error->message : "no session bus");
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  g_autofree gchar* uri = g_filename_to_uri(path, nullptr, nullptr);
  if (uri != nullptr) {
    g_autoptr(GError) fm_error = nullptr;
    if (TryFileManagerShowItems(bus, uri, &fm_error)) {
      g_autoptr(FlValue) map = ResultMap(
          "fileManager",
          "opened the file manager with the file selected");
      response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
      fl_method_call_respond(call, response, nullptr);
      return;
    }
  }

  g_autoptr(GError) portal_error = nullptr;
  if (TryPortalOpenFile(bus, path, &portal_error)) {
    g_autoptr(FlValue) map = ResultMap(
        "portalOpenWith",
        "opened the system app chooser (xdg-desktop-portal)");
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
    fl_method_call_respond(call, response, nullptr);
    return;
  }

  g_autoptr(FlValue) map = ResultMap(
      "failed",
      portal_error != nullptr
          ? portal_error->message
          : "no file manager or portal answered on the session bus");
  response = FL_METHOD_RESPONSE(fl_method_success_response_new(map));
  fl_method_call_respond(call, response, nullptr);
}

}  // namespace

FlMethodChannel* share_linux_register(FlBinaryMessenger* messenger) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  FlMethodChannel* channel = fl_method_channel_new(
      messenger, "au.parmtech.tongcut/share", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(channel, ShareMethodCall,
                                            nullptr, nullptr);
  return channel;
}
