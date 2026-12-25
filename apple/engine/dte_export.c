/*
    export, as darktable's export module runs it: the settings its GUI
    keeps in darktablerc become the format's params (control_jobs.c,
    dt_control_export and _control_export_job_run), the disk storage names
    the files (imageio/storage/disk.c, store) and dt_imageio_export()
    renders each image from its saved history. darktable-cli does the same.
    the disk storage's store() is restated rather than called: it neither
    reports the files it wrote nor names them without writing, and the
    frontend shows both
*/

#include "dtengine.h"
#include "dte_library.h"

#include "common/colorspaces.h"
#include "common/darktable.h"
#include "common/debug.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/mipmap_cache.h"
#include "common/utility.h"
#include "common/variables.h"
#include "control/conf.h"
#include "imageio/imageio_common.h"
#include "imageio/imageio_module.h"

#include <errno.h>
#include <glib/gstdio.h>
#include <json-glib/json-glib.h>
#include <stdio.h>
#include <string.h>
#include <sys/mount.h>
#include <unistd.h>

// disk.c, dt_disk_onconflict_actions_t
enum
{
  _CONFLICT_UNIQUE = 0,
  _CONFLICT_OVERWRITE = 1,
  _CONFLICT_SKIP = 3,
};

// a format the frontend offers, and the darktablerc keys its get_params()
// reads (data/darktableconfig.xml.in has their ranges and defaults)
typedef struct _format_t
{
  const char *name, *label;
  const char *quality_key;
  int quality_min, quality_max, quality_default;
  const char *depth_key;
  // bits per channel, 0 ends; the float ones as negative
  int depths[6];
  int depth_default;
  // a key that picks lossy compression, and its value: quality means
  // nothing in these formats' lossless modes
  const char *lossy_key;
  int lossy;
} _format_t;

static const _format_t _formats[] = {
  { "jpeg", "JPEG", "plugins/imageio/format/jpeg/quality", 5, 100, 95,
    NULL, { 8 }, 8, NULL, 0 },
  { "heif", "HEIF", "plugins/imageio/format/heif/quality", 0, 100, 50,
    "plugins/imageio/format/heif/bitdepth", { 8, 10, 12 }, 8,
    "plugins/imageio/format/heif/compression_type", 1 },
  { "avif", "AVIF", "plugins/imageio/format/avif/quality", 0, 100, 90,
    "plugins/imageio/format/avif/bpp", { 8, 10, 12 }, 8,
    "plugins/imageio/format/avif/compression_type", 1 },
  { "jpegxl", "JPEG XL", "plugins/imageio/format/jxl/quality", 4, 100, 95,
    "plugins/imageio/format/jxl/bpp", { 8, 10, 12, 16 }, 8, NULL, 0 },
  { "webp", "WebP", "plugins/imageio/format/webp/quality", 0, 100, 95,
    NULL, { 8 }, 8, "plugins/imageio/format/webp/comp_type", 0 },
  { "png", "PNG", NULL, 0, 0, 0,
    "plugins/imageio/format/png/bpp", { 8, 16 }, 8, NULL, 0 },
  // tiff.c: 32 bits are floats
  { "tiff", "TIFF", NULL, 0, 0, 0,
    "plugins/imageio/format/tiff/bpp", { 8, 16, -32 }, 8, NULL, 0 },
  // exr.cc get_params: bpp >> 4 is the pixel type, half or float
  { "exr", "OpenEXR", NULL, 0, 0, 0,
    "plugins/imageio/format/exr/bpp", { -16, -32 }, -32, NULL, 0 },
};

static const _format_t *_format(const char *name)
{
  for(size_t i = 0; i < G_N_ELEMENTS(_formats); i++)
    if(!g_strcmp0(_formats[i].name, name)) return &_formats[i];
  return NULL;
}

static gboolean _has_depth(const _format_t *f, const int bits)
{
  for(int i = 0; i < G_N_ELEMENTS(f->depths) && f->depths[i]; i++)
    if(abs(f->depths[i]) == bits) return TRUE;
  return FALSE;
}

