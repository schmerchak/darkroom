/*
    spektrafilm's data pack, for the frontend's film and paper menus.
    darktable's module reads the pack in its GTK code, all of it static
    (iop/spektrafilm.c), so the parts the menus need are restated here
    from the shared pack API (common/spektra_fetch.h, common/spektra_sim.h)
*/

#include "dtengine.h"

#include "common/darktable.h"
#include "common/spektra_fetch.h"
#include "common/spektra_sim.h"

#include <json-glib/json-glib.h>
#include <string.h>

// spektrafilm.c _name_hash(): a stock's identity in params
static uint32_t _name_hash(const char *s)
{
  const dt_hash_t h = dt_hash(DT_INITHASH, s, strlen(s));
  const uint32_t h32 = (uint32_t)(h ^ (h >> 32));
  return h32 ? h32 : 1;
}

uint32_t dte_spektrafilm_stock_hash(const char *stock)
{
  return stock ? _name_hash(stock) : 0;
}

// spektrafilm.c _dir_has_table()
static gboolean _dir_has_table(const char *dir, const uint32_t table_hash)
{
  sf_table_info_t info[SF_MAX_TABLES];
  const int n = sf_pack_peek_tables(dir, info, SF_MAX_TABLES);
  for(int i = 0; i < n; i++)
    if(info[i].lut_hash == table_hash) return TRUE;
  return FALSE;
}

// spektrafilm.c _pack_dir_with_table() and _legacy_pack_dir_with_table():
// the installed pack carrying a table, and for legacy one that declares
// no identity of its own
static gboolean _pack_with_table(const uint32_t table_hash, const gboolean legacy,
                                 char *dst, const size_t dstsz)
{
  if(!table_hash) return FALSE;
  gboolean found = FALSE;
  GPtrArray *packs = sf_fetch_list_packs();
  for(guint i = 0; packs && i < packs->len && !found; i++)
  {
    const sf_fetch_pack_t *fp = g_ptr_array_index(packs, i);
    if(legacy && sf_fetch_peek_pack_hash(fp->dir)) continue;
    if(_dir_has_table(fp->dir, table_hash))
    {
      g_strlcpy(dst, fp->dir, dstsz);
      found = TRUE;
    }
  }
  if(packs) g_ptr_array_unref(packs);
  return found;
}

// spektrafilm.c _edit_pack_dir(): the pack an edit renders with, and
// whether it is the one it was made with
static int _edit_pack(const uint32_t pack_hash, const uint32_t lut_hash,
                      const uint32_t upsampling_hash, char *dir, const size_t dstsz)
{
  const uint32_t want_table = upsampling_hash ? upsampling_hash : lut_hash;
  if(pack_hash && sf_fetch_pack_dir_for_pack_hash(pack_hash, dir, dstsz)
     && (!upsampling_hash || _dir_has_table(dir, upsampling_hash)))
    return DTE_SPEKTRAFILM_PACK_OK;

  const gboolean unidentified = !pack_hash && !upsampling_hash && lut_hash;
  if(unidentified && _pack_with_table(lut_hash, TRUE, dir, dstsz))
    return DTE_SPEKTRAFILM_PACK_OK;

  gboolean exact = FALSE;
  if(upsampling_hash && _pack_with_table(upsampling_hash, FALSE, dir, dstsz))
    exact = TRUE;
  else if(!sf_fetch_resolve_pack_dir(lut_hash, dir, dstsz, &exact))
  {
    // spektrafilm.c _pack_dir(): where a pack is installed by hand
    gchar *hand = g_build_filename(g_get_user_data_dir(), "darktable", "spektrafilm", NULL);
    g_strlcpy(dir, hand, dstsz);
    g_free(hand);
    return DTE_SPEKTRAFILM_PACK_NONE;
  }
  if(pack_hash) return DTE_SPEKTRAFILM_PACK_SUBSTITUTE;
  if(unidentified && sf_fetch_peek_pack_hash(dir)) return DTE_SPEKTRAFILM_PACK_SUBSTITUTE;
  return (exact || !want_table) ? DTE_SPEKTRAFILM_PACK_OK : DTE_SPEKTRAFILM_PACK_SUBSTITUTE;
}

// spektrafilm.c _shorten_name(): words the menus' sections already say
static void _shorten_name(char *s)
{
  static const char *const filler[] = { " Professional", " Negative Film", " Reversal Film" };
  for(size_t f = 0; f < G_N_ELEMENTS(filler); f++)
  {
    char *at = strstr(s, filler[f]);
    if(!at) continue;
    const size_t flen = strlen(filler[f]);
    memmove(at, at + flen, strlen(at + flen) + 1);
  }
}

static const char *_state_name(const int state)
{
  switch(state)
  {
    case DTE_SPEKTRAFILM_PACK_OK: return "ok";
    case DTE_SPEKTRAFILM_PACK_SUBSTITUTE: return "substitute";
    case DTE_SPEKTRAFILM_PACK_UNREADABLE: return "unreadable";
    default: return "none";
  }
}

