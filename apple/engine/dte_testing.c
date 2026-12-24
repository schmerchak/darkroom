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

char *dte_test_rows(const int image)
{
  sqlite3 *db = dt_database_get(darktable.db);
  GString *rows = g_string_new(NULL);
  sqlite3_stmt *tables, *stmt;
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_prepare_v2(db,
                     "SELECT m.name, c.name FROM main.sqlite_master AS m, pragma_table_info(m.name) AS c"
                     " WHERE m.type = 'table' AND (c.name = 'imgid' OR (m.name IN ('images', 'meta_data') AND c.name = 'id'))"
                     " ORDER BY m.name", -1, &tables, NULL);
  while(sqlite3_step(tables) == SQLITE_ROW)
  {
    const char *table = (const char *)sqlite3_column_text(tables, 0);
    gchar *sql = g_strdup_printf("SELECT * FROM main.%s WHERE %s = %d ORDER BY 1, 2", table, sqlite3_column_text(tables, 1), image);
    sqlite3_prepare_v2(db, sql, -1, &stmt, NULL);
    while(sqlite3_step(stmt) == SQLITE_ROW)
    {
      g_string_append(rows, table);
      for(int i = 0; i < sqlite3_column_count(stmt); i++)
      {
        g_string_append_printf(rows, " %s=", sqlite3_column_name(stmt, i));
        if(sqlite3_column_type(stmt, i) == SQLITE_BLOB)
        {
          gchar *sum = g_compute_checksum_for_data(G_CHECKSUM_SHA1, sqlite3_column_blob(stmt, i), sqlite3_column_bytes(stmt, i));
          g_string_append(rows, sum);
          g_free(sum);
        }
        else
          g_string_append(rows, sqlite3_column_text(stmt, i) ? (const char *)sqlite3_column_text(stmt, i) : "null");
      }
      g_string_append_c(rows, '\n');
    }
    sqlite3_finalize(stmt);
    g_free(sql);
  }
  sqlite3_finalize(tables);
  g_mutex_unlock(&dte_library_write_lock);
  return g_string_free(rows, FALSE);
}

// only what writes the library: what is in memory cannot run out of disk.
// from here vdbeCommit() fails as it does where a write to the disk did
static int _refuse(void *data)
{
  return sqlite3_txn_state(dt_database_get(darktable.db), "main") == SQLITE_TXN_WRITE;
}

void dte_test_fail_commits(const int fail)
{
  sqlite3_commit_hook(dt_database_get(darktable.db), fail ? _refuse : NULL, NULL);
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
