/*
    what is known of an image beside its edit, for the frontend's Info
    pane: how it was taken, its text fields and its tags. the fields are
    darktable's own (data.meta_data), and tags go through common/tags.h, so
    that they are where darktable and the library's filters look for them
*/

#include "dte_library.h"

#include "common/database.h"
#include "common/datetime.h"
#include "common/debug.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/metadata.h"
#include "common/tags.h"

#include <json-glib/json-glib.h>
#include <math.h>
#include <string.h>

#define _OWN_TAGS "darktable|"
// what darktable reads back of a tag in a sidecar: exif.cc
// _exif_import_tags() has a buffer of 1024
#define _TAG_BYTES 1000

static void _add_string(JsonBuilder *b, const char *name, const char *value)
{
  if(!value) return;
  gchar *valid = g_strstrip(g_utf8_make_valid(value, -1));
  if(valid[0])
  {
    json_builder_set_member_name(b, name);
    json_builder_add_string_value(b, valid);
  }
  g_free(valid);
}

// JSON has no NaN and no infinity
static void _add_number(JsonBuilder *b, const char *name, const double value)
{
  if(!isfinite(value)) return;
  json_builder_set_member_name(b, name);
  json_builder_add_double_value(b, value);
}

static void _add_positive(JsonBuilder *b, const char *name, const double value)
{
  if(value > 0.0) _add_number(b, name, value);
}

static void _add_time(JsonBuilder *b, const char *name, const GTimeSpan since_origin)
{
  if(!since_origin) return;
  GDateTime *t = g_date_time_add(darktable.origin_gdt, since_origin);
  if(!t) return;
  _add_number(b, name, g_date_time_to_unix(t));
  g_date_time_unref(t);
}

static char *_json(JsonBuilder *b)
{
  JsonNode *root = json_builder_get_root(b);
  char *json = json_to_string(root, FALSE);
  json_node_unref(root);
  g_object_unref(b);
  return json;
}

char *dte_session_metadata_json(dte_session *s)
{
  if(!s) return NULL;
  const dt_imgid_t imgid = dte_session_image_id(s);
  JsonBuilder *b = json_builder_new();
  json_builder_begin_object(b);

  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  if(img)
  {
    _add_string(b, "maker", img->camera_maker);
    // as darktable's image information names the camera
    _add_string(b, "camera", img->camera_alias[0] ? img->camera_alias : img->camera_model);
    _add_string(b, "lens", img->exif_lens);
    // the raw's own size until rawprepare, which crops its borders, has run
    const gboolean prepared = img->p_width > 0 && img->p_height > 0;
    const int width = prepared ? img->p_width : img->width, height = prepared ? img->p_height : img->height;
    const gboolean upright = img->orientation != ORIENTATION_NULL && (img->orientation & ORIENTATION_SWAP_XY);
    _add_positive(b, "width", upright ? height : width);
    _add_positive(b, "height", upright ? width : height);
    _add_positive(b, "iso", img->exif_iso);
    _add_positive(b, "focalLength", img->exif_focal_length);
    _add_positive(b, "aperture", img->exif_aperture);
    _add_positive(b, "shutter", img->exif_exposure);
    if(img->exif_exposure_bias != DT_EXIF_TAG_UNINITIALIZED) _add_number(b, "bias", img->exif_exposure_bias);
    _add_string(b, "program", img->exif_exposure_program);
    _add_string(b, "metering", img->exif_metering_mode);
    _add_string(b, "flash", img->exif_flash);
    _add_string(b, "whiteBalance", img->exif_whitebalance);
    // 0xFFFFFFFF stands for infinity (libs/metadata_view.c)
    if(img->exif_focus_distance >= (float)0xFFFFFF00)
    {
      json_builder_set_member_name(b, "focusedAtInfinity");
      json_builder_add_boolean_value(b, TRUE);
    }
    else
      _add_positive(b, "focusDistance", img->exif_focus_distance);
    _add_positive(b, "cropFactor", img->exif_crop);
    _add_positive(b, "highlightPreservation", img->exif_highlight_preservation);
    char captured[DT_DATETIME_LENGTH] = { 0 };
    if(dt_datetime_img_to_exif(captured, sizeof(captured), img)) _add_string(b, "captured", captured);
    _add_time(b, "imported", img->import_timestamp);
    _add_time(b, "exported", img->export_timestamp);
    if(isfinite(img->geoloc.latitude) && isfinite(img->geoloc.longitude))
    {
      _add_number(b, "latitude", img->geoloc.latitude);
      _add_number(b, "longitude", img->geoloc.longitude);
      _add_number(b, "altitude", img->geoloc.elevation);
    }
    dt_image_cache_read_release(img);
  }

  // not in the middle of a write
  g_mutex_lock(&dte_library_write_lock);
  json_builder_set_member_name(b, "texts");
  json_builder_begin_array(b);
  dt_pthread_mutex_lock(&darktable.metadata_threadsafe);
  for(const GList *l = dt_metadata_get_list(); l; l = g_list_next(l))
  {
    const dt_metadata_t *field = l->data;
    if(field->internal) continue;
    GList *values = dt_metadata_get(imgid, field->tagname, NULL);
    if(values && ((const char *)values->data)[0])
    {
      json_builder_begin_object(b);
      _add_string(b, "key", field->tagname);
      _add_string(b, "name", field->name);
      _add_string(b, "value", values->data);
      json_builder_end_object(b);
    }
    g_list_free_full(values, g_free);
  }
  dt_pthread_mutex_unlock(&darktable.metadata_threadsafe);
  json_builder_end_array(b);

  json_builder_set_member_name(b, "tags");
  json_builder_begin_array(b);
  // its own by name: a tag that came with a sidecar is not on darktable's
  // list of them (memory.darktable_tags) before the next start
  GList *tags = NULL;
  dt_tag_get_attached(imgid, &tags, FALSE);
  for(const GList *l = tags; l; l = g_list_next(l))
  {
    const char *name = ((const dt_tag_t *)l->data)->tag;
    if(name && !g_str_has_prefix(name, _OWN_TAGS)) json_builder_add_string_value(b, name);
  }
  dt_tag_free_result(&tags);
  json_builder_end_array(b);
  g_mutex_unlock(&dte_library_write_lock);

  json_builder_end_object(b);
  return _json(b);
}

