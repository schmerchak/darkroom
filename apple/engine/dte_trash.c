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
#include "common/datetime.h"
#include "common/dtdata.h"
#include "common/film.h"
#include "common/image.h"
#include "common/image_cache.h"

#include <glib/gstdio.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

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
static gboolean _end_uses_within(const GArray *ids, const gint64 time)
{
  const gint64 until = g_get_monotonic_time() + time;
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

static gboolean _end_uses(const GArray *ids) { return _end_uses_within(ids, 10 * G_TIME_SPAN_SECOND); }

static gboolean _prepare(void)
{
  gboolean ok = dte_run("CREATE TABLE IF NOT EXISTS memory.leaving (id INTEGER PRIMARY KEY);"
                        "CREATE TABLE IF NOT EXISTS memory.kept_images AS SELECT * FROM main.images WHERE 0;"
                        "CREATE INDEX IF NOT EXISTS memory.kept_images_id ON kept_images (id);"
                        // on their way back. a table cannot be dropped while anyone
                        // reads the library, so it stays
                        "CREATE TABLE IF NOT EXISTS memory.coming AS SELECT * FROM main.images WHERE 0;"
                        "CREATE TABLE IF NOT EXISTS memory.kept_folders (id INTEGER PRIMARY KEY, folder VARCHAR);"
                        // the photos a group was left with: the one that led them, and leads now
                        "CREATE TABLE IF NOT EXISTS memory.kept_groups (id INTEGER, led INTEGER, leads INTEGER);"
                        "CREATE INDEX IF NOT EXISTS memory.kept_groups_led ON kept_groups (led);"
                        // its tags by name: an album can be deleted meanwhile, and its
                        // number be another tag's
                        "CREATE TABLE IF NOT EXISTS memory.kept_tag_names (imgid INTEGER, tagid INTEGER, name VARCHAR);"
                        "CREATE INDEX IF NOT EXISTS memory.kept_tag_names_photo ON kept_tag_names (imgid);"
                        // the sidecars set aside (_set_aside()), in that order
                        "CREATE TABLE IF NOT EXISTS memory.kept_aside"
                        " (n INTEGER PRIMARY KEY, id INTEGER, sidecar VARCHAR, aside VARCHAR, ours INTEGER);"
                        "CREATE INDEX IF NOT EXISTS memory.kept_aside_photo ON kept_aside (id)");
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = dte_run("CREATE TABLE IF NOT EXISTS memory.kept_%s AS SELECT * FROM main.%s WHERE 0;"
                 "CREATE INDEX IF NOT EXISTS memory.kept_%s_photo ON kept_%s (%s)",
                 _tables[i].name, _tables[i].name, _tables[i].name, _tables[i].name, _tables[i].photo);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = dte_run("CREATE TABLE IF NOT EXISTS memory.kept_%s AS SELECT * FROM main.%s WHERE 0", _names[i].name, _names[i].name);
  return ok && dte_run("DELETE FROM memory.leaving");
}

static gboolean _forget_kept(void)
{
  gboolean ok = dte_run("DELETE FROM memory.kept_images WHERE id IN " _LEAVING
                        "; DELETE FROM memory.kept_groups WHERE led IN " _LEAVING
                        "; DELETE FROM memory.kept_tag_names WHERE imgid IN " _LEAVING
                        "; DELETE FROM memory.kept_aside WHERE id IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = dte_run("DELETE FROM memory.kept_%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].photo);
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
// `images` of the library, or of what was kept. DTE_OUT_DONE, _GONE, or _FAILED
// for a library that cannot be read, as after a write to a full disk
static int _file_of(const int image, const char *images, const char *folders, gchar **folder, gchar **name)
{
  gchar *sql = g_strdup_printf("SELECT f.folder, i.filename FROM %s AS i JOIN %s AS f ON f.id = i.film_id WHERE i.id = %d",
                               images, folders, image);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), sql, -1, &stmt, NULL);
  const int step = sqlite3_step(stmt);
  if(step == SQLITE_ROW)
  {
    *folder = g_strdup((const char *)sqlite3_column_text(stmt, 0));
    *name = g_strdup((const char *)sqlite3_column_text(stmt, 1));
  }
  sqlite3_finalize(stmt);
  g_free(sql);
  return step == SQLITE_ROW ? DTE_OUT_DONE : step == SQLITE_DONE ? DTE_OUT_GONE : DTE_OUT_FAILED;
}

// two names but for their Unicode form, and with `folded` their case
static gboolean _is_same_text(const char *a, const char *b, const gboolean folded)
{
  gchar *form_a = g_utf8_normalize(a, -1, G_NORMALIZE_NFD), *form_b = g_utf8_normalize(b, -1, G_NORMALIZE_NFD);
  if(folded && form_a && form_b)
  {
    gchar *folded_a = g_utf8_casefold(form_a, -1), *folded_b = g_utf8_casefold(form_b, -1);
    g_free(form_a);
    g_free(form_b);
    form_a = folded_a;
    form_b = folded_b;
  }
  const gboolean same = form_a && form_b && !strcmp(form_a, form_b);
  g_free(form_a);
  g_free(form_b);
  return same;
}

// two names in a folder are one file's. the disk says so if it has the file; if
// not, what it does with such names
static gboolean _is_same_name(const char *folder, const char *a, const char *b)
{
  if(!strcmp(a, b)) return TRUE;
  if(g_str_is_ascii(a) && g_str_is_ascii(b) && g_ascii_strcasecmp(a, b)) return FALSE;
  const long minds_case = pathconf(folder, _PC_CASE_SENSITIVE);
  const gboolean same_case = _is_same_text(a, b, FALSE);
  if(!same_case && (minds_case == 1 || !_is_same_text(a, b, TRUE))) return FALSE;
  gchar *path_a = g_build_filename(folder, a, NULL), *path_b = g_build_filename(folder, b, NULL);
  GStatBuf there_a, there_b;
  const gboolean has_a = !g_lstat(path_a, &there_a), has_b = !g_lstat(path_b, &there_b);
  const gboolean same = has_a && has_b ? there_a.st_dev == there_b.st_dev && there_a.st_ino == there_b.st_ino
                                       : !has_a && !has_b && (same_case || minds_case == 0);
  g_free(path_a);
  g_free(path_b);
  return same;
}

