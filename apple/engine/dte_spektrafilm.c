/*
    spektrafilm's data pack, for the frontend's film and paper menus.
    darktable's module reads the pack in its GTK code, all of it static
    (iop/spektrafilm.c), so the parts the menus need are restated here
    from the shared pack API (common/spektra_fetch.h, common/spektra_sim.h)
*/

#include "dte_library.h"
#include "dtengine.h"

#include "common/darktable.h"
#include "common/spektra_fetch.h"
#include "common/spektra_sim.h"

#include <glib/gstdio.h>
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

// spektrafilm.c _stamp_lut_hash(): an edit that names neither a table nor a
// pack gets those it resolves to with the user's first change, so that it
// renders the same once another pack is the default. a pack that is a
// substitute, and an edit that names either, are left alone, for the reasons
// given there. it reads the pack's headers: not with a lock held that the
// main thread takes
dte_film_stamp dte_spektrafilm_stamp(const dt_iop_module_t *m)
{
  dte_film_stamp stamp = { .module = m };
  const uint32_t *lut = m->so->get_p(m->params, "lut_hash");
  const uint32_t *pack = m->so->get_p(m->params, "pack_hash");
  const uint32_t *upsampling = m->so->get_p(m->params, "upsampling_hash");
  char dir[PATH_MAX];
  if(!lut || !pack || !upsampling || *lut
     || _edit_pack(*pack, *lut, *upsampling, dir, sizeof dir) != DTE_SPEKTRAFILM_PACK_OK)
    return stamp;
  sf_table_info_t info[SF_MAX_TABLES];
  // the default table comes first
  if(sf_pack_peek_tables(dir, info, SF_MAX_TABLES) <= 0) return stamp;
  stamp.table = info[0].lut_hash;
  if(stamp.table && !*pack) stamp.pack = sf_fetch_peek_pack_hash(dir);
  return stamp;
}

