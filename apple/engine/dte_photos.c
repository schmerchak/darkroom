/*
    what the library holds: its folders and photos. darktable lists photos
    through its collection, whose rules and order are preferences shared by
    everything in the process (common/collection.c). these are queries of our
    own over the same tables, for one source and order at a time, sorted as
    dt_collection_get_sort_query() does. they only read
*/

#include "dte_library.h"

#include "common/colorlabels.h"
#include "common/database.h"
#include "common/datetime.h"
#include "common/debug.h"
#include "common/ratings.h"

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

// what a photo has to be, of its row and `picked`; ?1 is the source's value
static const char *const _wheres[] = {
  [DTE_PHOTOS_ALL] = "?1 = ?1",
  [DTE_PHOTOS_PICKED] = "picked AND flags & 8 = 0 AND ?1 = ?1",
  [DTE_PHOTOS_REJECTED] = "flags & 8 = 8 AND ?1 = ?1",
  [DTE_PHOTOS_ADDED_SINCE] = "import_timestamp >= ?1",
  [DTE_PHOTOS_FOLDER] = "film_id = ?1",
};

#define _PICKED_COLUMN                                                                                       \
  "EXISTS (SELECT 1 FROM main.tagged_images AS t JOIN data.tags AS g ON g.id = t.tagid"                      \
  "        WHERE t.imgid = i.id AND g.name = '" DTE_PICKED "') AS picked"

static void _bind_value(sqlite3_stmt *stmt, const int source, const int64_t value)
{
  sqlite3_bind_int64(stmt, 1, source == DTE_PHOTOS_ADDED_SINCE
                                ? (sqlite3_int64)((value + _UNIX_EPOCH_SECONDS) * 1e6) : value);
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

int dte_library_count(const int source, const int64_t value)
{
  if(!darktable.db || source < 0 || source >= G_N_ELEMENTS(_wheres)) return -1;
  gchar *query = g_strdup_printf("SELECT COUNT(*) FROM (SELECT flags, film_id, import_timestamp, " _PICKED_COLUMN
                                 " FROM main.images AS i) WHERE %s", _wheres[source]);
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), query, -1, &stmt, NULL);
  _bind_value(stmt, source, value);
  const int count = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : -1;
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  g_free(query);
  return count;
}

dte_photo *dte_library_photos(const int source, const int64_t value, const int sort, const int descending, int *count)
{
  *count = 0;
  static const char *const sorts[] = {
    [DTE_SORT_CAPTURED] = "datetime_taken",
    [DTE_SORT_NAME] = "filename",
    [DTE_SORT_ADDED] = "import_timestamp",
    [DTE_SORT_STARS] = "CASE WHEN flags & 8 = 8 THEN -1 ELSE flags & 7 END",
  };
  if(!darktable.db || source < 0 || source >= G_N_ELEMENTS(_wheres) || sort < 0 || sort >= G_N_ELEMENTS(sorts))
    return NULL;
  const char *way = descending ? " DESC" : "";
  // edited: as dt_history_hash_get_status() tells it for one photo.
  // the id settles two photos of one name in different folders
  gchar *query = g_strdup_printf(
      "SELECT i.id, film_id, version, flags, datetime_taken, import_timestamp, filename,"
      "       " _PICKED_COLUMN ","
      "       (SELECT SUM(1 << color) FROM main.color_labels WHERE imgid = i.id),"
      "       h.current_hash IS NOT NULL AND h.current_hash IS NOT h.basic_hash"
      "         AND h.current_hash IS NOT h.auto_hash,"
      "       output_width, output_height, width, height, orientation, aspect_ratio"
      " FROM main.images AS i LEFT JOIN main.history_hash AS h ON h.imgid = i.id"
      " WHERE %s ORDER BY %s%s, filename%s, version, i.id", _wheres[source], sorts[sort], way, way);

  GArray *photos = g_array_new(FALSE, TRUE, sizeof(dte_photo));
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), query, -1, &stmt, NULL);
  _bind_value(stmt, source, value);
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
      .marks = { .stars = MIN(flags & DT_VIEW_RATINGS_MASK, 5),
                 .flag = flags & DT_IMAGE_REJECTED ? DTE_FLAG_REJECT
                         : sqlite3_column_int(stmt, 7) ? DTE_FLAG_PICK : DTE_FLAG_NONE,
                 .labels = sqlite3_column_int(stmt, 8) & ((1 << DT_COLORLABELS_LAST) - 1) },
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

void dte_photos_free(dte_photo *photos, const int count)
{
  for(int i = 0; i < count; i++) g_free(photos[i].name);
  g_free(photos);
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