// all the library has of a file, or of one version. its folder may be there by
// two paths. a hard link of the name in another folder is another file. NULL:
// the library cannot be read
static GArray *_photos_of(const char *folder, const char *name, const int version)
{
  GStatBuf own, other;
  const gboolean is_there = !g_stat(folder, &own);
  GArray *films = g_array_new(FALSE, FALSE, sizeof(int)), *photos = g_array_new(FALSE, FALSE, sizeof(int));
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT id, folder FROM main.film_rolls", -1, &stmt, NULL);
  int step;
  while((step = sqlite3_step(stmt)) == SQLITE_ROW)
  {
    const int film = sqlite3_column_int(stmt, 0);
    const char *path = (const char *)sqlite3_column_text(stmt, 1);
    if(!g_strcmp0(path, folder)
       || (is_there && path && !g_stat(path, &other) && other.st_dev == own.st_dev && other.st_ino == own.st_ino))
      g_array_append_val(films, film);
  }
  sqlite3_finalize(stmt);
  gboolean ok = step == SQLITE_DONE;
  // those that may be the same: _is_same_name() tells
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT id, filename FROM main.images WHERE film_id = ?1 AND (?3 < 0 OR version = ?3)"
                              " AND (filename = ?2 COLLATE NOCASE OR filename GLOB '*[^ -~]*')", -1, &stmt, NULL);
  for(guint i = 0; ok && i < films->len; i++)
  {
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, g_array_index(films, int, i));
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 2, name, -1, SQLITE_TRANSIENT);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 3, version);
    while((step = sqlite3_step(stmt)) == SQLITE_ROW)
    {
      const int photo = sqlite3_column_int(stmt, 0);
      if(_is_same_name(folder, name, (const char *)sqlite3_column_text(stmt, 1))) g_array_append_val(photos, photo);
    }
    ok = step == SQLITE_DONE;
    sqlite3_reset(stmt);
  }
  sqlite3_finalize(stmt);
  g_array_free(films, TRUE);
  if(ok) return photos;
  g_array_free(photos, TRUE);
  return NULL;
}

// or it cannot be told
static gboolean _has(const char *folder, const char *name, const int version)
{
  GArray *photos = _photos_of(folder, name, version);
  const gboolean has = !photos || photos->len > 0;
  if(photos) g_array_free(photos, TRUE);
  return has;
}

// into memory.leaving
static gboolean _gather(const char *folder, const char *name)
{
  GArray *photos = _photos_of(folder, name, -1);
  if(!photos) return FALSE;
  gboolean ok = photos->len > 0;
  for(guint i = 0; ok && i < photos->len; i++)
    ok = dte_run("INSERT OR IGNORE INTO memory.leaving VALUES (%d)", g_array_index(photos, int, i));
  g_array_free(photos, TRUE);
  return ok;
}

// a file is there, or its disk is not and nobody can tell
static gboolean _may_be_there(const char *path)
{
  GStatBuf there;
  if(!g_lstat(path, &there)) return TRUE;
  if(errno != ENOENT && errno != ENOTDIR) return TRUE;
  // as FileState has it in PhotoLibrary.swift
  gchar **parts = g_strsplit(path, "/", 4);
  gboolean is_away = FALSE;
  if(g_strv_length(parts) == 4 && !strcmp(parts[1], "Volumes"))
  {
    gchar *volume = g_strconcat("/Volumes/", parts[2], NULL);
    is_away = g_stat(volume, &there) != 0;
    g_free(volume);
  }
  g_strfreev(parts);
  return is_away;
}

// what of a photo's edits would be lost with its rows
typedef enum _lack_t
{
  _LACKS_NOTHING,
  _LACKS_EDITS,  // its sidecar is without them
  _IS_ANOTHERS   // so is its sidecar, which another application wrote
} _lack_t;

static _lack_t _lack(const int image, const char *sidecar)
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
    "            WHERE t.imgid = i.id AND (n.name NOT LIKE 'darktable|%' OR n.name = '" DTE_PICKED "'"
    "                                  OR n.name LIKE '" DTE_ALBUM "%'))"
    " FROM main.images AS i LEFT JOIN main.history_hash AS h ON h.imgid = i.id WHERE i.id = ?1",
    -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, image);
  // so it is said if the library cannot be read
  _lack_t lack = _LACKS_EDITS;
  if(sqlite3_step(stmt) == SQLITE_ROW)
  {
    lack = _LACKS_NOTHING;
    // dte_note_library_ahead() in dtengine.c
    const sqlite3_int64 written = sqlite3_column_int64(stmt, 0);
    const gboolean is_ahead = written < -1, has_edits = is_ahead || sqlite3_column_int(stmt, 1);
    GStatBuf there;
    if(!g_stat(sidecar, &there))
    {
      if(there.st_mtime != ABS(written))
        lack = has_edits ? _IS_ANOTHERS : _LACKS_NOTHING;
      else if(is_ahead)
        lack = _LACKS_EDITS;
    }
    else if(is_ahead || (has_edits && (written <= 0 || !_may_be_there(sidecar))))
      lack = _LACKS_EDITS;
  }
  sqlite3_finalize(stmt);
  return lack;
}

static gboolean _lacks_nothing(const int image)
{
  gchar *sidecar = dte_sidecar_of(image);
  const _lack_t lack = _lack(image, sidecar);
  g_free(sidecar);
  return lack == _LACKS_NOTHING;
}

// by its fields: written anew, their order can change
static gboolean _says_the_same(const char *sidecar, const char *other)
{
  GHashTable *a = dte_sidecar_fields(sidecar), *b = dte_sidecar_fields(other);
  gboolean same = g_hash_table_size(a) == g_hash_table_size(b);
  GHashTableIter each;
  gpointer key, value;
  g_hash_table_iter_init(&each, a);
  while(same && g_hash_table_iter_next(&each, &key, &value)) same = !g_strcmp0(value, g_hash_table_lookup(b, key));
  g_hash_table_destroy(a);
  g_hash_table_destroy(b);
  return same;
}

