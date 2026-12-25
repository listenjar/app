#include "my_application.h"

#include <errno.h>
#include <flutter_linux/flutter_linux.h>
#include <string.h>

#include "flutter/generated_plugin_registrant.h"
#include "youtube_sign_in.h"

// One Listenjar window per build. The sign-in page in the browser opens
// <kUrlScheme>://sign-in (appScheme in lib/config.dart); the process the
// desktop starts for it activates the running instance over D-Bus, which
// presents its window, and exits. A <kUrlScheme>://open?url=… link, one of
// the app's addresses (<kUrlScheme>://podcasts/…, lib/links.dart), or a link
// as the argument, goes on to the running instance's Dart side
// (lib/shared_links.dart) the same way. Debug builds use their own scheme and
// application ID, so a dev build and an installed release don't take each
// other's links or windows.
#ifdef NDEBUG
static constexpr char kUrlScheme[] = "listenjar";
static constexpr char kApplicationId[] = APPLICATION_ID;
#else
static constexpr char kUrlScheme[] = "listenjar-dev";
static constexpr char kApplicationId[] = APPLICATION_ID ".dev";
#endif

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  // lib/shared_links.dart: links for Dart, held until it asks for them.
  FlMethodChannel* links;
  GPtrArray* pending_links;
  gboolean links_ready;
  // lib/wakelock.dart: the session's idle inhibitor, while one is held.
  FlMethodChannel* wakelock;
  guint idle_inhibitor;
  // lib/appearance.dart: the title bar's mode.
  FlMethodChannel* appearance;
  // lib/updates.dart: whether the app quit to start again ("restart").
  FlMethodChannel* updates;
  gboolean restart;
  // lib/notifications.dart: new episodes' notifications.
  FlMethodChannel* notifications;
  // lib/youtube_sign_in.dart: YouTube's sign-in page (youtube_sign_in.h).
  FlMethodChannel* youtube_sign_in;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// The action a notification's click runs, with its link.
static constexpr char kOpenLinkAction[] = "open-link";

