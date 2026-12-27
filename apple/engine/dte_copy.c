/*
    edit settings copied from one photo and pasted into others. darktable's own
    (common/history.c, dt_history_copy_and_paste_on_image) reads the source from
    the library as it is by then, passes over what the source has at its
    defaults, records an undo that only its lighttable takes back, and writes
    both with no word of a write that failed. what must not travel is its rule
    (dt_history_module_skip_copy), and the way it merges a module's settings in
    is followed here
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/debug.h"
#include "common/history.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/iop_order.h"
#include "develop/blend.h"
#include "develop/develop.h"

#include <math.h>

typedef struct _item_t
{
  char op[20];
  int multi_priority;
  char name[128];
  gboolean named;
  gboolean enabled;
  // it does something for such a photo: not so rawdenoise for a JPEG
  gboolean applies;
  // as the photo started
  gboolean at_start;
  // on, and drawn on that photo: it stays there
  gboolean drawn;
  gchar *title;
  int size;
  void *params;
  dt_develop_blend_params_t blend;
} _item_t;

struct dte_copied
{
  gint uses;
  dt_imgid_t imgid;
  gboolean gathered;
  gboolean raw;
  char camera[128];
  GList *items; // _item_t, in the pipe's order
  GList *order;
  // white balance: its mode, and for one set by hand what light that was
  int wb_mode;
  gboolean wb_known;
  double temperature, tint;
};

// temperature.c, dt_iop_temperature_params_t and DT_IOP_TEMP_*
typedef struct _wb_t
{
  float coeffs[4];
  int preset;
  gboolean late_correction;
} _wb_t;
enum { _WB_UNKNOWN = -1, _WB_AS_SHOT = 0, _WB_USER = 2, _WB_REFERENCE = 3 };

#define _FILM "spektrafilm"
// ViewTransforms.replaced
static const char *const _mappers[] = { "sigmoid", "filmicrgb", "agx" };
// FilmLevels.name: Whites and Blacks with film on
#define _FILM_LEVELS "film whites and blacks"

static gboolean _in(const char *op, const char *const *ops, const size_t n)
{
  for(size_t i = 0; i < n; i++)
    if(!strcmp(op, ops[i])) return TRUE;
  return FALSE;
}
#define _IN(op, ...) _in(op, (const char *const[]){ __VA_ARGS__ }, G_N_ELEMENTS(((const char *const[]){ __VA_ARGS__ })))

// where one module is behind two groups, the settings that go with the first
typedef struct _split_t
{
  const char *op;
  unsigned part, rest;
  const char *fields[8];
} _split_t;
static const _split_t _splits[] = {
  { "colorbalancergb", DTE_PART_LIGHT, DTE_PART_PRESENCE, { "contrast", "grey_fulcrum" } },
  // Highlights and Shadows with the filter they depend on; Texture and Clarity
  { "contrastntexture", DTE_PART_LIGHT, DTE_PART_PRESENCE,
    { "gain_shadows", "gain_highlights", "base_detail_level", "halo_control", "noise_bias" } },
  { "channelmixerrgb", DTE_PART_WHITE_BALANCE, DTE_PART_OTHER,
    { "illuminant", "illum_fluo", "illum_led", "adaptation", "x", "y", "temperature" } },
};

static const _split_t *_split_of(const char *op)
{
  for(size_t i = 0; i < G_N_ELEMENTS(_splits); i++)
    if(!strcmp(op, _splits[i].op)) return &_splits[i];
  return NULL;
}

// the groups a module belongs to
static unsigned _parts_of(const char *op)
{
  const _split_t *split = _split_of(op);
  if(split) return split->part | split->rest;
  if(!strcmp(op, "exposure") || _in(op, _mappers, G_N_ELEMENTS(_mappers))) return DTE_PART_LIGHT;
  if(!strcmp(op, "temperature")) return DTE_PART_WHITE_BALANCE;
  if(!strcmp(op, _FILM)) return DTE_PART_FILM;
  if(_IN(op, "crop", "ashift")) return DTE_PART_CROP;
  return DTE_PART_OTHER;
}

// strokes, spots and pictures laid on the one photo
static gboolean _is_drawn(const char *op) { return _IN(op, "retouch", "liquify", "overlay", "rasterfile"); }

// for no other photo, and what for: raw preparation, lens and orientation by
// darktable's flags, retired modules too. colorin is not among them there, but
// the profile it names is the camera's, or the file's own
static gboolean _stays(const dt_iop_module_t *m)
{
  return dt_history_module_skip_copy(m->flags()) || !strcmp(m->op, "colorin");
}

static gboolean _has_blending(const dt_iop_module_t *m) { return (m->flags() & IOP_FLAGS_SUPPORTS_BLENDING) != 0; }
static gboolean _is_masked(const dt_develop_blend_params_t *b)
{
  return b->mask_mode & DEVELOP_MASK_ENABLED && b->mask_mode & ~DEVELOP_MASK_ENABLED;
}
static gboolean _is_levels(const char *op, const char *name, const gboolean named)
{
  return named && !strcmp(op, "tonecurve") && !strcmp(name, _FILM_LEVELS);
}

static void *_copy_of(const void *data, const size_t size) { return memcpy(g_malloc(size), data, size); }

static dt_develop_t *_load(const dt_imgid_t imgid, const gboolean starting)
{
  dt_develop_t *dev = g_malloc0(sizeof(dt_develop_t));
  dt_dev_init(dev, FALSE);
  if(dte_load_edit(dev, imgid, starting)) return dev;
  dte_free_develop(dev);
  return NULL;
}

void dte_free_develop(dt_develop_t *dev)
{
  if(!dev) return;
  dt_dev_cleanup(dev);
  g_free(dev);
}

// MARK: copying

dte_copied *dte_copied_new(const dt_imgid_t imgid)
{
  dte_copied *c = g_new0(dte_copied, 1);
  c->uses = 1;
  c->imgid = imgid;
  return c;
}

void dte_copied_use_again(dte_copied *c) { g_atomic_int_inc(&c->uses); }

static void _item_free(gpointer data)
{
  _item_t *item = data;
  g_free(item->title);
  g_free(item->params);
  g_free(item);
}

void dte_copied_free(dte_copied *c)
{
  if(!c || !g_atomic_int_dec_and_test(&c->uses)) return;
  g_list_free_full(c->items, _item_free);
  dt_ioppr_iop_order_list_free(c->order);
  g_free(c);
}


// temperature.c _params_mode()
static int _wb_mode(const _wb_t *wb, const dt_dev_chroma_t *chr)
{
  if(wb->preset != _WB_UNKNOWN) return wb->preset;
  if(dt_dev_equal_chroma(wb->coeffs, chr->as_shot)) return _WB_AS_SHOT;
  if(dt_dev_equal_chroma(wb->coeffs, chr->wb.D65coeffs)) return _WB_REFERENCE;
  return _WB_UNKNOWN;
}

void dte_copy_from(dt_develop_t *dev, dte_copied *c)
{
  const dt_image_t *img = &dev->image_storage;
  c->raw = dt_image_is_raw(img);
  g_strlcpy(c->camera, img->camera_makermodel, sizeof(c->camera));
  c->order = dt_ioppr_iop_order_copy_deep(dev->iop_order_list);
  for(const GList *l = dev->iop; l; l = g_list_next(l))
  {
    const dt_iop_module_t *m = l->data;
    if(_stays(m)) continue;
    _item_t *item = g_new0(_item_t, 1);
    g_strlcpy(item->op, m->op, sizeof(item->op));
    item->multi_priority = m->multi_priority;
    g_strlcpy(item->name, m->multi_name, sizeof(item->name));
    item->named = m->multi_name_hand_edited;
    item->enabled = m->enabled;
    item->applies = !m->hide_enable_button || m->default_enabled;
    item->title = g_strdup(m->name());
    item->size = m->params_size;
    item->params = _copy_of(m->params, m->params_size);
    if(m->blend_params) item->blend = *m->blend_params;
    item->drawn = m->enabled && (_is_drawn(m->op) || (_has_blending(m) && _is_masked(m->blend_params)));
    c->items = g_list_append(c->items, item);

    if(!strcmp(m->op, "temperature") && m->params_size == sizeof(_wb_t))
    {
      const _wb_t *wb = item->params;
      double coeffs[4], xyz_to_cam[4][3], cam_to_xyz[3][4];
      for(int i = 0; i < 4; i++) coeffs[i] = isfinite(wb->coeffs[i]) ? wb->coeffs[i] : 0.0;
      c->wb_mode = _wb_mode(wb, &dev->chroma);
      c->wb_known = dte_camera_matrices(img, xyz_to_cam, cam_to_xyz)
                    && !dte_wb_temperature(&cam_to_xyz[0][0], coeffs, &c->temperature, &c->tint);
    }
  }
  c->gathered = TRUE;
}

static dt_iop_module_t *_instance(const dt_develop_t *dev, const char *op, const int multi_priority)
{
  return dt_iop_get_module_by_op_priority(dev->iop, op, multi_priority);
}

int dte_copied_ready(dte_copied *c)
{
  if(!c || !c->gathered) return 0;
  // of a photo gone since, nothing counts as it started
  if(!dte_begin_use(c->imgid)) return 1;
  dt_develop_t *start = _load(c->imgid, TRUE);
  for(GList *l = start ? c->items : NULL; l; l = g_list_next(l))
  {
    _item_t *item = l->data;
    const dt_iop_module_t *m = _instance(start, item->op, item->multi_priority);
    item->at_start = m && m->enabled == item->enabled && m->params_size == item->size
                     && !memcmp(m->params, item->params, item->size)
                     && (!_has_blending(m) || !memcmp(m->blend_params, &item->blend, sizeof(item->blend)));
  }
  dte_free_develop(start);
  dte_end_use(c->imgid);
  return 1;
}

dte_copied *dte_photo_copy_edit(const int image)
{
  if(!darktable.db || !dte_begin_use(image)) return NULL;
  dte_copied *c = NULL;
  const gboolean had = dte_has_decoded(image);
  dt_develop_t *dev = _load(image, FALSE);
  if(dev)
  {
    c = dte_copied_new(image);
    dte_copy_from(dev, c);
    dte_free_develop(dev);
    dte_copied_ready(c);
  }
  if(!had) dte_drop_decoded(image);
  dte_end_use(image);
  return c;
}

char *dte_copied_left_out_json(const dte_copied *c, const unsigned parts)
{
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(const GList *l = c->items; l; l = g_list_next(l))
  {
    const _item_t *item = l->data;
    if(item->drawn && _parts_of(item->op) & parts) json_builder_add_string_value(b, item->title);
  }
  json_builder_end_array(b);
  return dte_json_finish(b);
}

// MARK: pasting

typedef struct _target_t
{
  dt_develop_t *dev;
  const dt_develop_t *start;
  const dte_copied *c;
  unsigned parts;
  // one is a raw and the other is not
  gboolean crosses;
  gboolean same_camera;
  gboolean changed;
} _target_t;

// NULL for blending or a name: as they are
static void _store(_target_t *t, dt_iop_module_t *m, gboolean enabled, const void *params,
                   const dt_develop_blend_params_t *blend, const _item_t *name)
{
  if(m->hide_enable_button) enabled = m->enabled;
  if(!_has_blending(m)) blend = NULL;
  if(name && (!name->named || !strcmp(name->name, m->multi_name))) name = NULL;
  if(!name && m->enabled == enabled && !memcmp(m->params, params, m->params_size)
     && (!blend || !memcmp(m->blend_params, blend, sizeof(*blend))))
    return;
  if(m->params != params) memcpy(m->params, params, m->params_size);
  if(blend) *m->blend_params = *blend;
  if(name)
  {
    g_strlcpy(m->multi_name, name->name, sizeof(m->multi_name));
    m->multi_name_hand_edited = TRUE;
  }
  m->enabled = enabled;
  dt_dev_add_history_item_ext(t->dev, m, FALSE, TRUE);
  t->changed = TRUE;
}

static void _switch(_target_t *t, dt_iop_module_t *m, const gboolean enabled)
{
  _store(t, m, enabled, m->params, NULL, NULL);
}

// the fields of a split between two params. all of them have four bytes
static void _take_fields(const dt_iop_module_t *m, const _split_t *split, void *to, const void *from)
{
  for(size_t i = 0; i < G_N_ELEMENTS(split->fields) && split->fields[i]; i++)
  {
    void *field = m->so->get_p(to, split->fields[i]);
    if(field) memcpy(field, m->so->get_p(from, split->fields[i]), 4);
  }
}

// a module that two groups share, with only one of them pasted
static void _paste_split(_target_t *t, dt_iop_module_t *m, const _item_t *item, const _split_t *split)
{
  // what is off does nothing, whatever it is set to
  const void *own = m->enabled ? m->params : m->default_params;
  const void *other = item->enabled ? item->params : m->default_params;
  const gboolean is_part = (t->parts & split->part) != 0;
  void *params = _copy_of(is_part ? own : other, m->params_size);
  _take_fields(m, split, params, is_part ? other : own);
  const gboolean turns_on = !m->enabled && item->enabled && memcmp(params, m->default_params, m->params_size);
  if(m->enabled || turns_on)
    _store(t, m, TRUE, params, item->enabled && !is_part ? &item->blend : NULL, NULL);
  g_free(params);
}

static void _paste_white_balance(_target_t *t, dt_iop_module_t *m, const _item_t *item)
{
  const dt_image_t *img = &t->dev->image_storage;
  if(m->params_size != sizeof(_wb_t) || dt_image_monochrome_flags(img) & DT_IMAGE_MONOCHROME) return;
  _wb_t wb = *(const _wb_t *)item->params;
  const double *own = t->c->wb_mode == _WB_AS_SHOT ? t->dev->chroma.as_shot
                      : t->c->wb_mode == _WB_REFERENCE ? t->dev->chroma.wb.D65coeffs : NULL;
  if(own)
  {
    wb.preset = t->c->wb_mode;
    for(int i = 0; i < 4; i++) wb.coeffs[i] = own[i];
  }
  else if(item->enabled && t->c->raw && !t->same_camera)
  {
    // the multipliers are one sensor's: the same light, as this one sees it
    double xyz_to_cam[4][3], cam_to_xyz[3][4], coeffs[4];
    if(!t->c->wb_known || !dte_camera_matrices(img, xyz_to_cam, cam_to_xyz)) return;
    dte_wb_coefficients(&xyz_to_cam[0][0], t->c->temperature, t->c->tint, coeffs);
    for(int i = 0; i < 4; i++)
      wb.coeffs[i] = isfinite(coeffs[i]) ? coeffs[i] : ((const _wb_t *)m->default_params)->coeffs[i];
    // a preset's number counts in the list of the other camera
    wb.preset = _WB_USER;
  }
  _store(t, m, item->enabled, &wb, NULL, NULL);
}

// a module's instances in the order of their numbers, but the one of Whites and
// Blacks under film
static GPtrArray *_instances(const dt_develop_t *dev, const char *op)
{
  GPtrArray *found = g_ptr_array_new();
  int highest = 0;
  for(const GList *l = dev->iop; l; l = g_list_next(l))
    if(!strcmp(((dt_iop_module_t *)l->data)->op, op)) highest = MAX(highest, ((dt_iop_module_t *)l->data)->multi_priority);
  for(int i = 0; i <= highest; i++)
  {
    dt_iop_module_t *m = _instance(dev, op, i);
    if(m && !_is_levels(m->op, m->multi_name, m->multi_name_hand_edited)) g_ptr_array_add(found, m);
  }
  return found;
}

// where the copied one is: before the next module after it that is here too
static void _place(_target_t *t, dt_iop_module_t *m, const _item_t *item)
{
  GList *l = dt_ioppr_get_iop_order_link(t->c->order, item->op, item->multi_priority);
  for(l = l ? g_list_next(l) : NULL; l; l = g_list_next(l))
  {
    const dt_iop_order_entry_t *entry = l->data;
    dt_iop_module_t *next = strcmp(entry->operation, item->op) ? _instance(t->dev, entry->operation, entry->instance) : NULL;
    if(!next || next->iop_order == INT_MAX) continue;
    const int was = m->iop_order;
    // it goes by the order list, and its history item has to say so too
    if(dt_ioppr_move_iop_before(t->dev, m, next) && m->iop_order != was)
    {
      dt_dev_add_history_item_ext(t->dev, m, FALSE, TRUE);
      t->changed = TRUE;
    }
    return;
  }
}

static dt_iop_module_t *_add_instance(_target_t *t, const char *op)
{
  dt_iop_module_t *base = _instance(t->dev, op, -1);
  if(!base || base->flags() & IOP_FLAGS_ONE_INSTANCE) return NULL;
  dt_iop_module_t *m = dt_dev_module_duplicate_ext(t->dev, base, TRUE);
  if(m) dt_iop_reload_defaults(m);
  return m;
}

static void _paste_item(_target_t *t, dt_iop_module_t *m, const _item_t *item, const int index)
{
  const _split_t *split = _split_of(item->op);
  if(t->crosses && item->at_start)
  {
    // a raw starts with other settings than a JPEG
    const dt_iop_module_t *own = t->start && m ? _instance(t->start, item->op, m->multi_priority) : NULL;
    if(!own) return;
    _item_t as_started = *item;
    as_started.enabled = own->enabled;
    as_started.params = own->params;
    if(own->blend_params) as_started.blend = *own->blend_params;
    if(split && (t->parts & _parts_of(item->op)) != _parts_of(item->op))
      _paste_split(t, m, &as_started, split);
    else
      _store(t, m, own->enabled, own->params, &as_started.blend, NULL);
    return;
  }
  const gboolean is_new = !m;
  if(is_new && !item->enabled) return;
  if(is_new) m = _add_instance(t, item->op);
  if(!m || m->params_size != item->size) return;

  const unsigned both = split ? split->part | split->rest : 0;
  if(split && (t->parts & both) != both)
    _paste_split(t, m, item, split);
  else if(!strcmp(item->op, "ashift"))
  {
    // the lens it works out the perspective with is the photo's own
    void *params = _copy_of(item->params, item->size);
    const char *const own[] = { "f_length", "crop_factor" };
    for(size_t i = 0; i < G_N_ELEMENTS(own); i++)
      memcpy(m->so->get_p(params, own[i]), m->so->get_p(m->params, own[i]), sizeof(float));
    _store(t, m, item->enabled, params, &item->blend, NULL);
    g_free(params);
  }
  else
    _store(t, m, item->enabled, item->params, _is_masked(&item->blend) ? NULL : &item->blend, item);
  if(index > 0) _place(t, m, item);
}

// one of them renders the photo for display, or film does: never both, nor
// none for a raw (ViewTransforms.swift)
static void _paste_view_transform(_target_t *t, const gboolean had_film)
{
  const gboolean light = t->parts & DTE_PART_LIGHT, film = t->parts & DTE_PART_FILM;
  gboolean source_film = FALSE, source_mapper = FALSE;
  for(const GList *l = t->c->items; l; l = g_list_next(l))
  {
    const _item_t *item = l->data;
    if(!strcmp(item->op, _FILM)) source_film |= item->enabled;
    if(_in(item->op, _mappers, G_N_ELEMENTS(_mappers))) source_mapper |= item->enabled;
  }
  const gboolean has_film = film ? source_film : had_film;
  // the switches go along where film is, or is not, for both
  const gboolean switches = light && !t->crosses && has_film == source_film;
  for(const GList *l = t->c->items; l; l = g_list_next(l))
  {
    const _item_t *item = l->data;
    if(!_in(item->op, _mappers, G_N_ELEMENTS(_mappers)) || item->multi_priority) continue;
    dt_iop_module_t *m = _instance(t->dev, item->op, 0);
    if(!m || m->params_size != item->size || item->drawn) continue;
    if(light && !t->crosses)
      _store(t, m, switches ? item->enabled : m->enabled, item->params, _is_masked(&item->blend) ? NULL : &item->blend, NULL);
    // with both on there, film has no data to render with
    if(film && source_film && !source_mapper && m->enabled) _switch(t, m, FALSE);
  }
  if(!film || !had_film || source_film) return;
  gboolean has_mapper = FALSE;
  for(size_t i = 0; i < G_N_ELEMENTS(_mappers); i++)
  {
    const dt_iop_module_t *m = _instance(t->dev, _mappers[i], 0);
    has_mapper |= m && m->enabled;
  }
  if(has_mapper) return;
  // film went, and nothing took its place: what the photo had before it, or
  // what the other one has
  dt_iop_module_t *back = NULL;
  for(const GList *l = t->dev->history; l; l = g_list_next(l))
  {
    const dt_dev_history_item_t *h = l->data;
    if(h->enabled && !h->multi_priority && _in(h->op_name, _mappers, G_N_ELEMENTS(_mappers))) back = h->module;
  }
  for(const GList *l = t->c->items; l && !back && !t->crosses; l = g_list_next(l))
  {
    const _item_t *item = l->data;
    if(item->enabled && !item->multi_priority && _in(item->op, _mappers, G_N_ELEMENTS(_mappers)))
      back = _instance(t->dev, item->op, 0);
  }
  if(!back && dt_image_is_raw(&t->dev->image_storage)) back = _instance(t->dev, "sigmoid", 0);
  if(back) _switch(t, back, TRUE);
}

// Whites and Blacks with film on, a tone curve of their own after it
static void _paste_film_levels(_target_t *t)
{
  const dt_iop_module_t *film = _instance(t->dev, _FILM, -1);
  const gboolean has_film = film && film->enabled;
  dt_iop_module_t *own = NULL;
  for(const GList *l = t->dev->iop; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    if(_is_levels(m->op, m->multi_name, m->multi_name_hand_edited)) own = m;
  }
  const _item_t *copied = NULL;
  gboolean source_film = FALSE;
  for(const GList *l = t->c->items; l; l = g_list_next(l))
  {
    const _item_t *item = l->data;
    if(_is_levels(item->op, item->name, item->named)) copied = item;
    if(!strcmp(item->op, _FILM)) source_film |= item->enabled;
  }
  if(own && !has_film)
    _switch(t, own, FALSE);
  else if(t->parts & DTE_PART_LIGHT && has_film && source_film)
  {
    if(copied && copied->enabled && !copied->drawn)
    {
      const gboolean is_new = !own;
      if(is_new) own = _add_instance(t, copied->op);
      if(!own) return;
      _store(t, own, TRUE, copied->params, &copied->blend, copied);
      if(is_new) _place(t, own, copied);
    }
    else if(own && !(copied && copied->drawn))
      _switch(t, own, FALSE);
  }
}

gboolean dte_paste_into(dt_develop_t *dev, const dt_develop_t *start, const dte_copied *c, const unsigned parts)
{
  _target_t t = { .dev = dev, .start = start, .c = c, .parts = parts };
  const dt_image_t *img = &dev->image_storage;
  t.crosses = c->raw != dt_image_is_raw(img);
  t.same_camera = c->camera[0] && !strcmp(c->camera, img->camera_makermodel);
  const dt_iop_module_t *film = _instance(dev, _FILM, -1);
  const gboolean had_film = film && film->enabled;

  GHashTable *seen = g_hash_table_new(g_str_hash, g_str_equal);
  for(const GList *l = c->items; l; l = g_list_next(l))
  {
    const char *op = ((const _item_t *)l->data)->op;
    if(!(_parts_of(op) & parts) || _in(op, _mappers, G_N_ELEMENTS(_mappers)) || _is_drawn(op)
       || !g_hash_table_add(seen, (gpointer)op))
      continue;
    dt_iop_module_t *first = _instance(dev, op, -1);
    // a module this kind of photo has no use for
    if(!first || (first->hide_enable_button && !first->default_enabled)) continue;
    // for one sensor's pattern; and a raw's repairs are for raws
    if(!strcmp(op, "demosaic") && !t.same_camera) continue;
    if(t.crosses && _IN(op, "temperature", "demosaic", "highlights", "hotpixels", "cacorrect", "rawdenoise")) continue;
    GPtrArray *own = _instances(dev, op);
    guint index = 0;
    for(int n = 0; n < 128; n++)
    {
      const _item_t *item = NULL;
      for(const GList *i = c->items; i && !item; i = g_list_next(i))
      {
        const _item_t *one = i->data;
        if(!strcmp(one->op, op) && one->multi_priority == n && !_is_levels(one->op, one->name, one->named)) item = one;
      }
      if(!item) continue;
      dt_iop_module_t *m = index < own->len ? g_ptr_array_index(own, index) : NULL;
      if(!item->drawn && item->applies)
      {
        if(!strcmp(op, "temperature"))
          _paste_white_balance(&t, m, item);
        else
          _paste_item(&t, m, item, index);
      }
      index++;
    }
    // the photo's further ones do nothing the other photo has
    const _split_t *split = _split_of(op);
    if(!split || (parts & _parts_of(op)) == _parts_of(op))
      for(; index < own->len; index++) _switch(&t, g_ptr_array_index(own, index), FALSE);
    g_ptr_array_free(own, TRUE);
  }
  g_hash_table_destroy(seen);

  if(parts & (DTE_PART_LIGHT | DTE_PART_FILM))
  {
    _paste_view_transform(&t, had_film);
    _paste_film_levels(&t);
  }
  if(t.changed)
  {
    dt_ioppr_resync_modules_order(dev);
    dt_ioppr_resync_iop_list(dev);
  }
  return t.changed;
}

dt_develop_t *dte_start_for_paste(const dte_copied *c, const dt_imgid_t imgid)
{
  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  const gboolean crosses = img && c->raw != dt_image_is_raw(img);
  if(img) dt_image_cache_read_release(img);
  return crosses ? _load(imgid, TRUE) : NULL;
}

// MARK: the library

// what an edit is there, but for the photo's own row
static const char *const _tables[] = { "history", "masks_history", "module_order", "history_hash" };

static gboolean _run(const char *format, ...) G_GNUC_PRINTF(1, 2);
static gboolean _run(const char *format, ...)
{
  va_list args;
  va_start(args, format);
  gchar *sql = g_strdup_vprintf(format, args);
  va_end(args);
  const gboolean done = sqlite3_exec(dt_database_get(darktable.db), sql, NULL, NULL, NULL) == SQLITE_OK;
  if(!done) dt_print(DT_DEBUG_ALWAYS, "[dtengine] %s: %s", sqlite3_errmsg(dt_database_get(darktable.db)), sql);
  g_free(sql);
  return done;
}

static gboolean _has_presets(const dt_imgid_t imgid)
{
  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  const gboolean has = img && (img->flags & DT_IMAGE_AUTO_PRESETS_APPLIED) != 0;
  if(img) dt_image_cache_read_release(img);
  return has;
}

// whether darktable gave the photo its presets, and is not to do it again
static void _set_presets(const dt_imgid_t imgid, const gboolean has)
{
  if(_has_presets(imgid) == has) return;
  // a decoding under way would write the flags back as they were
  dt_mipmap_buffer_t raw;
  const gboolean decodes = dte_has_decoded(imgid);
  if(decodes) dte_hold_decoded(imgid, &raw);
  dt_image_t *img = dt_image_cache_get(imgid, 'w');
  if(img)
  {
    img->flags = has ? img->flags | DT_IMAGE_AUTO_PRESETS_APPLIED : img->flags & ~DT_IMAGE_AUTO_PRESETS_APPLIED;
    dt_image_cache_write_release(img, DT_IMAGE_CACHE_RELAXED);
  }
  if(decodes) dte_release_decoded(&raw);
}

// a kept edit's rows are those of a photo with its number below zero, in the
// in-memory database
int dte_keep_edit(const dt_imgid_t imgid)
{
  static int last = 0;
  const int kept = last + 1;
  int end = 0;
  dt_image_get_history_end(imgid, &end);
  gboolean ok = _run("CREATE TABLE IF NOT EXISTS memory.edit_kept"
                     " (kept INTEGER PRIMARY KEY, history_end INTEGER, presets INTEGER);"
                     "INSERT INTO memory.edit_kept VALUES (%d, %d, %d)", kept, end, _has_presets(imgid));
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("CREATE TABLE IF NOT EXISTS memory.edit_%s AS SELECT * FROM main.%s WHERE 0;"
              "CREATE INDEX IF NOT EXISTS memory.edit_%s_photo ON edit_%s (imgid);"
              "INSERT INTO memory.edit_%s SELECT * FROM main.%s WHERE imgid = %d;"
              "UPDATE memory.edit_%s SET imgid = %d WHERE imgid = %d",
              _tables[i], _tables[i], _tables[i], _tables[i], _tables[i], _tables[i], imgid, _tables[i], -kept, imgid);
  if(!ok) return 0;
  return last = kept;
}

static void _forget(const int kept)
{
  _run("DELETE FROM memory.edit_kept WHERE kept = %d", kept);
  for(size_t i = 0; i < G_N_ELEMENTS(_tables); i++) _run("DELETE FROM memory.edit_%s WHERE imgid = %d", _tables[i], -kept);
}

void dte_forget_edit(const int kept)
{
  if(!kept || !darktable.db) return;
  g_mutex_lock(&dte_library_write_lock);
  _forget(kept);
  g_mutex_unlock(&dte_library_write_lock);
}

typedef struct _swap_t
{
  int kept, now;
} _swap_t;

static gboolean _write_kept(const dt_imgid_t imgid, gconstpointer data)
{
  _swap_t *swap = (_swap_t *)data;
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT history_end, presets FROM memory.edit_kept WHERE kept = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, swap->kept);
  gboolean ok = sqlite3_step(stmt) == SQLITE_ROW;
  const int end = ok ? sqlite3_column_int(stmt, 0) : 0;
  const gboolean presets = ok && sqlite3_column_int(stmt, 1);
  sqlite3_finalize(stmt);
  if(!ok || !(swap->now = dte_keep_edit(imgid))) return FALSE;
  for(size_t i = 0; ok && i < G_N_ELEMENTS(_tables); i++)
    ok = _run("DELETE FROM main.%s WHERE imgid = %d;"
              "UPDATE memory.edit_%s SET imgid = %d WHERE imgid = %d;"
              "INSERT INTO main.%s SELECT * FROM memory.edit_%s WHERE imgid = %d;"
              "UPDATE memory.edit_%s SET imgid = %d WHERE imgid = %d",
              _tables[i], imgid, _tables[i], imgid, -swap->kept, _tables[i], _tables[i], imgid, _tables[i], -swap->kept, imgid);
  if(!ok || !_run("UPDATE main.images SET history_end = %d WHERE id = %d", end, imgid)) return FALSE;
  // with the rest, as the sidecar has it from there
  _set_presets(imgid, presets);
  return TRUE;
}

// with the write lock held
static int _write(const dt_imgid_t imgid, const dte_write write, gconstpointer data)
{
  const gboolean presets = _has_presets(imgid);
  const int failed = dte_image_write(imgid, write, data);
  if(failed == 1)
  {
    // the library is as it was: the image cache too
    _set_presets(imgid, presets);
    return DTE_PASTE_NOT_SAVED;
  }
  dte_set_final_size(imgid, 0, 0);
  return failed ? DTE_PASTE_NO_SIDECAR : DTE_PASTE_DONE;
}

int dte_swap_kept_edit(const dt_imgid_t imgid, int *kept)
{
  _swap_t swap = { .kept = *kept };
  const int result = _write(imgid, _write_kept, &swap);
  if(result == DTE_PASTE_NOT_SAVED) return result;
  _forget(*kept);
  *kept = swap.now;
  return result;
}

int dte_photo_put_back_edit(const int image, int *kept)
{
  if(!darktable.db || !dte_begin_use(image)) return DTE_PASTE_GONE;
  g_mutex_lock(&dte_library_write_lock);
  const int result = dte_is_open(image) ? DTE_PASTE_IN_USE : dte_swap_kept_edit(image, kept);
  g_mutex_unlock(&dte_library_write_lock);
  dte_end_use(image);
  return result;
}

typedef struct _pasted_t
{
  dt_develop_t *dev;
  int kept;
} _pasted_t;

static gboolean _write_pasted(const dt_imgid_t imgid, gconstpointer data)
{
  _pasted_t *p = (_pasted_t *)data;
  if(!(p->kept = dte_keep_edit(imgid))) return FALSE;
  dt_dev_write_history_ext(p->dev, imgid);
  if(!dte_library_holds(imgid, p->dev)) return FALSE;
  // they are in the history that was read
  _set_presets(imgid, TRUE);
  return TRUE;
}

int dte_photo_paste(const int image, const dte_copied *c, const unsigned parts, int *kept)
{
  *kept = 0;
  if(!darktable.db || !c->gathered || !dte_begin_use(image)) return DTE_PASTE_GONE;
  const gboolean had = dte_has_decoded(image);
  g_mutex_lock(&dte_library_write_lock);
  const gboolean is_open = dte_is_open(image);
  gchar *before = dte_edit_name(image);
  g_mutex_unlock(&dte_library_write_lock);
  int result = is_open ? DTE_PASTE_IN_USE : DTE_PASTE_UNREADABLE;
  dt_develop_t *dev = is_open ? NULL : _load(image, FALSE);
  if(dev)
  {
    dt_develop_t *start = dte_start_for_paste(c, image);
    dt_pthread_mutex_lock(&dev->history_mutex);
    const gboolean changed = dte_paste_into(dev, start, c, parts);
    dt_pthread_mutex_unlock(&dev->history_mutex);
    dte_free_develop(start);
    result = DTE_PASTE_UNCHANGED;
    if(changed)
    {
      g_mutex_lock(&dte_library_write_lock);
      gchar *now = dte_edit_name(image);
      if(dte_is_open(image) || g_strcmp0(before, now))
        result = DTE_PASTE_IN_USE;
      else
      {
        _pasted_t pasted = { .dev = dev };
        result = _write(image, _write_pasted, &pasted);
        if(result != DTE_PASTE_NOT_SAVED) *kept = pasted.kept;
      }
      g_free(now);
      g_mutex_unlock(&dte_library_write_lock);
    }
  }
  dte_free_develop(dev);
  if(!had) dte_drop_decoded(image);
  g_free(before);
  dte_end_use(image);
  return result;
}
