/*
    a photo's file taken out of the library, and put back: all the library has
    of it, every version, with the files moved in between by the caller. each
    is one transaction, ended last, with the write lock held all the while:
    killed on the way, the library is as it was, whatever became of the files,
    and nothing can write a sidecar where one was just moved away.

    dt_image_remove() is not used: taking a photo out of its group it writes
    sidecars anew, and what it deletes is gone. the rows are kept in the
    in-memory database until the app quits: a sidecar does not hold them all
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/debug.h"
#include "common/dtdata.h"
#include "common/film.h"
#include "common/image.h"
#include "common/image_cache.h"

#include <glib/gstdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

// the tables with rows of a photo, and the column that names it. not images
static const struct { const char *name, *photo; } _tables[] = {
  { "history", "imgid" },     { "masks_history", "imgid" }, { "module_order", "imgid" }, { "history_hash", "imgid" },
  { "tagged_images", "imgid" }, { "color_labels", "imgid" }, { "meta_data", "id" },       { "harmony_guide", "imgid" },
  { "overlay", "imgid" },
};

// what a photo names by number. the library drops one with the last photo that
// has it (database.c, remove_makers and the like)
static const struct { const char *name, *column, *same; } _names[] = {
  { "makers", "maker_id", "m.name IS k.name" },
  { "models", "model_id", "m.name IS k.name" },
  { "lens", "lens_id", "m.name IS k.name" },
  { "cameras", "camera_id", "m.maker IS k.maker AND m.model IS k.model AND m.alias IS k.alias" },
};

static gboolean _run(const char *format, ...) G_GNUC_PRINTF(1, 2);
static gboolean _run(const char *format, ...)
{
  va_list args;
  va_start(args, format);
  gchar *sql = g_strdup_vprintf(format, args);
  va_end(args);
  char *error = NULL;
  const gboolean done = sqlite3_exec(dt_database_get(darktable.db), sql, NULL, NULL, &error) == SQLITE_OK;
  if(!done) dt_print(DT_DEBUG_ALWAYS, "[dtengine] %s: %s", error, sql);
  sqlite3_free(error);
  g_free(sql);
  return done;
}

static int _number(const char *sql)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), sql, -1, &stmt, NULL);
  const int number = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0;
  sqlite3_finalize(stmt);
  return number;
}

// memory.leaving has the photos it is about
#define _LEAVING "(SELECT id FROM memory.leaving)"

static GMutex _use_lock;
static GCond _unused;
// how many use a photo, by its number, and the photos on their way out or gone
static GHashTable *_uses, *_out;

static void _use(const dt_imgid_t imgid, const int more)
{
  g_mutex_lock(&_use_lock);
  if(!_uses) _uses = g_hash_table_new(NULL, NULL);
  const int uses = GPOINTER_TO_INT(g_hash_table_lookup(_uses, GINT_TO_POINTER(imgid))) + more;
  if(uses > 0)
    g_hash_table_insert(_uses, GINT_TO_POINTER(imgid), GINT_TO_POINTER(uses));
  else
  {
    g_hash_table_remove(_uses, GINT_TO_POINTER(imgid));
    g_cond_broadcast(&_unused);
  }
  g_mutex_unlock(&_use_lock);
}

void dte_use_again(const dt_imgid_t imgid) { _use(imgid, 1); }
void dte_end_use(const dt_imgid_t imgid) { _use(imgid, -1); }

gboolean dte_begin_use(const dt_imgid_t imgid)
{
  if(!dt_is_valid_imgid(imgid)) return FALSE;
  g_mutex_lock(&_use_lock);
  const gboolean is_out = _out && g_hash_table_contains(_out, GINT_TO_POINTER(imgid));
  g_mutex_unlock(&_use_lock);
  if(is_out) return FALSE;
  // counted before it is looked at again
  _use(imgid, 1);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT 1 FROM main.images WHERE id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  gboolean is_there = sqlite3_step(stmt) == SQLITE_ROW;
  sqlite3_finalize(stmt);
  g_mutex_lock(&_use_lock);
  if(_out && g_hash_table_contains(_out, GINT_TO_POINTER(imgid))) is_there = FALSE;
  g_mutex_unlock(&_use_lock);
  if(!is_there) _use(imgid, -1);
  return is_there;
}

static void _let_use(const GArray *ids)
{
  g_mutex_lock(&_use_lock);
  for(guint i = 0; i < ids->len; i++) g_hash_table_remove(_out, GINT_TO_POINTER(g_array_index(ids, int, i)));
  g_mutex_unlock(&_use_lock);
}

// from now on nothing uses them. FALSE if something goes on using one
static gboolean _end_uses(const GArray *ids)
{
  const gint64 until = g_get_monotonic_time() + 10 * G_TIME_SPAN_SECOND;
  gboolean in_time = TRUE;
  g_mutex_lock(&_use_lock);
  if(!_out) _out = g_hash_table_new(NULL, NULL);
  for(guint i = 0; i < ids->len; i++) g_hash_table_add(_out, GINT_TO_POINTER(g_array_index(ids, int, i)));
  for(guint i = 0; i < ids->len; i++)
    while(in_time && _uses && g_hash_table_contains(_uses, GINT_TO_POINTER(g_array_index(ids, int, i))))
      in_time = g_cond_wait_until(&_unused, &_use_lock, until);
  g_mutex_unlock(&_use_lock);
  if(!in_time) _let_use(ids);
  return in_time;
}

static gboolean _prepare(void)
{
  gboolean ok = _run("CREATE TABLE IF NOT EXISTS memory.leaving (id INTEGER PRIMARY KEY);"
                     "CREATE TABLE IF NOT EXISTS memory.kept_images AS SELECT * FROM main.images WHERE 0;"
                     "CREATE INDEX IF NOT EXISTS memory.kept_images_id ON kept_images (id);"
                     // on their way back. a table cannot be dropped while anyone
                     // reads the library, so it stays
                     "CREATE TABLE IF NOT EXISTS memory.coming AS SELECT * FROM main.images WHERE 0;"
                     "CREATE TABLE IF NOT EXISTS memory.kept_folders (id INTEGER PRIMARY KEY, folder VARCHAR);"
                     // the photos a group was left with: the one that led them, and leads now
                     "CREATE TABLE IF NOT EXISTS memory.kept_groups (id INTEGER, led INTEGER, leads INTEGER)");
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("CREATE TABLE IF NOT EXISTS memory.kept_%s AS SELECT * FROM main.%s WHERE 0;"
              "CREATE INDEX IF NOT EXISTS memory.kept_%s_photo ON kept_%s (%s)",
              _tables[i].name, _tables[i].name, _tables[i].name, _tables[i].name, _tables[i].photo);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = _run("CREATE TABLE IF NOT EXISTS memory.kept_%s AS SELECT * FROM main.%s WHERE 0", _names[i].name, _names[i].name);
  return ok && _run("DELETE FROM memory.leaving");
}

static gboolean _forget_kept(void)
{
  gboolean ok = _run("DELETE FROM memory.kept_images WHERE id IN " _LEAVING
                     "; DELETE FROM memory.kept_groups WHERE led IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("DELETE FROM memory.kept_%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].photo);
  return ok;
}

static GArray *_ids(const char *sql)
{
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(int));
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), sql, -1, &stmt, NULL);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int id = sqlite3_column_int(stmt, 0);
    g_array_append_val(ids, id);
  }
  sqlite3_finalize(stmt);
  return ids;
}

// a photo's folder as the library has it, and its file's name there. from
// `images` of the library, or of what was kept
static gboolean _file_of(const int image, const char *images, const char *folders, gchar **folder, gchar **name)
{
  gchar *sql = g_strdup_printf("SELECT f.folder, i.filename FROM %s AS i JOIN %s AS f ON f.id = i.film_id WHERE i.id = %d",
                               images, folders, image);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), sql, -1, &stmt, NULL);
  const gboolean found = sqlite3_step(stmt) == SQLITE_ROW;
  if(found)
  {
    *folder = g_strdup((const char *)sqlite3_column_text(stmt, 0));
    *name = g_strdup((const char *)sqlite3_column_text(stmt, 1));
  }
  sqlite3_finalize(stmt);
  g_free(sql);
  return found;
}

// into memory.leaving: all the library has of the file. its folder may be
// there by two paths. a hard link of the name in another folder is another file
static gboolean _gather(const char *folder, const char *name)
{
  GStatBuf own, other;
  const gboolean is_there = !g_stat(folder, &own);
  GArray *films = g_array_new(FALSE, FALSE, sizeof(int));
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT DISTINCT f.id, f.folder FROM main.images AS i"
                              " JOIN main.film_rolls AS f ON f.id = i.film_id WHERE i.filename = ?1",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, name, -1, SQLITE_TRANSIENT);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int film = sqlite3_column_int(stmt, 0);
    const char *path = (const char *)sqlite3_column_text(stmt, 1);
    if(!g_strcmp0(path, folder)
       || (is_there && !g_stat(path, &other) && other.st_dev == own.st_dev && other.st_ino == own.st_ino))
      g_array_append_val(films, film);
  }
  sqlite3_finalize(stmt);
  gboolean ok = TRUE;
  for(guint i = 0; ok && i < films->len; i++)
  {
    DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                                "INSERT OR IGNORE INTO memory.leaving"
                                " SELECT id FROM main.images WHERE film_id = ?1 AND filename = ?2",
                                -1, &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, g_array_index(films, int, i));
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 2, name, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
  }
  g_array_free(films, TRUE);
  return ok;
}

// the library has more of a photo than its file and its sidecar tell
static gboolean _holds_more(const int image, const gboolean has_sidecar)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(
    dt_database_get(darktable.db),
    "SELECT i.write_timestamp,"
    " i.version > 0 OR i.flags & 15 <> 0"
    " OR (EXISTS (SELECT 1 FROM main.history WHERE imgid = i.id)"
    "     AND (h.current_hash IS NULL OR " DTE_IS_EDITED_SQL "))"
    " OR EXISTS (SELECT 1 FROM main.color_labels WHERE imgid = i.id)"
    " OR EXISTS (SELECT 1 FROM main.meta_data WHERE id = i.id)"
    " OR EXISTS (SELECT 1 FROM main.tagged_images AS t JOIN data.tags AS n ON n.id = t.tagid"
    "            WHERE t.imgid = i.id AND (n.name NOT LIKE 'darktable|%' OR n.name = '" DTE_PICKED "'))"
    " FROM main.images AS i LEFT JOIN main.history_hash AS h ON h.imgid = i.id WHERE i.id = ?1",
    -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, image);
  gboolean more = FALSE;
  if(sqlite3_step(stmt) == SQLITE_ROW)
  {
    // _note_library_ahead() in dtengine.c. one changed later is another
    // application's: it stays as it is
    const sqlite3_int64 written = sqlite3_column_int64(stmt, 0);
    more = written < -1 || ((written <= 0 || !has_sidecar) && sqlite3_column_int(stmt, 1));
  }
  sqlite3_finalize(stmt);
  return more;
}

// so that each version's sidecar has what the library has of it. FALSE: one
// could not be written
static gboolean _flush(const GArray *ids, gboolean *wrote)
{
  *wrote = FALSE;
  gboolean ok = TRUE;
  for(guint i = 0; ok && i < ids->len; i++)
  {
    const int image = g_array_index(ids, int, i);
    gchar *sidecar = dte_sidecar_of(image);
    if(_holds_more(image, g_file_test(sidecar, G_FILE_TEST_EXISTS)))
    {
      ok = !dte_write_sidecar(image) && g_file_test(sidecar, G_FILE_TEST_EXISTS);
      *wrote = TRUE;
    }
    g_free(sidecar);
  }
  return ok;
}

// "IMG_1_02.CR2": 2, and the length of "IMG_1"; -1 for a name without a number
static int _version_in(const char *name, size_t *stem)
{
  const char *end = strrchr(name, '.');
  if(!end) end = name + strlen(name);
  const char *digits = end;
  while(digits > name && g_ascii_isdigit(digits[-1])) digits--;
  if(digits == end || digits == name || digits[-1] != '_') return -1;
  *stem = digits - 1 - name;
  return atoi(digits);
}

static gboolean _has_version(const char *folder, const char *name, const int version)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT 1 FROM main.images AS i JOIN main.film_rolls AS f ON f.id = i.film_id"
                              " WHERE f.folder = ?1 AND i.filename = ?2 AND i.version = ?3", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, folder, -1, SQLITE_TRANSIENT);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 2, name, -1, SQLITE_TRANSIENT);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 3, version);
  const gboolean has = sqlite3_step(stmt) == SQLITE_ROW;
  sqlite3_finalize(stmt);
  return has;
}

// the files that go with a photo, itself last. a version's are named after it,
// "IMG_1_01.CR2.xmp", and so are those of another photo IMG_1_01.CR2: they are
// that one's, or if both use them nobody can tell. then it is NULL
static GPtrArray *_files(const char *folder, const char *name)
{
  size_t stem = 0;
  const int number = _version_in(name, &stem);
  if(number > 0)
  {
    const char *end = strrchr(name, '.');
    gchar *other = g_strdup_printf("%.*s%s", (int)stem, name, end ? end : "");
    const gboolean shared = _has_version(folder, other, number);
    g_free(other);
    if(shared) return NULL;
  }
  const char *end = strrchr(name, '.');
  const size_t length = end ? (size_t)(end - name) : strlen(name);
  GPtrArray *files = g_ptr_array_new_with_free_func(g_free);
  gboolean shared = FALSE;
  GDir *directory = g_dir_open(folder, 0, NULL);
  const char *file;
  while(directory && !shared && (file = g_dir_read_name(directory)))
  {
    const char *kind = g_str_has_suffix(file, ".xmp") ? ".xmp" : g_str_has_suffix(file, DT_DTDATA_EXT) ? DT_DTDATA_EXT : NULL;
    if(!kind || strncmp(file, name, length)) continue;
    gchar *of = g_strndup(file, strlen(file) - strlen(kind));
    gboolean is_own = !strcmp(of, name);
    size_t of_stem = 0;
    const int version = is_own ? 0 : _version_in(of, &of_stem);
    const char *of_end = strrchr(of, '.');
    if(!is_own && version >= 0 && of_stem == length && !g_strcmp0(of_end, end))
    {
      gchar *photo = g_build_filename(folder, of, NULL);
      GStatBuf there;
      const gboolean is_others = !g_lstat(photo, &there);
      g_free(photo);
      shared = is_others && _has_version(folder, name, version);
      is_own = !is_others;
    }
    if(is_own) g_ptr_array_add(files, g_build_filename(folder, file, NULL));
    g_free(of);
  }
  if(directory) g_dir_close(directory);
  if(shared)
  {
    g_ptr_array_free(files, TRUE);
    return NULL;
  }
  g_ptr_array_add(files, g_build_filename(folder, name, NULL));
  return files;
}

// a copy of the rows goes to memory
static gboolean _keep(void)
{
  gboolean ok = _forget_kept()
                && _run("INSERT INTO memory.kept_images SELECT * FROM main.images WHERE id IN " _LEAVING
                        "; INSERT OR REPLACE INTO memory.kept_folders SELECT id, folder FROM main.film_rolls"
                        " WHERE id IN (SELECT film_id FROM main.images WHERE id IN " _LEAVING ")"
                        "; INSERT INTO memory.kept_groups SELECT id, group_id,"
                        "  (SELECT MIN(o.id) FROM main.images AS o WHERE o.group_id = i.group_id AND o.id NOT IN " _LEAVING ")"
                        " FROM main.images AS i WHERE group_id IN " _LEAVING " AND id NOT IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("INSERT INTO memory.kept_%s SELECT * FROM main.%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].name,
              _tables[i].photo);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = _run("INSERT INTO memory.kept_%s SELECT * FROM main.%s"
              " WHERE id IN (SELECT %s FROM main.images WHERE id IN " _LEAVING ")"
              " AND id NOT IN (SELECT id FROM memory.kept_%s)", _names[i].name, _names[i].name, _names[i].column, _names[i].name);
  return ok;
}

static gboolean _delete(void)
{
  gboolean ok = _run("UPDATE main.images SET group_id = (SELECT leads FROM memory.kept_groups AS g WHERE g.id = images.id AND g.led IN " _LEAVING ")"
                     " WHERE group_id IN " _LEAVING " AND id NOT IN " _LEAVING
                     // one that leads others cannot be deleted before them
                     "; UPDATE main.images SET group_id = id WHERE id IN " _LEAVING
                     "; DELETE FROM main.selected_images WHERE imgid IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("DELETE FROM main.%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].photo);
  return ok && _run("DELETE FROM main.images WHERE id IN " _LEAVING);
}

// the rows as they were, in a folder that has this number now
static gboolean _insert(const int film)
{
  gboolean ok = TRUE;
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = _run("INSERT INTO main.%s SELECT * FROM memory.kept_%s AS k"
              " WHERE k.id IN (SELECT %s FROM memory.kept_images WHERE id IN " _LEAVING ")"
              " AND NOT EXISTS (SELECT 1 FROM main.%s AS m WHERE %s);"
              // another photo may have brought the name back, with another number
              "UPDATE memory.kept_images SET %s ="
              " (SELECT m.id FROM memory.kept_%s AS k JOIN main.%s AS m ON %s WHERE k.id = %s ORDER BY m.id <> k.id LIMIT 1)"
              " WHERE id IN " _LEAVING " AND %s IN (SELECT id FROM memory.kept_%s)",
              _names[i].name, _names[i].name, _names[i].column, _names[i].name, _names[i].same, _names[i].column,
              _names[i].name, _names[i].name, _names[i].same, _names[i].column, _names[i].column, _names[i].name);
  ok = ok && _run("DELETE FROM memory.coming; INSERT INTO memory.coming SELECT * FROM memory.kept_images WHERE id IN " _LEAVING
                  "; UPDATE memory.coming SET group_id = id; UPDATE memory.coming SET film_id = %d WHERE %d > 0"
                  "; INSERT INTO main.images SELECT * FROM memory.coming; DELETE FROM memory.coming", film, film)
       // to the group it was of, if that is there, and what it led
       && _run("UPDATE main.images SET group_id = (SELECT k.group_id FROM memory.kept_images AS k WHERE k.id = images.id)"
               " WHERE id IN " _LEAVING " AND (SELECT k.group_id FROM memory.kept_images AS k WHERE k.id = images.id)"
               "                              IN (SELECT id FROM main.images)"
               "; UPDATE main.images SET group_id = (SELECT g.led FROM memory.kept_groups AS g"
               "   WHERE g.id = images.id AND g.leads = images.group_id AND g.led IN " _LEAVING ")"
               " WHERE EXISTS (SELECT 1 FROM memory.kept_groups AS g"
               "   WHERE g.id = images.id AND g.leads = images.group_id AND g.led IN " _LEAVING ")");
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("INSERT OR REPLACE INTO main.%s SELECT * FROM memory.kept_%s WHERE %s IN " _LEAVING, _tables[i].name,
              _tables[i].name, _tables[i].photo);
  return ok;
}

// what darktable remembers of them, and of the photos that were or are in a
// group with them
static void _forget_cached(const GArray *ids, const GArray *others)
{
  for(guint i = 0; i < ids->len; i++)
  {
    dte_drop_decoded(g_array_index(ids, int, i));
    dt_image_cache_remove(g_array_index(ids, int, i));
  }
  for(guint i = 0; i < others->len; i++) dt_image_cache_remove(g_array_index(others, int, i));
}

#define _GROUPED "SELECT id FROM memory.kept_groups WHERE led IN " _LEAVING

// TRUE if it is in the library, or gone from it, for good
static gboolean _commit(void)
{
  dt_database_release_transaction(darktable.db);
  return !dte_end_failed_commit();
}

// all the library has of a photo's file; NULL for a photo it does not have
static GArray *_all_of(const int image)
{
  gchar *folder = NULL, *name = NULL;
  GArray *ids = NULL;
  g_mutex_lock(&dte_library_write_lock);
  if(_file_of(image, "main.images", "main.film_rolls", &folder, &name) && _prepare() && _gather(folder, name))
    ids = _ids("SELECT id FROM memory.leaving ORDER BY id");
  g_mutex_unlock(&dte_library_write_lock);
  g_free(name);
  g_free(folder);
  return ids;
}

// of a file nothing uses, all of `ids`. call it with the lock held
static int _take_out(const int image, const dte_move_files move, void *data, const GArray *ids)
{
  gchar *folder = NULL, *name = NULL;
  if(!_file_of(image, "main.images", "main.film_rolls", &folder, &name)) return DTE_OUT_GONE;
  int result = DTE_OUT_FAILED;
  GPtrArray *files = NULL;
  gchar *path = g_build_filename(folder, name, NULL);
  GStatBuf there;
  const gboolean is_there = !g_lstat(path, &there);
  if(move && !is_there)
    result = DTE_OUT_MISSING;
  else if(!_prepare() || !_gather(folder, name))
    result = DTE_OUT_FAILED;
  else if(_number("SELECT COUNT(*) FROM memory.leaving") != (int)ids->len)
    // another version came just now
    result = DTE_OUT_BUSY;
  else
  {
    // without its file nothing can be written beside it: what is in no sidecar
    // would be lost with the app's end
    gboolean ok = TRUE, wrote = FALSE;
    for(guint i = 0; !is_there && ok && i < ids->len; i++)
      if(_holds_more(g_array_index(ids, int, i), TRUE)) ok = FALSE;
    if(!ok)
      result = DTE_OUT_UNSAVED;
    else if(_number("SELECT 1 FROM main.overlay WHERE overlay_id IN " _LEAVING " AND imgid NOT IN " _LEAVING))
      result = DTE_OUT_USED;
    else if(move && !(files = _files(folder, name)))
      result = DTE_OUT_SHARED;
    else if(is_there && !_flush(ids, &wrote))
      result = DTE_OUT_UNSAVED;
    else
    {
      if(files && wrote)
      {
        // it is among them
        g_ptr_array_free(files, TRUE);
        files = _files(folder, name);
      }
      dt_database_start_transaction(darktable.db);
      const gboolean out = (files || !move) && _keep() && _delete();
      const char *const *paths = files ? (const char *const *)files->pdata : NULL;
      const gboolean moved = out && (!move || !move(data, FALSE, paths, files->len));
      if(!moved)
      {
        dt_database_rollback_transaction(darktable.db);
        dte_end_failed_commit();
        if(out) result = DTE_OUT_REFUSED;
      }
      else if(_commit())
      {
        GArray *others = _ids(_GROUPED);
        _forget_cached(ids, others);
        g_array_free(others, TRUE);
        result = DTE_OUT_DONE;
      }
      else if(move)
        move(data, TRUE, paths, files->len);
    }
  }
  if(files) g_ptr_array_free(files, TRUE);
  g_free(path);
  g_free(name);
  g_free(folder);
  return result;
}

int dte_photo_take_out(const int image, const dte_move_files move, void *data, int **ids, int *count)
{
  *ids = NULL;
  *count = 0;
  if(!darktable.db) return DTE_OUT_FAILED;
  GArray *photos = _all_of(image);
  if(!photos) return DTE_OUT_GONE;
  int result = DTE_OUT_BUSY;
  if(_end_uses(photos))
  {
    g_mutex_lock(&dte_library_write_lock);
    result = _take_out(image, move, data, photos);
    g_mutex_unlock(&dte_library_write_lock);
    if(result != DTE_OUT_DONE) _let_use(photos);
  }
  if(result == DTE_OUT_DONE)
  {
    *count = photos->len;
    *ids = malloc(sizeof(int) * photos->len);
    memcpy(*ids, photos->data, sizeof(int) * photos->len);
  }
  g_array_free(photos, TRUE);
  return result;
}

// the number of a folder of the library, of the one it was if that is still so
static int _film_of(const char *folder)
{
  const dt_filmid_t film = dt_film_get_id(folder);
  if(dt_is_valid_filmid(film)) return film;
  dt_film_t made;
  dt_film_init(&made);
  const dt_filmid_t id = dt_film_new(&made, folder);
  dt_film_cleanup(&made);
  return dt_is_valid_filmid(id) ? id : 0;
}

static int _put_back(const GArray *ids, const dte_move_files move, void *data)
{
  gchar *folder = NULL, *name = NULL;
  if(!ids->len || !_prepare()) return DTE_OUT_FAILED;
  for(guint i = 0; i < ids->len; i++)
    if(!_run("INSERT OR IGNORE INTO memory.leaving VALUES (%d)", g_array_index(ids, int, i))) return DTE_OUT_FAILED;
  if(_number("SELECT COUNT(*) FROM memory.kept_images WHERE id IN " _LEAVING) != (int)ids->len
     || !_file_of(g_array_index(ids, int, 0), "memory.kept_images", "memory.kept_folders", &folder, &name))
    return DTE_OUT_GONE;
  int result = DTE_OUT_FAILED;
  gchar *path = g_build_filename(folder, name, NULL);
  if(_number("SELECT 1 FROM main.images WHERE id IN " _LEAVING) || dt_is_valid_imgid(dt_image_get_id_full_path(path))
     || dt_is_valid_imgid(dte_photo_at(path)))
    // it was added again
    result = DTE_OUT_KNOWN;
  else
  {
    dt_database_start_transaction(darktable.db);
    // the paths of its folder each have their own. all but the first keep
    // theirs: a folder's number goes with nothing but its removal
    const gboolean is_one = _number("SELECT COUNT(DISTINCT film_id) FROM memory.kept_images WHERE id IN " _LEAVING) == 1;
    const int film = is_one ? _film_of(folder) : 0;
    const gboolean in = (!is_one || film) && _insert(film);
    const gboolean moved = in && (!move || !move(data, FALSE, NULL, 0));
    if(!moved)
    {
      dt_database_rollback_transaction(darktable.db);
      dte_end_failed_commit();
      if(in) result = DTE_OUT_REFUSED;
    }
    else if(_commit())
    {
      GArray *others = _ids(_GROUPED);
      _forget_cached(ids, others);
      g_array_free(others, TRUE);
      _forget_kept();
      // one that did not come back from the Trash is written anew. without the
      // file, on a disk that is not there, nothing is
      GStatBuf there;
      gboolean wrote;
      if(!g_lstat(path, &there)) _flush(ids, &wrote);
      result = DTE_OUT_DONE;
    }
    else if(move)
      move(data, TRUE, NULL, 0);
  }
  g_free(path);
  g_free(name);
  g_free(folder);
  return result;
}

int dte_photo_put_back(const int *ids, const int count, const dte_move_files move, void *data)
{
  if(!darktable.db || !ids || count < 1) return DTE_OUT_FAILED;
  GArray *photos = g_array_new(FALSE, FALSE, sizeof(int));
  g_array_append_vals(photos, ids, count);
  g_mutex_lock(&dte_library_write_lock);
  const int result = _put_back(photos, move, data);
  g_mutex_unlock(&dte_library_write_lock);
  if(result == DTE_OUT_DONE) _let_use(photos);
  g_array_free(photos, TRUE);
  return result;
}