// The icon CMake installed next to the executable, in data/; null if the
// executable can't be found.
static gchar* icon_path() {
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (executable == nullptr) {
    return nullptr;
  }
  g_autofree gchar* directory = g_path_get_dirname(executable);
  return g_build_filename(directory, "data", "app_icon.png", nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Hands a shared link to Dart, or holds it until Dart is listening.
static void send_link(MyApplication* self, const gchar* link) {
  if (self->links_ready && self->links != nullptr) {
    g_autoptr(FlValue) argument = fl_value_new_string(link);
    fl_method_channel_invoke_method(self->links, "open", argument, nullptr,
                                    nullptr, nullptr);
    return;
  }
  g_ptr_array_add(self->pending_links, g_strdup(link));
}

// Dart asks for the links that came before it listened ("pending").
static void links_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                          gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "pending") == 0) {
    g_autoptr(FlValue) list = fl_value_new_list();
    for (guint i = 0; i < self->pending_links->len; i++) {
      fl_value_append_take(
          list, fl_value_new_string(static_cast<const gchar*>(
                    g_ptr_array_index(self->pending_links, i))));
    }
    g_ptr_array_set_size(self->pending_links, 0);
    self->links_ready = TRUE;
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(list));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Dart keeps the screen on while a video plays full screen, or lets it sleep
// again ("keep"): one inhibitor at most, however often it's asked.
static void wakelock_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                             gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  if (strcmp(fl_method_call_get_name(call), "keep") == 0) {
    FlValue* args = fl_method_call_get_args(call);
    gboolean on = args != nullptr &&
                  fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                  fl_value_get_bool(args);
    GtkApplication* app = GTK_APPLICATION(self);
    if (on && self->idle_inhibitor == 0) {
      GList* windows = gtk_application_get_windows(app);
      // 0 where the session can't be asked: the screen sleeps as it would.
      self->idle_inhibitor = gtk_application_inhibit(
          app, windows != nullptr ? GTK_WINDOW(windows->data) : nullptr,
          GTK_APPLICATION_INHIBIT_IDLE, "Playing video");
    } else if (!on && self->idle_inhibitor != 0) {
      gtk_application_uninhibit(app, self->idle_inhibitor);
      self->idle_inhibitor = 0;
    }
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Dart says whether the app is dark ("set"), as it starts and whenever that
// changes: GTK's own title bar and menus are too, where the theme has both.
static void appearance_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                               gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(fl_method_call_get_name(call), "set") == 0 && args != nullptr &&
      fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* dark = fl_value_lookup_string(args, "dark");
    g_object_set(gtk_settings_get_default(),
                 "gtk-application-prefer-dark-theme",
                 dark != nullptr &&
                     fl_value_get_type(dark) == FL_VALUE_TYPE_BOOL &&
                     fl_value_get_bool(dark),
                 nullptr);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// Closes the window, which shuts the engine down, and quits, for main() to
// start the app again. In a turn of its own: the call that asked came through
// the view this destroys.
static gboolean restart_cb(gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  self->restart = TRUE;
  GList* windows =
      g_list_copy(gtk_application_get_windows(GTK_APPLICATION(self)));
  for (GList* window = windows; window != nullptr; window = window->next) {
    gtk_widget_destroy(GTK_WIDGET(window->data));
  }
  g_list_free(windows);
  g_application_quit(G_APPLICATION(self));
  return G_SOURCE_REMOVE;
}

// Linux has no updater of its own: Dart asks only whether the app can start
// itself again ("state"), onto a patch that waits, and to do it ("restart").
static void updates_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                            gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* method = fl_method_call_get_name(call);
  if (strcmp(method, "state") == 0) {
    g_autoptr(FlValue) state = fl_value_new_map();
    fl_value_set_string_take(state, "available", fl_value_new_bool(FALSE));
    fl_value_set_string_take(state, "restarts", fl_value_new_bool(TRUE));
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(state));
  } else if (strcmp(method, "restart") == 0) {
    g_idle_add(restart_cb, self);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

// |arguments|' string under |key|, or an empty one.
static const gchar* text_in(FlValue* arguments, const gchar* key) {
  FlValue* text = fl_value_lookup_string(arguments, key);
  return text != nullptr && fl_value_get_type(text) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(text)
             : "";
}

// Posts a new episode's notification ("show"), whose click opens its link as
// any link opened with Listenjar. The desktop asks the listener nothing, and
// says neither whether it shows them nor where to change that.
static void notifications_call_cb(FlMethodChannel* channel, FlMethodCall* call,
                                  gpointer user_data) {
  g_autoptr(FlMethodResponse) response = nullptr;
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(method, "access") == 0) {
    g_autoptr(FlValue) access = fl_value_new_string("on");
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(access));
  } else if (strcmp(method, "ask") == 0) {
    g_autoptr(FlValue) may = fl_value_new_bool(TRUE);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(may));
  } else if (strcmp(method, "show") == 0 && args != nullptr &&
             fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    const gchar* link = text_in(args, "link");
    g_autoptr(GNotification) notification =
        g_notification_new(text_in(args, "title"));
    g_notification_set_body(notification, text_in(args, "body"));
    g_autofree gchar* path = icon_path();
    if (path != nullptr) {
      g_autoptr(GFile) file = g_file_new_for_path(path);
      g_autoptr(GIcon) icon = g_file_icon_new(file);
      g_notification_set_icon(notification, icon);
    }
    g_autofree gchar* action = g_strdup_printf("app.%s", kOpenLinkAction);
    g_notification_set_default_action_and_target(notification, action, "s",
                                                 link);
    // The same link again takes the place of the one there.
    g_application_send_notification(G_APPLICATION(user_data), link,
                                    notification);
    response = FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
  } else {
    response = FL_METHOD_RESPONSE(fl_method_not_implemented_response_new());
  }
  fl_method_call_respond(call, response, nullptr);
}

static void youtube_sign_in_call_cb(FlMethodChannel* channel,
                                    FlMethodCall* call, gpointer user_data) {
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(user_data));
  youtube_sign_in_call(
      call, windows != nullptr ? GTK_WINDOW(windows->data) : nullptr);
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  // Activated again, say by the sign-in page's link: present the window.
  GList* windows = gtk_application_get_windows(GTK_APPLICATION(application));
  if (windows != nullptr) {
    gtk_window_present(GTK_WINDOW(windows->data));
    return;
  }

  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);
  // Narrower than this, lib/main.dart's top bar and feed rows overflow.
  gtk_widget_set_size_request(GTK_WIDGET(window), 520, 400);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "Listenjar");

  g_autofree gchar* icon = icon_path();
  if (icon != nullptr) {
    gtk_window_set_icon_from_file(window, icon, nullptr);
  }

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#f5f4f0");  // paper (DESIGN.md)
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  self->links = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/links", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->links, links_call_cb, self,
                                            nullptr);
  self->wakelock = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/wakelock", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->wakelock, wakelock_call_cb,
                                            self, nullptr);
  self->appearance = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/appearance", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->appearance, appearance_call_cb, self, nullptr);
  self->updates = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/updates", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->updates, updates_call_cb,
                                            self, nullptr);

  self->notifications = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/notifications", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->notifications, notifications_call_cb, self, nullptr);

  self->youtube_sign_in = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "listenjar/youtube_sign_in", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(
      self->youtube_sign_in, youtube_sign_in_call_cb, self, nullptr);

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

  // Opened again with links (`listenjar <link>`, or a <kUrlScheme>://open
  // link): hand them to the running instance, which opens them. A first
  // launch gives them to Dart as arguments instead (lib/main.dart).
  gchar** links = *arguments + 1;
  if (g_application_get_is_remote(application) && links[0] != nullptr) {
    guint count = g_strv_length(links);
    GFile** files = g_new(GFile*, count);
    for (guint i = 0; i < count; i++) {
      files[i] = g_file_new_for_commandline_arg(links[i]);
    }
    g_application_open(application, files, count, "");
    for (guint i = 0; i < count; i++) {
      g_object_unref(files[i]);
    }
    g_free(files);
  } else {
    g_application_activate(application);
  }
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::open: links from another launch, in the running
// instance. Presents the window and hands them to Dart.
static void my_application_open(GApplication* application, GFile** files,
                                gint count, const gchar* hint) {
  MyApplication* self = MY_APPLICATION(application);
  my_application_activate(application);
  for (gint i = 0; i < count; i++) {
    g_autofree gchar* uri = g_file_get_uri(files[i]);
    send_link(self, uri);
  }
}