char *dte_export_formats_json(void)
{
  if(!darktable.imageio) return NULL;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(size_t i = 0; i < G_N_ELEMENTS(_formats); i++)
  {
    const _format_t *f = &_formats[i];
    // only those this build has: their plugins are optional
    dt_imageio_module_format_t *module = dt_imageio_get_format_by_name(f->name);
    if(!module) continue;
    json_builder_begin_object(b);
    dte_json_string(b, "name", f->name);
    dte_json_string(b, "label", f->label);
    dt_imageio_module_data_t *data = module->get_params(module);
    dte_json_string(b, "extension", data ? module->extension(data) : f->name);
    if(data) module->free_params(module, data);
    if(f->quality_key)
    {
      json_builder_set_member_name(b, "quality");
      json_builder_begin_object(b);
      dte_json_int(b, "min", f->quality_min);
      dte_json_int(b, "max", f->quality_max);
      dte_json_int(b, "default", f->quality_default);
      json_builder_end_object(b);
    }
    json_builder_set_member_name(b, "depths");
    json_builder_begin_array(b);
    for(int d = 0; d < G_N_ELEMENTS(f->depths) && f->depths[d]; d++)
    {
      json_builder_begin_object(b);
      dte_json_int(b, "bits", abs(f->depths[d]));
      dte_json_bool(b, "float", f->depths[d] < 0);
      json_builder_end_object(b);
    }
    json_builder_end_array(b);
    dte_json_int(b, "depth", abs(f->depth_default));
    json_builder_end_object(b);
  }
  json_builder_end_array(b);
  return dte_json_finish(b);
}

typedef struct _settings_t
{
  const _format_t *format;
  int quality, depth;
  int max_size;
  double scale;
  gboolean upscale;
  dt_colorspaces_color_profile_type_t profile_type;
  gchar *profile_filename;
  gboolean metadata, location;
  gchar *folder;
  // folder/template
  gchar *pattern;
  int on_conflict;
} _settings_t;

static void _settings_clear(_settings_t *s)
{
  g_free(s->profile_filename);
  g_free(s->folder);
  g_free(s->pattern);
  memset(s, 0, sizeof(*s));
}

static gboolean _parse(const char *json, _settings_t *s)
{
  memset(s, 0, sizeof(*s));
  if(!json) return FALSE;
  JsonParser *parser = json_parser_new();
  if(!json_parser_load_from_data(parser, json, -1, NULL)
     || !JSON_NODE_HOLDS_OBJECT(json_parser_get_root(parser)))
  {
    g_object_unref(parser);
    return FALSE;
  }
  JsonObject *o = json_node_get_object(json_parser_get_root(parser));

  s->format = _format(json_object_get_string_member_with_default(o, "format", "jpeg"));
  const char *folder = json_object_get_string_member_with_default(o, "folder", "");
  const char *template = json_object_get_string_member_with_default(o, "template", "$(FILE_NAME)");
  if(!s->format || !folder[0] || !template[0])
  {
    g_object_unref(parser);
    return FALSE;
  }
  s->quality = json_object_get_int_member_with_default(o, "quality",
                                                       s->format->quality_default);
  if(s->format->quality_key)
    s->quality = CLAMP(s->quality, s->format->quality_min, s->format->quality_max);
  s->depth = json_object_get_int_member_with_default(o, "depth", abs(s->format->depth_default));
  if(!_has_depth(s->format, s->depth)) s->depth = abs(s->format->depth_default);
  s->max_size = MAX(0, json_object_get_int_member_with_default(o, "max_size", 0));
  s->scale = MAX(0.0, json_object_get_double_member_with_default(o, "scale", 0.0));
  s->upscale = json_object_get_boolean_member_with_default(o, "upscale", FALSE);
  s->profile_type = json_object_get_int_member_with_default(o, "profile_type", DT_COLORSPACE_NONE);
  s->profile_filename = g_strdup(json_object_get_string_member_with_default(o, "profile_filename", ""));
  s->metadata = json_object_get_boolean_member_with_default(o, "metadata", TRUE);
  s->location = json_object_get_boolean_member_with_default(o, "location", TRUE);
  s->folder = g_strdup(folder);
  s->pattern = g_build_filename(folder, template, NULL);
  const char *conflict = json_object_get_string_member_with_default(o, "on_conflict", "unique");
  s->on_conflict = !g_strcmp0(conflict, "overwrite") ? _CONFLICT_OVERWRITE
                 : !g_strcmp0(conflict, "skip") ? _CONFLICT_SKIP
                 : _CONFLICT_UNIQUE;
  g_object_unref(parser);
  return TRUE;
}

// the format's params as its GUI would leave them: get_params() reads
// darktablerc, which the GUI writes (darktable-cli also goes through it,
// main.c: "set the bpp without going through the config"). an export and the
// sheet's names for other settings may ask at once, on two threads
static dt_imageio_module_data_t *_format_params(const _settings_t *s,
                                                dt_imageio_module_format_t *module)
{
  static GMutex lock;
  const _format_t *f = s->format;
  g_mutex_lock(&lock);
  if(f->quality_key) dt_conf_set_int(f->quality_key, s->quality);
  if(f->lossy_key) dt_conf_set_int(f->lossy_key, f->lossy);
  if(f->depth_key) dt_conf_set_int(f->depth_key, s->depth);
  dt_imageio_module_data_t *data = module->get_params(module);
  g_mutex_unlock(&lock);
  return data;
}