// where another application wrote the sidecar anew, both versions are kept: the
// one with the library's edits takes its name, which is the one that is read as
// the photo is added again, and the other's is beside it, "IMG_1.CR2.other.xmp",
// untouched. the library is not told, as it would be of a sidecar of its own:
// it is as it was once they are back (_put_asides_back())
static gboolean _set_aside(const int image, const char *sidecar)
{
  gchar *stem = g_strndup(sidecar, strlen(sidecar) - strlen(".xmp")), *aside = g_strconcat(stem, ".other.xmp", NULL);
  gchar *directory = g_path_get_dirname(sidecar), *name = g_path_get_basename(sidecar);
  gchar *ours = g_strdup_printf("%s/.%s.ours", directory, name);
  GStatBuf there;
  for(int n = 2; !g_lstat(aside, &there); n++)
  {
    g_free(aside);
    aside = g_strdup_printf("%s.%d.other.xmp", stem, n);
  }
  g_unlink(ours);
  gboolean ok = !dte_write_sidecar_to(image, sidecar, ours);
  // none is written if theirs has all of it. it may only have been copied
  if(ok && !g_stat(ours, &there) && !_says_the_same(sidecar, ours))
  {
    sqlite3_stmt *stmt;
    DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                                "INSERT INTO memory.kept_aside (id, sidecar, aside, ours) VALUES (?1, ?2, ?3, ?4)", -1,
                                &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, image);
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 2, sidecar, -1, SQLITE_TRANSIENT);
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 3, aside, -1, SQLITE_TRANSIENT);
    DT_DEBUG_SQLITE3_BIND_INT64(stmt, 4, there.st_mtime);
    ok = sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
    ok = ok && !g_rename(sidecar, aside);
    if(ok && g_rename(ours, sidecar))
    {
      g_rename(aside, sidecar);
      ok = FALSE;
    }
  }
  g_unlink(ours);
  g_free(aside);
  g_free(ours);
  g_free(name);
  g_free(directory);
  g_free(stem);
  return ok;
}

// ours goes, unless it was changed since: the library has what it says
static void _put_asides_back(void)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT sidecar, aside, ours FROM memory.kept_aside WHERE id IN " _LEAVING " ORDER BY n DESC",
                              -1, &stmt, NULL);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const char *sidecar = (const char *)sqlite3_column_text(stmt, 0), *aside = (const char *)sqlite3_column_text(stmt, 1);
    GStatBuf there, other;
    if(!g_lstat(aside, &other) && (g_lstat(sidecar, &there) || there.st_mtime == sqlite3_column_int64(stmt, 2)))
      g_rename(aside, sidecar);
  }
  sqlite3_finalize(stmt);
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
    const _lack_t lack = _lack(image, sidecar);
    if(lack == _LACKS_EDITS) ok = !dte_write_sidecar(image) && g_file_test(sidecar, G_FILE_TEST_EXISTS);
    if(lack == _IS_ANOTHERS) ok = _set_aside(image, sidecar);
    if(lack != _LACKS_NOTHING) *wrote = TRUE;
    g_free(sidecar);
  }
  return ok;
}

static void _write_missing(const GArray *ids)
{
  for(guint i = 0; i < ids->len; i++)
  {
    gchar *sidecar = dte_sidecar_of(g_array_index(ids, int, i));
    if(_lack(g_array_index(ids, int, i), sidecar) == _LACKS_EDITS) dte_write_sidecar(g_array_index(ids, int, i));
    g_free(sidecar);
  }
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
    const gboolean shared = _has(folder, other, number);
    g_free(other);
    if(shared) return NULL;
  }
  const char *end = strrchr(name, '.');
  gchar *own_stem = g_strndup(name, end ? (size_t)(end - name) : strlen(name));
  GPtrArray *files = g_ptr_array_new_with_free_func(g_free);
  gboolean shared = FALSE;
  GDir *directory = g_dir_open(folder, 0, NULL);
  const char *file;
  while(directory && !shared && (file = g_dir_read_name(directory)))
  {
    static const char *const kinds[] = { ".xmp", DT_DTDATA_EXT };
    const char *kind = NULL;
    for(size_t i = 0; i < G_N_ELEMENTS(kinds); i++)
    {
      const size_t all = strlen(file), its = strlen(kinds[i]);
      if(all > its && !g_ascii_strcasecmp(file + all - its, kinds[i])) kind = kinds[i];
    }
    if(!kind) continue;
    gchar *of = g_strndup(file, strlen(file) - strlen(kind)), *as = g_strconcat(name, kind, NULL);
    gboolean is_own = _is_same_name(folder, file, as);
    size_t of_stem = 0;
    const int version = is_own ? -1 : _version_in(of, &of_stem);
    if(version >= 0)
    {
      // as it would be called if it is a version's
      const char *of_end = strrchr(of, '.');
      g_free(as);
      as = g_strdup_printf("%s%.*s%s%s", own_stem, (int)((of_end ? (size_t)(of_end - of) : strlen(of)) - of_stem), of + of_stem,
                           end ? end : "", kind);
      if(_is_same_name(folder, file, as))
      {
        // the photo of that name may be missing
        gchar *photo = g_build_filename(folder, of, NULL);
        GStatBuf there;
        const gboolean is_others = !g_lstat(photo, &there) || _has(folder, of, -1);
        g_free(photo);
        shared = is_others && _has(folder, name, version);
        is_own = !is_others;
      }
    }
    if(is_own) g_ptr_array_add(files, g_build_filename(folder, file, NULL));
    g_free(as);
    g_free(of);
  }
  g_free(own_stem);
  if(directory) g_dir_close(directory);
  if(shared)
  {
    g_ptr_array_free(files, TRUE);
    return NULL;
  }
  // with its sidecars, those of theirs that were set aside
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT aside FROM memory.kept_aside WHERE id IN " _LEAVING " ORDER BY n", -1, &stmt, NULL);
  while(sqlite3_step(stmt) == SQLITE_ROW) g_ptr_array_add(files, g_strdup((const char *)sqlite3_column_text(stmt, 0)));
  sqlite3_finalize(stmt);
  g_ptr_array_add(files, g_build_filename(folder, name, NULL));
  return files;
}

// a copy of the rows goes to memory
static gboolean _keep(void)
{
  gboolean ok = dte_run("INSERT INTO memory.kept_images SELECT * FROM main.images WHERE id IN " _LEAVING
                        "; INSERT OR REPLACE INTO memory.kept_folders SELECT id, folder FROM main.film_rolls"
                        " WHERE id IN (SELECT film_id FROM main.images WHERE id IN " _LEAVING ")"
                        "; INSERT INTO memory.kept_groups SELECT id, group_id,"
                        "  (SELECT MIN(o.id) FROM main.images AS o WHERE o.group_id = i.group_id AND o.id NOT IN " _LEAVING ")"
                        " FROM main.images AS i WHERE group_id IN " _LEAVING " AND id NOT IN " _LEAVING
                        "; INSERT INTO memory.kept_tag_names SELECT t.imgid, t.tagid, n.name"
                        " FROM main.tagged_images AS t JOIN data.tags AS n ON n.id = t.tagid WHERE t.imgid IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = dte_run("INSERT INTO memory.kept_%s SELECT * FROM main.%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].name,
                 _tables[i].photo);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = dte_run("INSERT INTO memory.kept_%s SELECT * FROM main.%s"
                 " WHERE id IN (SELECT %s FROM main.images WHERE id IN " _LEAVING ")"
                 " AND id NOT IN (SELECT id FROM memory.kept_%s)", _names[i].name, _names[i].name, _names[i].column, _names[i].name);
  return ok;
}

