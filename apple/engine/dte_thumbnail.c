/*
    what a thumbnail is made from: the preview the camera left in the file, or
    the photo rendered with its edit. darktable's thumbnail cache is not used:
    it renders an edited photo through dt_dev_load_image(), which rewrites the
    photo's history in the library and may write its sidecar, beside an edit
    being saved (dte_load.c), and keeps what it made after a change
*/

#include "dte_library.h"

#include "common/colorspaces.h"
#include "common/exif.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/debug.h"
#include "develop/develop.h"
#include "develop/imageop.h"
#include "develop/pixelpipe_hb.h"
#include "imageio/imageio_module.h"

int dte_photo_look(const int image, dte_look *look)
{
  memset(look, 0, sizeof(*look));
  if(!darktable.db || !dte_begin_use(image)) return 0;
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT f.folder || '/' || i.filename,"
                              "       CASE WHEN " DTE_IS_EDITED_SQL " THEN HEX(h.current_hash) END"
                              " FROM main.images AS i JOIN main.film_rolls AS f ON f.id = i.film_id"
                              " LEFT JOIN main.history_hash AS h ON h.imgid = i.id"
                              " WHERE i.id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, image);
  if(sqlite3_step(stmt) == SQLITE_ROW)
  {
    look->path = g_strdup((const char *)sqlite3_column_text(stmt, 0));
    const char *hash = (const char *)sqlite3_column_text(stmt, 1);
    if(hash && *hash) look->edit = g_strdup(hash);
  }
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  if(!look->path)
  {
    dte_end_use(image);
    return 0;
  }

  look->orientation = dt_image_get_orientation(image);
  const dt_image_t *img = dt_image_cache_get(image, 'r');
  if(img)
  {
    // their orientation is not read right (mipmap_cache.c, _init_8)
    look->render = look->edit || !strncmp(img->exif_maker, "Phase One", 9);
    const gboolean final = img->final_width > 0 && img->final_height > 0;
    look->width = final ? img->final_width : MAX(0, img->width - img->crop_x - img->crop_right);
    look->height = final ? img->final_height : MAX(0, img->height - img->crop_y - img->crop_bottom);
    dt_image_cache_read_release(img);
  }
  dte_end_use(image);
  return 1;
}

void dte_look_free(dte_look *look)
{
  g_free(look->path);
  g_free(look->edit);
  memset(look, 0, sizeof(*look));
}

unsigned char *dte_embedded_preview(const char *path, size_t *size)
{
  uint8_t *data = NULL;
  char *type = NULL;
  *size = 0;
  if(!darktable.db || dt_exif_get_thumbnail(path, &data, size, &type)) data = NULL;
  free(type);
  return data;
}

// from extended linear sRGB
static void _to_display_p3(const float *in, unsigned char *out, const size_t n)
{
  static const float m[3][3] = { { 0.8224621f, 0.1775380f, 0.0f },
                                 { 0.0331941f, 0.9668058f, 0.0f },
                                 { 0.0170827f, 0.0723974f, 0.9105199f } };
  for(size_t i = 0; i < n; i++, in += 4, out += 4)
  {
    for(int c = 0; c < 3; c++)
    {
      const float v = CLAMP(m[c][0] * in[0] + m[c][1] * in[1] + m[c][2] * in[2], 0.0f, 1.0f);
      out[c] = roundf(255.0f * (v <= 0.0031308f ? 12.92f * v : 1.055f * powf(v, 1.0f / 2.4f) - 0.055f));
    }
    out[3] = 255;
  }
}

// the large preview's pipe while it runs, and whether it is to stop
static GMutex _preview_lock;
static dt_dev_pixelpipe_t *_preview_pipe;
static gboolean _preview_stopped;

// FALSE if it was stopped before it began
static gboolean _set_preview_pipe(dt_dev_pixelpipe_t *pipe)
{
  g_mutex_lock(&_preview_lock);
  const gboolean goes_on = !_preview_stopped;
  _preview_pipe = pipe;
  g_mutex_unlock(&_preview_lock);
  return goes_on;
}