// the image's id, by that or by its path, for use: dte_end_use() follows
static dt_imgid_t _image(const char *path)
{
  if(path && g_ascii_isdigit(path[0]))
  {
    const dt_imgid_t imgid = atoi(path);
    return dte_begin_use(imgid) ? imgid : NO_IMGID;
  }
  // one the library does not have is added to it as it is. nothing is written
  // beside it
  int added = NO_IMGID, folder = 0;
  dte_library_add(path, &added, &folder);
  return dte_begin_use(added) ? added : NO_IMGID;
}

// the file an image is, to be named to the user. release with g_free()
static gchar *_source(const char *path)
{
  if(!g_ascii_isdigit(path[0])) return g_strdup(path);
  char full[PATH_MAX] = { 0 };
  dt_image_full_path(atoi(path), full, sizeof(full), NULL);
  return g_strdup(full[0] ? full : path);
}

// one file, whatever ways lead to it
static gboolean _is_same_file(const char *a, const char *b)
{
  GStatBuf one, other;
  return !g_stat(a, &one) && !g_stat(b, &other) && one.st_dev == other.st_dev && one.st_ino == other.st_ino;
}

// the files an export has written or, for the sheet, would have: by name, as
// most disks tell names apart, and by the file, which has other ways to it
static gchar *_key_of_name(const char *filename)
{
  gchar *folded = g_utf8_casefold(filename, -1), *key = g_utf8_normalize(folded, -1, G_NORMALIZE_ALL);
  g_free(folded);
  return key ? key : g_strdup(filename);
}

static gchar *_key_of_file(const char *filename)
{
  GStatBuf there;
  return g_stat(filename, &there) ? NULL : g_strdup_printf("%d:%llu", there.st_dev, (unsigned long long)there.st_ino);
}

static void _take(GHashTable *taken, const char *filename)
{
  g_hash_table_add(taken, _key_of_name(filename));
  gchar *file = _key_of_file(filename);
  if(file) g_hash_table_add(taken, file);
}

static gboolean _is_taken(GHashTable *taken, const char *filename)
{
  gchar *name = _key_of_name(filename), *file = _key_of_file(filename);
  const gboolean is = g_hash_table_contains(taken, name) || (file && g_hash_table_contains(taken, file));
  g_free(name);
  g_free(file);
  return is;
}

// a file that is not to be replaced, whatever was asked for: a photo of the
// library, or one the export has yet to read. sidecars need no look: a name
// ends with the format's extension, and none is a sidecar's
static gboolean _is_photo(const char *filename, const char *const *paths, const int count)
{
  if(!g_file_test(filename, G_FILE_TEST_EXISTS)) return FALSE;
  if(dt_is_valid_imgid(dte_photo_at(filename))) return TRUE;
  for(int i = 0; i < count; i++)
    if(!g_ascii_isdigit(paths[i][0]) && _is_same_file(filename, paths[i])) return TRUE;
  return FALSE;
}

