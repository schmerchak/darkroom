/*
    for tests: what they cannot reach from outside, above all moments that
    otherwise last too short to be met
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/dtpthread.h"

#include <string.h>

int dte_test_loading_goes_on(const int image, void (*start)(void *), void *data)
{
  dt_lock_image(image);
  start(data);
  // until it waits for this thread, with the library locked
  for(int i = 0; i < 20000; i++)
  {
    if(!g_mutex_trylock(&dte_library_write_lock)) break;
    g_mutex_unlock(&dte_library_write_lock);
    g_usleep(1000);
  }
  // it may not be there yet: free now and then is not enough
  gboolean free = FALSE;
  for(int i = 0, times = 0; i < 5000 && !free; i++)
  {
    g_usleep(1000);
    if(dt_pthread_mutex_trylock(&darktable.dev_threadsafe))
      times = 0;
    else
    {
      dt_pthread_mutex_unlock(&darktable.dev_threadsafe);
      free = ++times == 300;
    }
  }
  dt_unlock_image(image);
  return free;
}

void dte_test_hold_decoded(const int image, const int hold)
{
  static dt_mipmap_buffer_t raw;
  if(hold)
    dte_hold_decoded(image, &raw);
  else
    dte_release_decoded(&raw);
}

static gint _unlocked_writes;

// on the thread that writes. that the lock can be had says that thread does
// not hold it, and nor does another
static void _wrote(void *data, int what, const char *database, const char *table, sqlite3_int64 row)
{
  static const char *const edits[] = { "history", "masks_history", "module_order", "history_hash" };
  if(strcmp(database, "main")) return;
  for(size_t i = 0; i < G_N_ELEMENTS(edits); i++)
    if(!strcmp(table, edits[i]) && g_mutex_trylock(&dte_library_write_lock))
    {
      g_mutex_unlock(&dte_library_write_lock);
      g_atomic_int_inc(&_unlocked_writes);
    }
}

int dte_test_unlocked_writes(const int count)
{
  sqlite3 *db = dt_database_get(darktable.db);
  if(count) g_atomic_int_set(&_unlocked_writes, 0);
  sqlite3_update_hook(db, count ? _wrote : NULL, NULL);
  return g_atomic_int_get(&_unlocked_writes);
}