void dte_preview_stop(const int stop)
{
  g_mutex_lock(&_preview_lock);
  _preview_stopped = stop != 0;
  // not dt_dev_pixelpipe_set_shutdown(), which passes over a pipe that is about
  // to start. one that starts with it set stops at once
  if(stop && _preview_pipe) dt_atomic_set_int(&_preview_pipe->shutdown, DT_DEV_PIXELPIPE_STOP_NODES);
  g_mutex_unlock(&_preview_lock);
}

// in Display P3, eight bits a value; or for a large preview in extended linear
// sRGB, as floats, which dte_preview_stop() ends
static void *_render(dt_develop_t *dev, const dt_mipmap_buffer_t *raw, const int size, const gboolean large,
                     int *width, int *height)
{
  void *pixels = NULL;
  dt_dev_pixelpipe_t pipe;
  // as dt_imageio_export_with_flags() renders one, but to the canvas's
  // profile (dte_init()): filmic fits colors into the one a pipe ends in, so
  // that another makes other colors. a thumbnail pipe takes no profile, but
  // the one of darktable's own cache (colorout.c, _request_output)
  if(dt_dev_pixelpipe_init_export(&pipe, dev->image_storage.width, dev->image_storage.height,
                                  IMAGEIO_RGB | IMAGEIO_FLOAT, FALSE))
  {
    dt_ioppr_resync_modules_order(dev);
    dt_dev_pixelpipe_set_icc(&pipe, DT_COLORSPACE_LIN_REC709, NULL, DT_INTENT_PERCEPTUAL);
    dt_dev_pixelpipe_set_input(&pipe, dev, (float *)raw->buf, raw->width, raw->height, raw->iscale);
    dt_dev_pixelpipe_create_nodes(&pipe, dev);
    dt_dev_pixelpipe_synch_all(&pipe, dev);
    dt_dev_pixelpipe_get_dimensions(&pipe, dev, pipe.iwidth, pipe.iheight, &pipe.processed_width,
                                    &pipe.processed_height);
    const double scale = fmin(1.0, (double)size / MAX(1, MAX(pipe.processed_width, pipe.processed_height)));
    const int w = MAX(1, (int)floor(scale * pipe.processed_width + 1e-6));
    const int h = MAX(1, (int)floor(scale * pipe.processed_height + 1e-6));
    // scaled down right after demosaic, not at the end
    for(GList *l = pipe.nodes; l; l = g_list_next(l))
    {
      dt_dev_pixelpipe_iop_t *piece = l->data;
      if(dt_iop_module_is_finalscale(piece->module)) piece->enabled = FALSE;
    }
    const gboolean goes_on = !large || _set_preview_pipe(&pipe);
    const gboolean failed = !goes_on || dt_dev_pixelpipe_process_no_gamma(&pipe, dev, 0, 0, w, h, scale);
    if(large) _set_preview_pipe(NULL);
    if(!failed && pipe.backbuf && pipe.backbuf_width == w && pipe.backbuf_height == h)
    {
      const size_t n = (size_t)w * h;
      pixels = malloc(n * 4 * (large ? sizeof(float) : 1));
      if(pixels && large) memcpy(pixels, pipe.backbuf, n * 4 * sizeof(float));
      else if(pixels) _to_display_p3((const float *)pipe.backbuf, pixels, n);
      *width = w;
      *height = h;
    }
  }
  dt_dev_pixelpipe_cleanup(&pipe);
  return pixels;
}

static void *_photo_render(const int image, const int size, const gboolean large, int *width, int *height)
{
  *width = *height = 0;
  if(!darktable.db || size < 1 || !dte_begin_use(image)) return NULL;
  // the cache holds a few decoded photos, the open one's among them: this
  // one is not to push it out
  const gboolean had = dte_has_decoded(image);
  void *pixels = NULL;
  dt_develop_t dev;
  dt_dev_init(&dev, FALSE);
  if(dte_load_edit(&dev, image, FALSE))
  {
    dt_mipmap_buffer_t raw;
    if(dte_hold_decoded(image, &raw)) pixels = _render(&dev, &raw, size, large, width, height);
    dte_release_decoded(&raw);
  }
  dt_dev_cleanup(&dev);
  // one that failed is tried again, the file may be put right
  if(!had) dt_mipmap_cache_evict_at_size(image, DT_MIPMAP_FULL);
  dte_end_use(image);
  return pixels;
}