// the files an image goes to, as disk.c store() names them: the pattern
// expanded, the extension added, and the conflict policy applied. NULL
// with *error set when it cannot be; an empty list when skipped. unlike
// there, overwriting never means the photo itself, which is kept: the
// export gets the name with a number that a second one gets too. nor does it
// mean a file of the same export, as two photos of one name in two folders
// would have, or another photo
static GList *_names(const _settings_t *s, dt_variables_params_t *vp, const dt_imgid_t imgid,
                     const char *extension, const int max_width, const int max_height,
                     const int num, const char *const *paths, const int total,
                     GHashTable *taken, gchar **error)
{
  char input[PATH_MAX] = { 0 };
  dt_image_full_path(imgid, input, sizeof(input), NULL);
  dt_variables_set_max_width_height(vp, max_width, max_height);
  dt_variables_set_upscale(vp, s->upscale);
  vp->filename = input;
  vp->jobcode = "export";
  vp->imgid = imgid;
  vp->sequence = num;
  vp->export_extension = extension;

  char pattern[DT_MAX_PATH_FOR_PARAMS];
  g_strlcpy(pattern, s->pattern, sizeof(pattern));
  // disk.c: a batch with a fixed name would overwrite itself
  if(total > 1 && !g_strrstr(pattern, "$"))
    g_strlcat(pattern, "_$(SEQUENCE)", sizeof(pattern));
  gchar *fixed = dt_util_fix_path(pattern);
  GList *expanded = dt_variables_expand_path_multi(vp, fixed, TRUE);
  g_free(fixed);
  if(!expanded)
  {
    *error = g_strdup_printf(_("the file name template expands to too many files"));
    return NULL;
  }

  GList *names = NULL;
  for(GList *l = expanded; l; l = g_list_next(l))
  {
    char filename[PATH_MAX] = { 0 };
    g_strlcpy(filename, l->data, sizeof(filename));
    const size_t length = strlen(filename);
    if(!length || filename[length - 1] == G_DIR_SEPARATOR)
    {
      *error = g_strdup_printf(_("the file name template gives no name for `%s'"), input);
      g_list_free_full(names, g_free);
      names = NULL;
      break;
    }
    char *c = filename + dt_util_strcase_extension_offset(filename, extension);
    const size_t free_space = sizeof(filename) - (c - filename);
    if(!dt_util_strcase_ends_with_extension(filename, extension))
      snprintf(c, free_space, ".%s", extension);

    const gboolean is_unique = s->on_conflict == _CONFLICT_UNIQUE;
    const gboolean replaces = s->on_conflict == _CONFLICT_OVERWRITE;
    // a name taken by an earlier file of this image counts too
    for(int seq = 1;
        (is_unique && g_file_test(filename, G_FILE_TEST_EXISTS))
          || (replaces && _is_same_file(filename, input))
          || g_list_find_custom(names, filename, (GCompareFunc)g_strcmp0)
          || _is_taken(taken, filename);
        seq++)
      snprintf(c, free_space, "_%.2d.%s", seq, extension);
    if(s->on_conflict == _CONFLICT_SKIP && g_file_test(filename, G_FILE_TEST_EXISTS)) continue;
    if(replaces && _is_photo(filename, paths, total))
    {
      *error = g_strdup_printf(_("`%s' is a photo itself, and was not replaced"), filename);
      g_list_free_full(names, g_free);
      names = NULL;
      break;
    }
    names = g_list_append(names, g_strdup(filename));
  }
  g_list_free_full(expanded, g_free);
  return names;
}

// the size limits, as _control_export_job_run() combines the format's,
// the storage's and the export's
static void _dimensions(const _settings_t *s, dt_imageio_module_format_t *format,
                        dt_imageio_module_data_t *fdata, int *max_width, int *max_height)
{
  uint32_t fw = 0, fh = 0;
  format->dimension(format, fdata, &fw, &fh);
  const uint32_t limit = s->scale > 0.0 ? 0 : s->max_size;
  *max_width = (limit && fw) ? MIN(fw, limit) : MAX(fw, limit);
  *max_height = (limit && fh) ? MIN(fh, limit) : MAX(fh, limit);
}

struct dte_export
{
  _settings_t settings;
  gchar **paths;
  int count, first;
  gint done, canceled;
  // the image being exported, -1 for none
  gint at;
  gboolean ran, has_folder;
  // what it has written
  GHashTable *taken;
  // per image: its file, its edit as the export was made, whether it had
  // another one by its turn, status, files, error
  gchar **sources, **edits;
  gboolean *changed;
  const char **status;
  GList **files;
  gchar **errors;
};

// names a photo's edit of the user's: NULL for none, so that a photo that was
// only opened, and got darktable's presets, has none still
static gchar *_edit_of(const dt_imgid_t imgid)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT HEX(h.current_hash) FROM main.history_hash AS h WHERE h.imgid = ?1 AND " DTE_IS_EDITED_SQL,
                              -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  gchar *edit = sqlite3_step(stmt) == SQLITE_ROW ? g_strdup((const char *)sqlite3_column_text(stmt, 0)) : NULL;
  sqlite3_finalize(stmt);
  return edit;
}

dte_export *dte_export_new(const char *settings, const char *const *paths, const int count, const int first)
{
  if(!darktable.imageio || count < 0 || (count && !paths)) return NULL;
  dte_export *e = calloc(1, sizeof(dte_export));
  if(!_parse(settings, &e->settings))
  {
    free(e);
    return NULL;
  }
  e->count = count;
  e->first = CLAMP(first, 0, MAX(count - 1, 0));
  e->at = -1;
  e->taken = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  e->paths = g_new0(gchar *, count + 1);
  e->sources = g_new0(gchar *, count + 1);
  e->edits = g_new0(gchar *, count);
  e->changed = g_new0(gboolean, count);
  for(int i = 0; i < count; i++)
  {
    e->paths[i] = g_strdup(paths[i]);
    // it may be gone by its turn, and nothing would tell its name
    e->sources[i] = _source(paths[i]);
    if(!g_ascii_isdigit(paths[i][0])) continue;
    g_mutex_lock(&dte_library_write_lock);
    e->edits[i] = _edit_of(atoi(paths[i]));
    g_mutex_unlock(&dte_library_write_lock);
  }
  e->status = g_new0(const char *, count);
  e->files = g_new0(GList *, count);
  e->errors = g_new0(gchar *, count);
  return e;
}

