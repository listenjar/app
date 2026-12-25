#ifndef RUNNER_YOUTUBE_SIGN_IN_H_
#define RUNNER_YOUTUBE_SIGN_IN_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Readies the process for WebKitGTK, before it has other threads.
void youtube_sign_in_prepare();

// YouTube's sign-in page in a window of its own over |owner|, for
// lib/youtube_sign_in.dart. "open" answers |call| with the cookies once the
// page comes back signed in, with null once the listener has closed the
// window, and with an error where the system has no WebKitGTK; "close" closes
// the window.
void youtube_sign_in_call(FlMethodCall* call, GtkWindow* owner);

// Closes the window, if it's open.
void youtube_sign_in_close();

#endif  // RUNNER_YOUTUBE_SIGN_IN_H_
