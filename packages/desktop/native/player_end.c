// Ends a libmpv whose Dart is gone, for lib/player_end.dart.
#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

// lib/player_end.dart's _End: a libmpv, and the functions of its client API
// this calls, which only Dart knows where to find on every platform.
typedef struct {
  void *player;
  void (*set_wakeup_callback)(void *player, void (*callback)(void *), void *data);
  int (*command_async)(void *player, uint64_t reply, const char **command);
} PlayerEnd;

// The finalizer. Setting the callback returns once libmpv is in none before it,
// and from then on it calls none. Quitting stops the sound and waits for
// nothing: this is the main thread, and the app may be closing.
EXPORT void listenjar_player_end(PlayerEnd *end) {
  const char *quit[] = {"quit", NULL};
  end->set_wakeup_callback(end->player, NULL, NULL);
  end->command_async(end->player, 0, quit);
}