void dte_export_free(dte_export *e)
{
  if(!e) return;
  for(int i = 0; i < e->count; i++)
  {
    g_list_free_full(e->files[i], g_free);
    g_free(e->errors[i]);
    g_free(e->edits[i]);
  }
  g_hash_table_destroy(e->taken);
  g_strfreev(e->sources);
  g_free(e->edits);
  g_free(e->changed);
  g_free(e->files);
  g_free(e->errors);
  g_free(e->status);
  g_strfreev(e->paths);
  _settings_clear(&e->settings);
  free(e);
}

void dte_export_cancel(dte_export *e)
{
  if(e) g_atomic_int_set(&e->canceled, 1);
}

int dte_export_done(const dte_export *e)
{
  return e ? g_atomic_int_get(&((dte_export *)e)->done) : 0;
}

int dte_export_at(const dte_export *e)
{
  return e ? g_atomic_int_get(&((dte_export *)e)->at) : -1;
}

char *dte_export_names_json(const char *settings, const char *const *paths, const int count)
{
  _settings_t s;
  if(!darktable.imageio || !_parse(settings, &s)) return NULL;
  dt_imageio_module_format_t *format = dt_imageio_get_format_by_name(s.format->name);
  dt_imageio_module_data_t *fdata = format ? _format_params(&s, format) : NULL;
  if(!fdata)
  {
    _settings_clear(&s);
    return NULL;
  }
  int max_width = 0, max_height = 0;
  _dimensions(&s, format, fdata, &max_width, &max_height);
  dt_variables_params_t *vp = NULL;
  dt_variables_params_init(&vp);

  GHashTable *taken = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(int i = 0; i < count; i++)
  {
    json_builder_begin_array(b);
    const dt_imgid_t imgid = _image(paths[i]);
    if(dt_is_valid_imgid(imgid))
    {
      gchar *error = NULL;
      dt_pthread_mutex_lock(&darktable.plugin_threadsafe);
      GList *names = _names(&s, vp, imgid, format->extension(fdata), max_width, max_height,
                            i + 1, paths, count, taken, &error);
      dt_pthread_mutex_unlock(&darktable.plugin_threadsafe);
      for(GList *l = names; l; l = g_list_next(l))
      {
        json_builder_add_string_value(b, l->data);
        _take(taken, l->data);
      }
      g_list_free_full(names, g_free);
      g_free(error);
      dte_end_use(imgid);
    }
    json_builder_end_array(b);
  }
  json_builder_end_array(b);

  g_hash_table_destroy(taken);
  dt_variables_params_destroy(vp);
  format->free_params(format, fdata);
  _settings_clear(&s);
  return dte_json_finish(b);
}

// why a folder cannot take the files, as disk.c checks it; NULL if it can
static gchar *_folder_error(const char *filename)
{
  gchar *folder = g_path_get_dirname(filename);
  gchar *error = NULL;
  if(g_mkdir_with_parents(folder, 0755))
    error = g_strdup_printf(_("the folder `%s' could not be created"), folder);
  else if(g_access(folder, W_OK | X_OK))
    error = g_strdup_printf(_("the folder `%s' is not writable"), folder);
  g_free(folder);
  return error;
}

// how much room the disk has, or -1
static gint64 _room_at(const char *filename)
{
  gchar *folder = g_path_get_dirname(filename);
  struct statfs disk;
  const gint64 room = statfs(folder, &disk) ? -1 : (gint64)disk.f_bavail * disk.f_bsize;
  g_free(folder);
  return room;
}

static gboolean _has_room(const char *filename, const gint64 size)
{
  const gint64 room = _room_at(filename);
  return room < 0 || room >= size + 1024 * 1024;
}

// darktable does not tell a write that did not fit from others, nor always
// that there was one: with the metadata a file is written twice. so one that
// leaves no room for another of its size does not count as whole
static gboolean _is_disk_full(const char *part)
{
  GStatBuf file;
  return !_has_room(part, g_stat(part, &file) ? 0 : file.st_size);
}