static gboolean _delete(void)
{
  gboolean ok = dte_run("UPDATE main.images SET group_id = (SELECT leads FROM memory.kept_groups AS g WHERE g.id = images.id AND g.led IN " _LEAVING ")"
                        " WHERE group_id IN " _LEAVING " AND id NOT IN " _LEAVING
                        // one that leads others cannot be deleted before them
                        "; UPDATE main.images SET group_id = id WHERE id IN " _LEAVING
                        "; DELETE FROM main.selected_images WHERE imgid IN " _LEAVING);
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = dte_run("DELETE FROM main.%s WHERE %s IN " _LEAVING, _tables[i].name, _tables[i].photo);
  return ok && dte_run("DELETE FROM main.images WHERE id IN " _LEAVING);
}

gboolean dte_trash_rename_tag(const int tag, const char *name)
{
  // none was in the Trash yet
  if(!_number("SELECT 1 FROM memory.sqlite_master WHERE name = 'kept_tag_names'")) return TRUE;
  sqlite3 *db = dt_database_get(darktable.db);
  static const char *const steps[] = {
    // their sidecars have the old one
    "UPDATE memory.kept_images SET write_timestamp = -write_timestamp WHERE write_timestamp > 0"
    " AND id IN (SELECT k.imgid FROM memory.kept_tag_names AS k JOIN data.tags AS t ON t.id = k.tagid AND t.name = k.name"
    "            WHERE t.id = ?1 AND ?2 <> '')",
    "UPDATE memory.kept_tag_names SET name = ?2 WHERE tagid = ?1 AND name = (SELECT name FROM data.tags WHERE id = ?1)",
  };
  gboolean ok = TRUE;
  for(size_t i = 0; ok && i < G_N_ELEMENTS(steps); i++)
  {
    sqlite3_stmt *stmt;
    DT_DEBUG_SQLITE3_PREPARE_V2(db, steps[i], -1, &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, tag);
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 2, name, -1, SQLITE_TRANSIENT);
    ok = sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
  }
  return ok;
}

// the tags that are still there, whichever number they have now. without one of
// them the sidecar says too much, and is written anew
static gboolean _insert_tags(void)
{
  return dte_run("INSERT OR REPLACE INTO main.tagged_images (imgid, tagid, position)"
                 " SELECT k.imgid, t.id, k.position FROM memory.kept_tagged_images AS k"
                 " JOIN memory.kept_tag_names AS n ON n.imgid = k.imgid AND n.tagid = k.tagid"
                 " JOIN data.tags AS t ON t.name = n.name WHERE k.imgid IN " _LEAVING
                 "; UPDATE main.images SET write_timestamp = -write_timestamp WHERE write_timestamp > 0 AND id IN " _LEAVING
                 " AND id IN (SELECT imgid FROM memory.kept_tag_names WHERE name NOT IN (SELECT name FROM data.tags))");
}

// the rows as they were, in a folder that has this number now
static gboolean _insert(const int film)
{
  gboolean ok = TRUE;
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_names); i++)
    ok = dte_run("INSERT INTO main.%s SELECT * FROM memory.kept_%s AS k"
                 " WHERE k.id IN (SELECT %s FROM memory.kept_images WHERE id IN " _LEAVING ")"
                 " AND NOT EXISTS (SELECT 1 FROM main.%s AS m WHERE %s);"
                 // another photo may have brought the name back, with another number
                 "UPDATE memory.kept_images SET %s ="
                 " (SELECT m.id FROM memory.kept_%s AS k JOIN main.%s AS m ON %s WHERE k.id = %s ORDER BY m.id <> k.id LIMIT 1)"
                 " WHERE id IN " _LEAVING " AND %s IN (SELECT id FROM memory.kept_%s)",
                 _names[i].name, _names[i].name, _names[i].column, _names[i].name, _names[i].same, _names[i].column,
                 _names[i].name, _names[i].name, _names[i].same, _names[i].column, _names[i].column, _names[i].name);
  ok = ok && dte_run("DELETE FROM memory.coming; INSERT INTO memory.coming SELECT * FROM memory.kept_images WHERE id IN " _LEAVING
                     "; UPDATE memory.coming SET group_id = id; UPDATE memory.coming SET film_id = %d WHERE %d > 0"
                     "; INSERT INTO main.images SELECT * FROM memory.coming; DELETE FROM memory.coming", film, film)
       // to the group it was of, if that is there, and what it led
       && dte_run("UPDATE main.images SET group_id = (SELECT k.group_id FROM memory.kept_images AS k WHERE k.id = images.id)"
                  " WHERE id IN " _LEAVING " AND (SELECT k.group_id FROM memory.kept_images AS k WHERE k.id = images.id)"
                  "                              IN (SELECT id FROM main.images)"
                  "; UPDATE main.images SET group_id = (SELECT g.led FROM memory.kept_groups AS g"
                  "   WHERE g.id = images.id AND g.leads = images.group_id AND g.led IN " _LEAVING ")"
                  " WHERE EXISTS (SELECT 1 FROM memory.kept_groups AS g"
                  "   WHERE g.id = images.id AND g.leads = images.group_id AND g.led IN " _LEAVING ")");
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    if(strcmp(_tables[i].name, "tagged_images"))
      ok = dte_run("INSERT OR REPLACE INTO main.%s SELECT * FROM memory.kept_%s WHERE %s IN " _LEAVING, _tables[i].name,
                   _tables[i].name, _tables[i].photo);
  return ok && _insert_tags();
}

// what darktable remembers of them, and of the photos that were or are in a
// group with them
static void _forget_cached(const GArray *ids)
{
  for(guint i = 0; i < ids->len; i++)
  {
    dte_drop_decoded(g_array_index(ids, int, i));
    dt_image_cache_remove(g_array_index(ids, int, i));
  }
  GArray *others = _ids("SELECT id FROM memory.kept_groups WHERE led IN " _LEAVING);
  for(guint i = 0; i < others->len; i++) dt_image_cache_remove(g_array_index(others, int, i));
  g_array_free(others, TRUE);
}