unsigned char *dte_photo_render(const int image, const int size, int *width, int *height)
{
  return _photo_render(image, size, FALSE, width, height);
}

float *dte_photo_render_large(const int image, const int size, int *width, int *height)
{
  return _photo_render(image, size, TRUE, width, height);
}

void dte_set_final_size(const dt_imgid_t imgid, const int width, const int height)
{
  dt_image_t *img = dt_image_cache_get(imgid, 'w');
  if(!img) return;
  img->final_width = width;
  img->final_height = height;
  dt_image_cache_write_release(img, DT_IMAGE_CACHE_RELAXED);
}

gchar *dte_edit_name(const dt_imgid_t imgid, const gboolean users)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT HEX(h.current_hash) FROM main.history_hash AS h WHERE h.imgid = ?1"
                              " AND (?2 = 0 OR " DTE_IS_EDITED_SQL ")", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 2, users);
  gchar *name = sqlite3_step(stmt) == SQLITE_ROW ? g_strdup((const char *)sqlite3_column_text(stmt, 0)) : NULL;
  sqlite3_finalize(stmt);
  return name;
}

// dt_image_get_final_size() works it out through dt_dev_load_image()
static double _measure(const dt_imgid_t image)
{
  g_mutex_lock(&dte_library_write_lock);
  gchar *edit = dte_edit_name(image, FALSE);
  const dt_image_t *img = dt_image_cache_get(image, 'r');
  const double known = img && img->final_width > 0 && img->final_height > 0
                       ? (double)img->final_width / img->final_height : 0.0;
  if(img) dt_image_cache_read_release(img);
  g_mutex_unlock(&dte_library_write_lock);
  if(known > 0.0)
  {
    g_free(edit);
    return known;
  }

  const gboolean had = dte_has_decoded(image);
  int width = 0, height = 0;
  dt_develop_t dev;
  dt_dev_init(&dev, FALSE);
  if(dte_load_edit(&dev, image, FALSE))
  {
    dt_dev_pixelpipe_t pipe;
    const int w = dev.image_storage.width, h = dev.image_storage.height;
    if(dt_dev_pixelpipe_init_dummy(&pipe, w, h))
    {
      dt_dev_pixelpipe_set_input(&pipe, &dev, NULL, w, h, 1.0f);
      dt_dev_pixelpipe_create_nodes(&pipe, &dev);
      dt_dev_pixelpipe_synch_all(&pipe, &dev);
      dt_dev_pixelpipe_get_dimensions(&pipe, &dev, pipe.iwidth, pipe.iheight, &width, &height);
      dt_dev_pixelpipe_cleanup(&pipe);
    }
  }
  dt_dev_cleanup(&dev);
  if(!had) dt_mipmap_cache_evict_at_size(image, DT_MIPMAP_FULL);
  if(width <= 0 || height <= 0)
  {
    g_free(edit);
    return 0.0;
  }

  g_mutex_lock(&dte_library_write_lock);
  // one saved meanwhile is measured by whoever saved it
  gchar *now = dte_edit_name(image, FALSE);
  if(!g_strcmp0(edit, now)) dte_set_final_size(image, width, height);
  g_mutex_unlock(&dte_library_write_lock);
  g_free(now);
  g_free(edit);
  return (double)width / height;
}

double dte_photo_measure(const int image)
{
  if(!darktable.db || !dte_begin_use(image)) return 0.0;
  const double aspect = _measure(image);
  dte_end_use(image);
  return aspect;
}

int dte_photo_prepare(const int image)
{
  if(!darktable.db || !dte_begin_use(image)) return 0;
  dt_mipmap_buffer_t raw;
  const gboolean loaded = dte_hold_decoded(image, &raw);
  if(loaded)
    dte_release_decoded(&raw);
  else
    dte_release_failed(image, &raw);
  dte_end_use(image);
  return loaded;
}

int dte_image_decoded(const int image, const int forget)
{
  if(forget) dte_drop_decoded(image);
  return dte_has_decoded(image);
}