// what has to be free before an image is rendered. on a full disk OpenEXR
// throws, and nothing in darktable catches it (exr.cc, write_image): it would
// end the app. so its files need room for all of their pixels, four floats
static gint64 _room_for(const _settings_t *s, const dt_imgid_t imgid)
{
  if(strcmp(s->format->name, "exr")) return 0;
  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  gint64 pixels = img ? (gint64)img->width * img->height : 0;
  if(img) dt_image_cache_read_release(img);
  if(s->max_size && s->scale <= 0.0)
  {
    const gint64 most = (gint64)s->max_size * s->max_size;
    pixels = s->upscale ? most : MIN(pixels, most);
  }
  return pixels * 4 * sizeof(float);
}

// where a file is written until it is whole: beside its place, which a rename
// then gives it
static gchar *_part_of(const char *filename)
{
  gchar *folder = g_path_get_dirname(filename), *name = g_path_get_basename(filename);
  gchar *part = g_strdup_printf("%s/.%s.part", folder, name);
  g_free(name);
  g_free(folder);
  return part;
}

// emptied first: where a JPEG does not fit, darktable leaves it open (jpeg.c,
// write_image), and the disk would stay full until the app ends
static void _drop_part(const char *part)
{
  truncate(part, 0);
  g_unlink(part);
}

// darktable's TIFFs tell the path they are written to (tiff.c,
// TIFFTAG_DOCUMENTNAME): the one of their place, which is shorter
static void _name_tiff(const char *part, const char *filename)
{
  FILE *f = g_fopen(part, "r+b");
  if(!f) return;
  // little-endian, as this machine and darktable's TIFFs are
  struct { char kind[4]; uint32_t directory; } head;
  struct __attribute__((packed)) { uint16_t tag, type; uint32_t count, at; } entry;
  uint16_t entries = 0;
  const size_t length = strlen(part) + 1;
  gchar *there = g_malloc0(length), *name = g_malloc0(length);
  g_strlcpy(name, filename, length);
  if(fread(&head, sizeof(head), 1, f) == 1 && !memcmp(head.kind, "II*", 4) && !fseeko(f, head.directory, SEEK_SET)
     && fread(&entries, sizeof(entries), 1, f) == 1)
    for(; entries && fread(&entry, sizeof(entry), 1, f) == 1; entries--)
    {
      if(entry.tag != 269) continue;
      if(entry.count == length && !fseeko(f, entry.at, SEEK_SET) && fread(there, length, 1, f) == 1
         && !memcmp(there, part, length) && !fseeko(f, entry.at, SEEK_SET))
        fwrite(name, length, 1, f);
      break;
    }
  g_free(name);
  g_free(there);
  fclose(f);
}

// give a whole file its place. one that came there since its name was chosen
// stays, unless files are to be replaced
static gboolean _take_place(const char *part, const char *filename, const char *input, const gboolean replace,
                            const dte_export *e)
{
  if(_is_same_file(filename, input) || _is_photo(filename, (const char *const *)e->paths, e->count)) return FALSE;
  if(!replace)
  {
    if(!renamex_np(part, filename, RENAME_EXCL)) return TRUE;
    // FAT cannot do that
    if(errno != ENOTSUP || g_file_test(filename, G_FILE_TEST_EXISTS)) return FALSE;
  }
  return !g_rename(part, filename);
}

// darktable's export first reads the photo's edit, which writes it to the
// library, and then renders for seconds. the write lock is held for the first
// only: what darktable asks the format next, as it makes the pipe, ends it
// (imageio.c, dt_imageio_export_with_flags). an export runs on one thread
static _Thread_local struct
{
  dte_loading loading;
  gboolean is_loading;
  int (*levels)(dt_imageio_module_data_t *data);
} _reading;

static void _end_reading(void)
{
  if(_reading.is_loading) dte_end_loading(&_reading.loading);
  _reading.is_loading = FALSE;
}

static int _levels(dt_imageio_module_data_t *data)
{
  _end_reading();
  return _reading.levels(data);
}

// what each image of an export is written with
typedef struct _writer_t
{
  dt_imageio_module_format_t *format;
  dt_imageio_module_data_t *fdata;
  dt_imageio_module_storage_t *storage;
  dt_imageio_module_data_t *sdata;
  dt_variables_params_t *vp;
  int max_width, max_height;
  gboolean upscale;
  dt_export_metadata_t metadata;
} _writer_t;

static gboolean _fail(dte_export *e, const int i, gchar *error)
{
  e->status[i] = "failed";
  e->errors[i] = error;
  return FALSE;
}

