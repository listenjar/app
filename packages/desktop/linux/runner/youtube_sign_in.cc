#include "youtube_sign_in.h"

#include <dlfcn.h>
#include <string.h>

// The page's size.
static constexpr int kWidth = 480;
static constexpr int kHeight = 720;

// WebKitLoadEvent, from webkit2/webkit2.h.
static constexpr int kLoadCommitted = 2;
static constexpr int kLoadFinished = 3;

typedef struct _WebKitWebContext WebKitWebContext;
typedef struct _WebKitCookieManager WebKitCookieManager;
typedef struct _SoupCookie SoupCookie;

// WebKitGTK, and the libsoup its cookies are of. Loaded as someone signs in:
// Listenjar needs GTK alone, and few of its listeners this.
struct WebKit {
  WebKitWebContext* (*context_new_ephemeral)();
  WebKitCookieManager* (*context_get_cookie_manager)(WebKitWebContext*);
  GtkWidget* (*view_new_with_context)(WebKitWebContext*);
  void (*view_load_uri)(GtkWidget*, const gchar*);
  const gchar* (*view_get_uri)(GtkWidget*);
  void (*get_cookies)(WebKitCookieManager*, const gchar*, GCancellable*,
                      GAsyncReadyCallback, gpointer);
  GList* (*get_cookies_finish)(WebKitCookieManager*, GAsyncResult*, GError**);
  const char* (*cookie_get_name)(SoupCookie*);
  const char* (*cookie_get_value)(SoupCookie*);
  void (*cookie_free)(SoupCookie*);
};
static WebKit webkit;

// The window, while it's open.
struct SignIn {
  FlMethodCall* call;
  gchar* home;
  gchar* title;
  GtkWidget* window;
  GtkWidget* view;
  WebKitWebContext* context;
  GCancellable* cancellable;
};

static SignIn* open_sign_in = nullptr;

void youtube_sign_in_prepare() {
  // NVIDIA's own driver draws nothing in WebKitGTK's faster renderer.
  if (g_file_test("/proc/driver/nvidia/version", G_FILE_TEST_EXISTS)) {
    g_setenv("WEBKIT_DISABLE_DMABUF_RENDERER", "1", FALSE);
  }
}

template <typename Function>
static bool find(void* library, const char* name, Function* function) {
  *function = reinterpret_cast<Function>(dlsym(library, name));
  return *function != nullptr;
}

// Whether the system has WebKitGTK; asked again at each sign-in, as it may be
// installed meanwhile. Never unloaded: its types stay with GLib.
static bool load_webkit() {
  static bool loaded = false;
  if (loaded) {
    return true;
  }
  void* library = dlopen("libwebkit2gtk-4.1.so.0", RTLD_LAZY | RTLD_LOCAL);
  if (library == nullptr) {
    return false;
  }
  loaded =
      find(library, "webkit_web_context_new_ephemeral",
           &webkit.context_new_ephemeral) &&
      find(library, "webkit_web_context_get_cookie_manager",
           &webkit.context_get_cookie_manager) &&
      find(library, "webkit_web_view_new_with_context",
           &webkit.view_new_with_context) &&
      find(library, "webkit_web_view_load_uri", &webkit.view_load_uri) &&
      find(library, "webkit_web_view_get_uri", &webkit.view_get_uri) &&
      find(library, "webkit_cookie_manager_get_cookies",
           &webkit.get_cookies) &&
      find(library, "webkit_cookie_manager_get_cookies_finish",
           &webkit.get_cookies_finish) &&
      find(library, "soup_cookie_get_name", &webkit.cookie_get_name) &&
      find(library, "soup_cookie_get_value", &webkit.cookie_get_value) &&
      find(library, "soup_cookie_free", &webkit.cookie_free);
  return loaded;
}

// Closes the window and answers Dart, with |cookie| or null.
static void end(const gchar* cookie) {
  SignIn* self = open_sign_in;
  if (self == nullptr) {
    return;
  }
  // Destroying the window comes back here.
  open_sign_in = nullptr;
  g_cancellable_cancel(self->cancellable);
  gtk_widget_destroy(self->window);

  g_autoptr(FlValue) value =
      cookie == nullptr ? fl_value_new_null() : fl_value_new_string(cookie);
  g_autoptr(GError) error = nullptr;
  if (!fl_method_call_respond_success(self->call, value, &error)) {
    g_warning("Failed to answer the sign-in: %s", error->message);
  }

  g_object_unref(self->cancellable);
  g_object_unref(self->context);
  g_object_unref(self->call);
  g_free(self->home);
  g_free(self->title);
  g_free(self);
}

static gboolean release_cb(gpointer context) {
  g_object_unref(context);
  return G_SOURCE_REMOVE;
}