// the text as XML and darktable keep it: line ends as \n, no characters
// XML 1.0 forbids, which would leave a sidecar no one can read, and no
// space around it
static gchar *_clean(const char *text)
{
  gchar *valid = g_utf8_make_valid(text ? text : "", -1);
  GString *out = g_string_new(NULL);
  for(const char *p = valid; *p; p = g_utf8_next_char(p))
  {
    const gunichar c = g_utf8_get_char(p);
    if(c == '\r')
    {
      if(p[1] != '\n') g_string_append_c(out, '\n');
    }
    else if(c == '\n' || c == '\t' || (c >= 0x20 && c != 0x7f && c != 0xfffe && c != 0xffff))
      g_string_append_unichar(out, c);
  }
  g_free(valid);
  return g_strstrip(g_string_free(out, FALSE));
}

typedef struct _text_t
{
  const char *key;
  const char *value;
} _text_t;

static gboolean _write_text(const dt_imgid_t imgid, gconstpointer data)
{
  const _text_t *text = data;
  dt_pthread_mutex_lock(&darktable.metadata_threadsafe);
  dt_metadata_set(imgid, text->key, text->value, FALSE);
  // darktable's writers do not say whether they could write
  GList *now = dt_metadata_get(imgid, text->key, NULL);
  dt_pthread_mutex_unlock(&darktable.metadata_threadsafe);
  const gboolean holds = !g_strcmp0(now ? now->data : "", text->value);
  g_list_free_full(now, g_free);
  return holds;
}

int dte_session_set_text_field(dte_session *s, const char *key, const char *value)
{
  dt_pthread_mutex_lock(&darktable.metadata_threadsafe);
  const dt_metadata_t *field = key ? dt_metadata_get_metadata_by_tagname(key) : NULL;
  const gboolean known = field && !field->internal;
  dt_pthread_mutex_unlock(&darktable.metadata_threadsafe);
  if(!s || !known) return -1;
  gchar *clean = _clean(value);
  const _text_t text = { key, clean };
  const int failed = dte_session_write(s, _write_text, &text);
  g_free(clean);
  return failed;
}

typedef struct _tag_t
{
  const char *name;
  gboolean attached;
} _tag_t;

static gboolean _write_tag(const dt_imgid_t imgid, gconstpointer data)
{
  const _tag_t *tag = data;
  guint id = 0;
  if(tag->attached)
  {
    if(!dt_tag_new(tag->name, &id) || !id) return FALSE;
    dt_tag_attach(id, imgid, FALSE, FALSE);
  }
  else
  {
    if(!dt_tag_exists(tag->name, &id)) return TRUE;
    dt_tag_detach(id, imgid, FALSE, FALSE);
  }
  return dt_is_tag_attached(id, imgid) == tag->attached;
}

int dte_session_set_tag(dte_session *s, const char *name, const int attached)
{
  if(!s || !name) return -1;
  // one that is there already may be taken off whatever its name
  gchar *clean = attached ? _clean(name) : g_strdup(name);
  // a sidecar's tags are split at commas as they are read back
  const gboolean keeps = clean[0] && strlen(clean) <= _TAG_BYTES && !strpbrk(clean, ",\n\t");
  int failed = -1;
  if(!g_str_has_prefix(clean, _OWN_TAGS) && (keeps || !attached))
  {
    const _tag_t tag = { clean, attached != 0 };
    failed = dte_session_write(s, _write_tag, &tag);
  }
  g_free(clean);
  return failed;
}

char *dte_tags_json(void)
{
  if(!darktable.db) return NULL;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  g_mutex_lock(&dte_library_write_lock);
  sqlite3_stmt *stmt;
  // clang-format off
  DT_DEBUG_SQLITE3_PREPARE_V2
    (dt_database_get(darktable.db),
     "SELECT t.name"
     " FROM data.tags AS t JOIN main.tagged_images AS i ON i.tagid = t.id"
     " WHERE SUBSTR(t.name, 1, LENGTH(?1)) != ?1"
     " GROUP BY t.id"
     " ORDER BY COUNT(*) DESC, t.name", -1, &stmt, NULL);
  // clang-format on
  DT_DEBUG_SQLITE3_BIND_TEXT(stmt, 1, _OWN_TAGS, -1, SQLITE_STATIC);
  while(sqlite3_step(stmt) == SQLITE_ROW)
    json_builder_add_string_value(b, (const char *)sqlite3_column_text(stmt, 0));
  sqlite3_finalize(stmt);
  g_mutex_unlock(&dte_library_write_lock);
  json_builder_end_array(b);
  return _json(b);
}