// FALSE if it failed; its status, files and error are set
static gboolean _export_image(dte_export *e, const int i, _writer_t *w)
{
  const _settings_t *s = &e->settings;
  // it was made as the export began: a disk that was taken out, or a folder
  // thrown away, does not come back empty
  if(!g_file_test(s->folder, G_FILE_TEST_IS_DIR))
    return _fail(e, i, g_strdup_printf(e->has_folder ? _("the folder `%s' is not there any more")
                                                     : _("the folder `%s' could not be created"), s->folder));
  const dt_imgid_t imgid = _image(e->paths[i]);
  if(!dt_is_valid_imgid(imgid))
    return _fail(e, i, g_ascii_isdigit(e->paths[i][0])
                         ? g_strdup(_("it was taken out of the library before its turn"))
                         : g_strdup_printf(_("`%s' could not be opened"), e->sources[i]));
  if(!g_file_test(e->sources[i], G_FILE_TEST_EXISTS))
  {
    dte_end_use(imgid);
    return _fail(e, i, g_strdup(_("its file is not there. if it is on another disk, connect it")));
  }
  // decoded before its edit is read, which holds up the library
  const gboolean had = dte_has_decoded(imgid);
  dt_mipmap_buffer_t raw;
  if(!dte_hold_decoded(imgid, &raw))
  {
    dte_release_failed(imgid, &raw);
    dte_end_use(imgid);
    return _fail(e, i, g_strdup_printf(_("`%s' could not be opened"), e->sources[i]));
  }
  gchar *error = NULL;
  // disk.c: names are decided under the lock, exported after it
  dt_pthread_mutex_lock(&darktable.plugin_threadsafe);
  GList *names = _names(s, w->vp, imgid, w->format->extension(w->fdata), w->max_width, w->max_height,
                        i + 1, (const char *const *)e->paths, e->count, e->taken, &error);
  for(GList *l = names; l && !error; l = g_list_next(l)) error = _folder_error(l->data);
  dt_pthread_mutex_unlock(&darktable.plugin_threadsafe);

  e->status[i] = names || error ? "exported" : "skipped";
  char input[PATH_MAX] = { 0 };
  dt_image_full_path(imgid, input, sizeof(input), NULL);
  const gboolean is_scaling = s->scale > 0.0;
  // all of them are rendered before any takes its place: one that fails or
  // is canceled leaves what was there
  int written = 0;
  const gint64 room = _room_for(s, imgid);
  for(GList *l = names; l && !error && !g_atomic_int_get(&e->canceled); l = g_list_next(l))
  {
    if(!_has_room(l->data, room))
    {
      error = g_strdup(_("there is not enough room on the disk"));
      break;
    }
    gchar *part = _part_of(l->data);
    // left by a crash
    g_unlink(part);
    written++;
    dte_begin_loading(&_reading.loading, imgid);
    _reading.is_loading = TRUE;
    if(g_ascii_isdigit(e->paths[i][0]))
    {
      gchar *edit = _edit_of(imgid);
      if(g_strcmp0(edit, e->edits[i])) e->changed[i] = TRUE;
      g_free(edit);
    }
    // not in high quality: darktable's default (darktableconfig.xml.in,
    // high_quality_processing)
    if(dt_imageio_export(imgid, part, w->format, w->fdata, FALSE, w->upscale,
                         is_scaling, is_scaling ? s->scale : 1.0, TRUE, FALSE,
                         s->profile_type, s->profile_filename, (dt_iop_color_intent_t)-1,
                         w->storage, w->sdata, i + 1, e->count, &w->metadata))
      // some formats leave nothing of a file that did not fit
      error = !_has_room(part, 100 * 1024 * 1024) ? g_strdup(_("there is not enough room on the disk"))
                                  : g_strdup_printf(_("`%s' could not be written"), (const char *)l->data);
    else if(_is_disk_full(part))
      error = g_strdup(_("there is not enough room on the disk"));
    else if(!strcmp(s->format->name, "tiff"))
      _name_tiff(part, l->data);
    // it failed before it made a pipe
    _end_reading();
    g_free(part);
  }
  const gboolean canceled = names && g_atomic_int_get(&e->canceled);
  for(GList *l = names; l && written > 0; l = g_list_next(l), written--)
  {
    const char *filename = l->data;
    gchar *part = _part_of(filename);
    if(error || canceled)
      _drop_part(part);
    else if(!_take_place(part, filename, input, s->on_conflict == _CONFLICT_OVERWRITE, e))
    {
      error = g_strdup_printf(_("`%s' could not be written"), filename);
      _drop_part(part);
    }
    else
    {
      e->files[i] = g_list_append(e->files[i], g_strdup(filename));
      _take(e->taken, filename);
    }
    g_free(part);
  }
  g_list_free_full(names, g_free);

  if(error)
    e->status[i] = "failed";
  else if(canceled)
    e->status[i] = "canceled";
  e->errors[i] = error;
  dte_release_decoded(&raw);
  // darktable-cli: a batch never comes back to an image, so its decoded
  // raw would only keep memory from the next ones. but the window may have it
  if(e->count > 1 && !had) dte_drop_decoded(imgid);
  dte_end_use(imgid);
  return !error;
}

