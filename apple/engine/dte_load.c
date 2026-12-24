/*
    a photo's edit read for looking at it only: a thumbnail, and how it
    looked before the edit. darktable's own reading
    (develop.c, dt_dev_read_history_ext) deletes and rewrites the photo's
    history in the library, gives a photo its presets there and may write its
    sidecar. beside a session's save that would lose an edit. it writes none
    of it for a snapshot of a history (dev->snapshot_id), which lives in
    memory: that is what is read here. and what a photo's edit is read with:
    its decoded raw
*/

#include "dte_library.h"

#include "common/debug.h"
#include "common/history.h"
#include "common/history_snapshot.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/iop_order.h"
#include "common/presets.h"
#include "control/conf.h"
#include "develop/develop.h"
#include "gui/presets.h"

#include <glib/gstdio.h>

static void _exec(const char *query, const int snapshot, const dt_imgid_t imgid, const int count)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), query, -1, &stmt, NULL);
  if(!stmt) return;
  const int values[] = { snapshot, imgid, count };
  for(int i = 0; i < MIN(3, sqlite3_bind_parameter_count(stmt)); i++) sqlite3_bind_int(stmt, i + 1, values[i]);
  sqlite3_step(stmt);
  sqlite3_finalize(stmt);
}

// the presets darktable gives a new photo like this one, as the snapshot's
// first items (develop.c, _dev_auto_apply_presets). how many
static int _add_presets(dt_develop_t *dev, const int snapshot)
{
  const dt_image_t *img = &dev->image_storage;
  int format = dt_image_is_rawprepare_supported(img) ? FOR_RAW : FOR_LDR;
  if(dt_image_is_matrix_correction_supported(img)) format |= FOR_MATRIX;
  if(dt_image_is_hdr(img)) format |= FOR_HDR;
  const int excluded = dt_image_monochrome_flags(img) ? FOR_NOT_MONO : FOR_NOT_COLOR;

  _exec("DELETE FROM memory.history", 0, 0, 0);
  dt_presets_stage_auto_apply(img->id, img, format, excluded,
                              dt_conf_get_bool("darkroom/ui/auto_module_name_update"), !dt_is_display_referred(),
                              dt_image_is_ai_denoised(img));
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db), "SELECT COUNT(*) FROM memory.history", -1, &stmt, NULL);
  const int count = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : 0;
  sqlite3_finalize(stmt);
  // in the order they were staged (_dev_merge_history)
  _exec("UPDATE memory.snapshot_history SET num = num + ?3 WHERE id = ?1 AND imgid = ?2", snapshot, img->id, count);
  _exec("UPDATE memory.snapshot_masks_history SET num = num + ?3 WHERE id = ?1 AND imgid = ?2", snapshot, img->id, count);
  _exec("INSERT INTO memory.snapshot_history"
        " SELECT ?1, imgid, (SELECT COUNT(*) FROM memory.history AS b WHERE b.rowid < a.rowid), module, operation,"
        "        op_params, enabled, blendop_params, blendop_version, multi_priority, multi_name,"
        "        multi_name_hand_edited"
        " FROM memory.history AS a WHERE imgid = ?2", snapshot, img->id, 0);
  _exec("DELETE FROM memory.history", 0, 0, 0);
  return count;
}

void dte_order_modules(dt_develop_t *dev, GList *order)
{
  dt_ioppr_iop_order_list_free(dev->iop_order_list);
  dev->iop_order_list = order;
  for(GList *l = dev->history; l; l = g_list_next(l))
  {
    dt_dev_history_item_t *h = l->data;
    h->iop_order = dt_ioppr_get_iop_order(order, h->op_name, h->multi_priority);
  }
}

GList *dte_starting_order(const dt_image_t *img)
{
  return dt_ioppr_get_iop_order_list_version(dt_is_display_referred() ? DT_IOP_ORDER_LEGACY
                                             : dt_image_is_rawprepare_supported(img) ? DT_DEFAULT_IOP_ORDER_RAW
                                                                                     : DT_DEFAULT_IOP_ORDER_JPG);
}

gchar *dte_sidecar_of(const dt_imgid_t imgid)
{
  char path[PATH_MAX] = { 0 };
  gboolean from_cache = FALSE;
  dt_image_full_path(imgid, path, sizeof(path), &from_cache);
  dt_image_path_append_version(imgid, path, sizeof(path));
  return g_strconcat(path, ".xmp", NULL);
}