// all the library has of a photo's file. DTE_OUT_DONE, or why not
static int _all_of(const int image, GArray **ids)
{
  gchar *folder = NULL, *name = NULL;
  g_mutex_lock(&dte_library_write_lock);
  int result = _file_of(image, "main.images", "main.film_rolls", &folder, &name);
  if(result == DTE_OUT_DONE)
  {
    if(_prepare() && _gather(folder, name))
      *ids = _ids("SELECT id FROM memory.leaving ORDER BY id");
    else
      result = DTE_OUT_FAILED;
  }
  g_mutex_unlock(&dte_library_write_lock);
  g_free(name);
  g_free(folder);
  return result;
}

// of a file nothing uses, all of `ids`. call it with the lock held
static int _take_out(const int image, const gboolean anyway, const dte_move_files move, void *data, const GArray *ids)
{
  gchar *folder = NULL, *name = NULL;
  int result = _file_of(image, "main.images", "main.film_rolls", &folder, &name);
  if(result != DTE_OUT_DONE) return result;
  result = DTE_OUT_FAILED;
  GPtrArray *files = NULL;
  gchar *path = g_build_filename(folder, name, NULL);
  GStatBuf there;
  const gboolean is_there = !g_lstat(path, &there);
  if(move && !is_there)
    result = DTE_OUT_MISSING;
  else if(!_prepare() || !_gather(folder, name) || !_forget_kept())
    result = DTE_OUT_FAILED;
  else if(_number("SELECT COUNT(*) FROM memory.leaving") != (int)ids->len)
    // another version came just now
    result = DTE_OUT_BUSY;
  else
  {
    // without its file nothing can be written beside it: what is in no sidecar
    // is lost with the app's end
    gboolean ok = TRUE, wrote = FALSE;
    for(guint i = 0; !is_there && !anyway && ok && i < ids->len; i++) ok = _lacks_nothing(g_array_index(ids, int, i));
    if(!ok)
      result = DTE_OUT_UNSAVED;
    else if(_number("SELECT 1 FROM main.overlay WHERE overlay_id IN " _LEAVING " AND imgid NOT IN " _LEAVING))
      result = DTE_OUT_USED;
    else if(move && !(files = _files(folder, name)))
      result = DTE_OUT_SHARED;
    else if(is_there && !_flush(ids, &wrote) && !anyway)
      result = DTE_OUT_UNSAVED;
    else
    {
      if(files && wrote)
      {
        // it is among them
        g_ptr_array_free(files, TRUE);
        files = _files(folder, name);
      }
      // kept first: what is taken back here must not take the copies along
      const gboolean begun = (files || !move) && _keep() && dte_begin(), out = begun && _delete();
      const char *const *paths = files ? (const char *const *)files->pdata : NULL;
      const gboolean moved = out && (!move || !move(data, FALSE, paths, files->len));
      if(!moved)
      {
        if(begun) dte_rollback();
        if(out) result = DTE_OUT_REFUSED;
      }
      else if(dte_commit())
      {
        _forget_cached(ids);
        result = DTE_OUT_DONE;
      }
      else if(move)
        move(data, TRUE, paths, files->len);
    }
    if(result != DTE_OUT_DONE)
    {
      _put_asides_back();
      _forget_kept();
    }
  }
  if(files) g_ptr_array_free(files, TRUE);
  g_free(path);
  g_free(name);
  g_free(folder);
  return result;
}

