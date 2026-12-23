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

static gboolean _read(const dt_imgid_t imgid, dte_marks *marks)
{
  const int flags = dt_is_valid_imgid(imgid) ? _library_flags(imgid) : -1;
  if(flags < 0) return FALSE;
  // 6 is darktable's value for a reject, and 7 none
  marks->stars = MIN(flags & DT_VIEW_RATINGS_MASK, _MAX_STARS);
  marks->flag = flags & DT_IMAGE_REJECTED ? DTE_FLAG_REJECT : _picked(imgid) ? DTE_FLAG_PICK : DTE_FLAG_NONE;
  marks->labels = dt_colorlabels_get_labels(imgid) & _LABELS;
  return TRUE;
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

typedef struct _change_t
{
  dte_marks from, to;
} _change_t;

static gboolean _write_marks(const dt_imgid_t imgid, gconstpointer data)
{
  const _change_t *c = data;
  if(c->to.stars != c->from.stars || c->to.flag != c->from.flag)
    dte_set_rating_bits(imgid, c->to.stars | (c->to.flag == DTE_FLAG_REJECT ? DT_IMAGE_REJECTED : 0));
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
  return _read(imgid, &now) && now.stars == c->to.stars && now.flag == c->to.flag && now.labels == c->to.labels;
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
    // the library is as it was: the image cache too
    if(failed == 1)
      dte_set_rating_bits(image, change.from.stars | (change.from.flag == DTE_FLAG_REJECT ? DT_IMAGE_REJECTED : 0));
  }
  g_mutex_unlock(&dte_library_write_lock);
  return failed;
}
