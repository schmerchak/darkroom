/*
    stars, flags and color labels, by image id. stars, reject and labels are
    darktable's own (common/ratings.c, common/colorlabels.c); its functions
    for them are not used, as they write the sidecar themselves, in place,
    and say nothing of a write that failed. a pick is a tag: it needs no
    change to the library, and the sidecar keeps it
*/

#include "dte_library.h"

#include "common/colorlabels.h"
#include "common/database.h"
#include "common/debug.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/ratings.h"
#include "common/tags.h"

#define _MAX_STARS 5
#define _LABELS ((1 << DT_COLORLABELS_LAST) - 1)

int dte_rating_bits(const dt_imgid_t imgid)
{
  const dt_image_t *img = dt_is_valid_imgid(imgid) ? dt_image_cache_get(imgid, 'r') : NULL;
  if(!img) return -1;
  const int bits = img->flags & DTE_RATING_BITS;
  dt_image_cache_read_release(img);
  return bits;
}

// from the library, not the image cache: whether a write arrived. -1 for no
// such image
static int _library_flags(const dt_imgid_t imgid)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT flags FROM main.images WHERE id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  const int flags = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : -1;
  sqlite3_finalize(stmt);
  return flags;
}

static gboolean _picked(const dt_imgid_t imgid)
{
  guint tag = 0;
  return dt_tag_exists(DTE_PICKED, &tag) && dt_is_tag_attached(tag, imgid);
}

dte_marks dte_marks_of(const int flags, const gboolean picked, const int labels)
{
  // 6 is darktable's value for a reject, and 7 none
  return (dte_marks){ .stars = MIN(flags & DT_VIEW_RATINGS_MASK, _MAX_STARS),
                      .flag = flags & DT_IMAGE_REJECTED ? DTE_FLAG_REJECT : picked ? DTE_FLAG_PICK : DTE_FLAG_NONE,
                      .labels = labels & _LABELS };
}

static int _rating_bits_of(const dte_marks *marks)
{
  return marks->stars | (marks->flag == DTE_FLAG_REJECT ? DT_IMAGE_REJECTED : 0);
}

static gboolean _read(const dt_imgid_t imgid, dte_marks *marks)
{
  const int flags = dt_is_valid_imgid(imgid) ? _library_flags(imgid) : -1;
  if(flags < 0) return FALSE;
  *marks = dte_marks_of(flags, !(flags & DT_IMAGE_REJECTED) && _picked(imgid), dt_colorlabels_get_labels(imgid));
  return TRUE;
}

static gboolean _same(const dte_marks *a, const dte_marks *b)
{
  return a->stars == b->stars && a->flag == b->flag && a->labels == b->labels;
}

int dte_image_marks(const int image, dte_marks *marks)
{
  if(!darktable.db || !marks) return 0;
  g_mutex_lock(&dte_library_write_lock);
  const gboolean found = _read(image, marks);
  g_mutex_unlock(&dte_library_write_lock);
  return found;
}

void dte_set_rating_bits(const dt_imgid_t imgid, const int bits)
{
  dt_image_t *img = dt_image_cache_get(imgid, 'w');
  if(!img) return;
  img->flags = (img->flags & ~DTE_RATING_BITS) | bits;
  dt_image_cache_write_release(img, DT_IMAGE_CACHE_RELAXED);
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

typedef struct _change_t
{
  dte_marks from, to;
} _change_t;

static gboolean _write_marks(const dt_imgid_t imgid, gconstpointer data)
{
  const _change_t *c = data;
  if(c->to.stars != c->from.stars || c->to.flag != c->from.flag)
    dte_set_rating_bits(imgid, _rating_bits_of(&c->to));
  if(c->to.flag != c->from.flag)
  {
    guint tag = 0;
    if(c->to.flag == DTE_FLAG_PICK)
    {
      if(!dt_tag_new(DTE_PICKED, &tag) || !tag) return FALSE;
      dt_tag_attach(tag, imgid, FALSE, FALSE);
    }
    else if(dt_tag_exists(DTE_PICKED, &tag))
      dt_tag_detach(tag, imgid, FALSE, FALSE);
    if(_picked(imgid) != (c->to.flag == DTE_FLAG_PICK)) return FALSE;
  }
  if(c->to.labels != c->from.labels)
  {
    dt_colorlabels_remove_all_labels(imgid);
    for(int i = 0; i < DT_COLORLABELS_LAST; i++)
      if(c->to.labels & (1 << i)) dt_colorlabels_set_label(imgid, i);
  }
  dte_marks now;
  return _read(imgid, &now) && _same(&now, &c->to);
}

int dte_image_set_marks(const int image, const dte_marks *marks)
{
  if(!darktable.db || !marks || marks->stars < 0 || marks->stars > _MAX_STARS || marks->flag < DTE_FLAG_NONE
     || marks->flag > DTE_FLAG_REJECT || marks->labels & ~_LABELS)
    return -1;
  g_mutex_lock(&dte_library_write_lock);
  int failed = -1;
  _change_t change = { .to = *marks };
  if(_read(image, &change.from))
  {
    failed = dte_image_write(image, _write_marks, &change);
    // one being decoded now may have been read before that, and is written
    // back as it was: seen to once it is done. a decoding that starts later
    // reads the marks as they are now. the library is not kept from others
    // meanwhile: it takes some 100 ms
    if(dte_has_decoded(image))
    {
      dt_mipmap_buffer_t buf;
      g_mutex_unlock(&dte_library_write_lock);
      dte_hold_decoded(image, &buf);
      g_mutex_lock(&dte_library_write_lock);
      dte_marks now;
      if(_read(image, &now) && !_same(&now, marks))
      {
        change.from = now;
        failed = dte_image_write(image, _write_marks, &change);
      }
      dte_release_decoded(&buf);
    }
    // the library is as it was: the image cache too
    if(failed == 1) dte_set_rating_bits(image, _rating_bits_of(&change.from));
  }
  g_mutex_unlock(&dte_library_write_lock);
  return failed;
}