int dte_photo_take_out(const int image, const int anyway, const dte_move_files move, void *data, int **ids, int *count)
{
  *ids = NULL;
  *count = 0;
  if(!darktable.db) return DTE_OUT_FAILED;
  GArray *photos = NULL;
  int result = _all_of(image, &photos);
  if(result != DTE_OUT_DONE) return result;
  result = DTE_OUT_BUSY;
  if(_end_uses(photos))
  {
    g_mutex_lock(&dte_library_write_lock);
    result = _take_out(image, anyway && !move, move, data, photos);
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
    if(!dte_run("INSERT OR IGNORE INTO memory.leaving VALUES (%d)", g_array_index(ids, int, i))) return DTE_OUT_FAILED;
  if(_number("SELECT COUNT(*) FROM memory.kept_images WHERE id IN " _LEAVING) != (int)ids->len
     || _file_of(g_array_index(ids, int, 0), "memory.kept_images", "memory.kept_folders", &folder, &name) != DTE_OUT_DONE)
    return DTE_OUT_GONE;
  int result = DTE_OUT_FAILED;
  gchar *path = g_build_filename(folder, name, NULL);
  if(_number("SELECT 1 FROM main.images WHERE id IN " _LEAVING) || dt_is_valid_imgid(dt_image_get_id_full_path(path))
     || dt_is_valid_imgid(dte_photo_at(path)) || _has(folder, name, -1))
    // it was added again
    result = DTE_OUT_KNOWN;
  else
  {
    const gboolean begun = dte_begin();
    // the paths of its folder each have their own. all but the first keep
    // theirs: a folder's number goes with nothing but its removal
    const gboolean is_one = _number("SELECT COUNT(DISTINCT film_id) FROM memory.kept_images WHERE id IN " _LEAVING) == 1;
    const int film = begun && is_one ? _film_of(folder) : 0;
    const gboolean in = begun && (!is_one || film) && _insert(film);
    const gboolean moved = in && (!move || !move(data, FALSE, NULL, 0));
    if(!moved)
    {
      if(begun) dte_rollback();
      if(in) result = DTE_OUT_REFUSED;
    }
    else if(dte_commit())
    {
      _forget_cached(ids);
      _put_asides_back();
      _forget_kept();
      // one that did not come back from the Trash is written anew. without the
      // file, on a disk that is not there, nothing is
      GStatBuf there;
      if(!g_lstat(path, &there)) _write_missing(ids);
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

int dte_is_file_of(const int image, const char *path)
{
  dt_image_basic_exif_t exif;
  if(!darktable.db || !path || !dte_basic_exif(path, &exif)) return 0;
  gboolean is_same = FALSE;
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT i.datetime_taken, IFNULL(c.alias, ''), IFNULL(m.name, '')"
                              " FROM main.images AS i LEFT JOIN main.cameras AS c ON c.id = i.camera_id"
                              " LEFT JOIN main.models AS m ON m.id = i.model_id WHERE i.id = ?1",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, image);
  char time[DTE_TIME_LENGTH] = { 0 };
  if(sqlite3_step(stmt) == SQLITE_ROW && dt_datetime_gtimespan_to_exif(time, sizeof(time), sqlite3_column_int64(stmt, 0)))
    // not by the maker: reading the model can end it before its first letter,
    // one past the array beside it (exif.cc:2217). the model is then not looked
    // up, and is as the camera wrote it
    is_same = !strncmp(time, exif.datetime, DTE_TIME_LENGTH - 1)
              && (!g_strcmp0((const char *)sqlite3_column_text(stmt, 1), exif.model)
                  || !g_strcmp0((const char *)sqlite3_column_text(stmt, 2), exif.model));
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  return is_same;
}

// into memory.leaving, instead of what is in it
static gboolean _leave(const GArray *ids)
{
  gboolean ok = dte_run("DELETE FROM memory.leaving");
  for(guint i = 0; ok && i < ids->len; i++) ok = dte_run("INSERT OR IGNORE INTO memory.leaving VALUES (%d)", g_array_index(ids, int, i));
  return ok;
}

// each photo of a move as it was. `gone`: it left the library, and is among
// the kept ones
static gboolean _prepare_moves(void)
{
  return dte_run("CREATE TABLE IF NOT EXISTS memory.kept_moves AS SELECT 0 AS move, 0 AS gone, 0 AS other, '' AS folder, *"
                 " FROM main.images WHERE 0");
}

#define _USER_TAGS_OF                                                                                        \
  "SELECT t.tagid FROM main.tagged_images AS t JOIN data.tags AS n ON n.id = t.tagid"                        \
  " WHERE (n.name NOT LIKE 'darktable|%%' OR n.name = '" DTE_PICKED "' OR n.name LIKE '" DTE_ALBUM "%%')"     \
  " AND t.imgid = "

// the library has nothing of `image` that it does not have of `other` too
static gboolean _adds_nothing(const int image, const int other)
{
  gchar *sql = g_strdup_printf(
    "SELECT 1 FROM main.images AS i JOIN main.images AS o ON o.id = %d"
    " LEFT JOIN main.history_hash AS h ON h.imgid = i.id LEFT JOIN main.history_hash AS g ON g.imgid = o.id"
    " WHERE i.id = %d"
    " AND (NOT EXISTS (SELECT 1 FROM main.history WHERE imgid = i.id)"
    "      OR (h.current_hash IS NOT NULL AND (NOT " DTE_IS_EDITED_SQL " OR h.current_hash IS g.current_hash)))"
    " AND (i.flags & 15 = 0 OR i.flags & 15 = o.flags & 15)"
    " AND NOT EXISTS (SELECT color FROM main.color_labels WHERE imgid = i.id"
    "                 EXCEPT SELECT color FROM main.color_labels WHERE imgid = o.id)"
    " AND NOT EXISTS (SELECT key, value FROM main.meta_data WHERE id = i.id"
    "                 EXCEPT SELECT key, value FROM main.meta_data WHERE id = o.id)"
    " AND NOT EXISTS (" _USER_TAGS_OF "i.id EXCEPT " _USER_TAGS_OF "o.id)"
    " AND NOT EXISTS (SELECT 1 FROM main.overlay WHERE overlay_id = i.id)",
    other, image);
  const gboolean adds_nothing = _number(sql) == 1;
  g_free(sql);
  return adds_nothing;
}

// those of `ids` that one of `others` has all of go to `gone`, the rest to `stay`
static void _part(const GArray *ids, const GArray *others, GArray *stay, GArray *gone)
{
  for(guint i = 0; i < ids->len; i++)
  {
    const int image = g_array_index(ids, int, i);
    gboolean goes = FALSE;
    for(guint o = 0; !goes && o < others->len; o++) goes = _adds_nothing(image, g_array_index(others, int, o));
    g_array_append_val(goes ? gone : stay, image);
  }
}

static int _version_of(const int image)
{
  gchar *sql = g_strdup_printf("SELECT version FROM main.images WHERE id = %d", image);
  const int version = _number(sql);
  g_free(sql);
  return version;
}

// what the file's metadata says, for another picture than it was. marks stay
static void _read_metadata(const int image, const char *path)
{
  const int rating = dte_rating_bits(image);
  int width = 0, height = 0;
  const gboolean has_preview = dte_preview_size(path, &width, &height);
  dt_image_t *img = dt_image_cache_get(image, 'w');
  if(!img) return;
  const int32_t job_flags = img->job_flags;
  img->job_flags |= DT_IMAGE_JOB_NO_METADATA;
  dt_exif_read(img, path);
  img->job_flags = job_flags;
  dt_image_cache_write_release(img, DT_IMAGE_CACHE_RELAXED);
  if(rating >= 0) dte_set_rating_bits(image, rating);
  if(has_preview) dte_take_preview_size(image, width, height);
  dte_set_final_size(image, 0, 0);
}

static void _forget_all_cached(const GArray *ids)
{
  for(guint i = 0; i < ids->len; i++)
  {
    dte_drop_decoded(g_array_index(ids, int, i));
    dt_image_cache_remove(g_array_index(ids, int, i));
  }
}

// the photos `own` to the file `real`, of which the library has `there`. call
// it with the lock held, and nothing using them
static int _relocate(const GArray *own, const GArray *there, const char *real, const gboolean other, dte_relocated *relocated)
{
  static int last_number;
  const int number = last_number + 1;
  GArray *stay = g_array_new(FALSE, FALSE, sizeof(int)), *gone = g_array_new(FALSE, FALSE, sizeof(int));
  GArray *moving = g_array_new(FALSE, FALSE, sizeof(int));
  _part(there, own, stay, gone);
  // the one without anything of its own is this one
  if(own->len == 1 && stay->len && _version_of(g_array_index(own, int, 0)) == 0)
    _part(own, stay, moving, gone);
  else
    g_array_append_vals(moving, own->data, own->len);

  gchar *directory = g_path_get_dirname(real), *name = g_path_get_basename(real);
  gboolean ok = _prepare() && _prepare_moves() && _leave(gone) && _forget_kept();
  for(guint i = 0; ok && i < own->len + there->len; i++)
  {
    const int image = i < own->len ? g_array_index(own, int, i) : g_array_index(there, int, i - own->len);
    ok = dte_run("INSERT INTO memory.kept_moves SELECT %d, i.id IN " _LEAVING ", %d, f.folder, i.* FROM main.images AS i"
                 " JOIN main.film_rolls AS f ON f.id = i.film_id WHERE i.id = %d", number, other && i < own->len, image);
  }
  const gboolean begun = ok && _keep() && dte_begin();
  ok = begun && (!gone->len || _delete());
  int film = 0;
  if(ok && there->len)
  {
    // as the library has it: it may be spelled another way
    gchar *sql = g_strdup_printf("SELECT film_id FROM memory.kept_moves WHERE move = %d AND id = %d", number, g_array_index(there, int, 0));
    film = _number(sql);
    g_free(sql);
  }
  else if(ok && moving->len)
  {
    gchar *folder = dte_library_folder(directory);
    film = _film_of(folder);
    g_free(folder);
  }
  int highest = -1;
  for(guint i = 0; i < stay->len; i++) highest = MAX(highest, _version_of(g_array_index(stay, int, i)));
  for(guint i = 0; i < moving->len; i++) highest = MAX(highest, _version_of(g_array_index(moving, int, i)));
  for(guint i = 0; ok && i < moving->len; i++)
  {
    const int image = g_array_index(moving, int, i);
    // a sidecar has its version's number in its name: those that are there keep theirs
    int version = _version_of(image);
    for(guint s = 0; s < stay->len; s++)
      if(_version_of(g_array_index(stay, int, s)) == version)
      {
        version = ++highest;
        break;
      }
    sqlite3_stmt *stmt;
    DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                                there->len
                                  ? "UPDATE main.images SET film_id = ?1, version = ?2,"
                                    " filename = (SELECT filename FROM memory.kept_moves WHERE move = ?5 AND id = ?6)"
                                    " WHERE id = ?4 AND ?3 = ?3"
                                  : "UPDATE main.images SET film_id = ?1, version = ?2, filename = ?3 WHERE id = ?4",
                                -1, &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, film);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 2, version);
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 3, name, -1, SQLITE_TRANSIENT);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 4, image);
    if(there->len)
    {
      DT_DEBUG_SQLITE3_BIND_INT(stmt, 5, number);
      DT_DEBUG_SQLITE3_BIND_INT(stmt, 6, g_array_index(there, int, 0));
    }
    ok = film && sqlite3_step(stmt) == SQLITE_DONE;
    sqlite3_finalize(stmt);
  }
  for(guint i = 0; ok && i < moving->len + stay->len; i++)
    ok = dte_run("UPDATE main.images SET max_version = MAX(max_version, %d) WHERE id = %d", highest,
                 i < moving->len ? g_array_index(moving, int, i) : g_array_index(stay, int, i - moving->len));
  if(dte_end(ok) && ok)
  {
    last_number = number;
    _forget_cached(gone);
    _forget_all_cached(moving);
    _forget_all_cached(stay);
    if(other)
      for(guint i = 0; i < moving->len; i++) _read_metadata(g_array_index(moving, int, i), real);
    // what cannot be written now the library has, as after any edit
    gboolean wrote;
    if(_leave(moving) && dte_run("DELETE FROM memory.kept_aside WHERE id IN " _LEAVING)) _flush(moving, &wrote);
    relocated->number = number;
    relocated->image = moving->len ? g_array_index(moving, int, 0) : g_array_index(stay, int, 0);
    relocated->count = gone->len;
    relocated->gone = malloc(sizeof(int) * MAX(1, gone->len));
    if(gone->len) memcpy(relocated->gone, gone->data, sizeof(int) * gone->len);
  }
  else
  {
    ok = FALSE;
    _leave(gone);
    _forget_kept();
    dte_run("DELETE FROM memory.kept_moves WHERE move = %d", number);
  }
  g_free(name);
  g_free(directory);
  g_array_free(moving, TRUE);
  g_array_free(gone, TRUE);
  g_array_free(stay, TRUE);
  return ok ? DTE_OUT_DONE : DTE_OUT_FAILED;
}

