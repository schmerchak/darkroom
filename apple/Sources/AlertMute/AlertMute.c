// loaded into automation runs only (AlertMute.swift in Darkroom): the
// process plays no alert sound, and counts them instead. a key nothing
// takes makes AppKit play one, which the user hears from a test in the
// background. interposed, as AppKit plays most of them from inside
#include "AlertMute.h"
#include <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>

static atomic_int swallowed;

int darkroom_swallowed_alerts(void) { return atomic_load(&swallowed); }

static void play(SystemSoundID sound) { atomic_fetch_add(&swallowed, 1); }

static void play_then(SystemSoundID sound, void (^done)(void)) {
  atomic_fetch_add(&swallowed, 1);
  if (done) done();
}

#define INTERPOSE(with, original)                                              \
  __attribute__((used)) static const struct {                                 \
    const void *with_, *original_;                                             \
  } interpose_##original __attribute__((section("__DATA,__interpose"))) = {   \
      (const void *)&with, (const void *)&original}

INTERPOSE(play, AudioServicesPlayAlertSound);
INTERPOSE(play, AudioServicesPlaySystemSound);
INTERPOSE(play_then, AudioServicesPlayAlertSoundWithCompletion);
INTERPOSE(play_then, AudioServicesPlaySystemSoundWithCompletion);