void dte_spektrafilm_take_stamp(dt_iop_module_t *m, const dte_film_stamp stamp)
{
  uint32_t *lut = m->so->get_p(m->params, "lut_hash");
  uint32_t *pack = m->so->get_p(m->params, "pack_hash");
  if(!stamp.table || !lut || !pack || *lut) return;
  *lut = stamp.table;
  if(stamp.pack && !*pack) *pack = stamp.pack;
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

// the files of a pack's profiles, by path
static GPtrArray *_profile_files(const char *packdir)
{
  GPtrArray *files = g_ptr_array_new_with_free_func(g_free);
  gchar *profdir = g_build_filename(packdir, "profiles", NULL);
  GDir *d = g_dir_open(profdir, 0, NULL);
  const char *fn;
  while(d && (fn = g_dir_read_name(d)))
    if(g_str_has_suffix(fn, ".json")) g_ptr_array_add(files, g_build_filename(profdir, fn, NULL));
  if(d) g_dir_close(d);
  g_free(profdir);
  return files;
}

static sf_profile_t *_load_profile(const char *path, const float development)
{
  char *err = NULL;
  sf_profile_t *prof = sf_profile_load(path, development, &err);
  free(err);
  return prof;
}

// spektrafilm.c _scan_profiles(): every profile in the pack, from its info
// header. a profile that does not load is left out, as there
static JsonNode *_stocks(const GPtrArray *files)
{
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(guint f = 0; f < files->len; f++)
  {
    const char *path = g_ptr_array_index(files, f);
    sf_profile_t *prof = _load_profile(path, 0.5f);
    if(!prof) continue;
    gchar *stock = sf_profile_stock(prof) ? g_strdup(sf_profile_stock(prof)) : g_path_get_basename(path);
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
    dte_json_string(b, "stock", stock);
    dte_json_string(b, "name", name);
    dte_json_int(b, "hash", _name_hash(stock));
    dte_json_bool(b, "printing", stage && !strcmp(stage, "printing"));
    dte_json_bool(b, "positive", type && !strcmp(type, "positive"));
    dte_json_bool(b, "bw", model && !strcmp(model, "bw"));
    dte_json_string(b, "target_print", target ? target : "");
    json_builder_set_member_name(b, "development_times");
    json_builder_begin_array(b);
    for(int i = 0; i < n_dev; i++) json_builder_add_double_value(b, times[i]);
    json_builder_end_array(b);
    json_builder_end_object(b);
    g_free(stock);
    sf_profile_free(prof);
  }
  json_builder_end_array(b);
  JsonNode *stocks = json_builder_get_root(b);
  g_object_unref(b);
  return stocks;
}

// _stocks(), read again only when a file is another: photos are stepped
// through, and parsing them all takes tens of ms. call it, and use what it
// returns, with the lock held: json-glib counts references without one
static GMutex _stocks_lock;
static JsonNode *_known_stocks(const GPtrArray *files)
{
  static gchar *known;
  static JsonNode *stocks;
  GString *key = g_string_new(NULL);
  for(guint i = 0; i < files->len; i++)
  {
    const char *path = g_ptr_array_index(files, i);
    // the time of its last change of any kind: a copy can keep the time of
    // the original's last writing
    GStatBuf there = { 0 };
    g_stat(path, &there);
    g_string_append_printf(key, "%s\n%lld %ld %lld\n", path, (long long)there.st_ctimespec.tv_sec,
                           there.st_ctimespec.tv_nsec, (long long)there.st_size);
  }
  if(!stocks || strcmp(known, key->str))
  {
    if(stocks) json_node_unref(stocks);
    stocks = _stocks(files);
    g_free(known);
    known = g_string_free(key, FALSE);
  }
  else
    g_string_free(key, TRUE);
  return json_node_copy(stocks);
}

char *dte_spektrafilm_pack_json(const uint32_t pack_hash, const uint32_t lut_hash,
                                const uint32_t upsampling_hash)
{
  char dir[PATH_MAX];
  int state = _edit_pack(pack_hash, lut_hash, upsampling_hash, dir, sizeof dir);

  JsonBuilder *b = json_builder_new();
  json_builder_begin_object(b);
  dte_json_string(b, "directory", dir);
  GPtrArray *files = state == DTE_SPEKTRAFILM_PACK_NONE ? g_ptr_array_new() : _profile_files(dir);
  g_mutex_lock(&_stocks_lock);
  JsonNode *stocks = _known_stocks(files);
  g_ptr_array_unref(files);
  // found, but nothing in it loads
  if(state != DTE_SPEKTRAFILM_PACK_NONE && !json_array_get_length(json_node_get_array(stocks)))
    state = DTE_SPEKTRAFILM_PACK_UNREADABLE;
  json_builder_set_member_name(b, "stocks");
  json_builder_add_value(b, stocks);
  sf_table_info_t info[SF_MAX_TABLES];
  const int ntab = state != DTE_SPEKTRAFILM_PACK_NONE ? sf_pack_peek_tables(dir, info, SF_MAX_TABLES) : 0;
  // the default table's id names the release, "irradiance_xy_tc@0.3.3"
  dte_json_string(b, "table", ntab > 0 ? info[0].lut_id : "");
  dte_json_string(b, "state", _state_name(state));
  json_builder_end_object(b);

  char *json = dte_json_finish(b);
  g_mutex_unlock(&_stocks_lock);
  return json;
}

// the lightest and the darkest tone a stock can give, as spektrafilm
// renders it, in linear luminance, 1 being display white: a paper as a
// film printed on it leaves it unexposed or fully exposed, a film scanned.
// slides are scanned with the black and white point corrections the menus
// set with them (spektrafilm.c _film_changed())
static gboolean _tones(const sf_pack_t *pack, const sf_profile_t *film, const sf_profile_t *paper,
                       double *light, double *dark)
{
  sf_sim_params_t p;
  sf_sim_params_defaults(&p);
  sf_sim_params_set_output_srgb(&p);
  const char *type = sf_profile_type(film);
  p.scan_film = !paper;
  p.scan_black_correction = p.scan_white_correction = !paper && type && !strcmp(type, "positive");
  // these are spektrafilm's own defaults (iop/spektrafilm.c params)
  p.scan_black_level = 0.01;
  p.scan_white_level = 0.98;
  // two pixels: exact, without the tables a render builds
  p.lut_steps = 0;
  char *err = NULL;
  sf_sim_t *sim = sf_sim_build(pack, film, paper, &p, &err);
  free(err);
  if(!sim) return FALSE;
  // far below and far above any exposure the curves cover
  const float exposure[6] = { -10.0f, -10.0f, -10.0f, 10.0f, 10.0f, 10.0f };
  float cmy[6], rgb[6];
  sf_sim_develop(sim, exposure, NULL, cmy, 2, 3, 3);
  if(paper)
  {
    // the film's densest and clearest parts are what the paper gets: the
    // densest still lets enough light through to gray some papers a little
    float print[6];
    sf_sim_print_expose(sim, cmy, print, 2, 3, 3);
    sf_sim_print_develop(sim, print, cmy, 2, 3, 3);
  }
  sf_sim_scan(sim, cmy, NULL, rgb, 2, 3, 3);
  sf_sim_free(sim);
  double y[2];
  for(int i = 0; i < 2; i++)
    y[i] = 0.2126 * rgb[3 * i] + 0.7152 * rgb[3 * i + 1] + 0.0722 * rgb[3 * i + 2];
  *light = MAX(y[0], y[1]);
  *dark = MAX(0.0, MIN(y[0], y[1]));
  return isfinite(*light) && isfinite(*dark);
}

// the negative to print with for _tones(): one made for the paper, else a
// black and white one for such a paper, else any. what other films and
// development times leave differs by a few levels
static const sf_profile_t *_negative_for(const GPtrArray *profiles, const sf_profile_t *paper)
{
  const char *stock = sf_profile_stock(paper);
  const sf_profile_t *same = NULL, *any = NULL;
  for(guint i = 0; i < profiles->len; i++)
  {
    const sf_profile_t *prof = g_ptr_array_index(profiles, i);
    const char *type = sf_profile_type(prof), *target = sf_profile_target_print(prof);
    if(!type || strcmp(type, "negative") || !strcmp(sf_profile_stage(prof), "printing")) continue;
    if(target && !strcmp(target, stock)) return prof;
    if(!same && !g_strcmp0(sf_profile_channel_model(prof), sf_profile_channel_model(paper))) same = prof;
    if(!any) any = prof;
  }
  return same ? same : any;
}

char *dte_spektrafilm_tones_json(const uint32_t pack_hash, const uint32_t lut_hash,
                                 const uint32_t upsampling_hash)
{
  char dir[PATH_MAX];
  if(_edit_pack(pack_hash, lut_hash, upsampling_hash, dir, sizeof dir) == DTE_SPEKTRAFILM_PACK_NONE)
    return NULL;
  char *err = NULL;
  sf_pack_t *pack = sf_pack_load(dir, &err, NULL);
  free(err);
  if(!pack) return NULL;

  GPtrArray *profiles = g_ptr_array_new_with_free_func((GDestroyNotify)sf_profile_free);
  GPtrArray *files = _profile_files(dir);
  for(guint i = 0; i < files->len; i++)
  {
    // at its default development time, which moves these tones little
    sf_profile_t *prof = _load_profile(g_ptr_array_index(files, i), 0.0f);
    if(prof && sf_profile_stock(prof) && sf_profile_stage(prof))
      g_ptr_array_add(profiles, prof);
    else if(prof)
      sf_profile_free(prof);
  }
  g_ptr_array_unref(files);

  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(guint i = 0; i < profiles->len; i++)
  {
    const sf_profile_t *prof = g_ptr_array_index(profiles, i);
    const char *stock = sf_profile_stock(prof);
    const gboolean printing = !strcmp(sf_profile_stage(prof), "printing");
    const sf_profile_t *film = printing ? _negative_for(profiles, prof) : prof;
    double light, dark;
    if(!film || !_tones(pack, film, printing ? prof : NULL, &light, &dark)) continue;
    json_builder_begin_object(b);
    dte_json_int(b, "hash", _name_hash(stock));
    json_builder_set_member_name(b, "light");
    json_builder_add_double_value(b, light);
    json_builder_set_member_name(b, "dark");
    json_builder_add_double_value(b, dark);
    json_builder_end_object(b);
  }
  json_builder_end_array(b);
  g_ptr_array_unref(profiles);
  sf_pack_free(pack);

  return dte_json_finish(b);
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