// the photo's own, and those of the file it is to have. DTE_OUT_DONE, or why
// not. call it with the lock held
static int _of_both(const int image, const char *real, GArray **own, GArray **there)
{
  gchar *folder = NULL, *name = NULL;
  int result = _file_of(image, "main.images", "main.film_rolls", &folder, &name);
  if(result == DTE_OUT_DONE)
  {
    gchar *path = g_build_filename(folder, name, NULL);
    GStatBuf here;
    if(!g_lstat(path, &here)) result = DTE_OUT_KNOWN;
    g_free(path);
  }
  if(result == DTE_OUT_DONE)
  {
    gchar *directory = g_path_get_dirname(real), *file = g_path_get_basename(real);
    *own = _photos_of(folder, name, -1);
    *there = _photos_of(directory, file, -1);
    if(!*own || !(*own)->len || !*there) result = DTE_OUT_FAILED;
    g_free(file);
    g_free(directory);
  }
  g_free(name);
  g_free(folder);
  return result;
}

static void _free_both(GArray **own, GArray **there)
{
  if(*own) g_array_free(*own, TRUE);
  if(*there) g_array_free(*there, TRUE);
  *own = *there = NULL;
}

int dte_photo_relocate(const int image, const char *path, const int other, const int waits, dte_relocated *relocated)
{
  memset(relocated, 0, sizeof(*relocated));
  if(!darktable.db || !path) return DTE_OUT_FAILED;
  char *real = realpath(path, NULL);
  GStatBuf file;
  if(!real || g_stat(real, &file) || !S_ISREG(file.st_mode) || !dte_is_photo_name(real) || g_access(real, R_OK))
  {
    free(real);
    return DTE_OUT_MISSING;
  }
  GArray *own = NULL, *there = NULL;
  g_mutex_lock(&dte_library_write_lock);
  int result = _of_both(image, real, &own, &there);
  g_mutex_unlock(&dte_library_write_lock);
  if(result == DTE_OUT_DONE)
  {
    GArray *all = g_array_new(FALSE, FALSE, sizeof(int));
    g_array_append_vals(all, own->data, own->len);
    if(there->len) g_array_append_vals(all, there->data, there->len);
    _free_both(&own, &there);
    result = DTE_OUT_BUSY;
    // meanwhile none of them can be opened
    if(_end_uses_within(all, waits ? 10 * G_TIME_SPAN_SECOND : 200 * G_TIME_SPAN_MILLISECOND))
    {
      g_mutex_lock(&dte_library_write_lock);
      result = _of_both(image, real, &own, &there);
      // another version came just now
      if(result == DTE_OUT_DONE && own->len + there->len != all->len) result = DTE_OUT_BUSY;
      if(result == DTE_OUT_DONE) result = _relocate(own, there, real, other, relocated);
      g_mutex_unlock(&dte_library_write_lock);
      _let_use(all);
      GArray *gone = g_array_new(FALSE, FALSE, sizeof(int));
      if(relocated->count) g_array_append_vals(gone, relocated->gone, relocated->count);
      if(gone->len) _end_uses(gone);
      g_array_free(gone, TRUE);
    }
    g_array_free(all, TRUE);
  }
  _free_both(&own, &there);
  free(real);
  return result;
}