// spektrafilm.c _scan_profiles(): every profile in the pack, from its info
// header. a profile that does not load is left out, as there
static void _add_profiles(JsonBuilder *b, const char *packdir, int *count)
{
  gchar *profdir = g_build_filename(packdir, "profiles", NULL);
  GDir *d = g_dir_open(profdir, 0, NULL);
  const char *fn;
  while(d && (fn = g_dir_read_name(d)))
  {
    if(!g_str_has_suffix(fn, ".json")) continue;
    gchar *path = g_build_filename(profdir, fn, NULL);
    char *err = NULL;
    sf_profile_t *prof = sf_profile_load(path, 0.5f, &err);
    g_free(path);
    if(!prof)
    {
      free(err);
      continue;
    }
    gchar *stock = g_strdup(sf_profile_stock(prof) ? sf_profile_stock(prof) : fn);
    char *dot = strstr(stock, ".json");
    if(dot) *dot = 0;
    char name[128];
    g_strlcpy(name, sf_profile_name(prof) ? sf_profile_name(prof) : stock, sizeof name);
    _shorten_name(name);
    const char *stage = sf_profile_stage(prof);
    const char *type = sf_profile_type(prof);
    const char *model = sf_profile_channel_model(prof);
    const char *target = sf_profile_target_print(prof);
    double times[SF_MAX_DEV_TIMES];
    const int n_dev = sf_profile_dev_times(prof, times, SF_MAX_DEV_TIMES);

    json_builder_begin_object(b);
    json_builder_set_member_name(b, "stock");
    json_builder_add_string_value(b, stock);
    json_builder_set_member_name(b, "name");
    json_builder_add_string_value(b, name);
    json_builder_set_member_name(b, "hash");
    json_builder_add_int_value(b, _name_hash(stock));
    json_builder_set_member_name(b, "printing");
    json_builder_add_boolean_value(b, stage && !strcmp(stage, "printing"));
    json_builder_set_member_name(b, "positive");
    json_builder_add_boolean_value(b, type && !strcmp(type, "positive"));
    json_builder_set_member_name(b, "bw");
    json_builder_add_boolean_value(b, model && !strcmp(model, "bw"));
    json_builder_set_member_name(b, "target_print");
    json_builder_add_string_value(b, target ? target : "");
    json_builder_set_member_name(b, "development_times");
    json_builder_begin_array(b);
    for(int i = 0; i < n_dev; i++) json_builder_add_double_value(b, times[i]);
    json_builder_end_array(b);
    json_builder_end_object(b);
    (*count)++;
    g_free(stock);
    sf_profile_free(prof);
  }
  if(d) g_dir_close(d);
  g_free(profdir);
}

char *dte_spektrafilm_pack_json(const uint32_t pack_hash, const uint32_t lut_hash,
                                const uint32_t upsampling_hash)
{
  char dir[PATH_MAX];
  int state = _edit_pack(pack_hash, lut_hash, upsampling_hash, dir, sizeof dir);

  JsonBuilder *b = json_builder_new();
  json_builder_begin_object(b);
  json_builder_set_member_name(b, "directory");
  json_builder_add_string_value(b, dir);
  json_builder_set_member_name(b, "stocks");
  json_builder_begin_array(b);
  int count = 0;
  if(state != DTE_SPEKTRAFILM_PACK_NONE) _add_profiles(b, dir, &count);
  json_builder_end_array(b);
  // found, but nothing in it loads
  if(state != DTE_SPEKTRAFILM_PACK_NONE && !count) state = DTE_SPEKTRAFILM_PACK_UNREADABLE;
  sf_table_info_t info[SF_MAX_TABLES];
  const int ntab = state != DTE_SPEKTRAFILM_PACK_NONE ? sf_pack_peek_tables(dir, info, SF_MAX_TABLES) : 0;
  // the default table's id names the release, "irradiance_xy_tc@0.3.3"
  json_builder_set_member_name(b, "table");
  json_builder_add_string_value(b, ntab > 0 ? info[0].lut_id : "");
  json_builder_set_member_name(b, "state");
  json_builder_add_string_value(b, _state_name(state));
  json_builder_end_object(b);

  JsonNode *root = json_builder_get_root(b);
  char *json = json_to_string(root, FALSE);
  json_node_unref(root);
  g_object_unref(b);
  return json;
}

int dte_spektrafilm_download(const uint32_t pack_hash, const uint32_t lut_hash,
                             const uint32_t upsampling_hash)
{
  // spektrafilm.c _update_data_row(): the table the edit wants, and the
  // pack, which outranks it. 0 for both asks for the default pack
  const uint32_t table = upsampling_hash ? upsampling_hash : lut_hash;
  return sf_fetch_start(table, pack_hash) ? 0 : 1;
}

int dte_spektrafilm_download_status(char *message, const int size, double *progress)
{
  return (int)sf_fetch_status(message, size > 0 ? (size_t)size : 0, progress);
}

_Static_assert(DTE_SPEKTRAFILM_FETCH_IDLE == (int)SF_FETCH_IDLE, "fetch states moved");
_Static_assert(DTE_SPEKTRAFILM_FETCH_RUNNING == (int)SF_FETCH_RUNNING, "fetch states moved");
_Static_assert(DTE_SPEKTRAFILM_FETCH_DONE == (int)SF_FETCH_DONE, "fetch states moved");
_Static_assert(DTE_SPEKTRAFILM_FETCH_FAILED == (int)SF_FETCH_FAILED, "fetch states moved");