int dte_export_run(dte_export *e, const dte_exported exported, void *data)
{
  if(!e || e->ran) return 1;
  e->ran = TRUE;
  const _settings_t *s = &e->settings;

  dt_imageio_module_format_t *format = dt_imageio_get_format_by_name(s->format->name);
  dt_imageio_module_storage_t *storage = dt_imageio_get_storage_by_name("disk");
  dt_imageio_module_data_t *fdata = format ? _format_params(s, format) : NULL;
  dt_imageio_module_data_t *sdata = storage ? storage->get_params(storage) : NULL;
  if(!fdata || !sdata)
  {
    for(int i = 0; i < e->count; i++)
    {
      e->status[i] = "failed";
      e->errors[i] = g_strdup(fdata ? _("darktable's disk storage is missing")
                                    : _("this format is not available"));
    }
    if(fdata) format->free_params(format, fdata);
    if(sdata) storage->free_params(storage, sdata);
    return 1;
  }
  // the storage's params name the pattern for Lua scripts that read them
  g_strlcpy((char *)sdata, s->pattern, DT_MAX_PATH_FOR_PARAMS);

  dt_imageio_module_format_t reading_format = *format;
  _reading.levels = format->levels;
  reading_format.levels = _levels;
  _writer_t w = { .format = &reading_format, .fdata = fdata, .storage = storage, .sdata = sdata };
  _dimensions(s, format, fdata, &w.max_width, &w.max_height);
  fdata->max_width = w.max_width;
  fdata->max_height = w.max_height;
  fdata->style[0] = '\0';
  fdata->style_append = TRUE;
  // dt_control_export: no limit to enlarge to
  w.upscale = (w.max_width == 0 && w.max_height == 0 && s->scale <= 0.0) ? FALSE : s->upscale;
  // darktable's defaults, less what is left out (metadata_export.c)
  if(s->metadata)
    w.metadata.flags |= dt_lib_export_metadata_default_flags() & ~DT_META_GEOTAG;
  if(s->location) w.metadata.flags |= DT_META_GEOTAG;
  dt_variables_params_init(&w.vp);

  e->has_folder = !g_mkdir_with_parents(s->folder, 0755);
  int failed = 0;
  for(int turn = 0; turn < e->count; turn++)
  {
    const int i = turn == 0 ? e->first : turn <= e->first ? turn - 1 : turn;
    if(g_atomic_int_get(&e->canceled))
    {
      e->status[i] = "canceled";
      continue;
    }
    g_atomic_int_set(&e->at, i);
    if(!_export_image(e, i, &w)) failed++;
    g_atomic_int_set(&e->at, -1);
    if(exported) exported(i, data);
    g_atomic_int_inc(&e->done);
  }

  dt_variables_params_destroy(w.vp);
  storage->free_params(storage, sdata);
  format->free_params(format, fdata);
  return failed ? 1 : 0;
}

static void _add_image(JsonBuilder *b, const dte_export *e, const int i)
{
  json_builder_begin_object(b);
  dte_json_string(b, "source", e->sources[i]);
  dte_json_string(b, "status", e->status[i] ? e->status[i] : "canceled");
  json_builder_set_member_name(b, "files");
  json_builder_begin_array(b);
  for(GList *l = e->files[i]; l; l = g_list_next(l)) json_builder_add_string_value(b, l->data);
  json_builder_end_array(b);
  if(e->changed[i]) dte_json_bool(b, "changed", TRUE);
  if(e->errors[i]) dte_json_string(b, "error", e->errors[i]);
  json_builder_end_object(b);
}

char *dte_export_image_json(const dte_export *e, const int i)
{
  if(!e || i < 0 || i >= e->count) return NULL;
  JsonBuilder *b = json_builder_new();
  _add_image(b, e, i);
  return dte_json_finish(b);
}

char *dte_export_result_json(const dte_export *e)
{
  if(!e) return NULL;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_object(b);
  dte_json_bool(b, "canceled", g_atomic_int_get(&((dte_export *)e)->canceled));
  json_builder_set_member_name(b, "images");
  json_builder_begin_array(b);
  for(int i = 0; i < e->count; i++) _add_image(b, e, i);
  json_builder_end_array(b);
  json_builder_end_object(b);
  return dte_json_finish(b);
}