// Points kUrlScheme at this executable for the current user: a hidden
// .desktop file in ~/.local/share/applications and the x-scheme-handler
// default, so the link works however the app was installed.
static void register_url_scheme() {
  g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
  // Desktop entry Exec quoting would need these escaped twice; skip instead.
  if (exe == nullptr || strpbrk(exe, "\"`$\\\n") != nullptr) {
    return;
  }
  g_autofree gchar* name = g_strdup_printf("%s.desktop", kApplicationId);
  g_autofree gchar* dir =
      g_build_filename(g_get_user_data_dir(), "applications", nullptr);
  g_autofree gchar* path = g_build_filename(dir, name, nullptr);
  g_autofree gchar* entry = g_strdup_printf(
      "[Desktop Entry]\n"
      "Type=Application\n"
      "Name=Listenjar\n"
      "Exec=\"%s\" %%u\n"
      "NoDisplay=true\n"
      "MimeType=x-scheme-handler/%s;\n",
      exe, kUrlScheme);
  g_autoptr(GError) error = nullptr;
  if (g_mkdir_with_parents(dir, 0700) != 0 ||
      !g_file_set_contents(path, entry, -1, &error)) {
    g_warning("Failed to register %s://: %s", kUrlScheme,
              error != nullptr ? error->message : g_strerror(errno));
    return;
  }
  g_autofree gchar* mime = g_strdup_printf("x-scheme-handler/%s", kUrlScheme);
  const gchar* argv[] = {"xdg-mime", "default", name, mime, nullptr};
  if (!g_spawn_async(nullptr, const_cast<gchar**>(argv), nullptr,
                     G_SPAWN_SEARCH_PATH, nullptr, nullptr, nullptr, &error)) {
    g_warning("Failed to register %s://: %s", kUrlScheme, error->message);
  }
}

// A notification was clicked: presents the window and hands its link to Dart.
static void open_link_cb(GSimpleAction* action, GVariant* link,
                         gpointer user_data) {
  my_application_activate(G_APPLICATION(user_data));
  send_link(MY_APPLICATION(user_data), g_variant_get_string(link, nullptr));
}

// Implements GApplication::startup: runs in the primary instance only.
static void my_application_startup(GApplication* application) {
  register_url_scheme();

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);

  g_autoptr(GSimpleAction) open =
      g_simple_action_new(kOpenLinkAction, G_VARIANT_TYPE_STRING);
  g_signal_connect(open, "activate", G_CALLBACK(open_link_cb), application);
  g_action_map_add_action(G_ACTION_MAP(application), G_ACTION(open));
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
  g_clear_object(&self->links);
  g_clear_object(&self->wakelock);
  g_clear_object(&self->appearance);
  g_clear_object(&self->updates);
  g_clear_object(&self->notifications);
  g_clear_object(&self->youtube_sign_in);
  g_clear_pointer(&self->pending_links, g_ptr_array_unref);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->pending_links = g_ptr_array_new_with_free_func(g_free);
}

gboolean my_application_restarts(MyApplication* self) {
  return self->restart;
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(kApplicationId);
  // What GTK and the desktop show as the app's name, which would otherwise
  // fall back to the application ID.
  g_set_application_name("Listenjar");

  // Unique: a second launch activates the first instance and exits.
  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", kApplicationId, "flags",
                                     G_APPLICATION_HANDLES_OPEN, nullptr));
}
