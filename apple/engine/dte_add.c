/*
    adding photos to the library where they are: many at a time, from a
    worker, beside an edit. one at a time, each whole or not at all: a photo
    half added when the app was killed was taken for one the library knows,
    without its date and the edits of its sidecar. nothing is written beside
    the photos
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/debug.h"
#include "common/exif.h"
#include "common/film.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/mipmap_cache.h"
#include "control/conf.h"
#include "imageio/imageio_jpeg.h"
// dt_supported_extensions
#include "config.h"

#include <errno.h>
#include <glib/gstdio.h>
#include <stdlib.h>
#include <string.h>

int dte_is_photo_name(const char *name)
{
  // dt_supported_image() takes any name that begins as one, .hdrx for .hdr,
  // which the import then refuses (image.c, _image_import_internal)
  const char *dot = name ? strrchr(name, '.') : NULL;
  if(!dot || dot == name) return 0;
  for(const char **e = dt_supported_extensions; *e; e++)
    if(!g_ascii_strcasecmp(dot + 1, *e)) return 1;
  return 0;
}

static gboolean _is_same_file(const char *folder, const char *name, const char *real)
{
  gchar *path = g_build_filename(folder, name, NULL);
  char *there = realpath(path, NULL);
  const gboolean same = !g_strcmp0(there, real);
  free(there);
  g_free(path);
  return same;
}

dt_imgid_t dte_photo_at(const char *path)
{
  char *real = realpath(path, NULL);
  if(!real) return NO_IMGID;
  gchar *directory = g_path_get_dirname(path), *name = g_path_get_basename(real);
  gchar *given = g_path_get_basename(path);
  const dt_filmid_t film = dt_film_get_id(directory);
  dt_imgid_t imgid = dt_is_valid_filmid(film) ? dt_image_get_id(film, given) : NO_IMGID;
  if(!dt_is_valid_imgid(imgid))
  {
    // the same file by another way: /tmp is /private/tmp
    sqlite3_stmt *stmt;
    DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                                "SELECT i.id, f.folder"
                                " FROM main.images AS i JOIN main.film_rolls AS f ON f.id = i.film_id"
                                " WHERE i.filename = ?1 ORDER BY i.version", -1, &stmt, NULL);
    DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, name, -1, SQLITE_TRANSIENT);
    while(!dt_is_valid_imgid(imgid) && sqlite3_step(stmt) == SQLITE_ROW)
      if(_is_same_file((const char *)sqlite3_column_text(stmt, 1), name, real)) imgid = sqlite3_column_int(stmt, 0);
    sqlite3_finalize(stmt);
  }
  g_free(given);
  g_free(name);
  g_free(directory);
  free(real);
  return imgid;
}

// a folder as the library names it, if it has it by another way: one folder
// is not to be two of its
static gchar *_library_folder(const char *real)
{
  gchar *found = NULL, *name = g_path_get_basename(real);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT folder FROM main.film_rolls", -1, &stmt, NULL);
  while(!found && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const char *folder = (const char *)sqlite3_column_text(stmt, 0);
    gchar *last = g_path_get_basename(folder);
    if(!g_ascii_strcasecmp(last, name))
    {
      char *there = realpath(folder, NULL);
      if(!g_strcmp0(there, real)) found = g_strdup(folder);
      free(there);
    }
    g_free(last);
  }
  sqlite3_finalize(stmt);
  g_free(name);
  return found ? found : g_strdup(real);
}

// whether its metadata tells a photo. it reads the file's first part into
// the disk's cache too, so that the library is not held up by the disk
static gboolean _is_known_kind(const char *path)
{
  int width = 0, height = 0;
  if(dt_exif_get_dimensions(path, &width, &height)) return TRUE;
  char time[DTE_TIME_LENGTH];
  return dte_capture_time(path, time);
}

gboolean dte_preview_size(const char *path, int *width, int *height)
{
  *width = *height = 0;
  const char *dot = strrchr(path, '.');
  if(!dot || !g_ascii_strcasecmp(dot, ".jpg") || !g_ascii_strcasecmp(dot, ".jpeg")) return FALSE;
  size_t size = 0;
  unsigned char *data = dte_embedded_preview(path, &size);
  dt_imageio_jpeg_t jpeg;
  if(data && !dt_imageio_jpeg_decompress_header(data, size, &jpeg))
  {
    *width = jpeg.width;
    *height = jpeg.height;
    jpeg_destroy_decompress(&jpeg.dinfo);
  }
  dte_free(data);
  return MAX(*width, *height) >= 640 && MIN(*width, *height) > 0;
}

void dte_take_preview_size(const dt_imgid_t imgid, const int width, const int height)
{
  dt_image_t *img = dt_image_cache_get(imgid, 'w');
  if(!img) return;
  const double shown = (double)width / height;
  if(img->width <= 0 || img->height <= 0 || fabs((double)img->width / img->height / shown - 1.0) > 0.01)
  {
    // as large as before: the picture can be a small one
    img->width = MAX(img->width, width);
    img->height = MAX(1, (int)round(img->width / shown));
    // worked out from them as this is written
    img->aspect_ratio = 0.0f;
  }
  dt_image_cache_write_release(img, DT_IMAGE_CACHE_RELAXED);
}

static int _folder_of(const dt_imgid_t imgid)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT film_id FROM main.images WHERE id = ?1", -1,
                              &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  const int folder = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0;
  sqlite3_finalize(stmt);
  return folder;
}

int dte_library_add(const char *path, int *image, int *folder_id)
{
  *image = NO_IMGID;
  *folder_id = 0;
  if(!darktable.db || !path) return DTE_ADD_FAILED;
  char *real = realpath(path, NULL);
  GStatBuf there;
  if(!real || g_stat(real, &there) || !S_ISREG(there.st_mode))
  {
    free(real);
    return DTE_ADD_MISSING;
  }

  g_mutex_lock(&dte_library_write_lock);
  dt_imgid_t imgid = dte_photo_at(real);
  *folder_id = _folder_of(imgid);
  g_mutex_unlock(&dte_library_write_lock);
  if(dt_is_valid_imgid(imgid))
  {
    *image = imgid;
    free(real);
    return DTE_ADD_KNOWN;
  }
  if(g_access(real, R_OK))
  {
    free(real);
    return DTE_ADD_NO_ACCESS;
  }
  if(there.st_size == 0 || !dte_is_photo_name(real))
  {
    free(real);
    return DTE_ADD_NO_PHOTO;
  }
  const gboolean is_known_kind = _is_known_kind(real);
  int width = 0, height = 0;
  const gboolean has_preview = dte_preview_size(real, &width, &height);

  int result = DTE_ADD_FAILED;
  sqlite3 *db = dt_database_get(darktable.db);
  gchar *directory = g_path_get_dirname(real), *name = g_path_get_basename(real);
  g_mutex_lock(&dte_library_write_lock);
  // it may have been opened meanwhile
  imgid = dte_photo_at(real);
  if(dt_is_valid_imgid(imgid))
  {
    *image = imgid;
    result = DTE_ADD_KNOWN;
  }
  else
  {
    gchar *folder = _library_folder(directory), *own = g_build_filename(folder, name, NULL);
    // darktable writes a sidecar beside each photo it imports, and one that is
    // there anew
    gchar *sidecars = dt_conf_get_string("write_sidecar_files");
    dt_conf_set_string("write_sidecar_files", "never");
    dt_database_start_transaction(darktable.db);
    dt_film_t film;
    dt_film_init(&film);
    const dt_filmid_t filmid = dt_film_new(&film, folder);
    imgid = dt_is_valid_filmid(filmid) ? dt_image_import(filmid, own, TRUE, FALSE) : NO_IMGID;
    dt_film_cleanup(&film);
    gboolean is_photo = is_known_kind;
    if(dt_is_valid_imgid(imgid) && !is_photo)
    {
      // a format exiv2 does not know, or no photo
      dt_mipmap_buffer_t raw;
      is_photo = dte_hold_decoded(imgid, &raw);
      dte_release_decoded(&raw);
      dt_mipmap_cache_evict_at_size(imgid, DT_MIPMAP_FULL);
    }
    if(dt_is_valid_imgid(imgid) && is_photo)
    {
      // as opening one does: a sidecar changed later is newer
      gchar *sidecar = g_strconcat(own, ".xmp", NULL);
      if(!g_stat(sidecar, &there)) dt_image_set_write_timestamp(imgid, there.st_mtime);
      g_free(sidecar);
      if(has_preview) dte_take_preview_size(imgid, width, height);
      dt_database_release_transaction(darktable.db);
      result = DTE_ADD_ADDED;
    }
    else
    {
      dt_database_rollback_transaction(darktable.db);
      if(!is_photo) result = DTE_ADD_NO_PHOTO;
    }
    // a commit that failed leaves its transaction open: a full disk
    if(!sqlite3_get_autocommit(db))
    {
      sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
      result = DTE_ADD_FAILED;
    }
    if(result == DTE_ADD_ADDED && dt_image_get_id(filmid, name) != imgid) result = DTE_ADD_FAILED;
    if(result == DTE_ADD_ADDED)
      *image = imgid;
    else if(dt_is_valid_imgid(imgid))
    {
      // the next photo gets its number
      dt_mipmap_cache_remove(imgid);
      dt_image_cache_remove(imgid);
    }
    dt_conf_set_string("write_sidecar_files", sidecars);
    g_free(sidecars);
    g_free(own);
    g_free(folder);
  }
  *folder_id = _folder_of(*image);
  g_mutex_unlock(&dte_library_write_lock);
  // with a sidecar's edit it may be cropped: its size is known as it is listed
  dte_look look;
  if(result == DTE_ADD_ADDED && dte_photo_look(*image, &look))
  {
    if(look.edit) dte_photo_measure(*image);
    dte_look_free(&look);
  }
  g_free(name);
  g_free(directory);
  free(real);
  return result;
}

// the most of a file that is read for its date at first: what the cameras
// write of it is at the start
#define _HEAD (512 * 1024)

static gboolean _time_in(const char *path, const size_t most, size_t *size, char *time)
{
  time[0] = '\0';
  *size = 0;
  // not through exiv2's own reading, which maps the file: a card pulled out
  // meanwhile would end the app
  FILE *f = g_fopen(path, "rb");
  if(!f) return FALSE;
  uint8_t *data = NULL;
  if(!fseeko(f, 0, SEEK_END))
  {
    *size = ftello(f);
    rewind(f);
    const size_t want = MIN(most, *size);
    data = want ? malloc(want) : NULL;
    const size_t got = data ? fread(data, 1, want, f) : 0;
    if(got)
    {
      dt_image_basic_exif_t exif = { 0 };
      dt_exif_get_basic_data(data, got, &exif);
      g_strlcpy(time, exif.datetime, DTE_TIME_LENGTH);
    }
  }
  free(data);
  fclose(f);
  // a camera whose clock was never set
  return strlen(time) == DTE_TIME_LENGTH - 1 && strncmp(time, "0000", 4);
}

int dte_capture_time(const char *path, char *time)
{
  size_t size = 0;
  if(_time_in(path, _HEAD, &size, time)) return 1;
  // elsewhere in the file, as some phones have it
  if(size > _HEAD && size < 256 * (size_t)DT_MEGA && _time_in(path, size, &size, time)) return 1;
  time[0] = '\0';
  return 0;
}
