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
#include "common/tags.h"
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

// some disks make nothing of the case of a name, or of how an accent is
// written: a file's name may not be spelled as the library has it. realpath()
// then tells whether it is the same
static gboolean _is_alike(const char *a, const char *b)
{
  gchar *x = g_utf8_normalize(a, -1, G_NORMALIZE_ALL_COMPOSE), *y = g_utf8_normalize(b, -1, G_NORMALIZE_ALL_COMPOSE);
  gchar *p = x ? g_utf8_casefold(x, -1) : NULL, *q = y ? g_utf8_casefold(y, -1) : NULL;
  const gboolean alike = p && q && !strcmp(p, q);
  g_free(p);
  g_free(q);
  g_free(x);
  g_free(y);
  return alike;
}

// the photo of a file by its real path, among those `query` finds by `name`
static dt_imgid_t _photo_among(const char *query, const char *name, const char *real)
{
  dt_imgid_t imgid = NO_IMGID;
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), query, -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, name, -1, SQLITE_TRANSIENT);
  while(!dt_is_valid_imgid(imgid) && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const char *own = (const char *)sqlite3_column_text(stmt, 2);
    if(_is_alike(own, name) && _is_same_file((const char *)sqlite3_column_text(stmt, 1), own, real))
      imgid = sqlite3_column_int(stmt, 0);
  }
  sqlite3_finalize(stmt);
  return imgid;
}

#define _PHOTOS_NAMED                                                                                        \
  "SELECT i.id, f.folder, i.filename FROM main.images AS i JOIN main.film_rolls AS f ON f.id = i.film_id"   \
  " WHERE i.id IN (SELECT id FROM main.images WHERE "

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
    imgid = _photo_among(_PHOTOS_NAMED "filename = ?1) ORDER BY i.version", name, real);
  }
  // or by another spelling. only the names are gone through, which have an index
  if(!dt_is_valid_imgid(imgid))
    imgid = _photo_among(g_str_is_ascii(name)
                           ? _PHOTOS_NAMED "filename = ?1 COLLATE NOCASE) ORDER BY i.version"
                           : _PHOTOS_NAMED "?1 = ?1 AND filename GLOB '*[^' || char(1) || '-~]*') ORDER BY i.version",
                         name, real);
  g_free(given);
  g_free(name);
  g_free(directory);
  free(real);
  return imgid;
}

