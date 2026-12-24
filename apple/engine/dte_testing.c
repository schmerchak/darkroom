/*
    for tests: what they cannot reach from outside, above all moments that
    otherwise last too short to be met
*/

#include "dte_library.h"

#include "common/database.h"

#include <string.h>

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