static GArray *_ids_of_move(const int number, const int gone)
{
  gchar *sql = g_strdup_printf("SELECT id FROM memory.kept_moves WHERE move = %d AND gone = %d ORDER BY id", number, gone);
  GArray *ids = _ids(sql);
  g_free(sql);
  return ids;
}

// what a file's metadata told, of the picture it was
#define _FILE_COLUMNS                                                                                        \
  "width, height, exposure, aperture, iso, focal_length, focus_distance, datetime_taken, output_width,"      \
  " output_height, crop, raw_parameters, raw_black, raw_maximum, orientation, longitude, latitude, altitude," \
  " color_matrix, colorspace, aspect_ratio, exposure_bias"

static int _relocate_back(const int number, const GArray *moved, const GArray *gone)
{
  gchar *folder = NULL, *sql;
  if(!_prepare() || !_leave(moved)) return DTE_OUT_FAILED;
  if(_number("SELECT COUNT(*) FROM main.images WHERE id IN " _LEAVING) != (int)moved->len) return DTE_OUT_GONE;
  // the file that was missing: of all in the move that are not where it is now
  sql = g_strdup_printf("SELECT k.id FROM memory.kept_moves AS k LEFT JOIN main.images AS i ON i.id = k.id"
                        " LEFT JOIN main.film_rolls AS f ON f.id = i.film_id"
                        " WHERE k.move = %d AND k.gone = 0 AND (f.folder <> k.folder OR i.filename <> k.filename) LIMIT 1", number);
  const int first = _number(sql);
  g_free(sql);
  if(first)
  {
    sql = g_strdup_printf("SELECT 1 FROM main.images AS i JOIN main.film_rolls AS f ON f.id = i.film_id"
                          " JOIN memory.kept_moves AS k ON k.move = %d AND k.id = %d"
                          " AND f.folder = k.folder AND i.filename = k.filename", number, first);
    const gboolean is_known = _number(sql) == 1;
    g_free(sql);
    // it was added again where it was
    if(is_known) return DTE_OUT_KNOWN;
  }
  gboolean ok = _leave(gone)
                && _number("SELECT COUNT(*) FROM memory.kept_images WHERE id IN " _LEAVING) == (int)gone->len;
  if(!ok) return DTE_OUT_GONE;
  const gboolean begun = dte_begin();
  ok = begun;
  for(guint i = 0; ok && i < moved->len; i++)
  {
    const int image = g_array_index(moved, int, i);
    sqlite3_stmt *stmt;
    DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                                "SELECT folder, other FROM memory.kept_moves WHERE move = ?1 AND id = ?2", -1, &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, number);
    DT_DEBUG_SQLITE3_BIND_INT(stmt, 2, image);
    ok = sqlite3_step(stmt) == SQLITE_ROW;
    folder = ok ? g_strdup((const char *)sqlite3_column_text(stmt, 0)) : NULL;
    const gboolean other = ok && sqlite3_column_int(stmt, 1);
    sqlite3_finalize(stmt);
    const int film = ok ? _film_of(folder) : 0;
    ok = ok && film
         && dte_run("UPDATE main.images SET film_id = %d, (filename, version, max_version) ="
                    " (SELECT filename, version, max_version FROM memory.kept_moves WHERE move = %d AND id = %d) WHERE id = %d",
                    film, number, image, image);
    if(ok && other)
    {
      ok = dte_run("UPDATE main.images SET (" _FILE_COLUMNS ") = (SELECT " _FILE_COLUMNS
                   " FROM memory.kept_moves WHERE move = %d AND id = %d) WHERE id = %d", number, image, image);
      for(size_t n = 0; ok && n < G_N_ELEMENTS(_names); n++)
        // the library drops a camera with its last photo
        ok = dte_run("UPDATE main.images SET %s = (SELECT k.%s FROM memory.kept_moves AS k WHERE k.move = %d AND k.id = %d)"
                     " WHERE id = %d AND EXISTS (SELECT 1 FROM memory.kept_moves AS k JOIN main.%s AS m ON m.id = k.%s"
                     "                           WHERE k.move = %d AND k.id = %d)",
                     _names[n].column, _names[n].column, number, image, image, _names[n].name, _names[n].column, number, image);
    }
    g_free(folder);
  }
  ok = ok && (!gone->len || _insert(0));
  if(!begun || !dte_end(ok) || !ok) return DTE_OUT_FAILED;
  _forget_cached(gone);
  _forget_all_cached(moved);
  _forget_kept();
  if(_leave(moved))
  {
    _put_asides_back();
    dte_run("DELETE FROM memory.kept_aside WHERE id IN " _LEAVING);
  }
  dte_run("DELETE FROM memory.kept_moves WHERE move = %d", number);
  return DTE_OUT_DONE;
}

int dte_photo_relocate_back(const int number)
{
  if(!darktable.db) return DTE_OUT_FAILED;
  g_mutex_lock(&dte_library_write_lock);
  const gboolean ok = _prepare_moves();
  GArray *moved = _ids_of_move(number, 0), *gone = _ids_of_move(number, 1);
  g_mutex_unlock(&dte_library_write_lock);
  int result = !ok ? DTE_OUT_FAILED : moved->len ? DTE_OUT_BUSY : DTE_OUT_GONE;
  if(result == DTE_OUT_BUSY && _end_uses(moved))
  {
    g_mutex_lock(&dte_library_write_lock);
    result = _relocate_back(number, moved, gone);
    g_mutex_unlock(&dte_library_write_lock);
    _let_use(moved);
    if(result == DTE_OUT_DONE) _let_use(gone);
  }
  g_array_free(gone, TRUE);
  g_array_free(moved, TRUE);
  return result;
}
