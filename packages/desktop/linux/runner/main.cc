#include <string.h>
#include <unistd.h>

#include "my_application.h"
#include "youtube_sign_in.h"

int main(int argc, char** argv) {
  youtube_sign_in_prepare();
  MyApplication* app = my_application_new();
  int status = g_application_run(G_APPLICATION(app), argc, argv);
  gboolean restart = my_application_restarts(app);
  // Gives up the application ID on the session bus, which a second instance
  // would only activate the first over.
  g_object_unref(app);
  if (restart) {
    // "Restart to update": this process becomes the app again, on the patch
    // it downloaded, with the environment it was started in and no links.
    g_autofree gchar* exe = g_file_read_link("/proc/self/exe", nullptr);
    if (exe != nullptr) {
      // A package upgrade put a new file where this one was.
      static const char kDeleted[] = " (deleted)";
      if (g_str_has_suffix(exe, kDeleted) &&
          !g_file_test(exe, G_FILE_TEST_EXISTS)) {
        exe[strlen(exe) - strlen(kDeleted)] = '\0';
      }
      char* arguments[] = {exe, nullptr};
      execv(exe, arguments);
    }
  }
  return status;
}
