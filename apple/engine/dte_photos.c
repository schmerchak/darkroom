/*
    what the library holds: its folders and photos. darktable lists photos
    through its collection, whose rules and order are preferences shared by
    everything in the process (common/collection.c). these are queries of our
    own over the same tables, for one source and order at a time, sorted as
    dt_collection_get_sort_query() does. they only read
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/datetime.h"
#include "common/debug.h"

// darktable's times count microseconds from the year 1
#define _UNIX_EPOCH_SECONDS 62135596800.0

static double _seconds(sqlite3_stmt *stmt, const int column)
{
  const sqlite3_int64 t = sqlite3_column_int64(stmt, column);
  return t > 0 ? t / 1e6 - _UNIX_EPOCH_SECONDS : DTE_NO_TIME;
}

dte_folder *dte_library_folders(int *count)
{
  *count = 0;
  if(!darktable.db) return NULL;
  GArray *folders = g_array_new(FALSE, TRUE, sizeof(dte_folder));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  // opening a file that is not a photo leaves its folder without any
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT f.id, f.folder, COUNT(*)"
                              " FROM main.film_rolls AS f JOIN main.images AS i ON i.film_id = f.id"
                              " GROUP BY f.id ORDER BY f.folder", -1, &stmt, NULL);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const dte_folder f = { .id = sqlite3_column_int(stmt, 0),
                           .path = g_strdup((const char *)sqlite3_column_text(stmt, 1)),
                           .count = sqlite3_column_int(stmt, 2) };
    g_array_append_val(folders, f);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  *count = folders->len;
  return (dte_folder *)g_array_free(folders, FALSE);
}

void dte_folders_free(dte_folder *folders, const int count)
{
  for(int i = 0; i < count; i++) g_free(folders[i].path);
  g_free(folders);
}

int dte_library_folder_at(const char *path)
{
  if(!darktable.db) return 0;
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT MIN(id) FROM main.film_rolls AS f"
                              " WHERE folder = ?1 AND EXISTS (SELECT 1 FROM main.images WHERE film_id = f.id)",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, path, -1, SQLITE_TRANSIENT);
  const int id = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0;
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  return id;
}

int *dte_library_ids(int *count)
{
  *count = 0;
  if(!darktable.db) return NULL;
  GArray *ids = g_array_new(FALSE, FALSE, sizeof(int));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT id FROM main.images", -1, &stmt, NULL);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int id = sqlite3_column_int(stmt, 0);
    g_array_append_val(ids, id);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  *count = ids->len;
  return (int *)g_array_free(ids, FALSE);
}

// what a photo has to be, of its row and `picked`; ?1 is the source's value,
// or with ?2 where its time starts and ends
static const char *const _wheres[] = {
  [DTE_PHOTOS_ALL] = "?1 = ?1",
  [DTE_PHOTOS_PICKED] = "picked AND flags & 8 = 0 AND ?1 = ?1",
  [DTE_PHOTOS_REJECTED] = "flags & 8 = 8 AND ?1 = ?1",
  [DTE_PHOTOS_ADDED_SINCE] = "import_timestamp >= ?1",
  [DTE_PHOTOS_ALBUM] = "i.id IN (SELECT imgid FROM main.tagged_images WHERE tagid = ?1)",
  // the same as DTE_SORT_STARS has it: a rejected photo keeps its stars
  [DTE_PHOTOS_RATED] = "flags & 8 = 0 AND flags & 7 >= ?1",
  [DTE_PHOTOS_YEAR] = "datetime_taken >= ?1 AND datetime_taken < ?2",
  [DTE_PHOTOS_MONTH] = "datetime_taken >= ?1 AND datetime_taken < ?2",
};

#define _PICKED_TAG "(SELECT id FROM data.tags WHERE name = '" DTE_PICKED "')"
// the tag's id is looked up once, not for each photo
#define _PICKED_COLUMN                                                                                       \
  "EXISTS (SELECT 1 FROM main.tagged_images WHERE imgid = i.id AND tagid = " _PICKED_TAG ") AS picked"

static sqlite3_int64 _library_time(const int64_t seconds)
{
  return (seconds + _UNIX_EPOCH_SECONDS) * 1e6;
}

// where a month starts, in the library's time, which has no zone. after the
// last year there is, no end
static sqlite3_int64 _month_start(const int year, const int month)
{
  GDateTime *start = g_date_time_new_utc(year, month, 1, 0, 0, 0);
  if(!start) return G_MAXINT64;
  const sqlite3_int64 t = g_date_time_difference(start, darktable.origin_gdt);
  g_date_time_unref(start);
  // 0 is no time (datetime.c, dt_datetime_exif_to_img)
  return MAX(t, 1);
}

// a photo's width over its height, from its row: the size its edit leaves, or
// else the file's. 0 for not known
static double _aspect(const int final_width, const int final_height, const int width, const int height,
                      const int orientation, const double usual, const gboolean raw, const gboolean edited,
                      int *measured)
{
  *measured = !edited || (final_width > 0 && final_height > 0);
  if(final_width > 0 && final_height > 0) return (double)final_width / final_height;
  const gboolean turned = orientation > 0 && orientation & ORIENTATION_SWAP_XY;
  const double file = width <= 0 || height <= 0 ? 0.0 : turned ? (double)height / width : (double)width / height;
  // a raw's are the sensor's once it was decoded, with margins of up to some
  // hundred pixels. what darktable rounds to usual proportions is without them
  // (dte_take_preview_size(); image.c, dt_usable_aspect)
  return usual > 0.0 && (raw || file == 0.0) ? usual : file;
}

dte_counts dte_library_counts(const int64_t since)
{
  dte_counts counts = { 0 };
  if(!darktable.db) return counts;
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  // as _wheres has them, in one pass over the photos. the picked are few, and
  // found by their tag
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT COUNT(*),"
                              "       (SELECT COUNT(*) FROM main.tagged_images AS t JOIN main.images AS p ON p.id = t.imgid"
                              "        WHERE t.tagid = " _PICKED_TAG " AND p.flags & 8 = 0),"
                              "       SUM(flags & 8 = 8), SUM(import_timestamp >= ?1),"
                              "       SUM(flags & 8 = 0 AND flags & 7 >= 1), SUM(flags & 8 = 0 AND flags & 7 >= 2),"
                              "       SUM(flags & 8 = 0 AND flags & 7 >= 3), SUM(flags & 8 = 0 AND flags & 7 >= 4),"
                              "       SUM(flags & 8 = 0 AND flags & 7 >= 5)"
                              " FROM main.images", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT64(stmt, 1, _library_time(since));
  if(sqlite3_step(stmt) == SQLITE_ROW)
  {
    counts = (dte_counts){ .all = sqlite3_column_int(stmt, 0), .picked = sqlite3_column_int(stmt, 1),
                           .rejected = sqlite3_column_int(stmt, 2), .added_since = sqlite3_column_int(stmt, 3) };
    for(int i = 0; i < 5; i++) counts.rated[i] = sqlite3_column_int(stmt, 4 + i);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  return counts;
}

// `where` as in _wheres, with its values
static dte_photo *_photos(const char *where, const sqlite3_int64 first, const sqlite3_int64 second, const int sort,
                          const int descending, int *count)
{
  *count = 0;
  static const char *const sorts[] = {
    [DTE_SORT_CAPTURED] = "datetime_taken",
    [DTE_SORT_NAME] = "filename",
    [DTE_SORT_ADDED] = "import_timestamp",
    [DTE_SORT_STARS] = "CASE WHEN flags & 8 = 8 THEN -1 ELSE flags & 7 END",
  };
  if(!darktable.db || sort < 0 || sort >= G_N_ELEMENTS(sorts)) return NULL;
  const char *way = descending ? " DESC" : "";
  // the id settles two photos of one name in different folders
  gchar *query = g_strdup_printf(
      "SELECT i.id, film_id, version, flags, datetime_taken, import_timestamp, filename,"
      "       " _PICKED_COLUMN ","
      "       (SELECT SUM(1 << color) FROM main.color_labels WHERE imgid = i.id),"
      "       " DTE_IS_EDITED_SQL ","
      "       output_width, output_height, width, height, orientation, aspect_ratio"
      " FROM main.images AS i LEFT JOIN main.history_hash AS h ON h.imgid = i.id"
      " WHERE %s ORDER BY %s%s, filename%s, version, i.id", where, sorts[sort], way, way);

  GArray *photos = g_array_new(FALSE, TRUE, sizeof(dte_photo));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), query, -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT64(stmt, 1, first);
  if(sqlite3_bind_parameter_count(stmt) > 1) DT_DEBUG_SQLITE3_BIND_INT64(stmt, 2, second);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int flags = sqlite3_column_int(stmt, 3);
    dte_photo p = {
      .id = sqlite3_column_int(stmt, 0),
      .folder = sqlite3_column_int(stmt, 1),
      .version = sqlite3_column_int(stmt, 2),
      .captured = _seconds(stmt, 4),
      .added = _seconds(stmt, 5),
      .name = g_strdup((const char *)sqlite3_column_text(stmt, 6)),
      .marks = dte_marks_of(flags, sqlite3_column_int(stmt, 7), sqlite3_column_int(stmt, 8)),
      .edited = sqlite3_column_int(stmt, 9),
    };
    p.aspect = _aspect(sqlite3_column_int(stmt, 10), sqlite3_column_int(stmt, 11), sqlite3_column_int(stmt, 12),
                       sqlite3_column_int(stmt, 13), sqlite3_column_int(stmt, 14), sqlite3_column_double(stmt, 15),
                       flags & DT_IMAGE_RAW, p.edited, &p.measured);
    g_array_append_val(photos, p);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  g_free(query);
  *count = photos->len;
  return (dte_photo *)g_array_free(photos, FALSE);
}

dte_photo *dte_library_photos(const int source, const int64_t value, const int sort, const int descending, int *count)
{
  *count = 0;
  if(source < 0 || source >= G_N_ELEMENTS(_wheres)) return NULL;
  if(source != DTE_PHOTOS_YEAR && source != DTE_PHOTOS_MONTH)
    return _photos(_wheres[source], source == DTE_PHOTOS_ADDED_SINCE ? _library_time(value) : value, 0, sort,
                   descending, count);
  const gboolean whole = source == DTE_PHOTOS_YEAR;
  const int year = whole ? value : value / 100, month = whole ? 1 : value % 100;
  const gboolean last = whole || month == 12;
  return _photos(_wheres[source], _month_start(year, month),
                 _month_start(last ? year + 1 : year, last ? 1 : month + 1), sort, descending, count);
}

dte_photo *dte_library_photos_of(const int *folders, const int folder_count, const int sort, const int descending,
                                 int *count)
{
  GString *where = g_string_new("?1 = ?1 AND film_id IN (");
  for(int i = 0; i < folder_count; i++) g_string_append_printf(where, i ? ",%d" : "%d", folders[i]);
  g_string_append_c(where, ')');
  dte_photo *photos = _photos(where->str, 0, 0, sort, descending, count);
  g_string_free(where, TRUE);
  return photos;
}

void dte_photos_free(dte_photo *photos, const int count)
{
  for(int i = 0; i < count; i++) g_free(photos[i].name);
  g_free(photos);
}

dte_month *dte_library_months(int *count)
{
  *count = 0;
  if(!darktable.db) return NULL;
  GArray *months = g_array_new(FALSE, TRUE, sizeof(dte_month));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  // no zone, as _month_start(). SQLite has no name for a time past the year
  // 9999. by day first: only the days are written out, not each photo's time
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT CAST(strftime('%Y%m', day * 86400 - ?1, 'unixepoch') AS INTEGER) AS m, SUM(photos)"
                              " FROM (SELECT datetime_taken / 86400000000 AS day, COUNT(*) AS photos"
                              "       FROM main.images WHERE datetime_taken > 0 GROUP BY day)"
                              " GROUP BY m HAVING m > 0 ORDER BY m DESC",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT64(stmt, 1, (sqlite3_int64)_UNIX_EPOCH_SECONDS);
  while(sqlite3_step(stmt) == SQLITE_ROW)
  {
    const int m = sqlite3_column_int(stmt, 0);
    const dte_month month = { .year = m / 100, .month = m % 100, .count = sqlite3_column_int(stmt, 1) };
    g_array_append_val(months, month);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  *count = months->len;
  return (dte_month *)g_array_free(months, FALSE);
}

void dte_months_free(dte_month *months)
{
  g_free(months);
}

int dte_library_exec(const char *sql)
{
  sqlite3 *db = darktable.db ? dt_database_get(darktable.db) : NULL;
  const char *file = db ? sqlite3_db_filename(db, "main") : NULL;
  if(!db || (file && *file)) return 1;
  g_mutex_lock(&dte_library_write_lock);
  const int failed = sqlite3_exec(db, sql, NULL, NULL, NULL) != SQLITE_OK;
  g_mutex_unlock(&dte_library_write_lock);
  return failed;
}