// a folder as the library names it, if it has it by another way: one folder
// is not to be two of its. one it has by its real path too keeps that
gchar *dte_library_folder(const char *real)
{
  // most often: the others are asked of their disks, one by one
  if(dt_is_valid_filmid(dt_film_get_id(real))) return g_strdup(real);
  gchar *found = NULL, *name = g_path_get_basename(real);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT folder FROM main.film_rolls", -1, &stmt, NULL);
  while(!found && sqlite3_step(stmt) == SQLITE_ROW)
  {
    const char *folder = (const char *)sqlite3_column_text(stmt, 0);
    gchar *last = g_path_get_basename(folder);
    if(_is_alike(last, name))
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

// the photos of a folder that have a file's name up to its ending
static GList *_named_alike(const dt_filmid_t folder, const char *name)
{
  const char *end = strrchr(name, '.');
  const size_t length = end ? (size_t)(end - name) + 1 : strlen(name);
  GList *photos = NULL;
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT id, filename FROM main.images WHERE film_id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, folder);
  while(sqlite3_step(stmt) == SQLITE_ROW)
    if(!g_ascii_strncasecmp((const char *)sqlite3_column_text(stmt, 1), name, length))
      photos = g_list_prepend(photos, GINT_TO_POINTER(sqlite3_column_int(stmt, 0)));
  sqlite3_finalize(stmt);
  return photos;
}

dt_imgid_t dte_library_import(const dt_filmid_t folder, const char *path)
{
  if(!dt_is_valid_filmid(folder)) return NO_IMGID;
  // darktable goes on without the row it could not write, and crashes
  // (image.c, _image_import_internal()): a write that changes nothing tells
  const gboolean can_write
      = dte_run("UPDATE main.film_rolls SET access_timestamp = access_timestamp WHERE id = %d", folder);
  const dt_imgid_t imgid = can_write ? dt_image_import(folder, path, TRUE, FALSE) : NO_IMGID;
  // an album that came with the sidecar: exports leave out the tags darktable
  // lists as its own, and it lists none that it reads
  if(dt_is_valid_imgid(imgid)) dt_set_darktable_tags();
  return imgid;
}

void dte_library_take_back(const dt_imgid_t imgid, const gboolean folder)
{
  g_mutex_lock(&dte_library_write_lock);
  const dt_filmid_t film = _folder_of(imgid);
  sqlite3_stmt *stmt;
  GList *photos = NULL;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT o.id FROM main.images AS o JOIN main.images AS i"
                              " ON o.film_id = i.film_id AND o.filename = i.filename WHERE i.id = ?1",
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  while(sqlite3_step(stmt) == SQLITE_ROW)
    photos = g_list_prepend(photos, GINT_TO_POINTER(sqlite3_column_int(stmt, 0)));
  sqlite3_finalize(stmt);
  for(GList *l = photos; l; l = g_list_next(l)) dt_image_remove(GPOINTER_TO_INT(l->data));
  g_list_free(photos);
  if(folder && dt_is_valid_filmid(film) && dt_film_is_empty(film)) dt_film_remove(film);
  g_mutex_unlock(&dte_library_write_lock);
}

// add a file the library does not have, whole or not at all. DTE_ADD_ and its
// id. call it with the write lock held
static int _add_new(const char *real, const gboolean is_known_kind, const gboolean has_preview, const int width,
                    const int height, dt_imgid_t *image)
{
  gchar *directory = g_path_get_dirname(real), *name = g_path_get_basename(real);
  gchar *folder = dte_library_folder(directory), *own = g_build_filename(folder, name, NULL);
  // darktable writes a sidecar beside each photo it imports, and one that is
  // there anew
  gchar *sidecars = dt_conf_get_string("write_sidecar_files");
  dt_conf_set_string("write_sidecar_files", "never");
  const gboolean begun = dte_begin();
  dt_film_t film;
  dt_film_init(&film);
  const dt_filmid_t filmid = begun ? dt_film_new(&film, folder) : NO_FILMID;
  const dt_imgid_t imgid = begun ? dte_library_import(filmid, own) : NO_IMGID;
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
  int result = DTE_ADD_FAILED;
  if(dt_is_valid_imgid(imgid) && is_photo)
  {
    gchar *sidecar = g_strconcat(own, ".xmp", NULL);
    dte_note_sidecar_read(imgid, sidecar);
    g_free(sidecar);
    if(has_preview) dte_take_preview_size(imgid, width, height);
    if(dte_commit()) result = DTE_ADD_ADDED;
  }
  else if(begun)
  {
    dte_rollback();
    if(dt_is_valid_imgid(imgid)) result = DTE_ADD_NO_PHOTO;
  }
  if(result == DTE_ADD_ADDED && dt_image_get_id(filmid, name) != imgid) result = DTE_ADD_FAILED;
  if(result == DTE_ADD_ADDED)
    *image = imgid;
  else if(dt_is_valid_imgid(imgid))
  {
    // the next photo gets its number
    dt_mipmap_cache_remove(imgid);
    dt_image_cache_remove(imgid);
    // the photos it was grouped with remember that number too
    GList *alike = _named_alike(filmid, name);
    for(GList *l = alike; l; l = g_list_next(l)) dt_image_cache_remove(GPOINTER_TO_INT(l->data));
    g_list_free(alike);
  }
  dt_conf_set_string("write_sidecar_files", sidecars);
  g_free(sidecars);
  g_free(own);
  g_free(folder);
  g_free(name);
  g_free(directory);
  return result;
}

// `real` is a file's path without links
static int _add(const char *real, const gboolean is_empty, int *image, int *folder_id)
{
  g_mutex_lock(&dte_library_write_lock);
  *image = dte_photo_at(real);
  *folder_id = _folder_of(*image);
  g_mutex_unlock(&dte_library_write_lock);
  if(dt_is_valid_imgid(*image)) return DTE_ADD_KNOWN;
  if(g_access(real, R_OK)) return DTE_ADD_NO_ACCESS;
  if(is_empty || !dte_is_photo_name(real)) return DTE_ADD_NO_PHOTO;
  const gboolean is_known_kind = _is_known_kind(real);
  int width = 0, height = 0;
  const gboolean has_preview = dte_preview_size(real, &width, &height);

  g_mutex_lock(&dte_library_write_lock);
  // it may have been opened meanwhile
  *image = dte_photo_at(real);
  const int result = dt_is_valid_imgid(*image)
                     ? DTE_ADD_KNOWN : _add_new(real, is_known_kind, has_preview, width, height, image);
  *folder_id = _folder_of(*image);
  g_mutex_unlock(&dte_library_write_lock);
  // with a sidecar's edit it may be cropped: its size is known as it is listed
  dte_look look;
  if(result == DTE_ADD_ADDED && dte_photo_look(*image, &look))
  {
    if(look.edit) dte_photo_measure(*image);
    dte_look_free(&look);
  }
  return result;
}

int dte_library_add(const char *path, int *image, int *folder_id)
{
  *image = NO_IMGID;
  *folder_id = 0;
  if(!darktable.db || !path) return DTE_ADD_FAILED;
  char *real = realpath(path, NULL);
  GStatBuf there;
  const int result = real && !g_stat(real, &there) && S_ISREG(there.st_mode)
                     ? _add(real, there.st_size == 0, image, folder_id) : DTE_ADD_MISSING;
  free(real);
  return result;
}

// the most of a file that is read for its date at first: what the cameras
// write of it is at the start
#define _HEAD (512 * 1024)

static gboolean _time_in(const char *path, const size_t most, size_t *size, dt_image_basic_exif_t *exif)
{
  memset(exif, 0, sizeof(*exif));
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
    if(got) dt_exif_get_basic_data(data, got, exif);
  }
  free(data);
  fclose(f);
  // a camera whose clock was never set
  return strlen(exif->datetime) >= DTE_TIME_LENGTH - 1 && strncmp(exif->datetime, "0000", 4);
}

gboolean dte_basic_exif(const char *path, dt_image_basic_exif_t *exif)
{
  size_t size = 0;
  // or elsewhere in the file, as some phones have it
  return _time_in(path, _HEAD, &size, exif)
         || (size > _HEAD && size < 256 * (size_t)DT_MEGA && _time_in(path, size, &size, exif));
}

int dte_capture_time(const char *path, char *time)
{
  dt_image_basic_exif_t exif;
  const gboolean has = dte_basic_exif(path, &exif);
  g_strlcpy(time, has ? exif.datetime : "", DTE_TIME_LENGTH);
  return has;
}
