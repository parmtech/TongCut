#include "my_application.h"

#include <flutter_linux/flutter_linux.h>

#include "flutter/generated_plugin_registrant.h"
#include "share_linux.h"
#include "native_crash_linux.h"
#include "voice_recorder_linux.h"

// Slice 8 OS file drag-drop (au.parmtech.tongcut/file_drop):
// text/uri-list drops on the Flutter view become real paths for
// Dart, which probes/validates like a picked import.
static FlMethodChannel* file_drop_channel = NULL;

static void file_drop_invoke_state(gboolean active) {
  if (file_drop_channel == NULL) return;
  g_autoptr(FlValue) map = fl_value_new_map();
  fl_value_set_string_take(map, "active", fl_value_new_bool(active));
  fl_method_channel_invoke_method(file_drop_channel, "dragState", map,
                                  NULL, NULL, NULL);
}

static gboolean file_drop_motion(GtkWidget* /*widget*/,
                                 GdkDragContext* context, gint /*x*/,
                                 gint /*y*/, guint time,
                                 gpointer /*data*/) {
  gdk_drag_status(context, GDK_ACTION_COPY, time);
  file_drop_invoke_state(TRUE);
  return TRUE;
}

static void file_drop_leave(GtkWidget* /*widget*/,
                            GdkDragContext* /*context*/, guint /*time*/,
                            gpointer /*data*/) {
  file_drop_invoke_state(FALSE);
}

static void file_drop_received(GtkWidget* /*widget*/,
                               GdkDragContext* context, gint /*x*/,
                               gint /*y*/,
                               GtkSelectionData* selection_data,
                               guint /*info*/, guint time,
                               gpointer /*data*/) {
  gchar** uris = gtk_selection_data_get_uris(selection_data);
  g_autoptr(FlValue) map = fl_value_new_map();
  g_autoptr(FlValue) paths = fl_value_new_list();
  gint refused = 0;
  if (uris != NULL) {
    for (gchar** uri = uris; *uri != NULL; uri++) {
      g_autoptr(GError) error = NULL;
      gchar* path = g_filename_from_uri(*uri, NULL, &error);
      if (path != NULL) {
        fl_value_append_take(paths, fl_value_new_string(path));
        g_free(path);
      } else {
        refused++;
      }
    }
    g_strfreev(uris);
  }
  fl_value_set_string_take(map, "paths", fl_value_ref(paths));
  fl_value_set_string_take(map, "nativeRefused",
                           fl_value_new_int(refused));
  if (file_drop_channel != NULL) {
    fl_method_channel_invoke_method(file_drop_channel, "filesDropped",
                                    map, NULL, NULL, NULL);
  }
  gtk_drag_finish(context, TRUE, FALSE, time);
}

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "tongcut");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  // Voiceover microphone channel (audio slice 3, ALSA capture).
  // Kept alive for the process lifetime.
  static FlMethodChannel* voice_recorder_channel =
      voice_recorder_linux_register(
          fl_engine_get_binary_messenger(fl_view_get_engine(view)));
  (void)voice_recorder_channel;

  // Slice B Linux share/reveal (FileManager1 ShowItems, then
  // xdg-desktop-portal OpenURI ask-chooser; Dart fallback
  // covers total failure and labels it).
  static FlMethodChannel* share_channel = share_linux_register(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)));
  (void)share_channel;
  // Slice C (9.4) native crash capture channel; Dart arms it
  // only with the user's opt-in consent.
  static FlMethodChannel* native_crash_channel =
      native_crash_linux_register(
          fl_engine_get_binary_messenger(fl_view_get_engine(view)));
  (void)native_crash_channel;

  // Slice 8 file drag-drop receiver on the Flutter view.
  {
    g_autoptr(FlStandardMethodCodec) codec =
        fl_standard_method_codec_new();
    file_drop_channel = fl_method_channel_new(
        fl_engine_get_binary_messenger(fl_view_get_engine(view)),
        "au.parmtech.tongcut/file_drop", FL_METHOD_CODEC(codec));
    static const GtkTargetEntry drop_targets[] = {
        {(gchar*)"text/uri-list", 0, 0},
    };
    gtk_drag_dest_set(GTK_WIDGET(view), GTK_DEST_DEFAULT_ALL,
                      drop_targets, 1, GDK_ACTION_COPY);
    g_signal_connect(view, "drag-motion",
                     G_CALLBACK(file_drop_motion), NULL);
    g_signal_connect(view, "drag-leave",
                     G_CALLBACK(file_drop_leave), NULL);
    g_signal_connect(view, "drag-data-received",
                     G_CALLBACK(file_drop_received), NULL);
  }

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
