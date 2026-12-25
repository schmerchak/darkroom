/*
    albums: tags of darktable's own kind, "darktable|album|Name", so that the
    sidecar carries them, and neither Info nor an exported file has them as
    keywords. one without photos is its tag alone.

    a change is one transaction, with every photo it is about noted as ahead of
    its sidecar. the sidecars follow one by one (dte_photo_write_sidecar()): a
    crash in between leaves them old, and the library right
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/debug.h"

#include <stdlib.h>
#include <string.h>

// what darktable reads back of a tag in a sidecar (dte_metadata.c)
#define _TAG_BYTES 1000
// a "|" is a level of a tag, and a sidecar's are split at commas as they are
// read back: signs that look the same stand for them
static const char *const _stand_ins[][2] = { { ",", "\u201a" }, { "|", "\u2223" } };

static gchar *_replaced(const char *text, const int from)
{
  gchar *result = g_strdup(text);
  for(size_t i = 0; i < G_N_ELEMENTS(_stand_ins); i++)
  {
    gchar **parts = g_strsplit(result, _stand_ins[i][from], -1);
    g_free(result);
    result = g_strjoinv(_stand_ins[i][!from], parts);
    g_strfreev(parts);
  }
  return result;
}

// NULL for a name darktable cannot keep
static gchar *_tag_of(const char *name)
{
  gchar *own = _replaced(name ? name : "", 0), *tag = g_strconcat(DTE_ALBUM, own, NULL);
  const gboolean keeps = own[0] && strlen(tag) <= _TAG_BYTES && g_utf8_validate(tag, -1, NULL);
  g_free(own);
  if(keeps) return tag;
  g_free(tag);
  return NULL;
}

// one statement. ?1 and ?2 are numbers, ?3 a text
static gboolean _run(const char *sql, const int one, const int two, const char *text)
{
  sqlite3 *db = dt_database_get(darktable.db);
  sqlite3_stmt *stmt = NULL;
  gboolean done = sqlite3_prepare_v2(db, sql, -1, &stmt, NULL) == SQLITE_OK;
  if(done)
  {
    const int count = sqlite3_bind_parameter_count(stmt);
    if(count > 0) sqlite3_bind_int(stmt, 1, one);
    if(count > 1) sqlite3_bind_int(stmt, 2, two);
    if(count > 2) sqlite3_bind_text(stmt, 3, text, -1, SQLITE_TRANSIENT);
    done = sqlite3_step(stmt) == SQLITE_DONE;
  }
  if(!done) dt_print(DT_DEBUG_ALWAYS, "[dtengine] %s: %s", sqlite3_errmsg(db), sql);
  sqlite3_finalize(stmt);
  return done;
}

static int _number(const char *sql, const int one, const int two, const char *text)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), sql, -1, &stmt, NULL);
  const int count = sqlite3_bind_parameter_count(stmt);
  if(count > 0) sqlite3_bind_int(stmt, 1, one);
  if(count > 1) sqlite3_bind_int(stmt, 2, two);
  if(count > 2) sqlite3_bind_text(stmt, 3, text, -1, SQLITE_TRANSIENT);
  const int number = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0;
  sqlite3_finalize(stmt);
  return number;
}

// a number can be another tag's by now
static gboolean _is_album(const int album)
{
  return _number("SELECT 1 FROM data.tags WHERE id = ?1 AND ?2 = 0 AND SUBSTR(name, 1, LENGTH(?3)) = ?3", album, 0, DTE_ALBUM);
}

static int _with_name(const char *tag)
{
  return _number("SELECT id FROM data.tags WHERE ?1 = 0 AND ?2 = 0 AND name = ?3", 0, 0, tag);
}

static GArray *_photos_of(const int album)
{
  GArray *photos = g_array_new(FALSE, FALSE, sizeof(int));
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT i.id FROM main.tagged_images AS t JOIN main.images AS i ON i.id = t.imgid"
                              " WHERE t.tagid = ?1 ORDER BY i.id", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, album);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int photo = sqlite3_column_int(stmt, 0);
    g_array_append_val(photos, photo);
  }
  sqlite3_finalize(stmt);
  return photos;
}

// before the change, and a few at a time, as it reads the sidecars: with a
// photo ahead of its sidecar already, the texts only that has would be lost
static gboolean _note_ahead(const int *photos, const int count)
{
  gboolean ok = TRUE;
  for(int i = 0; ok && i < count;)
  {
    g_mutex_lock(&dte_library_write_lock);
    ok = dte_begin();
    if(ok)
    {
      for(const int end = MIN(i + 50, count); i < end; i++)
        if(_number("SELECT 1 FROM main.images WHERE id = ?1", photos[i], 0, NULL)) dte_note_library_ahead(photos[i]);
      ok = dte_commit();
    }
    g_mutex_unlock(&dte_library_write_lock);
  }
  return ok;
}

// saved since that. in the change's transaction
static gboolean _still_ahead(const int photo)
{
  return _run("UPDATE main.images SET write_timestamp = MIN(-write_timestamp, -1) WHERE id = ?1 AND write_timestamp >= 0", photo, 0, NULL);
}

static void _give(GArray *photos, int **to, int *count)
{
  *count = photos->len;
  *to = photos->len ? malloc(sizeof(int) * photos->len) : NULL;
  if(photos->len) memcpy(*to, photos->data, sizeof(int) * photos->len);
  g_array_free(photos, TRUE);
}

dte_album *dte_library_albums(int *count)
{
  *count = 0;
  if(!darktable.db) return NULL;
  GArray *albums = g_array_new(FALSE, TRUE, sizeof(dte_album));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT t.id, SUBSTR(t.name, LENGTH(?1) + 1),"
                              "       (SELECT COUNT(*) FROM main.tagged_images AS i JOIN main.images AS p ON p.id = i.imgid"
                              "        WHERE i.tagid = t.id)"
                              " FROM data.tags AS t WHERE SUBSTR(t.name, 1, LENGTH(?1)) = ?1 AND LENGTH(t.name) > LENGTH(?1)",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, DTE_ALBUM, -1, SQLITE_STATIC);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const dte_album a = { .id = sqlite3_column_int(stmt, 0),
                          .name = _replaced((const char *)sqlite3_column_text(stmt, 1), 1),
                          .count = sqlite3_column_int(stmt, 2) };
    g_array_append_val(albums, a);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  *count = albums->len;
  return (dte_album *)g_array_free(albums, FALSE);
}

void dte_albums_free(dte_album *albums, const int count)
{
  for(int i = 0; i < count; i++) g_free(albums[i].name);
  g_free(albums);
}

// the photos put in, or taken out, that were not, or were. in a transaction
static gboolean _change(const int album, const int *photos, const int count, const gboolean in, GArray *changed)
{
  gboolean ok = TRUE;
  for(int i = 0; ok && i < count; i++)
  {
    ok = _run(in ? "INSERT OR IGNORE INTO main.tagged_images (imgid, tagid, position)"
                   " SELECT id, ?2, (SELECT (IFNULL(MAX(position), 0) & 0xFFFFFFFF00000000) + (1 << 32) FROM main.tagged_images)"
                   " FROM main.images WHERE id = ?1"
                 : "DELETE FROM main.tagged_images WHERE imgid = ?1 AND tagid = ?2", photos[i], album, NULL);
    if(ok && sqlite3_changes(dt_database_get(darktable.db)) > 0)
    {
      g_array_append_val(changed, photos[i]);
      ok = _still_ahead(photos[i]);
    }
  }
  return ok;
}

// the highest number a tag had since the app started. an album's is given to no
// other one: an undo step or a photo in the Trash may still mean it
static int _highest = 0;

static int _next_number(void)
{
  _highest = MAX(_highest, _number("SELECT MAX(id) FROM data.tags", 0, 0, NULL));
  return ++_highest;
}

int dte_album_make(const char *name, const int number, const int *photos, const int count, int *album)
{
  *album = 0;
  gchar *tag = darktable.db ? _tag_of(name) : NULL;
  if(!tag) return DTE_ALBUM_FAILED;
  int result = DTE_ALBUM_FAILED;
  const gboolean noted = _note_ahead(photos, count);
  g_mutex_lock(&dte_library_write_lock);
  if(noted && _with_name(tag))
    result = DTE_ALBUM_TAKEN;
  else if(noted && dte_begin())
  {
    // the one it had, unless a keyword got it meanwhile
    const gboolean is_free = number > 0 && !_number("SELECT 1 FROM data.tags WHERE id = ?1", number, 0, NULL);
    const int id = is_free ? number : _next_number();
    GArray *changed = g_array_new(FALSE, FALSE, sizeof(int));
    const gboolean ok = _run("INSERT INTO data.tags (id, name) SELECT ?1, ?3 WHERE ?2 = 0", id, 0, tag)
                        // so that exports leave it out (tags.c)
                        && _run("INSERT OR IGNORE INTO memory.darktable_tags (tagid) VALUES (?1)", id, 0, NULL)
                        && _change(id, photos, count, TRUE, changed);
    g_array_free(changed, TRUE);
    if(!ok)
      dte_rollback();
    else if(dte_commit())
    {
      *album = id;
      result = DTE_ALBUM_DONE;
    }
  }
  g_mutex_unlock(&dte_library_write_lock);
  g_free(tag);
  return result;
}

// what changes the tag itself, for all its photos: with `tag` its name, or
// else it goes
static int _change_all(const int album, const char *tag, int **photos, int *count)
{
  g_mutex_lock(&dte_library_write_lock);
  GArray *all = _photos_of(album);
  g_mutex_unlock(&dte_library_write_lock);
  const gboolean noted = _note_ahead((const int *)all->data, all->len);
  g_array_free(all, TRUE);
  int result = DTE_ALBUM_FAILED;
  g_mutex_lock(&dte_library_write_lock);
  // some may have come since
  all = _photos_of(album);
  const int taken = tag ? _with_name(tag) : 0;
  if(!noted)
    result = DTE_ALBUM_FAILED;
  else if(!_is_album(album))
    result = DTE_ALBUM_GONE;
  else if(taken && taken != album)
    result = DTE_ALBUM_TAKEN;
  else if(dte_begin())
  {
    gboolean ok = TRUE;
    for(guint i = 0; ok && i < all->len; i++) ok = _still_ahead(g_array_index(all, int, i));
    if(tag)
      ok = ok && dte_trash_rename_tag(album, tag) && _run("UPDATE data.tags SET name = ?3 WHERE id = ?1 AND ?2 = 0", album, 0, tag);
    else
    {
      _highest = MAX(_highest, album);
      ok = ok && _run("DELETE FROM main.tagged_images WHERE tagid = ?1", album, 0, NULL)
           && _run("DELETE FROM data.tags WHERE id = ?1", album, 0, NULL)
           && _run("DELETE FROM memory.darktable_tags WHERE tagid = ?1", album, 0, NULL);
    }
    if(!ok)
      dte_rollback();
    else if(dte_commit())
      result = DTE_ALBUM_DONE;
  }
  g_mutex_unlock(&dte_library_write_lock);
  if(result != DTE_ALBUM_DONE) g_array_set_size(all, 0);
  _give(all, photos, count);
  return result;
}

int dte_album_rename(const int album, const char *name, int **photos, int *count)
{
  *photos = NULL;
  *count = 0;
  gchar *tag = darktable.db ? _tag_of(name) : NULL;
  const int result = tag ? _change_all(album, tag, photos, count) : DTE_ALBUM_FAILED;
  g_free(tag);
  return result;
}

int dte_album_delete(const int album, int **photos, int *count)
{
  *photos = NULL;
  *count = 0;
  return darktable.db ? _change_all(album, NULL, photos, count) : DTE_ALBUM_FAILED;
}

int dte_album_change(const int album, const int *photos, const int count, const int in, int **changed, int *changed_count)
{
  *changed = NULL;
  *changed_count = 0;
  if(!darktable.db) return DTE_ALBUM_FAILED;
  int result = DTE_ALBUM_FAILED;
  GArray *done = g_array_new(FALSE, FALSE, sizeof(int));
  const gboolean noted = _note_ahead(photos, count);
  g_mutex_lock(&dte_library_write_lock);
  if(noted && !_is_album(album))
    result = DTE_ALBUM_GONE;
  else if(noted && dte_begin())
  {
    if(!_change(album, photos, count, in, done))
      dte_rollback();
    else if(dte_commit())
      result = DTE_ALBUM_DONE;
  }
  g_mutex_unlock(&dte_library_write_lock);
  if(result != DTE_ALBUM_DONE) g_array_set_size(done, 0);
  _give(done, changed, changed_count);
  return result;
}

int dte_photo_write_sidecar(const int image)
{
  // one that is gone has none to write
  if(!darktable.db || !dte_begin_use(image)) return 0;
  g_mutex_lock(&dte_library_write_lock);
  // or else a later change's was written already
  const gboolean is_ahead = _number("SELECT 1 FROM main.images WHERE id = ?1 AND write_timestamp < 0", image, 0, NULL);
  const gboolean failed = is_ahead && dte_write_sidecar(image);
  g_mutex_unlock(&dte_library_write_lock);
  dte_end_use(image);
  return failed;
}