gboolean dte_hold_decoded(const dt_imgid_t imgid, dt_mipmap_buffer_t *buf)
{
  dt_mipmap_cache_get(buf, imgid, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  return buf->buf && buf->loader_status == DT_IMAGEIO_OK;
}

// a photo that failed to decode before comes without a buffer, but held
void dte_release_decoded(dt_mipmap_buffer_t *buf)
{
  dt_mipmap_cache_release(buf);
}

void dte_release_failed(const dt_imgid_t imgid, dt_mipmap_buffer_t *buf)
{
  // first: evicting waits for whoever has it
  dte_release_decoded(buf);
  dt_mipmap_cache_evict_at_size(imgid, DT_MIPMAP_FULL);
}

void dte_drop_decoded(const dt_imgid_t imgid)
{
  // dt_mipmap_cache_evict_at_size() waits for whoever has it, a pass even
  dt_mipmap_buffer_t buf;
  dt_mipmap_cache_get(&buf, imgid, DT_MIPMAP_FULL, DT_MIPMAP_TESTLOCK, 'w');
  if(!buf.cache_entry) return;
  dt_mipmap_cache_release(&buf);
  dt_mipmap_cache_evict_at_size(imgid, DT_MIPMAP_FULL);
}

gboolean dte_has_decoded(const dt_imgid_t imgid)
{
  // mipmap_cache.c, _get_key()
  const uint32_t key = ((uint32_t)DT_MIPMAP_FULL << 28) | ((imgid - 1) & 0xfffffff);
  return dt_cache_contains(&darktable.mipmap_cache->mip_full.cache, key);
}

void dte_begin_loading(dte_loading *l, const dt_imgid_t imgid)
{
  l->sidecar = dte_sidecar_of(imgid);
  g_mutex_lock(&dte_library_write_lock);
  l->had_sidecar = g_file_test(l->sidecar, G_FILE_TEST_EXISTS);
  // for an old edit without a white balance it switches the workflow for a
  // moment, and back to a string it has freed (develop.c:2242-2247): photos
  // opened later then started with other settings
  l->workflow = dt_conf_get_string("plugins/darkroom/workflow");
}

void dte_end_loading(dte_loading *l)
{
  if(!dt_conf_is_equal("plugins/darkroom/workflow", l->workflow))
    dt_conf_set_string("plugins/darkroom/workflow", l->workflow);
  if(!l->had_sidecar) g_unlink(l->sidecar);
  g_mutex_unlock(&dte_library_write_lock);
  g_free(l->workflow);
  g_free(l->sidecar);
}

gboolean dte_load_edit(dt_develop_t *dev, const dt_imgid_t imgid, const gboolean starting)
{
  // develop.c, _dt_dev_load_raw: the photo's data is complete once it was
  // decoded
  dt_mipmap_buffer_t raw;
  const gboolean loaded = dte_hold_decoded(imgid, &raw);
  if(loaded)
  {
    const dt_image_t *img = dt_image_cache_get(imgid, 'r');
    dev->image_storage = *img;
    dt_image_cache_read_release(img);
    dev->requested_id = imgid;
  }
  dte_release_decoded(&raw);
  if(!loaded) return FALSE;

  dt_pthread_mutex_lock(&darktable.dev_threadsafe);
  dev->iop = dt_iop_load_modules(dev);
  dt_dev_reset_chroma(dev);
  for(GList *l = g_list_last(dev->iop); l; l = g_list_previous(l)) dt_iop_reload_defaults(l->data);
  dt_pthread_mutex_unlock(&darktable.dev_threadsafe);

  // a snapshot's rows are found by its number alone. darktable's own, for
  // undo, count up from 0
  static gint last = 1 << 30;
  const int snapshot = g_atomic_int_add(&last, 1);
  g_mutex_lock(&dte_library_write_lock);
  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  const gboolean has_presets = img && img->flags & DT_IMAGE_AUTO_PRESETS_APPLIED;
  if(img) dt_image_cache_read_release(img);
  int end = 0, first = 0;
  if(!starting)
  {
    dt_image_get_history_end(imgid, &end);
    // it makes an item of nothing for an empty history
    if(end > 0) dt_history_snapshot_create(imgid, snapshot, end);
  }
  if(starting || !has_presets) first = _add_presets(dev, snapshot);
  // the reading takes the photo's lock too: first, as dt_dev_load_image() has it
  dt_lock_image(imgid);
  dt_pthread_mutex_lock(&darktable.dev_threadsafe);
  dev->snapshot_id = snapshot;
  dt_dev_read_history_ext(dev, imgid, TRUE);
  dev->snapshot_id = -1;
  dt_pthread_mutex_unlock(&darktable.dev_threadsafe);
  dt_unlock_image(imgid);
  dt_history_snapshot_clear(imgid, snapshot);
  g_mutex_unlock(&dte_library_write_lock);

  if(starting) dte_order_modules(dev, dte_starting_order(&dev->image_storage));
  dt_print(DT_DEBUG_DEV, "[dtengine] read %d items, %d of them presets, of ID=%d", dev->history_end, first, imgid);
  dt_dev_pop_history_items_ext(dev, dev->history_end);
  return TRUE;
}
