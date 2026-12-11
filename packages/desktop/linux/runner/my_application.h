#ifndef FLUTTER_MY_APPLICATION_H_
#define FLUTTER_MY_APPLICATION_H_

#include <gtk/gtk.h>

G_DECLARE_FINAL_TYPE(MyApplication,
                     my_application,
                     MY,
                     APPLICATION,
                     GtkApplication)

/**
 * my_application_new:
 *
 * Creates a new Flutter-based application.
 *
 * Returns: a new #MyApplication.
 */
MyApplication* my_application_new();

/**
 * my_application_restarts:
 *
 * Whether the application quit to be started again ("Restart to update",
 * lib/patch_notice.dart), which main() does.
 */
gboolean my_application_restarts(MyApplication* self);

#endif  // FLUTTER_MY_APPLICATION_H_