// The cookies are the listener's sign-in once SAPISID, which requests are
// signed with, is among them; until then the listener goes on.
static void cookies_cb(GObject* manager, GAsyncResult* result,
                       gpointer context) {
  // In a turn of its own: WebKit lets go of the manager once this returns,
  // and crashes if its context went first, as it would with the window.
  g_idle_add(release_cb, context);
  g_autoptr(GError) error = nullptr;
  GList* cookies = webkit.get_cookies_finish(
      reinterpret_cast<WebKitCookieManager*>(manager), result, &error);
  if (error != nullptr) {
    // Cancelled, when the window closed meanwhile.
    if (!g_error_matches(error, G_IO_ERROR, G_IO_ERROR_CANCELLED)) {
      g_warning("Failed to read the sign-in's cookies: %s", error->message);
    }
    return;
  }
  g_autoptr(GString) header = g_string_new(nullptr);
  bool signed_in = false;
  for (GList* cookie = cookies; cookie != nullptr; cookie = cookie->next) {
    SoupCookie* pair = static_cast<SoupCookie*>(cookie->data);
    const char* name = webkit.cookie_get_name(pair);
    const char* value = webkit.cookie_get_value(pair);
    signed_in = signed_in || (g_strcmp0(name, "SAPISID") == 0 &&
                              value != nullptr && value[0] != '\0');
    g_string_append_printf(header, "%s%s=%s", header->len > 0 ? "; " : "",
                           name, value != nullptr ? value : "");
    webkit.cookie_free(pair);
  }
  g_list_free(cookies);
  if (signed_in) {
    end(header->str);
  }
}

static void load_changed_cb(GtkWidget* view, int event, gpointer user_data) {
  SignIn* self = open_sign_in;
  if (self == nullptr || self->view != view) {
    return;
  }
  const gchar* uri = webkit.view_get_uri(view);
  if (uri == nullptr) {
    return;
  }
  if (event == kLoadCommitted) {
    // Whose page the password goes into, in the title.
    g_autoptr(GUri) site = g_uri_parse(uri, G_URI_FLAGS_NONE, nullptr);
    const gchar* host = site != nullptr ? g_uri_get_host(site) : nullptr;
    g_autofree gchar* title =
        host != nullptr ? g_strdup_printf("%s – %s", self->title, host)
                        : g_strdup(self->title);
    gtk_window_set_title(GTK_WINDOW(self->window), title);
  } else if (event == kLoadFinished && g_str_has_prefix(uri, self->home)) {
    webkit.get_cookies(webkit.context_get_cookie_manager(self->context),
                       self->home, self->cancellable, cookies_cb,
                       g_object_ref(self->context));
  }
}

// The listener closed the window, or the app's took it along.
static void destroy_cb(GtkWidget* window, gpointer user_data) {
  if (open_sign_in != nullptr && open_sign_in->window == window) {
    end(nullptr);
  }
}

static const gchar* text_in(FlValue* arguments, const gchar* key) {
  FlValue* value = fl_value_lookup_string(arguments, key);
  return value != nullptr && fl_value_get_type(value) == FL_VALUE_TYPE_STRING
             ? fl_value_get_string(value)
             : "";
}

static void open(FlMethodCall* call, GtkWindow* owner) {
  if (!load_webkit()) {
    fl_method_call_respond_error(call, "webview", "No WebKitGTK 4.1", nullptr,
                                 nullptr);
    return;
  }
  FlValue* arguments = fl_method_call_get_args(call);
  SignIn* self = g_new0(SignIn, 1);
  self->call = FL_METHOD_CALL(g_object_ref(call));
  self->home = g_strdup(text_in(arguments, "home"));
  self->title = g_strdup(text_in(arguments, "title"));
  self->cancellable = g_cancellable_new();
  // Its cookies never reach the disk.
  self->context = webkit.context_new_ephemeral();
  self->window = gtk_window_new(GTK_WINDOW_TOPLEVEL);
  self->view = webkit.view_new_with_context(self->context);
  open_sign_in = self;

  GtkWindow* window = GTK_WINDOW(self->window);
  gtk_window_set_title(window, self->title);
  gtk_window_set_default_size(window, kWidth, kHeight);
  if (owner != nullptr) {
    gtk_window_set_transient_for(window, owner);
    gtk_window_set_destroy_with_parent(window, TRUE);
    gtk_window_set_position(window, GTK_WIN_POS_CENTER_ON_PARENT);
    gtk_window_set_icon(window, gtk_window_get_icon(owner));
  }
  gtk_container_add(GTK_CONTAINER(self->window), self->view);
  g_signal_connect(self->window, "destroy", G_CALLBACK(destroy_cb), nullptr);
  g_signal_connect(self->view, "load-changed", G_CALLBACK(load_changed_cb),
                   nullptr);
  gtk_widget_show_all(self->window);
  gtk_widget_grab_focus(self->view);
  webkit.view_load_uri(self->view, text_in(arguments, "url"));
}

void youtube_sign_in_close() { end(nullptr); }

void youtube_sign_in_call(FlMethodCall* call, GtkWindow* owner) {
  const gchar* method = fl_method_call_get_name(call);
  FlValue* arguments = fl_method_call_get_args(call);
  if (strcmp(method, "close") == 0) {
    end(nullptr);
    fl_method_call_respond_success(call, nullptr, nullptr);
  } else if (strcmp(method, "open") == 0 && arguments != nullptr &&
             fl_value_get_type(arguments) == FL_VALUE_TYPE_MAP) {
    end(nullptr);
    open(call, owner);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
  }
}
