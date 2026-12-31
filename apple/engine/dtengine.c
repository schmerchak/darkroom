#include "dtengine.h"
#include "dte_library.h"

#include "common/colorlabels.h"
#include "common/colorspaces.h"
// the camera matrices colorin offers: static tables, included as colorin.c
// includes them
#include "common/colormatrices.c"
#include "common/dng_opcode.h"
#include "common/darktable.h"
#include "common/debug.h"
#include "common/exif.h"
#include "common/file_location.h"
#include "common/film.h"
#include "common/history.h"
#include "common/image.h"
#include "common/image_cache.h"
#include "common/introspection.h"
#include "common/iop_order.h"
#include "common/iop_profile.h"
#include "common/metadata.h"
#include "common/mipmap_cache.h"
#include "common/opencl.h"
#include "common/ratings.h"
#include "common/tags.h"
#include "common/wb_presets.h"
#include "control/control.h"
#include "develop/develop.h"
#include "develop/frame.h"
#include "develop/imageop.h"
#include "develop/pixelpipe_hb.h"
#include "imageio/imageio_common.h"

#include <glib/gstdio.h>
#include <inttypes.h>
#include <json-glib/json-glib.h>
#include <locale.h>
#include <string.h>

struct dte_frame
{
  dt_frame_t *frame;
  uint64_t generation;
  // dte_frame_edit()
  uint64_t edit;
  // dte_frame_is_draft()
  gboolean draft;
  // where it lies in the image: dte_frame_region()
  int x, y;
  float scale;
  int image_width, image_height;
  // dte_frame_origin()
  double left, top;
  // dte_frame_geometry()
  uint64_t geometry;
  // dte_frame_orientation()
  int orientation;
  // dte_frame_crop(): rendered in crop mode, and where crop lies
  gboolean cropping;
  double box[4], bounds[4];
  // dte_frame_crop_image(): the corners of the image as rotation leaves it
  double image[8];
  // dte_frame_crop_input(): crop's input as the pass laid it out
  int crop_input[2];
};

// what is queued
typedef enum _kind_t
{
  // to an instance of a module (op, instance)
  _KIND_VALUE,      // a params field's: value, or text for a text field
  _KIND_ENABLED,    // value 1 on, 0 off
  _KIND_NEW,        // value 1 to duplicate
  _KIND_DELETE,
  _KIND_RENAME,     // to text
  _KIND_MOVE,       // value 1 later, 0 earlier
  // to the whole edit
  _KIND_CHECKPOINT, // take it there: dte_session_checkpoint()
  _KIND_RESTORE,    // go back to it
  _KIND_FORGET,     // release it
  _KIND_DISCARD,    // the history: dte_session_discard_history()
  _KIND_COPY,       // gather it into data: dte_session_copy_edit()
  _KIND_PASTE,      // data is a dte_paste: dte_session_queue_paste()
  _KIND_RELOAD,     // the history the library has: dte_session_put_back()
} _kind_t;

typedef struct _pending_t
{
  _kind_t kind;
  gchar *op;
  int instance;
  gchar *field;
  double value;
  gchar *text;
  uint64_t checkpoint;
  gpointer data;
} _pending_t;

struct dte_paste
{
  dte_copied *copied;
  unsigned parts;
  dt_develop_t *start;
  gboolean queued;
  gboolean changed;
};

// it ends an undo step: values queued before and after it are two changes
static gboolean _ends_step(const _kind_t kind)
{
  return kind != _KIND_VALUE && kind != _KIND_ENABLED && kind != _KIND_FORGET;
}

// it can add, remove, rename or reorder modules
static gboolean _is_structural(const _kind_t kind)
{
  return _ends_step(kind) && kind != _KIND_CHECKPOINT && kind != _KIND_COPY;
}

// an instance as a checkpoint found it: its number is not in the history
typedef struct _instance_t
{
  dt_iop_module_t *module;
  int multi_priority;
} _instance_t;

// the edit as it stood at a checkpoint: the whole history, as darktable's
// undo keeps it (dt_undo_history_t), its end, the order of the modules,
// and which instances there were. taken when the render thread reaches
// the checkpoint in the queue
typedef struct _checkpoint_t
{
  GList *history;
  int history_end;
  GList *iop_order_list;
  _instance_t *instances;
  int n_instances;
  gboolean taken;
  // dte_session.change then
  uint64_t change;
} _checkpoint_t;

struct dte_session
{
  dt_develop_t dev;
  dt_imgid_t imgid;
  // drafts render through a viewport and pipe of their own, beside
  // dev.full: on the full pipe, their quarter-scale outputs evicted the
  // settled view's from its cache, and the sharp frame after a drag
  // started over from the raw. both pipes read the one history, so they
  // cannot disagree about the edit, only lag it until they next render.
  // only the render thread touches it
  dt_dev_viewport_t draft_port;

  // the curve modules' histograms come from darktable's preview pipe,
  // dev.preview_pipe, run as darktable runs it: without a viewport, on the
  // small DT_MIPMAP_F input, the whole image. the full pipe renders only
  // the visible region when zoomed in, and the drafts follow it. a fixed
  // region means a curve's output taken from its cache was binned from
  // the same input. only dte_session_render_histograms() runs it, on a
  // thread of its own

  // the module the latest change was to: _cache_hint()
  dt_iop_module_t *edited;
  // instances deleted, or undone, while the session is open. they are
  // kept until it closes, as darktable keeps them (imageop.c, the end of
  // _gui_delete_callback): history items in checkpoints name them, and
  // an undo brings them back. only the render thread touches it
  GList *retired;
  // what dte_session_new_instance() made last: DTE_NEWEST_INSTANCE. only
  // the render thread touches it
  dt_iop_module_t *newest;

  // guards everything below; never held across a render
  GMutex lock;
  GList *pending; // _pending_t, oldest first
  // those taken from it, until they are in the edit (_write_pending())
  GList *applying;
  uint64_t generation;
  int width, height;
  gboolean viewport_changed;
  // dte_session_set_zoom(): scale <= 0 fits
  float zoom_scale, zoom_x, zoom_y;
  gboolean zoom_changed;
  // dte_session_set_draft(): 1 renders at full resolution
  float draft;
  gboolean draft_changed;
  // the next pass starts over: new data was installed
  gboolean reprocess;
  // dte_session_hold() depth: while above 0, passes leave pending alone
  int held;
  // the generation of the changes the last pass applied
  uint64_t applied;
  // _edit_hash() as the changes applied last left it, and as the image
  // starts: known when it opened unedited or was reset since
  uint64_t edit_hash, start_hash;
  gboolean start_known;
  // dte_session_set_crop_editing()
  gboolean crop_editing;
  // _checkpoint_t by id, and the next id
  GHashTable *checkpoints;
  uint64_t next_checkpoint;
  // the curve modules' input histograms as the preview pipe last
  // collected them: 256 bins of 4 channels (uint32_t) by "op:instance"
  GHashTable *histograms;
  // moves whenever one of them changes; read without the lock
  uint64_t histogram_serial;

  // crop mode as the render thread applied it: the canvas pipes commit
  // crop as the whole image (_commit_crop). written under the history
  // mutex by the render thread, which alone commits those pipes
  gboolean crop_bypass;
  // crop_bypass as the full pipe's last pass had it, for the geometry
  // read beside the render thread (_geometry)
  int full_crop_bypass;

  // names the edit as it stands: each change gives it a new number,
  // restoring a checkpoint gives it the checkpoint's. 0: as it opened.
  // guarded by render_lock; written under the history mutex too, which
  // is enough to read it
  uint64_t change, last_change;
  // passes started over for new data (reprocess): what renders the edit
  // differently without changing it. as change
  uint64_t reprocessed;
  // the change the library and the sidecar hold, _UNSAVED if neither
  // does. guarded by dte_library_write_lock
  uint64_t saved;

  // _geometry_of() the history the library holds. guarded as `saved`
  dt_hash_t saved_geometry;

  // dte_session_before(): never saved. how many items of its history are
  // the start's, and the geometry it follows (_follow_geometry)
  gboolean before;
  int start_items;
  uint64_t followed;

  // serializes dte_session_render() itself
  GMutex render_lock;
  // serializes dte_session_render_histograms(), which does not take the
  // render lock
  GMutex hist_lock;
};

#define _UNSAVED UINT64_MAX

GMutex dte_library_write_lock;

static gboolean _initialized = FALSE;

// what the draft pipe's cache may hold: a draft's line at full screen is
// about 4 MB
#define _DRAFT_CACHE_MB 64
// what the preview pipe's cache may hold. a line of the DT_MIPMAP_F input
// (1440x900 at most) takes 20-40 MB, so it keeps a few: a pass mostly
// starts over, beside the render thread, as darktable's preview does
#define _PREVIEW_CACHE_MB 64
// what a "before" session's full pipe may hold
#define _BEFORE_CACHE_MB 256

static GList *_take_pending(dte_session *s);
static void _apply_pending(dte_session *s, GList *pending);
static gboolean _can_move(const dt_develop_t *dev, dt_iop_module_t *m, const gboolean later);
static void _checkpoint_free(gpointer data);

// from src/external/whereami, which libdarktable links privately: the
// function dt_loc_init() finds the application directory with
int wai_getExecutablePath(char *out, int capacity, int *dirname_length);

// macOS's sqlite leaves its connections without locks unless it is told
// otherwise before its first use. dt_init() tells it, but a framework may have
// used it by then (Security does, for the app's signature), and the threads
// would write over each other's memory: so as the library is loaded
static __attribute__((constructor)) void _lock_connections(void)
{
  sqlite3_config(SQLITE_CONFIG_SERIALIZED);
  sqlite3_initialize();
}

static gboolean _prepared = FALSE;

void dte_prepare(const char *configdir)
{
  if(_prepared) return;
  _prepared = TRUE;

  // spektrafilm's data packs live under g_get_user_data_dir()
  // (common/spektra_fetch.c), which is ~/.local/share and shared with any
  // darktable on the machine: give the engine its own. glib reads this
  // once, on first use
  g_setenv("XDG_DATA_HOME", configdir, TRUE);

  // dt_init() puts its share directory in XDG_DATA_DIRS unless it is
  // there already (common/darktable.c, after dt_loc_init()). put it there
  // as dt_init() would, from the directory dt_loc_init() finds, so that
  // dt_init() leaves the environment alone
  int dirname_length = 0;
  const int length = wai_getExecutablePath(NULL, 0, &dirname_length);
  if(length > 0)
  {
    char *appdir = g_malloc0(length + 1);
    wai_getExecutablePath(appdir, length, &dirname_length);
    appdir[dirname_length] = '\0';
    dt_loc_init_sharedir(appdir);
    // a packaged app has ImageMagick's modules and settings in it
    // (apple/scripts/release), which would look for them in Homebrew
    gchar *engine = g_build_filename(appdir, "..", "Resources", "engine", NULL);
    gchar *magick = g_build_filename(engine, "lib", "ImageMagick", NULL);
    if(g_file_test(magick, G_FILE_TEST_IS_DIR))
    {
      gchar *coders = g_build_filename(magick, "modules-Q16HDRI", "coders", NULL);
      gchar *filters = g_build_filename(magick, "modules-Q16HDRI", "filters", NULL);
      gchar *settings = g_strdup_printf("%s/etc/ImageMagick" G_SEARCHPATH_SEPARATOR_S "%s/config-Q16HDRI",
                                        engine, magick);
      g_setenv("MAGICK_CODER_MODULE_PATH", coders, TRUE);
      g_setenv("MAGICK_CODER_FILTER_PATH", filters, TRUE);
      g_setenv("MAGICK_CONFIGURE_PATH", settings, TRUE);
      g_free(coders);
      g_free(filters);
      g_free(settings);
    }
    g_free(magick);
    g_free(engine);
    g_free(appdir);
    const char *sharedir = darktable.sharedir;
    const char *dirs = g_getenv("XDG_DATA_DIRS");
    gboolean found = FALSE;
    if(dirs && *dirs)
    {
      gchar **tokens = g_strsplit(dirs, G_SEARCHPATH_SEPARATOR_S, 0);
      for(char **t = tokens; *t; t++)
        if(!g_strcmp0(sharedir, *t)) found = TRUE;
      g_strfreev(tokens);
    }
    if(sharedir && !found)
    {
      gchar *value =
        dirs && *dirs
          ? g_strjoin(G_SEARCHPATH_SEPARATOR_S, sharedir, dirs, NULL)
          : g_strdup_printf("%s" G_SEARCHPATH_SEPARATOR_S "/usr/local/share/"
                            G_SEARCHPATH_SEPARATOR_S "/usr/share/", sharedir);
      g_setenv("XDG_DATA_DIRS", value, TRUE);
      g_free(value);
    }
    // dt_init() makes its own
    g_free(darktable.sharedir);
    darktable.sharedir = NULL;
  }

  // dt_init() and dt_l10n_init() both set the C locale from the
  // environment, through libintl, which picks the system language when
  // LANG is unset. done here first, their calls find it set and change
  // nothing (libc's loadlocale returns early for an unchanged category)
  setlocale(LC_ALL, "");
}

int dte_init(const char *root, const char *configdir, const char *library)
{
  // one start, however many threads ask: a later caller waits for it
  static GMutex lock;
  g_mutex_lock(&lock);
  if(_initialized)
  {
    g_mutex_unlock(&lock);
    return 0;
  }
  dte_prepare(configdir);

  gchar *datadir = g_build_filename(root, "share", "darktable", NULL);
  gchar *moduledir = g_build_filename(root, "lib", "darktable", NULL);
  // its own caches (thumbnails, compiled OpenCL kernels), not those of a
  // darktable installed on the same machine
  gchar *cachedir = g_build_filename(configdir, "cache", NULL);

  // DTENGINE_DEBUG takes darktable's -d values, such as "perf" or "pipe"
  const char *debug = g_getenv("DTENGINE_DEBUG");
  char *argv[] = { "dtengine",
                   "--datadir", datadir,
                   "--moduledir", moduledir,
                   "--configdir", (char *)configdir,
                   "--cachedir", cachedir,
                   "--library", (char *)library,
                   // OpenCL starts later, in dte_start_opencl()
                   "--disable-opencl",
                   debug ? "-d" : NULL, (char *)debug,
                   NULL };
  int argc = debug ? G_N_ELEMENTS(argv) - 1 : G_N_ELEMENTS(argv) - 3;

  const int failed = dt_init(argc, argv, FALSE, TRUE, NULL);
  g_free(datadir);
  g_free(moduledir);
  g_free(cachedir);
  // rather no start than a library that is damaged
  if(failed || !sqlite3_db_mutex(dt_database_get(darktable.db)))
  {
    const gboolean locked = failed && darktable.db && !dt_database_get_lock_acquired(darktable.db);
    g_mutex_unlock(&lock);
    return locked ? 2 : 1;
  }

  // a pass after a zoom or pan renders just the viewport, not 1.2 times
  // it (dt_dev_process_image_job): the next edit's pass, which renders
  // the viewport alone, then reuses the zoom's cached modules instead of
  // starting over from the raw. without the margin, a pan shows the
  // whole-image frame under the moved one at its leading edge until the
  // next frame lands
  dt_conf_set_float("darkroom/ui/anticipate_move", 1.0f);

  // a photo is added with write_sidecar_files "never" (dte_add.c), and
  // darktable then passes over the title and other texts of its sidecar but
  // for those marked so (metadata.c, dt_metadata_set_import()): the next write
  // of the sidecar left them out, and they were gone
  for(GList *l = dt_metadata_get_list(); l; l = g_list_next(l))
  {
    const dt_metadata_t *text = l->data;
    if(text->internal) continue;
    gchar *flag = g_strdup_printf("plugins/lighttable/metadata/%s_flag", dt_metadata_get_tag_subkey(text->tagname));
    dt_conf_set_int(flag, dt_conf_get_int(flag) | DT_METADATA_FLAG_IMPORTED);
    g_free(flag);
  }

  // frames are composited by Core Animation in extended linear sRGB, so
  // the pipe renders straight to that and the OS does the display
  // transform, as the Quartz presenter has it (gui/presenter_quartz.m)
  const dt_display_output_t output =
    { .image = { .type = DT_COLORSPACE_LIN_REC709,
                 .intent = DT_INTENT_PERCEPTUAL,
                 .headroom = 1.0f },
      .device = { .type = DT_COLORSPACE_SRGB,
                  .intent = DT_INTENT_PERCEPTUAL,
                  .headroom = 1.0f },
      .format = DT_FRAME_FLOAT };
  dt_colorspaces_set_window_output(DT_COLORSPACE_DISPLAY, &output);

  // darktable keeps the rollback journal in memory (database.c), where a
  // process killed while it commits can leave the library corrupt. with
  // saves while editing, one can be: keep it on disk
  sqlite3_exec(dt_database_get(darktable.db), "PRAGMA main.journal_mode = TRUNCATE", NULL, NULL, NULL);
  // and the tags': an album goes from both databases in one transaction, which
  // SQLite keeps whole through a crash only if both journals are on the disk
  sqlite3_exec(dt_database_get(darktable.db), "PRAGMA data.journal_mode = TRUNCATE", NULL, NULL, NULL);

  // a new photo has no stars, where darktable gives it one
  dt_conf_set_int("ui_last/import_initial_rating", 0);

  // darktable lists its own tags, which exports leave out, as it starts and
  // as it makes one (tags.c, memory.darktable_tags), not as it reads one
  // from a sidecar: make it before that
  dt_tag_new(DTE_PICKED, NULL);

  _initialized = TRUE;
  g_mutex_unlock(&lock);
  return 0;
}

static gint _opencl_inits = 0;

int dte_opencl_inits(void)
{
  return g_atomic_int_get(&_opencl_inits);
}

#ifdef HAVE_OPENCL
static gpointer _start_opencl(gpointer data)
{
  // darktable leaves OpenCL off by default on macOS (data/CMakeLists.txt)
  // as not stable enough there. this frontend targets one Apple Silicon
  // machine where it renders correctly, so it is on unless
  // DTENGINE_OPENCL=0
  if(!g_strcmp0(g_getenv("DTENGINE_OPENCL"), "0")) return GINT_TO_POINTER(1);
  dt_conf_set_bool("opencl", TRUE);
  g_atomic_int_inc(&_opencl_inits);
  // as darktable's GUI does it in a background job at startup
  // (_detect_opencl_job_run in common/darktable.c): pipes render on the
  // CPU until this is done
  dt_opencl_init(darktable.opencl, DT_OPENCL_OPTION_NONE, FALSE);
  return GINT_TO_POINTER(dt_opencl_is_enabled() ? 2 : 1);
}
#endif

int dte_start_opencl(void)
{
#ifdef HAVE_OPENCL
  if(!_initialized) return 0;
  // once: dt_opencl_init() reinitializes everything, and two at a time
  // corrupt Apple's OpenCL compiler. a later or concurrent caller waits
  // for the first and gets its result
  static GOnce once = G_ONCE_INIT;
  return GPOINTER_TO_INT(g_once(&once, _start_opencl, NULL)) == 2;
#else
  return 0;
#endif
}

// what the image looks like as the edit stands: each switched-on
// module's place, params and blending. the modules' state, not the
// history's, which darktable's library hashes (_history_hash_compute_from_db,
// common/history.c): a setting moved and moved back leaves the image as
// it was. call with the history mutex held
static uint64_t _edit_hash(const dte_session *s)
{
  dt_hash_t hash = DT_INITHASH;
  for(const GList *l = s->dev.iop; l; l = g_list_next(l))
  {
    const dt_iop_module_t *m = l->data;
    if(!m->enabled) continue;
    hash = dt_hash(hash, m->op, strlen(m->op));
    hash = dt_hash(hash, &m->multi_priority, sizeof(m->multi_priority));
    hash = dt_hash(hash, &m->iop_order, sizeof(m->iop_order));
    hash = dt_hash(hash, m->params, m->params_size);
    if(m->blend_params) hash = dt_hash(hash, m->blend_params, sizeof(dt_develop_blend_params_t));
  }
  return hash;
}

// _edit_hash() stored for dte_session_at_defaults(); `start`: the edit
// is the image's start. call with the history mutex held
static void _note_edit(dte_session *s, const gboolean start)
{
  const uint64_t hash = _edit_hash(s);
  g_mutex_lock(&s->lock);
  s->edit_hash = hash;
  if(start)
  {
    s->start_hash = hash;
    s->start_known = TRUE;
  }
  g_mutex_unlock(&s->lock);
}

int dte_session_at_defaults(dte_session *s)
{
  if(!s) return 0;
  g_mutex_lock(&s->lock);
  const gboolean at = s->start_known && s->edit_hash == s->start_hash;
  g_mutex_unlock(&s->lock);
  return at;
}

// when a sidecar was changed last, or 0 without one
static int64_t _sidecar_time(const char *sidecar)
{
  GStatBuf there;
  return g_stat(sidecar, &there) ? 0 : there.st_mtime;
}

/* which of a photo's library entry and sidecar is newer, for opening it by its
   path, where darktable reads the sidecar over the library. images'
   write_timestamp tells: it is the time of the sidecar that the library last
   read or wrote (as control/crawler.c has it), and below zero, the time negated,
   while the library holds more than that sidecar. it is made so before the
   library is written, and put right once the sidecar is, so that it holds
   whether the sidecar cannot be written or the app is killed between the two.
   a sidecar changed after that time is another application's or the user's, and
   is read. darktable's own crawler takes a time below zero for an old one, and
   asks */
static gboolean _library_is_ahead(const dt_imgid_t imgid, const char *sidecar)
{
  if(!dt_is_valid_imgid(imgid)) return FALSE;
  gchar *directory = g_path_get_dirname(sidecar);
  const int64_t time = _sidecar_time(sidecar);
  int64_t known = 0;
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "SELECT write_timestamp FROM main.images WHERE id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  if(sqlite3_step(stmt) == SQLITE_ROW) known = sqlite3_column_int64(stmt, 0);
  sqlite3_finalize(stmt);
  // a library from before the times below zero: where the sidecar cannot be
  // written, what was given since is in the library alone
  const gboolean ahead = time > 0
                         && (known < 0 ? time <= -known
                                       : g_access(directory, W_OK) != 0 && (known == 0 || time <= known));
  g_free(directory);
  return ahead;
}

// the texts of a sidecar were passed over as a photo was added, and the next
// sidecar is written without what the library lacks. they are taken over first,
// unless the library is ahead: a text the user cleared is in neither then
static void _take_texts(const dt_imgid_t imgid, const char *sidecar)
{
  if(_library_is_ahead(imgid, sidecar)) return;
  GHashTable *fields = dte_sidecar_fields(sidecar);
  dt_pthread_mutex_lock(&darktable.metadata_threadsafe);
  for(const GList *l = dt_metadata_get_list(); l; l = g_list_next(l))
  {
    const char *key = ((const dt_metadata_t *)l->data)->tagname;
    const char *text = g_hash_table_lookup(fields, key);
    if(!text || !text[0]) continue;
    GList *own = dt_metadata_get(imgid, key, NULL);
    if(!own) dt_metadata_set_import(imgid, key, text);
    g_list_free_full(own, g_free);
  }
  dt_pthread_mutex_unlock(&darktable.metadata_threadsafe);
  g_hash_table_destroy(fields);
}

void dte_note_library_ahead(const dt_imgid_t imgid)
{
  gchar *sidecar = dte_sidecar_of(imgid);
  const int64_t time = _sidecar_time(sidecar);
  if(time > 0) _take_texts(imgid, sidecar);
  // without one, or with its disk not connected, the time it had when the
  // library knew it: -1 if it never did
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2(dt_database_get(darktable.db),
                              "UPDATE main.images SET write_timestamp = CASE WHEN ?2 > 0 THEN -?2"
                              " WHEN write_timestamp > 0 THEN -write_timestamp"
                              " WHEN write_timestamp < 0 THEN write_timestamp ELSE -1 END WHERE id = ?1", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  DT_DEBUG_SQLITE3_BIND_INT64(stmt, 2, time);
  sqlite3_step(stmt);
  sqlite3_finalize(stmt);
  g_free(sidecar);
}

void dte_note_sidecar_read(const dt_imgid_t imgid, const char *sidecar)
{
  const int64_t time = _sidecar_time(sidecar);
  if(time > 0) dt_image_set_write_timestamp(imgid, time);
}

// import an image, or find it in the library, which then takes over what
// its sidecar says (image.c, _image_import_internal), unless it is ahead
static dt_imgid_t _import(const char *path, const char *sidecar)
{
  // dt_film_new() needs a zeroed film: it holds a mutex
  dt_film_t film;
  dt_film_init(&film);
  gchar *directory = g_path_get_dirname(path);
  gchar *name = g_path_get_basename(path);
  const dt_filmid_t filmid = dt_film_new(&film, directory);
  // the setting for a new photo's stars is used too for one the library has
  // whose sidecar tells none, another application's: it keeps its own
  const dt_imgid_t known = dt_image_get_id(filmid, name);
  const int before = dte_rating_bits(known);
  if(before > 0) dt_conf_set_int("ui_last/import_initial_rating", before & DT_VIEW_RATINGS_MASK);
  const gboolean ahead = _library_is_ahead(known, sidecar);
  gchar *edit = dte_edit_name(known, FALSE);
  darktable.prefer_library_history = ahead;
  const dt_imgid_t imgid = dte_library_import(filmid, path);
  darktable.prefer_library_history = FALSE;
  dt_conf_set_int("ui_last/import_initial_rating", 0);
  if(!ahead && dt_is_valid_imgid(imgid)) dte_note_sidecar_read(imgid, sidecar);
  // another edit may leave it another size
  gchar *now = dte_edit_name(imgid, FALSE);
  if(dt_is_valid_imgid(known) && g_strcmp0(edit, now)) dte_set_final_size(imgid, 0, 0);
  g_free(now);
  g_free(edit);
  // a sidecar cannot tell the stars of a rejected photo
  if(before > 0 && before & DT_IMAGE_REJECTED && dte_rating_bits(imgid) == DT_IMAGE_REJECTED)
    dte_set_rating_bits(imgid, before);
  g_free(name);
  g_free(directory);
  dt_film_cleanup(&film);
  return imgid;
}

// of a photo in use
static dte_session *_new_session(const dt_imgid_t imgid)
{
  dte_session *s = calloc(1, sizeof(dte_session));
  s->imgid = imgid;
  dte_use_again(imgid);
  g_mutex_init(&s->lock);
  g_mutex_init(&s->render_lock);
  g_mutex_init(&s->hist_lock);

  // as dt_dev_image() does: the pipes exist, but nothing signals a GUI
  dt_dev_init(&s->dev, TRUE);
  s->dev.gui_attached = FALSE;
  return s;
}

// a pipe's cache.mem_fraction for so many MB
static size_t _cache_fraction(const size_t mb)
{
  return MAX(1, dt_get_available_mem() / (mb * DT_MEGA));
}

// once its history has been read: what rendering needs
static void _ready(dte_session *s)
{
  dt_develop_t *dev = &s->dev;
  dev->full.zoom = DT_ZOOM_FIT;
  dev->full.ppd = 1.0;
  dev->full.dpi = 72.0;
  dev->full.dpi_factor = 1.0;
  dev->full.color_assessment = FALSE;

  // as dt_dev_init() makes dev->full's: the same kind of pipe, so that
  // modules render a draft as they render the full view, with a cache of
  // its own. it builds its nodes at its first pass (dt_dev_process_image_job
  // runs a loading pipe's dt_dev_pixelpipe_create_nodes), then takes every
  // module's params from the history
  s->draft_port = dev->full;
  s->draft_port.pipe = malloc(sizeof(dt_dev_pixelpipe_t));
  dt_dev_pixelpipe_init(s->draft_port.pipe);
  s->draft_port.pipe->window = DT_COLORSPACE_DISPLAY;
  // the cache trims its pipe to a fraction of the memory available
  // (dt_dev_pixelpipe_cache_checkmem): an eighth, 1.5 GB here, which a
  // drag fills with dozens of draft outputs no later pass reads. a few
  // lines are all drafts use, the edited module's input among them
  s->draft_port.pipe->cache.mem_fraction = _cache_fraction(_DRAFT_CACHE_MB);
  s->draft_port.pipe->loading = TRUE;
  s->draft_port.pipe->changed |= DT_DEV_PIPE_SYNCH;

  // dt_dev_init() made the preview pipe; dt_dev_load_image() marked it
  // loading. its cache, as the draft pipe's, keeps a few lines
  dev->preview_pipe->cache.mem_fraction = _cache_fraction(_PREVIEW_CACHE_MB);

  s->width = 1024;
  s->height = 768;
  s->viewport_changed = TRUE;
  // fit, as dte_session_set_zoom() names it
  s->zoom_x = s->zoom_y = 0.5f;
  s->draft = 1.0f;
  s->checkpoints = g_hash_table_new_full(g_int64_hash, g_int64_equal, g_free, _checkpoint_free);
  s->next_checkpoint = 1;
  s->histograms = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
}

// names what a history does to a photo's size: the last items of the modules
// that change it
static dt_hash_t _geometry_of(const GList *history, const int end)
{
  static const char *const ops[] = { "rawprepare", "flip", "ashift", "crop", "clipping", "borders", "enlargecanvas",
                                     "rotatepixels", "scalepixels" };
  dt_hash_t hash = DT_INITHASH;
  for(size_t i = 0; i < G_N_ELEMENTS(ops); i++)
  {
    // of several borders, the one changed last
    const dt_dev_history_item_t *last = NULL;
    const GList *l = history;
    for(int n = 0; l && n < end; l = g_list_next(l), n++)
    {
      const dt_dev_history_item_t *h = l->data;
      if(!strcmp(h->op_name, ops[i])) last = h;
    }
    if(!last) continue;
    hash = dt_hash(hash, ops[i], strlen(ops[i]));
    hash = dt_hash(hash, &last->enabled, sizeof(last->enabled));
    hash = dt_hash(hash, last->params, last->module->params_size);
  }
  return hash;
}

// its proportions without the sensor's margins, which only a decoded photo
// tells, if the import had them wrong
static void _take_decoded_size(const dt_imgid_t imgid)
{
  g_mutex_lock(&dte_library_write_lock);
  const dt_image_t *img = dt_image_cache_get(imgid, 'r');
  const gboolean turned = img && img->orientation > 0 && img->orientation & ORIENTATION_SWAP_XY;
  const int w = !img ? 0 : turned ? img->p_height : img->p_width;
  const int h = !img ? 0 : turned ? img->p_width : img->p_height;
  const gboolean wrong = w > 0 && h > 0 && fabs((double)w / h / img->aspect_ratio - 1.0) > 0.01
                         && !feqf(img->aspect_ratio, dt_usable_aspect((float)w / h), 0.001f);
  if(img) dt_image_cache_read_release(img);
  if(wrong) dt_image_set_aspect_ratio_to(imgid, (float)w / h, FALSE);
  g_mutex_unlock(&dte_library_write_lock);
}

// the photos with a session that saves, by how many. with the write lock held
static GHashTable *_opened;

gboolean dte_is_open(const dt_imgid_t imgid)
{
  return _opened && g_hash_table_contains(_opened, GINT_TO_POINTER(imgid));
}

static void _count_open(const dt_imgid_t imgid, const int more)
{
  if(!_opened) _opened = g_hash_table_new(NULL, NULL);
  const int count = GPOINTER_TO_INT(g_hash_table_lookup(_opened, GINT_TO_POINTER(imgid))) + more;
  if(count > 0)
    g_hash_table_insert(_opened, GINT_TO_POINTER(imgid), GINT_TO_POINTER(count));
  else
    g_hash_table_remove(_opened, GINT_TO_POINTER(imgid));
}

// a session of a photo in the library that is decoded and held
static dte_session *_open(const dt_imgid_t imgid)
{
  _take_decoded_size(imgid);

  dte_session *s = _new_session(imgid);
  dt_develop_t *dev = &s->dev;
  dte_loading loading;
  dte_begin_loading(&loading, imgid);
  _count_open(imgid, 1);
  dt_dev_load_image(dev, imgid);
  dte_end_loading(&loading);
  // dt_dev_load_image() reads the history without replaying it into the
  // modules' params
  dt_dev_pop_history_items_ext(dev, dev->history_end);

  _ready(s);
  // an image the library holds no edit of (dt_image_altered(), as the
  // lighttable marks one) starts where it opened
  dt_pthread_mutex_lock(&dev->history_mutex);
  _note_edit(s, !dt_image_altered(imgid));
  s->saved_geometry = _geometry_of(dev->history, dev->history_end);
  dt_pthread_mutex_unlock(&dev->history_mutex);
  return s;
}

dte_session *dte_session_open_photo(const int image)
{
  if(!_initialized || !dte_begin_use(image)) return NULL;
  char path[PATH_MAX] = { 0 };
  gboolean from_cache = FALSE;
  dt_image_full_path(image, path, sizeof(path), &from_cache);
  if(!g_file_test(path, G_FILE_TEST_IS_REGULAR))
  {
    dte_end_use(image);
    return NULL;
  }
  dt_mipmap_buffer_t raw;
  const gboolean loaded = dte_hold_decoded(image, &raw);
  dte_session *s = loaded ? _open(image) : NULL;
  if(loaded)
    dte_release_decoded(&raw);
  else
    dte_release_failed(image, &raw);
  dte_end_use(image);
  return s;
}

dte_session *dte_session_open(const char *path)
{
  if(!_initialized || !path || !g_file_test(path, G_FILE_TEST_IS_REGULAR))
    return NULL;

  // darktable imports any file with a raw's extension. decode it now, so
  // one that is not an image fails here rather than rendering nothing; the
  // first render then finds the buffer in the mipmap cache. a failed load
  // may still hand back a placeholder buffer, so the status decides. one
  // the library has is held before its sidecar is read again: a thumbnail's
  // decoding would take that back (dte_hold_decoded())
  dt_mipmap_buffer_t raw;
  gboolean loaded = FALSE;
  g_mutex_lock(&dte_library_write_lock);
  const dt_imgid_t known = dte_photo_at(path);
  char own[PATH_MAX] = { 0 };
  if(dt_is_valid_imgid(known) && !dt_is_valid_imgid(dt_image_get_id_full_path(path)))
  {
    // the library has it by another way there
    gboolean from_cache = FALSE;
    dt_image_full_path(known, own, sizeof(own), &from_cache);
    path = own;
  }
  g_mutex_unlock(&dte_library_write_lock);
  // it may be going just now
  if(dt_is_valid_imgid(known) && !dte_begin_use(known)) return NULL;
  if(dt_is_valid_imgid(known)) loaded = dte_hold_decoded(known, &raw);
  int width = 0, height = 0;
  const gboolean has_preview = !dt_is_valid_imgid(known) && dte_preview_size(path, &width, &height);

  g_mutex_lock(&dte_library_write_lock);
  // the import may write a sidecar (image.c, dt_image_synch_all_xmp). a photo
  // that had none is left without: it gets one with its first edit, _save()'s.
  // darktable's own setting for that, write_sidecar_files "after edit", would
  // delete the sidecar of a photo without an edit, and what others wrote in
  // it. one that is there with the lock held was written on purpose
  gchar *sidecar = g_strconcat(path, ".xmp", NULL);
  const gboolean had = g_file_test(sidecar, G_FILE_TEST_EXISTS);
  gchar *directory = g_path_get_dirname(path);
  const gboolean had_folder = dt_is_valid_filmid(dt_film_get_id(directory));
  g_free(directory);
  // it may have been added meanwhile
  const gboolean is_new = !dt_is_valid_imgid(known) && !dt_is_valid_imgid(dte_photo_at(path));
  const dt_imgid_t imgid = _import(path, sidecar);
  if(!had) g_unlink(sidecar);
  g_free(sidecar);
  if(has_preview && dt_is_valid_imgid(imgid)) dte_take_preview_size(imgid, width, height);
  g_mutex_unlock(&dte_library_write_lock);
  if(imgid != known)
  {
    if(dt_is_valid_imgid(known))
    {
      dte_release_decoded(&raw);
      dte_end_use(known);
    }
    if(!dt_is_valid_imgid(imgid) || !dte_begin_use(imgid)) return NULL;
    loaded = dte_hold_decoded(imgid, &raw);
  }
  if(!loaded)
  {
    if(!dt_is_valid_imgid(imgid)) return NULL;
    dte_release_failed(imgid, &raw);
    dte_end_use(imgid);
    if(is_new) dte_library_take_back(imgid, !had_folder);
    return NULL;
  }

  dte_session *s = _open(imgid);
  dte_release_decoded(&raw);
  dte_end_use(imgid);
  return s;
}

static void _pending_free(gpointer data)
{
  _pending_t *p = data;
  if(p->kind == _KIND_COPY) dte_copied_free(p->data);
  g_free(p->op);
  g_free(p->field);
  g_free(p->text);
  g_free(p);
}

// apply what is queued. a batch being queued is applied whole: holds are
// brief, as a batch is queued at once. call with s->render_lock held
static void _apply_queued(dte_session *s)
{
  g_mutex_lock(&s->lock);
  while(s->held)
  {
    g_mutex_unlock(&s->lock);
    g_usleep(1000);
    g_mutex_lock(&s->lock);
  }
  GList *pending = _take_pending(s);
  g_mutex_unlock(&s->lock);
  _apply_pending(s, pending);
}

// the library holds this history. darktable's writers do not say whether
// they could write (a full disk)
gboolean dte_library_holds(const dt_imgid_t imgid, const dt_develop_t *dev)
{
  sqlite3_stmt *stmt;
  DT_DEBUG_SQLITE3_PREPARE_V2
    (dt_database_get(darktable.db),
     "SELECT h.operation, h.enabled, h.op_params, h.blendop_params, i.history_end"
     " FROM main.history AS h JOIN main.images AS i ON i.id = h.imgid"
     " WHERE h.imgid = ?1 ORDER BY h.num", -1, &stmt, NULL);
  DT_DEBUG_SQLITE3_BIND_INT(stmt, 1, imgid);
  gboolean same = stmt != NULL;
  const GList *l = dev->history;
  for(; same && l; l = g_list_next(l))
  {
    const dt_dev_history_item_t *h = l->data;
    same = sqlite3_step(stmt) == SQLITE_ROW
           && !g_strcmp0((const char *)sqlite3_column_text(stmt, 0), h->module->op)
           && sqlite3_column_int(stmt, 1) == h->enabled
           && sqlite3_column_bytes(stmt, 2) == h->module->params_size
           && !memcmp(sqlite3_column_blob(stmt, 2), h->params, h->module->params_size)
           && sqlite3_column_bytes(stmt, 3) == sizeof(dt_develop_blend_params_t)
           && !memcmp(sqlite3_column_blob(stmt, 3), h->blend_params, sizeof(dt_develop_blend_params_t))
           && sqlite3_column_int(stmt, 4) == dev->history_end;
  }
  if(same) same = sqlite3_step(stmt) == SQLITE_DONE;
  sqlite3_finalize(stmt);
  return same;
}

// the sidecar's xmp:Label, which other applications write, made to say what
// the library's color labels say. darktable leaves it as it is, but reads it
// before its own field (exif.cc, _exif_decode_xmp_data): a label changed
// here came back as it was. `text` is as dt_exif_xmp_write() writes it, a
// field without children an attribute. NULL: it needs no change
static gchar *_with_label(const char *text, const int labels)
{
  static const char *names[] = { "Red", "Yellow", "Green", "Blue", "Purple" };
  // in a tag: "<" is escaped everywhere else
  GRegex *regex = g_regex_new("(<rdf:Description\\b[^<>]*?)\\s+xmp:Label=\"([^\"]*)\"", 0, 0, NULL);
  GMatchInfo *match = NULL;
  gchar *changed = NULL;
  if(g_regex_match(regex, text, 0, &match))
  {
    gchar *label = g_match_info_fetch(match, 2);
    int says = 0;
    const char *want = NULL;
    for(int i = 0; i < DT_COLORLABELS_LAST; i++)
    {
      if(!strcmp(label, names[i])) says = 1 << i;
      if(labels == 1 << i) want = names[i];
    }
    if(says != labels)
    {
      gchar *with = want ? g_strdup_printf("\\1 xmp:Label=\"%s\"", want) : g_strdup("\\1");
      changed = g_regex_replace(regex, text, -1, 0, with, 0, NULL);
      g_free(with);
    }
    g_free(label);
  }
  g_match_info_free(match);
  g_regex_unref(regex);
  return changed;
}

static gboolean _write_text_file(const char *path, const char *text)
{
  FILE *f = g_fopen(path, "wb");
  if(!f) return FALSE;
  const gboolean written = fputs(text, f) >= 0;
  return !fclose(f) && written;
}

// write the image's sidecar from what the library holds, so that a crash
// or a full disk leaves the old one or the new one, whole.
// dt_exif_xmp_write() truncates the file it writes and does not notice a
// failed write: it is given a copy beside the sidecar, which then takes
// its place. a copy, as it keeps what other applications wrote there
gboolean dte_write_sidecar_to(const dt_imgid_t imgid, const char *path, const char *to)
{
  gchar *directory = g_path_get_dirname(to);
  gchar *name = g_path_get_basename(to);
  gchar *temp = g_strdup_printf("%s/.%s.part", directory, name);

  gchar *before = NULL, *after = NULL;
  gboolean failed = FALSE;
  // left by a crash
  g_unlink(temp);
  if(g_file_get_contents(path, &before, NULL, NULL))
  {
    GFile *from = g_file_new_for_path(path), *copy = g_file_new_for_path(temp);
    failed = !g_file_copy(from, copy, G_FILE_COPY_OVERWRITE | G_FILE_COPY_ALL_METADATA, NULL, NULL, NULL, NULL);
    g_object_unref(from);
    g_object_unref(copy);
  }
  failed = failed || dt_exif_xmp_write(imgid, temp, FALSE)
           || !g_file_get_contents(temp, &after, NULL, NULL);
  gchar *labeled = failed ? NULL : _with_label(after, dt_colorlabels_get_labels(imgid));
  if(labeled)
  {
    g_free(after);
    after = NULL;
    failed = !_write_text_file(temp, labeled) || !g_file_get_contents(temp, &after, NULL, NULL);
    g_free(labeled);
  }
  failed = failed || !g_str_has_suffix(g_strchomp(after), "</x:xmpmeta>");
  if(!failed && before && !strcmp(g_strchomp(before), after))
    g_unlink(temp);
  else if(!failed)
    failed = g_rename(temp, to) != 0;
  if(failed)
  {
    g_unlink(temp);
    dt_print(DT_DEBUG_ALWAYS, "[dtengine] could not write %s", to);
  }
  g_free(before);
  g_free(after);
  g_free(temp);
  g_free(name);
  g_free(directory);
  return failed;
}

gboolean dte_write_sidecar(const dt_imgid_t imgid)
{
  gchar *path = dte_sidecar_of(imgid);
  // the photo is gone from the library
  const gboolean failed = !strcmp(path, ".xmp") || dte_write_sidecar_to(imgid, path, path);
  if(!failed) dt_image_set_write_timestamp(imgid, _sidecar_time(path));
  g_free(path);
  return failed;
}

// darktable counts its transactions, and those it starts within ours are part
// of ours only if that is counted too. what ends one there does not say
// whether it could: ours has ended by then, and it is given an empty one
static void _count_out(void)
{
  sqlite3_exec(dt_database_get(darktable.db), "BEGIN", NULL, NULL, NULL);
  dt_database_release_transaction(darktable.db);
}

gboolean dte_begin(void)
{
  dt_database_start_transaction(darktable.db);
  if(!sqlite3_get_autocommit(dt_database_get(darktable.db))) return TRUE;
  _count_out();
  return FALSE;
}

void dte_rollback(void)
{
  // on a full disk SQLite may have done it by itself
  sqlite3 *db = dt_database_get(darktable.db);
  if(!sqlite3_get_autocommit(db)) sqlite3_exec(db, "ROLLBACK", NULL, NULL, NULL);
  _count_out();
}

gboolean dte_commit(void)
{
  // only its own result tells: that no transaction is open after it is so too
  // where it failed, and SQLite took all of it back
  sqlite3 *db = dt_database_get(darktable.db);
  if(sqlite3_exec(db, "COMMIT", NULL, NULL, NULL) != SQLITE_OK)
  {
    dt_print(DT_DEBUG_ALWAYS, "[dtengine] could not write to the library: %s", sqlite3_errmsg(db));
    dte_rollback();
    return FALSE;
  }
  _count_out();
  return TRUE;
}

gboolean dte_end(const gboolean ok)
{
  if(ok) return dte_commit();
  dte_rollback();
  return FALSE;
}

gboolean dte_run(const char *format, ...)
{
  va_list args;
  va_start(args, format);
  gchar *sql = g_strdup_vprintf(format, args);
  va_end(args);
  sqlite3 *db = dt_database_get(darktable.db);
  const gboolean done = sqlite3_exec(db, sql, NULL, NULL, NULL) == SQLITE_OK;
  if(!done) dt_print(DT_DEBUG_ALWAYS, "[dtengine] %s: %s", sqlite3_errmsg(db), sql);
  g_free(sql);
  return done;
}

// write the edit, or a checkpoint's if one is named, to the library and
// the sidecar, as darktable's darkroom saves (develop.c, _dev_auto_save()),
// if they do not hold it yet. only a copy of the history is made with the
// render and history locks held, in under 0.1 ms; writing takes 2 ms, and
// 20 for a history of 300 items
static int _save(dte_session *s, const uint64_t checkpoint)
{
  if(s->before) return 0;
  g_mutex_lock(&s->render_lock);
  _apply_queued(s);
  // another write is under way, maybe another image's: wait for it without
  // the render lock, then start over, as the edit may have moved on
  while(!g_mutex_trylock(&dte_library_write_lock))
  {
    g_mutex_unlock(&s->render_lock);
    g_mutex_lock(&dte_library_write_lock);
    g_mutex_unlock(&dte_library_write_lock);
    g_mutex_lock(&s->render_lock);
    _apply_queued(s);
  }
  // what dt_dev_write_history() reads of a develop
  dt_develop_t *copy = NULL;
  uint64_t change = s->saved;
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  g_mutex_lock(&s->lock);
  const _checkpoint_t *c = checkpoint ? g_hash_table_lookup(s->checkpoints, &checkpoint) : NULL;
  if(!checkpoint) change = s->change;
  else if(c && c->taken) change = c->change;
  if(change != s->saved)
  {
    copy = calloc(1, sizeof(dt_develop_t));
    copy->image_storage = s->dev.image_storage;
    copy->iop_order_version = s->dev.iop_order_version;
    copy->history = dt_history_duplicate(c ? c->history : s->dev.history);
    copy->history_end = c ? c->history_end : s->dev.history_end;
    copy->iop_order_list = dt_ioppr_iop_order_copy_deep(c ? c->iop_order_list : s->dev.iop_order_list);
  }
  // one that was let go is no edit any more
  int failed = checkpoint && !(c && c->taken) ? 3 : 0;
  g_mutex_unlock(&s->lock);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  g_mutex_unlock(&s->render_lock);

  if(copy)
  {
    // the items' modules live as long as the session
    gboolean written = dte_begin();
    if(written)
    {
      dte_note_library_ahead(s->imgid);
      dt_dev_write_history_ext(copy, s->imgid);
      written = dte_end(dte_library_holds(s->imgid, copy));
    }
    if(!written)
    {
      dt_print(DT_DEBUG_ALWAYS, "[dtengine] could not write the edit to the library");
      failed = 1;
    }
    else if(dte_write_sidecar(s->imgid))
      failed = 2;
    s->saved = failed ? _UNSAVED : change;
    const dt_hash_t geometry = _geometry_of(copy->history, copy->history_end);
    if(failed != 1 && geometry != s->saved_geometry)
    {
      dte_set_final_size(s->imgid, 0, 0);
      s->saved_geometry = geometry;
    }
    g_list_free_full(copy->history, dt_dev_free_history_item);
    dt_ioppr_iop_order_list_free(copy->iop_order_list);
    free(copy);
  }
  g_mutex_unlock(&dte_library_write_lock);
  return failed;
}

int dte_session_image_id(const dte_session *s)
{
  return s ? s->imgid : NO_IMGID;
}

int dte_image_write(const dt_imgid_t imgid, const dte_write write, gconstpointer data)
{
  gboolean written = dte_begin();
  if(written)
  {
    dte_note_library_ahead(imgid);
    written = dte_end(write(imgid, data));
  }
  if(!written)
  {
    dt_print(DT_DEBUG_ALWAYS, "[dtengine] could not write to the library");
    return 1;
  }
  return dte_write_sidecar(imgid) ? 2 : 0;
}

int dte_session_write(dte_session *s, const dte_write write, gconstpointer data)
{
  if(s->before) return 1;
  g_mutex_lock(&dte_library_write_lock);
  const int failed = dte_image_write(s->imgid, write, data);
  if(failed == 2) s->saved = _UNSAVED;
  g_mutex_unlock(&dte_library_write_lock);
  return failed;
}

int dte_session_save(dte_session *s)
{
  return s ? _save(s, 0) : 1;
}

int dte_session_save_checkpoint(dte_session *s, const uint64_t checkpoint)
{
  return s && checkpoint ? _save(s, checkpoint) : 1;
}

void dte_session_close(dte_session *s)
{
  if(!s) return;
  // a histogram pass ends first
  g_mutex_lock(&s->hist_lock);
  _save(s, 0);
  if(!s->before)
  {
    g_mutex_lock(&dte_library_write_lock);
    _count_open(s->imgid, -1);
    g_mutex_unlock(&dte_library_write_lock);
  }
  g_mutex_lock(&s->render_lock);
  // before the modules its nodes belong to are gone
  dt_dev_pixelpipe_cleanup(s->draft_port.pipe);
  free(s->draft_port.pipe);
  // dt_dev_cleanup() frees the modules of dev.iop and dev.alliop: the
  // retired ones not brought back go to the latter, once each
  for(GList *l = s->retired; l; l = g_list_next(l))
    if(!g_list_find(s->dev.iop, l->data) && !g_list_find(s->dev.alliop, l->data))
      s->dev.alliop = g_list_append(s->dev.alliop, l->data);
  g_list_free(s->retired);
  dt_dev_cleanup(&s->dev);
  g_mutex_unlock(&s->render_lock);
  g_list_free_full(s->pending, _pending_free);
  g_hash_table_destroy(s->checkpoints);
  g_hash_table_destroy(s->histograms);
  g_mutex_clear(&s->lock);
  g_mutex_clear(&s->render_lock);
  g_mutex_unlock(&s->hist_lock);
  g_mutex_clear(&s->hist_lock);
  dte_end_use(s->imgid);
  free(s);
}

void dte_session_set_zoom(dte_session *s, float scale, float x, float y)
{
  if(!s) return;
  if(scale <= 0.0f) x = y = 0.5f;
  g_mutex_lock(&s->lock);
  if(scale != s->zoom_scale || x != s->zoom_x || y != s->zoom_y)
  {
    s->zoom_scale = scale;
    s->zoom_x = x;
    s->zoom_y = y;
    s->zoom_changed = TRUE;
    s->generation++;
  }
  g_mutex_unlock(&s->lock);
}

// the view darktable's darkroom keeps in its viewport: how much of the
// image the next pass renders, and at what scale. ppd is 1, so the scale
// is in the viewport's pixels
static void _apply_zoom(dt_dev_viewport_t *port, const float scale, const float x, const float y)
{
  const gboolean fit = scale <= 0.0f;
  dt_pthread_mutex_lock(&darktable.control->global_mutex);
  port->zoom = fit ? DT_ZOOM_FIT : DT_ZOOM_FREE;
  port->zoom_scale = fit ? 1.0f : scale;
  port->closeup = 0;
  dt_pthread_mutex_unlock(&darktable.control->global_mutex);
  // the position only, in the processed image's fractions from its
  // center: it is taken back to input pixels, where darktable keeps it,
  // and clamped to keep the viewport on the image. the scale is set
  // above, so moving does not also adjust for a pointer
  dt_dev_zoom_move(port, fit ? DT_ZOOM_FIT : DT_ZOOM_POSITION, 1.0f, 0,
                   x - 0.5f, y - 0.5f, FALSE);
  port->pipe->changed |= DT_DEV_PIPE_ZOOMED;
}

// the draft viewport shows what the full one does, at a fraction of its
// scale. the position is copied as darktable keeps it, in input pixels,
// which both pipes share: converting it from fractions as _apply_zoom()
// does takes the pipe's nodes, and the draft pipe has none before its
// first pass
static void _follow_zoom(dt_dev_viewport_t *draft, const dt_dev_viewport_t *full,
                         const float fraction)
{
  dt_pthread_mutex_lock(&darktable.control->global_mutex);
  draft->zoom = full->zoom;
  draft->zoom_scale = full->zoom == DT_ZOOM_FIT ? 1.0f : full->zoom_scale * fraction;
  draft->closeup = 0;
  draft->zoom_x = full->zoom_x;
  draft->zoom_y = full->zoom_y;
  dt_pthread_mutex_unlock(&darktable.control->global_mutex);
  draft->pipe->changed |= DT_DEV_PIPE_ZOOMED;
}

// a piece's processed_roi_out, which the transforms read the scale of the
// run that last computed it from (flip's mirror axis): they change with a
// pass at another scale
typedef struct _piece_roi_t
{
  const dt_dev_pixelpipe_iop_t *piece;
  dt_iop_roi_t roi;
} _piece_roi_t;

// every piece's processed_roi_out. history mutex held
static GArray *_piece_rois(const dt_dev_pixelpipe_t *pipe)
{
  GArray *rois = g_array_new(FALSE, FALSE, sizeof(_piece_roi_t));
  for(const GList *l = pipe->nodes; l; l = g_list_next(l))
  {
    const dt_dev_pixelpipe_iop_t *p = l->data;
    const _piece_roi_t saved = { p, p->processed_roi_out };
    g_array_append_val(rois, saved);
  }
  return rois;
}

// put back processed_roi_out as _piece_rois() saved it; a piece made since
// had none. history mutex held
static void _set_piece_rois(dt_dev_pixelpipe_t *pipe, const GArray *rois)
{
  for(GList *l = pipe->nodes; l; l = g_list_next(l))
  {
    dt_dev_pixelpipe_iop_t *p = l->data;
    dt_iop_roi_t roi = { 0 };
    for(guint i = 0; i < rois->len; i++)
    {
      const _piece_roi_t *saved = &g_array_index(rois, _piece_roi_t, i);
      if(saved->piece == p) roi = saved->roi;
    }
    p->processed_roi_out = roi;
  }
}

// how far a pass at scale has moved the picture from where a pass at
// full resolution puts it, in full resolution pixels: flip mirrors scaled
// pixels about the last scaled pixel, which is not the full size image's
// last pixel (_mirror_axis() in flip.c), and its transform says so. the
// modules after it carry the shift on. as _picture_shift() in overlay.c,
// over the whole pipe: flip's transform asked at the pass's scale, its
// processed_roi_out kept from the run that last computed it. history
// mutex held
static void _picture_shift(dt_dev_pixelpipe_t *pipe, const float scale, float *dx, float *dy)
{
  *dx = *dy = 0.0f;
  // a point of flip's output and the same point moved by the shift
  float DT_ALIGNED_ARRAY v[4] = { 0.0f };
  gboolean found = FALSE;
  for(const GList *l = pipe->nodes; l; l = g_list_next(l))
  {
    dt_dev_pixelpipe_iop_t *p = l->data;
    if(found && p->enabled && dt_iop_module_is_finalscale(p->module)) break;
    if(!p->enabled || !p->data || !p->module->distort_transform) continue;
    if(found)
    {
      p->module->distort_transform(p->module, p, v, 2);
      continue;
    }
    if(!dt_iop_module_is(p->module, "flip") || p->iscale > 1.0f) continue;
    dt_dev_pixelpipe_iop_t at = *p;
    at.processed_roi_out.scale = scale;
    float DT_ALIGNED_ARRAY c[4] = { 0.0f, 0.0f, p->buf_in.width - 1.0f, p->buf_in.height - 1.0f };
    p->module->distort_transform(p->module, &at, c, 2);
    const float sx = MIN(c[0], c[2]), sy = MIN(c[1], c[3]);
    if(sx == 0.0f && sy == 0.0f) break;
    v[0] = 0.5f * p->buf_out.width;
    v[1] = 0.5f * p->buf_out.height;
    v[2] = v[0] + sx;
    v[3] = v[1] + sy;
    found = TRUE;
  }
  if(found)
  {
    *dx = v[2] - v[0];
    *dy = v[3] - v[1];
  }
}

// where the pass just run lies in the image. its region is not kept, only
// its center taken back to the input image (zoom_pos), through the
// transforms as they stood before the pass: before_pass, the pieces' rois
// then. brought forward through those same transforms it is the region's
// center again, exactly. recomputed from the viewport through the
// transforms after the pass instead, the region came out up to several
// pixels off after a zoom of a mirrored image
static void _rendered_region(dt_develop_t *dev, dt_dev_pixelpipe_t *pipe, const GArray *before_pass,
                             dte_frame *out, const dt_frame_t *frame)
{
  const dt_frame_geometry_t *g = dt_frame_geometry(frame);
  const float scale = g->scale;
  const int pipe_width = scale * pipe->processed_width;
  const int pipe_height = scale * pipe->processed_height;
  const float iscale = pipe->iscale > 0.0f ? pipe->iscale : 1.0f;
  float DT_ALIGNED_ARRAY center[2] = { g->zoom_pos[0] / iscale, g->zoom_pos[1] / iscale };
  float dx, dy;
  dt_pthread_mutex_lock(&dev->history_mutex);
  GArray *after_pass = _piece_rois(pipe);
  _set_piece_rois(pipe, before_pass);
  dt_dev_distort_transform_plus(dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL_GEOMETRY, center, 1);
  _set_piece_rois(pipe, after_pass);
  g_array_free(after_pass, TRUE);
  _picture_shift(pipe, scale, &dx, &dy);
  dt_pthread_mutex_unlock(&dev->history_mutex);
  out->x = CLAMP((int)lroundf(center[0] * scale - 0.5f * g->width), 0, MAX(0, pipe_width - g->width));
  out->y = CLAMP((int)lroundf(center[1] * scale - 0.5f * g->height), 0, MAX(0, pipe_height - g->height));
  out->scale = scale;
  out->image_width = pipe->processed_width;
  out->image_height = pipe->processed_height;
  // the pipe's pixel (x, y) samples the full resolution image at the point
  // (x, y) / scale (dt_interpolation_resample() centers its kernel there),
  // the center of full resolution pixel (x, y) / scale, moved by the
  // shift; the frame's pixels are drawn as squares 1 / scale wide around
  // their centers
  out->left = (out->x - 0.5) / scale + 0.5 - dx;
  out->top = (out->y - 0.5) / scale + 0.5 - dy;
}

// how the pass just run turned the image: the orientation module's
// committed orientation, which is its params struct alone
// (flip.c:44-49, dt_iop_flip_data_t), autodetect resolved
// (commit_params, flip.c:491-494). a piece commit_params switched off for
// ORIENTATION_NONE, or a module switched off, turns nothing
static int _pass_orientation(const dt_dev_pixelpipe_t *pipe)
{
  for(const GList *n = pipe->nodes; n; n = g_list_next(n))
  {
    const dt_dev_pixelpipe_iop_t *piece = n->data;
    if(!strcmp(piece->module->op, "flip"))
      return piece->enabled && piece->data ? *(const dt_image_orientation_t *)piece->data : 0;
  }
  return 0;
}

void dte_session_set_viewport(dte_session *s, int width, int height)
{
  if(!s || width <= 0 || height <= 0) return;
  g_mutex_lock(&s->lock);
  if(width != s->width || height != s->height)
  {
    s->width = width;
    s->height = height;
    s->viewport_changed = TRUE;
    s->generation++;
  }
  g_mutex_unlock(&s->lock);
}

void dte_session_set_draft(dte_session *s, float fraction)
{
  if(!s || !(fraction > 0.0f)) return;
  fraction = MIN(fraction, 1.0f);
  g_mutex_lock(&s->lock);
  if(fraction != s->draft)
  {
    s->draft = fraction;
    // the draft viewport and its zoom scale both shrink by it
    s->draft_changed = TRUE;
  }
  g_mutex_unlock(&s->lock);
}

// an instance of a module. the list changes as instances are made and
// removed, which the render thread does under the history mutex (which is
// recursive); a module itself stays until the session closes, so the one
// returned can be used after the lock is let go
static dt_iop_module_t *_module(dte_session *s, const char *op, const int instance)
{
  if(!op || instance < 0) return NULL;
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  dt_iop_module_t *m = dt_iop_get_module_by_op_priority(s->dev.iop, op, instance);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return m;
}

// the module whose params a queued change is checked against: an instance,
// or for the newest, which may not be made yet, the first
static dt_iop_module_t *_checked_module(dte_session *s, const char *op, const int instance)
{
  return _module(s, op, instance == DTE_NEWEST_INSTANCE ? 0 : instance);
}

static gboolean _is_number(const dt_introspection_type_t t)
{
  switch(t)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:
    case DT_INTROSPECTION_TYPE_DOUBLE:
    case DT_INTROSPECTION_TYPE_INT:
    case DT_INTROSPECTION_TYPE_UINT:
    case DT_INTROSPECTION_TYPE_INT8:
    case DT_INTROSPECTION_TYPE_UINT8:
    case DT_INTROSPECTION_TYPE_SHORT:
    case DT_INTROSPECTION_TYPE_USHORT:
    case DT_INTROSPECTION_TYPE_BOOL:
    case DT_INTROSPECTION_TYPE_ENUM:
      return TRUE;
    default:
      return FALSE;
  }
}

// a number inside a top-level array, named by its path: "name[index]"
// for an array of numbers (negadoctor's "Dmin[1]"), and on through
// nested arrays and structs, "name[i][j].member" (tonecurve's
// "tonecurve[0][2].x"). the number's description, and its offset from
// the array's start, or NULL for any other name. introspection describes
// every element of an array as its first, "name[0]", so the offset is
// worked out here
static dt_introspection_field_t *_element(dt_iop_module_t *m, const char *field, size_t *offset)
{
  const size_t base_len = strcspn(field, "[.");
  if(field[base_len] != '[') return NULL;
  gchar *base = g_strndup(field, base_len);
  dt_introspection_field_t *f = m->so->get_f(base);
  g_free(base);
  if(!f || f->header.type != DT_INTROSPECTION_TYPE_ARRAY) return NULL;
  size_t at = 0;
  for(const char *c = field + base_len; *c;)
  {
    if(*c == '[')
    {
      gchar *end = NULL;
      const guint64 i = g_ascii_strtoull(c + 1, &end, 10);
      if(f->header.type != DT_INTROSPECTION_TYPE_ARRAY || end == c + 1 || *end != ']'
         || i >= f->Array.count)
        return NULL;
      f = f->Array.field;
      at += i * f->header.size;
      c = end + 1;
    }
    else if(*c == '.')
    {
      if(f->header.type != DT_INTROSPECTION_TYPE_STRUCT) return NULL;
      const size_t len = strcspn(c + 1, "[.");
      dt_introspection_field_t *member = NULL;
      for(dt_introspection_field_t **e = f->Struct.fields; e && *e && !member; e++)
        if(strlen((*e)->header.field_name) == len && !strncmp((*e)->header.field_name, c + 1, len))
          member = *e;
      if(!member) return NULL;
      // the members' offsets are from the params' start, as the struct's is
      at += member->header.offset - f->header.offset;
      f = member;
      c += 1 + len;
    }
    else
      return NULL;
  }
  if(!_is_number(f->header.type)) return NULL;
  *offset = at;
  return f;
}

// a scalar field of the module's params, by name, or a number inside an
// array, by its path (_element)
static dt_introspection_field_t *_field(dt_iop_module_t *m, const char *field)
{
  if(!m || !field || !m->so->have_introspection) return NULL;
  size_t offset;
  if(field[strcspn(field, "[.")]) return _element(m, field, &offset);
  dt_introspection_field_t *f = m->so->get_f(field);
  return f && _is_number(f->header.type) ? f : NULL;
}

// where _field()'s value lives in a params struct (m->params or
// m->default_params)
static void *_field_ptr(dt_iop_module_t *m, void *params, const char *field)
{
  const size_t base_len = strcspn(field, "[.");
  if(!field[base_len]) return m->so->get_p(params, field);
  size_t offset;
  if(!_element(m, field, &offset)) return NULL;
  // get_p() takes the array's name, not an element's
  gchar *base = g_strndup(field, base_len);
  uint8_t *array = m->so->get_p(params, base);
  g_free(base);
  return array + offset;
}

// a char array: a file name or other text, nul-terminated within it
static gboolean _is_text(const dt_introspection_field_t *f)
{
  return f->header.type == DT_INTROSPECTION_TYPE_ARRAY
      && f->Array.type == DT_INTROSPECTION_TYPE_CHAR;
}

static dt_introspection_field_t *_text_field(dt_iop_module_t *m, const char *field)
{
  if(!m || !field || !m->so->have_introspection) return NULL;
  dt_introspection_field_t *f = m->so->get_f(field);
  return f && _is_text(f) ? f : NULL;
}

// a field's range, or for bool and enum none: lo > hi
static void _range(const dt_introspection_field_t *f, double *lo, double *hi, double *def)
{
  *lo = 1.0;
  *hi = 0.0;
  switch(f->header.type)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:  *lo = f->Float.Min;  *hi = f->Float.Max;  *def = f->Float.Default;  break;
    case DT_INTROSPECTION_TYPE_DOUBLE: *lo = f->Double.Min; *hi = f->Double.Max; *def = f->Double.Default; break;
    case DT_INTROSPECTION_TYPE_INT:    *lo = f->Int.Min;    *hi = f->Int.Max;    *def = f->Int.Default;    break;
    case DT_INTROSPECTION_TYPE_UINT:   *lo = f->UInt.Min;   *hi = f->UInt.Max;   *def = f->UInt.Default;   break;
    case DT_INTROSPECTION_TYPE_INT8:   *lo = f->Int8.Min;   *hi = f->Int8.Max;   *def = f->Int8.Default;   break;
    case DT_INTROSPECTION_TYPE_UINT8:  *lo = f->UInt8.Min;  *hi = f->UInt8.Max;  *def = f->UInt8.Default;  break;
    case DT_INTROSPECTION_TYPE_SHORT:  *lo = f->Short.Min;  *hi = f->Short.Max;  *def = f->Short.Default;  break;
    case DT_INTROSPECTION_TYPE_USHORT: *lo = f->UShort.Min; *hi = f->UShort.Max; *def = f->UShort.Default; break;
    case DT_INTROSPECTION_TYPE_BOOL:   *def = f->Bool.Default; break;
    case DT_INTROSPECTION_TYPE_ENUM:   *def = f->Enum.Default; break;
    default: *def = 0.0; break;
  }
}

static double _read(const dt_introspection_field_t *f, const void *p)
{
  switch(f->header.type)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:  return *(const float *)p;
    case DT_INTROSPECTION_TYPE_DOUBLE: return *(const double *)p;
    case DT_INTROSPECTION_TYPE_INT:    return *(const int *)p;
    case DT_INTROSPECTION_TYPE_UINT:   return *(const unsigned int *)p;
    case DT_INTROSPECTION_TYPE_INT8:   return *(const int8_t *)p;
    case DT_INTROSPECTION_TYPE_UINT8:  return *(const uint8_t *)p;
    case DT_INTROSPECTION_TYPE_SHORT:  return *(const short *)p;
    case DT_INTROSPECTION_TYPE_USHORT: return *(const unsigned short *)p;
    case DT_INTROSPECTION_TYPE_BOOL:   return *(const gboolean *)p ? 1.0 : 0.0;
    case DT_INTROSPECTION_TYPE_ENUM:   return *(const int *)p;
    default: return 0.0;
  }
}

static void _write(const dt_introspection_field_t *f, void *p, const double v)
{
  switch(f->header.type)
  {
    case DT_INTROSPECTION_TYPE_FLOAT:  *(float *)p = v; break;
    case DT_INTROSPECTION_TYPE_DOUBLE: *(double *)p = v; break;
    case DT_INTROSPECTION_TYPE_INT:    *(int *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_UINT:   *(unsigned int *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_INT8:   *(int8_t *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_UINT8:  *(uint8_t *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_SHORT:  *(short *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_USHORT: *(unsigned short *)p = lround(v); break;
    case DT_INTROSPECTION_TYPE_BOOL:   *(gboolean *)p = v != 0.0; break;
    case DT_INTROSPECTION_TYPE_ENUM:   *(int *)p = lround(v); break;
    default: break;
  }
}

// a value the field can hold: in range, or one of the enum's values. *v
// becomes the value as _write() stores it, so that what is queued is what
// a read gives back once it is applied
static gboolean _valid(const dt_introspection_field_t *f, double *v)
{
  if(isnan(*v)) return FALSE;
  if(f->header.type == DT_INTROSPECTION_TYPE_ENUM)
  {
    for(const dt_introspection_type_enum_tuple_t *e = f->Enum.values; e && e->name; e++)
      if(e->value == round(*v))
      {
        *v = e->value;
        return TRUE;
      }
    return FALSE;
  }
  if(f->header.type == DT_INTROSPECTION_TYPE_BOOL)
  {
    *v = *v != 0.0 ? 1.0 : 0.0;
    return TRUE;
  }
  double lo, hi, def;
  _range(f, &lo, &hi, &def);
  if(lo <= hi) *v = CLAMP(*v, lo, hi);
  if(f->header.type != DT_INTROSPECTION_TYPE_FLOAT && f->header.type != DT_INTROSPECTION_TYPE_DOUBLE)
    *v = round(*v);
  return TRUE;
}

static gboolean _is(const _pending_t *p, const char *op, const int instance, const char *field)
{
  return (p->kind == _KIND_VALUE || p->kind == _KIND_ENABLED) && p->instance == instance
    && !strcmp(p->op, op) && !g_strcmp0(p->field, field);
}

static void _queue(dte_session *s, const _kind_t kind, const char *op, const int instance,
                   const char *field, const double value, const char *text)
{
  g_mutex_lock(&s->lock);
  // a newer value replaces a queued one for the same field, unless an undo
  // mark lies between them: the change before it belongs to the step it
  // ends. a change to instances, which can renumber them, ends a step too
  GList *same = NULL;
  for(GList *l = s->pending; l && !_ends_step(kind); l = g_list_next(l))
  {
    const _pending_t *p = l->data;
    if(_ends_step(p->kind))
      same = NULL;
    else if(_is(p, op, instance, field))
      same = l;
  }
  if(same)
  {
    _pending_t *p = same->data;
    p->value = value;
    g_free(p->text);
    p->text = g_strdup(text);
    // to the end: a value switches its module on, so that one queued before
    // the module was switched off must not come after that
    s->pending = g_list_remove_link(s->pending, same);
    s->pending = g_list_concat(s->pending, same);
  }
  else
  {
    _pending_t *p = g_new0(_pending_t, 1);
    p->kind = kind;
    p->op = g_strdup(op);
    p->instance = instance;
    p->field = g_strdup(field);
    p->value = value;
    p->text = g_strdup(text);
    s->pending = g_list_append(s->pending, p);
  }
  s->generation++;
  g_mutex_unlock(&s->lock);
}

// the latest change queued for a field, or being applied. a queued restore is
// not seen: the value it brings back is read once it is applied. call with
// s->lock held
static const _pending_t *_latest(const dte_session *s, const char *op, const int instance, const char *field)
{
  const _pending_t *latest = NULL;
  GList *const queues[] = { s->applying, s->pending };
  for(size_t i = 0; i < G_N_ELEMENTS(queues); i++)
    for(GList *l = queues[i]; l; l = g_list_next(l))
      if(_is(l->data, op, instance, field)) latest = l->data;
  return latest;
}

static gboolean _queued(dte_session *s, const char *op, const int instance, const char *field,
                        double *value)
{
  g_mutex_lock(&s->lock);
  const _pending_t *p = _latest(s, op, instance, field);
  if(p) *value = p->value;
  g_mutex_unlock(&s->lock);
  return p != NULL;
}

// a copy of the text queued for a field, or NULL
static gchar *_queued_text(dte_session *s, const char *op, const int instance, const char *field)
{
  g_mutex_lock(&s->lock);
  const _pending_t *p = _latest(s, op, instance, field);
  gchar *text = p ? g_strdup(p->text) : NULL;
  g_mutex_unlock(&s->lock);
  return text;
}

int dte_session_set_value(dte_session *s, const char *op, const int instance,
                          const char *field, double *value)
{
  if(!s || !value) return 1;
  dt_introspection_field_t *f = _field(_checked_module(s, op, instance), field);
  if(!f || !_valid(f, value)) return 1;
  _queue(s, _KIND_VALUE, op, instance, field, *value, NULL);
  return 0;
}

int dte_session_get_value(dte_session *s, const char *op, const int instance,
                          const char *field, double *value)
{
  if(!s || !value) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  dt_introspection_field_t *f = _field(m, field);
  if(!f) return 1;
  if(_queued(s, op, instance, field, value)) return 0;

  dt_pthread_mutex_lock(&s->dev.history_mutex);
  *value = _read(f, _field_ptr(m, m->params, field));
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return 0;
}

int dte_session_set_enabled(dte_session *s, const char *op, const int instance, int enabled)
{
  if(!s) return 1;
  dt_iop_module_t *m = _checked_module(s, op, instance);
  // modules darktable keeps on, such as rawprepare, have no switch
  if(!m || (m->hide_enable_button && !enabled)) return 1;
  _queue(s, _KIND_ENABLED, op, instance, NULL, enabled ? 1.0 : 0.0, NULL);
  return 0;
}

void dte_session_hold(dte_session *s, const int hold)
{
  if(!s) return;
  g_mutex_lock(&s->lock);
  s->held = MAX(0, s->held + (hold ? 1 : -1));
  g_mutex_unlock(&s->lock);
}

static void _checkpoint_free(gpointer data)
{
  _checkpoint_t *c = data;
  g_list_free_full(c->history, dt_dev_free_history_item);
  dt_ioppr_iop_order_list_free(c->iop_order_list);
  g_free(c->instances);
  g_free(c);
}

// queue what is no module's. call with s->lock held
static void _queue_mark(dte_session *s, const _kind_t kind, const uint64_t checkpoint)
{
  _pending_t *p = g_new0(_pending_t, 1);
  p->kind = kind;
  p->checkpoint = checkpoint;
  s->pending = g_list_append(s->pending, p);
}

uint64_t dte_session_checkpoint(dte_session *s)
{
  if(!s) return 0;
  g_mutex_lock(&s->lock);
  const uint64_t id = s->next_checkpoint++;
  uint64_t *key = g_new(uint64_t, 1);
  *key = id;
  g_hash_table_insert(s->checkpoints, key, g_new0(_checkpoint_t, 1));
  _queue_mark(s, _KIND_CHECKPOINT, id);
  g_mutex_unlock(&s->lock);
  return id;
}

int dte_session_restore(dte_session *s, const uint64_t checkpoint)
{
  if(!s) return 1;
  g_mutex_lock(&s->lock);
  const gboolean known = g_hash_table_contains(s->checkpoints, &checkpoint);
  if(known)
  {
    _queue_mark(s, _KIND_RESTORE, checkpoint);
    s->generation++;
  }
  g_mutex_unlock(&s->lock);
  return known ? 0 : 1;
}

void dte_session_forget(dte_session *s, const uint64_t checkpoint)
{
  if(!s) return;
  // in line: an undo releases the checkpoint it restores right after
  // queuing the restore, which must still find it
  g_mutex_lock(&s->lock);
  _queue_mark(s, _KIND_FORGET, checkpoint);
  g_mutex_unlock(&s->lock);
}

// take a checkpoint queued earlier: the history as it is now. call with
// the history mutex held
static void _take_checkpoint(dte_session *s, const uint64_t id)
{
  dt_develop_t *dev = &s->dev;
  g_mutex_lock(&s->lock);
  _checkpoint_t *c = g_hash_table_lookup(s->checkpoints, &id);
  if(c && !c->taken)
  {
    c->history = dt_history_duplicate(dev->history);
    c->history_end = dev->history_end;
    // as darktable's undo keeps the order (libs/history.c:834)
    c->iop_order_list = dt_ioppr_iop_order_copy_deep(dev->iop_order_list);
    c->n_instances = g_list_length(dev->iop);
    c->instances = g_new(_instance_t, c->n_instances);
    int i = 0;
    for(GList *l = dev->iop; l; l = g_list_next(l), i++)
    {
      dt_iop_module_t *m = l->data;
      c->instances[i] = (_instance_t){ m, m->multi_priority };
    }
    c->change = s->change;
    c->taken = TRUE;
  }
  g_mutex_unlock(&s->lock);
}

// a module removed from dev.iop, kept until the session closes
static void _retire(dte_session *s, dt_iop_module_t *m)
{
  if(!g_list_find(s->retired, m)) s->retired = g_list_prepend(s->retired, m);
}

static gboolean _same_modules(GList *a, GList *b)
{
  for(; a && b; a = g_list_next(a), b = g_list_next(b))
    if(a->data != b->data) return FALSE;
  return !a && !b;
}

// all modules may be other ones than `before`, or in another order, which needs
// new nodes. it takes the list
static void _modules_replaced(dte_session *s, GList *before)
{
  s->dev.full.pipe->changed |= _same_modules(before, s->dev.iop) ? DT_DEV_PIPE_SYNCH : DT_DEV_PIPE_REMOVE;
  g_list_free(before);
  // no one module was edited
  s->edited = NULL;
}

// bring back the edit a checkpoint took, as darktable's undo swaps
// histories (src/libs/history.c, _pop_undo): the instances there were,
// with their numbers, the modules' order, and the history, from which
// the modules' params are replayed; both pipes then synchronize with it.
// darktable recreates instances an undo needs (_create_deleted_modules);
// here none was ever freed, so the checkpoint's own come back. call with
// the history mutex held
static void _restore(dte_session *s, const uint64_t id)
{
  dt_develop_t *dev = &s->dev;
  GList *history = NULL, *order = NULL, *iop = NULL;
  int end = 0;
  gboolean found = FALSE;
  g_mutex_lock(&s->lock);
  const _checkpoint_t *c = g_hash_table_lookup(s->checkpoints, &id);
  if(c && c->taken)
  {
    // copies: the checkpoint can be restored again, by undo after redo
    history = dt_history_duplicate(c->history);
    order = dt_ioppr_iop_order_copy_deep(c->iop_order_list);
    end = c->history_end;
    s->change = c->change;
    for(int i = c->n_instances - 1; i >= 0; i--)
    {
      dt_iop_module_t *m = c->instances[i].module;
      if(m->multi_priority != c->instances[i].multi_priority)
        dt_iop_update_multi_priority(m, c->instances[i].multi_priority);
      iop = g_list_prepend(iop, m);
    }
    found = TRUE;
  }
  g_mutex_unlock(&s->lock);
  if(!found) return;

  GList *before = dev->iop;
  for(GList *l = before; l; l = g_list_next(l))
    if(!g_list_find(iop, l->data)) _retire(s, l->data);
  dev->iop = iop;
  dt_ioppr_iop_order_list_free(dev->iop_order_list);
  dev->iop_order_list = order;
  g_list_free_full(dev->history, dt_dev_free_history_item);
  dev->history = history;
  dev->history_end = end;
  dev->history_sealed = FALSE;
  // it orders dev.iop by the restored order list
  dt_dev_pop_history_items_ext(dev, end);
  // the drawn masks it brings back only with a change of the end, which the
  // history it replaced may have had elsewhere
  GList *forms = NULL;
  int i = 0;
  for(GList *l = dev->history; l && i < end; l = g_list_next(l), i++)
  {
    const dt_dev_history_item_t *h = l->data;
    if(h->forms) forms = h->forms;
  }
  dt_masks_replace_current_forms(dev, forms);
  _modules_replaced(s, before);
}

int dte_session_discard_history(dte_session *s)
{
  if(!s || s->before) return 1;
  g_mutex_lock(&s->lock);
  _queue_mark(s, _KIND_DISCARD, 0);
  s->generation++;
  g_mutex_unlock(&s->lock);
  return 0;
}

// discard the history, as the history panel's reset does
// (libs/history.c gui_reset): the library's history goes
// (dt_history_delete_on_image_ext), the auto-applied presets are let
// apply again, and dt_dev_reload_history_items() reads back what the
// image starts with, without its GUI. instances beyond each module's
// first are retired, as a fresh open of the image would not make them,
// and come back with a checkpoint's undo. without `discard` the library keeps
// its history, another one than the session's: that is read. call with the
// history mutex held
static void _read_history_again(dte_session *s, const gboolean discard)
{
  dt_develop_t *dev = &s->dev;
  GList *before = g_list_copy(dev->iop);

  // every module at its defaults, its name as darktable gives it
  // (develop.c:1816-1829)
  dt_dev_pop_history_items_ext(dev, 0);
  for(GList *l = dev->history; l; l = g_list_next(l))
  {
    dt_dev_history_item_t *hist = l->data;
    hist->module->multi_name_hand_edited = FALSE;
    g_strlcpy(hist->module->multi_name, "", sizeof(hist->module->multi_name));
  }
  g_list_free_full(dev->history, dt_dev_free_history_item);
  dev->history = NULL;
  dev->history_end = 0;
  dev->history_sealed = FALSE;
  for(GList *l = before; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    if(m->multi_priority > 0)
    {
      dev->iop = g_list_remove(dev->iop, m);
      _retire(s, m);
    }
  }

  if(discard)
  {
    dte_note_library_ahead(s->imgid);
    dt_history_delete_on_image_ext(s->imgid, FALSE, FALSE);
  }
  // its init_history step, _remove_preset_flag() (common/history.c:49),
  // without the reload that goes with it there
  dt_mipmap_buffer_t raw;
  dte_hold_decoded(s->imgid, &raw);
  dt_image_t *image = discard ? dt_image_cache_get(s->imgid, 'w') : NULL;
  if(image)
  {
    image->flags &= ~DT_IMAGE_AUTO_PRESETS_APPLIED;
    dt_image_cache_write_release_info(image, DT_IMAGE_CACHE_SAFE, "dte_session_discard_history");
  }

  // as dt_dev_load_image() reads it (develop.c:1149-1172), its locks in that
  // order
  dt_lock_image(s->imgid);
  dt_pthread_mutex_lock(&darktable.dev_threadsafe);
  dt_dev_read_history_ext(dev, s->imgid, FALSE);
  dt_pthread_mutex_unlock(&darktable.dev_threadsafe);
  dt_unlock_image(s->imgid);
  dte_release_decoded(&raw);
  dt_dev_pop_history_items_ext(dev, dev->history_end);
  dt_ioppr_resync_iop_list(dev);
  dt_ioppr_resync_modules_order(dev);

  _modules_replaced(s, before);
  if(discard) _note_edit(s, TRUE);
}

// with the history mutex held
static void _paste(dte_session *s, dte_paste *p)
{
  p->changed = dte_paste_into(&s->dev, p->start, p->copied, p->parts);
  if(!p->changed) return;
  s->dev.full.pipe->changed |= DT_DEV_PIPE_REMOVE;
  s->edited = NULL;
  s->change = ++s->last_change;
}

static void _queue_data(dte_session *s, const _kind_t kind, gpointer data)
{
  g_mutex_lock(&s->lock);
  _queue_mark(s, kind, 0);
  ((_pending_t *)g_list_last(s->pending)->data)->data = data;
  if(kind != _KIND_COPY) s->generation++;
  g_mutex_unlock(&s->lock);
}

dte_copied *dte_session_copy_edit(dte_session *s)
{
  if(!s || s->before) return NULL;
  dte_copied *c = dte_copied_new(s->imgid);
  // one for the queue
  dte_copied_use_again(c);
  _queue_data(s, _KIND_COPY, c);
  return c;
}

dte_paste *dte_session_prepare_paste(dte_session *s, dte_copied *c, const unsigned parts)
{
  dte_paste *p = g_new0(dte_paste, 1);
  dte_copied_use_again(c);
  p->copied = c;
  p->parts = parts;
  p->start = dte_start_for_paste(c, s->imgid);
  return p;
}

void dte_session_queue_paste(dte_session *s, dte_paste *p)
{
  p->queued = TRUE;
  _queue_data(s, _KIND_PASTE, p);
}

// the library has the edit of a checkpoint for a moment, to keep it as the
// library has edits, and then the session's
static int _keep(dte_session *s, const uint64_t checkpoint, int *kept)
{
  dte_session_sync(s);
  const int saved = _save(s, checkpoint);
  if(saved == 1 || saved == 3) return DTE_PASTE_NOT_SAVED;
  g_mutex_lock(&dte_library_write_lock);
  const int own = dte_keep_edit(s->imgid);
  g_mutex_unlock(&dte_library_write_lock);
  const int failed = own ? _save(s, 0) : 1;
  if(failed == 1)
  {
    dte_forget_edit(own);
    return DTE_PASTE_NOT_SAVED;
  }
  dte_forget_edit(*kept);
  *kept = own;
  return failed ? DTE_PASTE_NO_SIDECAR : DTE_PASTE_DONE;
}

int dte_session_finish_paste(dte_session *s, dte_paste *p, const uint64_t before, int *kept)
{
  *kept = 0;
  int result = DTE_PASTE_IN_USE;
  if(p->queued)
  {
    dte_session_sync(s);
    result = p->changed ? _keep(s, before, kept) : DTE_PASTE_UNCHANGED;
    if(result == DTE_PASTE_NOT_SAVED)
    {
      dte_session_restore(s, before);
      dte_session_sync(s);
    }
  }
  dte_free_develop(p->start);
  dte_copied_free(p->copied);
  g_free(p);
  return result;
}

int dte_session_exchange_kept(dte_session *s, const uint64_t before, int *kept)
{
  return _keep(s, before, kept);
}

int dte_session_put_back(dte_session *s, int *kept)
{
  if(!s || s->before) return DTE_PASTE_GONE;
  if(_save(s, 0) == 1) return DTE_PASTE_NOT_SAVED;
  // queued before anybody else can save: the session has the other edit still
  g_mutex_lock(&dte_library_write_lock);
  const int result = dte_swap_kept_edit(s->imgid, kept);
  if(result != DTE_PASTE_NOT_SAVED) _queue_data(s, _KIND_RELOAD, NULL);
  g_mutex_unlock(&dte_library_write_lock);
  dte_session_sync(s);
  return result;
}

// the modules that say how a photo is cropped, turned and straightened
static gboolean _is_geometry(const char *op)
{
  static const char *const ops[] = { "flip", "ashift", "crop", "clipping" };
  for(size_t i = 0; i < G_N_ELEMENTS(ops); i++)
    if(!strcmp(op, ops[i])) return TRUE;
  return FALSE;
}

// a history item with a module's setting as it stands. history mutex held
static dt_dev_history_item_t *_item_of(const dt_iop_module_t *m)
{
  dt_dev_history_item_t *h = calloc(1, sizeof(dt_dev_history_item_t));
  g_strlcpy(h->op_name, m->op, sizeof(h->op_name));
  g_strlcpy(h->multi_name, m->multi_name, sizeof(h->multi_name));
  h->multi_name_hand_edited = m->multi_name_hand_edited;
  h->multi_priority = m->multi_priority;
  h->iop_order = m->iop_order;
  h->enabled = m->enabled;
  h->params = malloc(m->params_size);
  memcpy(h->params, m->params, m->params_size);
  h->blend_params = malloc(sizeof(dt_develop_blend_params_t));
  memcpy(h->blend_params, m->blend_params, sizeof(dt_develop_blend_params_t));
  return h;
}

int dte_session_follow_geometry(dte_session *b, dte_session *s)
{
  if(!b || !s || !b->before || b->imgid != s->imgid) return 0;
  // one of these modules can be there twice
  GList *items = NULL;
  dt_hash_t hash = DT_INITHASH;
  g_mutex_lock(&s->render_lock);
  _apply_queued(s);
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  GList *more = dt_ioppr_extract_multi_instances_list(s->dev.iop_order_list);
  for(GList *l = s->dev.iop; l; l = g_list_next(l))
  {
    const dt_iop_module_t *m = l->data;
    if(!_is_geometry(m->op) || (!m->enabled && m->multi_priority)) continue;
    items = g_list_append(items, _item_of(m));
    hash = dt_hash(hash, &m->multi_priority, sizeof(m->multi_priority));
    hash = dt_hash(hash, &m->iop_order, sizeof(m->iop_order));
    hash = dt_hash(hash, &m->enabled, sizeof(m->enabled));
    hash = dt_hash(hash, m->params, m->params_size);
  }
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  g_mutex_unlock(&s->render_lock);

  g_mutex_lock(&b->render_lock);
  const gboolean moved = hash != b->followed;
  if(moved)
  {
    b->followed = hash;
    dt_develop_t *dev = &b->dev;
    dt_dev_pixelpipe_t *preview = dev->preview_pipe;
    dt_pthread_mutex_lock(&preview->mutex);
    dt_pthread_mutex_lock(&dev->history_mutex);
    dt_dev_pop_history_items_ext(dev, b->start_items);
    while((int)g_list_length(dev->history) > b->start_items)
    {
      GList *last = g_list_last(dev->history);
      dt_dev_free_history_item(last->data);
      dev->history = g_list_delete_link(dev->history, last);
    }
    dt_dev_pixelpipe_change_t change = DT_DEV_PIPE_SYNCH;
    for(GList *l = items; l; l = g_list_next(l))
    {
      dt_dev_history_item_t *h = l->data;
      dt_iop_module_t *m = _module(b, h->op_name, h->multi_priority);
      if(!m)
      {
        // as dt_dev_read_history_ext() makes an instance
        const dt_iop_module_t *base = _module(b, h->op_name, 0);
        m = base ? calloc(1, sizeof(dt_iop_module_t)) : NULL;
        // it frees a module it cannot load
        if(!m || dt_iop_load_module(m, base->so, dev))
        {
          dt_dev_free_history_item(h);
          continue;
        }
        dt_iop_update_multi_priority(m, h->multi_priority);
        m->instance = base->instance;
        dev->iop = g_list_append(dev->iop, m);
        change = DT_DEV_PIPE_REMOVE;
      }
      h->module = m;
      dev->history = g_list_append(dev->history, h);
    }
    dte_order_modules(dev, dt_ioppr_merge_multi_instance_iop_order_list(dte_starting_order(&dev->image_storage), more));
    dt_dev_pop_history_items_ext(dev, g_list_length(dev->history));
    b->change = ++b->last_change;
    dt_dev_pixelpipe_t *pipes[] = { dev->full.pipe, b->draft_port.pipe, preview };
    for(size_t i = 0; i < G_N_ELEMENTS(pipes); i++) pipes[i]->changed |= change;
    dt_pthread_mutex_unlock(&dev->history_mutex);
    dt_pthread_mutex_unlock(&preview->mutex);
    g_list_free(items);
    g_mutex_lock(&b->lock);
    b->generation++;
    g_mutex_unlock(&b->lock);
  }
  else
    g_list_free_full(items, dt_dev_free_history_item);
  g_mutex_unlock(&b->render_lock);
  dt_ioppr_iop_order_list_free(more);
  return moved;
}

dte_session *dte_session_before(dte_session *s)
{
  if(!s || s->before) return NULL;
  dte_session *b = _new_session(s->imgid);
  b->before = TRUE;
  dt_dev_pixelpipe_t *pipe = b->dev.full.pipe;
  if(!dte_load_edit(&b->dev, s->imgid, TRUE))
  {
    _ready(b);
    dte_session_close(b);
    return NULL;
  }
  // as dt_dev_load_image() leaves them
  pipe->loading = b->dev.preview_pipe->loading = b->dev.preview2.pipe->loading = TRUE;
  pipe->status = b->dev.preview_pipe->status = b->dev.preview2.pipe->status = DT_DEV_PIXELPIPE_DIRTY;
  // beside the edit's own pipe: it is looked at now and then
  pipe->cache.mem_fraction = _cache_fraction(_BEFORE_CACHE_MB);
  b->start_items = b->dev.history_end;
  _ready(b);
  dt_pthread_mutex_lock(&b->dev.history_mutex);
  _note_edit(b, TRUE);
  dt_pthread_mutex_unlock(&b->dev.history_mutex);
  dte_session_follow_geometry(b, s);
  return b;
}

int dte_session_get_enabled(dte_session *s, const char *op, const int instance, int *enabled)
{
  if(!s || !enabled) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  if(!m) return 1;
  double queued;
  if(_queued(s, op, instance, NULL, &queued))
  {
    *enabled = queued != 0.0;
    return 0;
  }
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  *enabled = m->enabled;
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return 0;
}

int dte_session_set_text(dte_session *s, const char *op, const int instance,
                         const char *field, const char *text)
{
  if(!s || !text) return 1;
  dt_introspection_field_t *f = _text_field(_module(s, op, instance), field);
  // it must fit with its terminator, or the module would read a cut name
  if(!f || strlen(text) >= f->Array.count) return 1;
  _queue(s, _KIND_VALUE, op, instance, field, 0.0, text);
  return 0;
}

char *dte_session_get_text(dte_session *s, const char *op, const int instance, const char *field)
{
  if(!s) return NULL;
  dt_iop_module_t *m = _module(s, op, instance);
  dt_introspection_field_t *f = _text_field(m, field);
  if(!f) return NULL;
  gchar *queued = _queued_text(s, op, instance, field);
  if(queued) return queued;

  dt_pthread_mutex_lock(&s->dev.history_mutex);
  gchar *text = g_strndup(m->so->get_p(m->params, field), f->Array.count);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return text;
}

static void _add_text_field(JsonBuilder *b, dte_session *s, dt_iop_module_t *m,
                            const dt_introspection_field_t *f)
{
  const char *name = f->header.field_name;
  json_builder_begin_object(b);
  dte_json_string(b, "name", name);
  dte_json_string(b, "label", f->header.description && *f->header.description ? f->header.description : name);
  gchar *value = _queued_text(s, m->op, m->multi_priority, name);
  if(!value) value = g_strndup(m->so->get_p(m->params, name), f->Array.count);
  dte_json_string(b, "value", value);
  g_free(value);
  gchar *def = m->default_params
    ? g_strndup(m->so->get_p(m->default_params, name), f->Array.count) : g_strdup("");
  dte_json_string(b, "default", def);
  g_free(def);
  json_builder_end_object(b);
}

// JSON has no NaN and no infinity, which old edits' settings can be
static void _add_number(JsonBuilder *b, const double v)
{
  if(isfinite(v))
    json_builder_add_double_value(b, v);
  else
    json_builder_add_null_value(b);
}

// a field, or with name set an element of an array: f then describes the
// element
static void _add_field(JsonBuilder *b, dte_session *s, dt_iop_module_t *m,
                       dt_introspection_field_t *f, const char *element)
{
  const char *name = element ? element : f->header.field_name;
  json_builder_begin_object(b);
  dte_json_string(b, "name", name);
  dte_json_string(b, "label", f->header.description && *f->header.description ? f->header.description : name);
  dte_json_string(b, "kind",
    f->header.type == DT_INTROSPECTION_TYPE_BOOL ? "toggle"
    : f->header.type == DT_INTROSPECTION_TYPE_ENUM ? "choice"
    : f->header.type == DT_INTROSPECTION_TYPE_FLOAT
      || f->header.type == DT_INTROSPECTION_TYPE_DOUBLE ? "float" : "int");

  double lo, hi, def;
  _range(f, &lo, &hi, &def);
  if(lo <= hi)
  {
    json_builder_set_member_name(b, "min");
    _add_number(b, lo);
    json_builder_set_member_name(b, "max");
    _add_number(b, hi);
  }
  // the image's own default, set by the module's reload_defaults, is what
  // darktable's reset restores (dt_iop_load_default_params in imageop.c); the
  // introspection default is the same for every image
  if(m->default_params)
    def = _read(f, _field_ptr(m, m->default_params, name));
  json_builder_set_member_name(b, "default");
  _add_number(b, def);

  double value;
  if(!_queued(s, m->op, m->multi_priority, name, &value))
    value = _read(f, _field_ptr(m, m->params, name));
  json_builder_set_member_name(b, "value");
  _add_number(b, value);

  if(f->header.type == DT_INTROSPECTION_TYPE_ENUM)
  {
    json_builder_set_member_name(b, "options");
    json_builder_begin_array(b);
    for(const dt_introspection_type_enum_tuple_t *e = f->Enum.values; e && e->name; e++)
    {
      json_builder_begin_object(b);
      dte_json_int(b, "value", e->value);
      dte_json_string(b, "label", e->description && *e->description ? e->description : e->name);
      // an empty description keeps a value out of darktable's menus: one
      // only old edits use (bauhaus.c, dt_bauhaus_combobox_add_introspection)
      dte_json_bool(b, "legacy", e->description && !*e->description);
      json_builder_end_object(b);
    }
    json_builder_end_array(b);
  }
  json_builder_end_object(b);
}

// the longest array of numbers dte_session_modules_json() lists
#define _LISTED_ARRAY_MAX 16
// the most numbers a nested array (of arrays or structs) it lists may
// hold: a curve's nodes, as tonecurve's 3 x 20 x and y
#define _LISTED_NESTED_MAX 128

// how many numbers an array or struct holds, or -1 if it holds anything
// else
static int _numbers_in(const dt_introspection_field_t *f)
{
  if(_is_number(f->header.type)) return 1;
  if(f->header.type == DT_INTROSPECTION_TYPE_ARRAY)
  {
    const int n = _numbers_in(f->Array.field);
    return n < 0 ? -1 : n * (int)f->Array.count;
  }
  if(f->header.type == DT_INTROSPECTION_TYPE_STRUCT)
  {
    int n = 0;
    for(dt_introspection_field_t **e = f->Struct.fields; e && *e; e++)
    {
      const int k = _numbers_in(*e);
      if(k < 0) return -1;
      n += k;
    }
    return n;
  }
  return -1;
}

// every number in a nested array, named by its path from the array's
// name (path)
static void _add_nested(JsonBuilder *b, dte_session *s, dt_iop_module_t *m,
                        dt_introspection_field_t *f, const char *path)
{
  if(_is_number(f->header.type))
    _add_field(b, s, m, f, path);
  else if(f->header.type == DT_INTROSPECTION_TYPE_ARRAY)
    for(size_t i = 0; i < f->Array.count; i++)
    {
      gchar *element = g_strdup_printf("%s[%zu]", path, i);
      _add_nested(b, s, m, f->Array.field, element);
      g_free(element);
    }
  else if(f->header.type == DT_INTROSPECTION_TYPE_STRUCT)
    for(dt_introspection_field_t **e = f->Struct.fields; e && *e; e++)
    {
      gchar *member = g_strdup_printf("%s.%s", path, (*e)->header.field_name);
      _add_nested(b, s, m, *e, member);
      g_free(member);
    }
}

char *dte_session_modules_json(dte_session *s)
{
  if(!s) return NULL;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);

  // params are written by the render thread between passes, under the
  // history mutex; it is held for those writes only, never for a pass
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  for(GList *l = s->dev.iop; l; l = g_list_next(l))
  {
    dt_iop_module_t *m = l->data;
    const int flags = m->flags();
    json_builder_begin_object(b);
    dte_json_string(b, "op", m->op);
    dte_json_int(b, "instance", m->multi_priority);
    dte_json_string(b, "name", m->name());
    dte_json_string(b, "multi_name", m->multi_name);
    dte_json_bool(b, "multi_name_hand_edited", m->multi_name_hand_edited);
    dte_json_int(b, "iop_order", m->iop_order);
    dte_json_bool(b, "can_new_instance", !(flags & IOP_FLAGS_ONE_INSTANCE));
    dte_json_bool(b, "can_move_earlier", _can_move(&s->dev, m, FALSE));
    dte_json_bool(b, "can_move_later", _can_move(&s->dev, m, TRUE));

    double queued;
    dte_json_bool(b, "enabled", _queued(s, m->op, m->multi_priority, NULL, &queued)
                                ? queued != 0.0 : m->enabled);
    dte_json_bool(b, "can_disable", !m->hide_enable_button);
    dte_json_bool(b, "hidden", (flags & IOP_FLAGS_HIDDEN) != 0);
    dte_json_bool(b, "deprecated", (flags & IOP_FLAGS_DEPRECATED) != 0);

    // the top-level scalars and texts; nested structs and other arrays
    // (curves, masks, tables) are only counted, as they need controls of
    // their own
    int other = 0;
    dt_introspection_field_t **top = NULL;
    if(m->so->have_introspection)
    {
      dt_introspection_field_t *root = m->so->get_introspection()->field;
      if(root && root->header.type == DT_INTROSPECTION_TYPE_STRUCT) top = root->Struct.fields;
    }
    json_builder_set_member_name(b, "fields");
    json_builder_begin_array(b);
    for(dt_introspection_field_t **f = top; f && *f; f++)
    {
      if(_is_number((*f)->header.type))
        _add_field(b, s, m, *f, NULL);
      else if(!_is_text(*f))
        other++;
    }
    json_builder_end_array(b);
    // short arrays of numbers (per-channel values), element by element,
    // and small nested ones (curves' nodes) number by number. they are
    // still counted in other_fields: none has a generated control.
    // longer ones are tables, such as colormapping's thousands of floats,
    // which made this ten times slower
    json_builder_set_member_name(b, "array_fields");
    json_builder_begin_array(b);
    for(dt_introspection_field_t **f = top; f && *f; f++)
    {
      if((*f)->header.type != DT_INTROSPECTION_TYPE_ARRAY) continue;
      const gboolean flat = _is_number((*f)->Array.type);
      const int n = _numbers_in(*f);
      if(n < 0 || n > (flat ? _LISTED_ARRAY_MAX : _LISTED_NESTED_MAX)) continue;
      _add_nested(b, s, m, *f, (*f)->header.field_name);
    }
    json_builder_end_array(b);
    json_builder_set_member_name(b, "text_fields");
    json_builder_begin_array(b);
    for(dt_introspection_field_t **f = top; f && *f; f++)
      if(_is_text(*f)) _add_text_field(b, s, m, *f);
    json_builder_end_array(b);
    dte_json_int(b, "other_fields", other);
    json_builder_end_object(b);
  }
  dt_pthread_mutex_unlock(&s->dev.history_mutex);

  json_builder_end_array(b);
  return dte_json_finish(b);
}

// sort the four corners' coordinates and take the mean of the two lowest
// and of the two highest, as color_picker.c's _sort_coordinates() and
// dt_color_picker_box() do: a turned area becomes the box between its
// outer and inner bounds
static void _picker_box(const float *pts, float *box)
{
  float x[4] = { pts[0], pts[2], pts[4], pts[6] }, y[4] = { pts[1], pts[3], pts[5], pts[7] };
  for(int i = 0; i < 4; i++)
    for(int j = i + 1; j < 4; j++)
    {
      if(x[j] < x[i]) { const float t = x[i]; x[i] = x[j]; x[j] = t; }
      if(y[j] < y[i]) { const float t = y[i]; y[i] = y[j]; y[j] = t; }
    }
  box[0] = 0.5f * (x[0] + x[1]);
  box[1] = 0.5f * (y[0] + y[1]);
  box[2] = 0.5f * (x[2] + x[3]);
  box[3] = 0.5f * (y[2] + y[3]);
}

static float *_module_input(dte_session *s, const char *op, const int instance, const float *area,
                            const int max_size, int *width, int *height)
{
  if(!s || !op || max_size < 1 || !width || !height) return NULL;
  dt_develop_t *dev = &s->dev;
  dt_iop_module_t *module = _module(s, op, instance);
  if(!module) return NULL;

  dt_mipmap_buffer_t buf;
  dt_mipmap_cache_get(&buf, s->imgid, DT_MIPMAP_FULL, DT_MIPMAP_BLOCKING, 'r');
  if(!buf.buf || !buf.width || !buf.height)
  {
    dt_mipmap_cache_release(&buf);
    return NULL;
  }

  // a pipe of its own on the session's develop, as an export runs one
  // (imageio.c, dt_imageio_export_with_flags): the window's pipe goes on
  // rendering meanwhile, as darktable's preview and full pipes do
  dt_dev_pixelpipe_t pipe;
  if(!dt_dev_pixelpipe_init_export(&pipe, buf.width, buf.height, IMAGEIO_FLOAT, FALSE))
  {
    dt_mipmap_cache_release(&buf);
    return NULL;
  }
  dt_dev_pixelpipe_set_input(&pipe, dev, (float *)buf.buf, buf.width, buf.height, buf.iscale);
  // as dt_dev_process_image_job() and dt_dev_pixelpipe_change() do
  dt_pthread_mutex_lock(&dev->history_mutex);
  dt_dev_pixelpipe_create_nodes(&pipe, dev);
  dt_dev_pixelpipe_synch_all(&pipe, dev);
  dt_pthread_mutex_unlock(&dev->history_mutex);

  // the area's corners in the module's input: taken back from the pipe's
  // output through the module and every module after it, all still on
  float pts[8];
  if(area)
  {
    int ow = 0, oh = 0;
    dt_dev_pixelpipe_get_dimensions(&pipe, dev, pipe.iwidth, pipe.iheight, &ow, &oh);
    for(int i = 0; i < 4; i++)
    {
      pts[2 * i] = ow * area[(i & 1) ? 2 : 0];
      pts[2 * i + 1] = oh * area[(i & 2) ? 3 : 1];
    }
    dt_dev_distort_backtransform_plus(dev, &pipe, module->iop_order, DT_DEV_TRANSFORM_DIR_FORW_INCL,
                                      pts, 4);
  }

  // the module and everything after it are left out: the pipe's output
  // is then the module's input
  dt_dev_pixelpipe_iop_t *found = NULL;
  for(GList *n = g_list_last(pipe.nodes); n && !found; n = g_list_previous(n))
  {
    dt_dev_pixelpipe_iop_t *piece = n->data;
    piece->enabled = FALSE;
    if(piece->module == module) found = piece;
  }

  float *out = NULL;
  if(found)
  {
    dt_dev_pixelpipe_get_dimensions(&pipe, dev, pipe.iwidth, pipe.iheight,
                                    &pipe.processed_width, &pipe.processed_height);
    // the whole input, or the area's box in it, clipped
    float box[4] = { 0.0f, 0.0f, pipe.processed_width, pipe.processed_height };
    if(area)
    {
      float b[4];
      _picker_box(pts, b);
      for(int c = 0; c < 4; c++) box[c] = CLAMP(b[c], 0.0f, c & 1 ? pipe.processed_height : pipe.processed_width);
    }
    const float bw = box[2] - box[0], bh = box[3] - box[1];
    const float scale = bw >= 1.0f && bh >= 1.0f ? fminf(1.0f, (float)max_size / fmaxf(bw, bh)) : 0.0f;
    const int x = (int)(scale * box[0]), y = (int)(scale * box[1]);
    const int w = MAX(1, (int)(scale * bw));
    const int h = MAX(1, (int)(scale * bh));
    if(scale > 0.0f
       && !dt_dev_pixelpipe_process(&pipe, dev, x, y, w, h, scale, DT_DEVICE_NONE)
       && pipe.backbuf && pipe.backbuf_width == w && pipe.backbuf_height == h)
    {
      out = g_try_malloc(sizeof(float) * 4 * w * h);
      if(out)
      {
        // the last module left in may work in another color space
        // (Lab, raw): converted as the pipe converts for the module
        const dt_iop_colorspace_type_t cst = module->input_colorspace(module, &pipe, found);
        dt_iop_colorspace_type_t converted = pipe.dsc.cst;
        if(pipe.dsc.cst != cst)
          dt_ioppr_transform_image_colorspace(module, pipe.backbuf, out, w, h, pipe.dsc.cst, cst,
                                              &converted, dt_ioppr_get_pipe_work_profile_info(&pipe));
        if(converted == cst)
        {
          if(pipe.dsc.cst == cst) memcpy(out, pipe.backbuf, sizeof(float) * 4 * w * h);
          *width = w;
          *height = h;
        }
        else
        {
          g_free(out);
          out = NULL;
        }
      }
    }
  }

  dt_dev_pixelpipe_cleanup(&pipe);
  dt_mipmap_cache_release(&buf);
  return out;
}

float *dte_session_module_input(dte_session *s, const char *op, const int instance,
                                const int max_size, int *width, int *height)
{
  return _module_input(s, op, instance, NULL, max_size, width, height);
}

// a module's full-resolution input as the pipe's last pass laid it out
// (develop.c, dt_dev_pixelpipe_get_dimensions); 0, 0 if it has none
static void _input_size(dte_session *s, dt_dev_pixelpipe_t *pipe, const char *op, const int instance,
                        int *width, int *height)
{
  dt_iop_module_t *m = _module(s, op, instance);
  // the node list changes under it
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const dt_dev_pixelpipe_iop_t *piece = m ? dt_dev_distort_get_iop_pipe(&s->dev, pipe, m) : NULL;
  *width = piece ? piece->buf_in.width : 0;
  *height = piece ? piece->buf_in.height : 0;
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
}

int dte_session_module_input_size(dte_session *s, const char *op, const int instance,
                                  int *width, int *height)
{
  if(!width || !height) return 0;
  *width = *height = 0;
  if(s) _input_size(s, s->dev.full.pipe, op, instance, width, height);
  return *width > 0 && *height > 0;
}

float *dte_session_module_input_area(dte_session *s, const char *op, const int instance,
                                     const float area[4], const int max_size, int *width,
                                     int *height)
{
  if(!area) return NULL;
  return _module_input(s, op, instance, area, max_size, width, height);
}

// rawprepare.c _gain_map_covers_image() and _check_gain_maps(), which
// are static: one map for every photosite, or four, one per Bayer filter
static gboolean _gain_map_covers_image(const dt_dng_gain_map_t *g, const dt_image_t *img,
                                       const uint32_t pitch)
{
  return g && g->plane == 0 && g->planes == 1 && g->map_planes == 1
    && g->row_pitch == pitch && g->col_pitch == pitch
    && g->map_points_v >= 2 && g->map_points_h >= 2
    && g->top < pitch && g->left < pitch
    && g->bottom == img->height && g->right == img->width;
}

static gboolean _has_usable_gain_maps(const dt_image_t *img)
{
  const guint n = g_list_length(img->dng_gain_maps);
  if(n != 1 && n != 4) return FALSE;
  for(GList *l = img->dng_gain_maps; l; l = g_list_next(l))
    if(!_gain_map_covers_image(l->data, img, n == 1 ? 1 : 2)) return FALSE;
  return TRUE;
}

unsigned dte_session_image_traits(dte_session *s)
{
  if(!s) return 0;
  const dt_image_t *img = &s->dev.image_storage;
  const uint32_t filters = img->buf_dsc.filters;
  unsigned traits = 0;
  if(dt_image_is_raw(img)) traits |= DTE_IMAGE_RAW;
  if(img->flags & DT_IMAGE_4BAYER) traits |= DTE_IMAGE_BAYER4;
  else if(filters == 9u) traits |= DTE_IMAGE_XTRANS;
  else if(filters && !dt_image_is_mono_sraw(img)) traits |= DTE_IMAGE_BAYER;
  if(dt_image_is_monochrome(img)) traits |= DTE_IMAGE_MONOCHROME;
  if(img->flags & DT_IMAGE_S_RAW) traits |= DTE_IMAGE_SRAW;
  // exposure.c gui_update
  if(dt_image_is_raw(img) && img->buf_dsc.channels == 1 && img->buf_dsc.datatype == TYPE_UINT16)
    traits |= DTE_IMAGE_INTEGER_RAW;
  // exposure.c _get_highlight_bias() and denoiseprofile.c
  // _get_iso_highlight_preservation_shift()
  const float preserved = img->exif_highlight_preservation;
  if(preserved > 0.0f && preserved != DT_EXIF_TAG_UNINITIALIZED)
    traits |= DTE_IMAGE_HIGHLIGHT_PRESERVATION;
  if(floorf(preserved) >= 1.0f)
    traits |= DTE_IMAGE_WHOLE_EV_HIGHLIGHT_PRESERVATION;
  if(_has_usable_gain_maps(img)) traits |= DTE_IMAGE_DNG_GAIN_MAP;
  // lens.cc gui_changed
  if(img->exif_correction_type == CORRECTION_TYPE_DNG)
  {
    traits |= DTE_IMAGE_DNG_LENS_CORRECTION;
    if(img->exif_correction_data.dng.has_warp) traits |= DTE_IMAGE_DNG_WARP;
    if(img->exif_correction_data.dng.has_vignette) traits |= DTE_IMAGE_DNG_VIGNETTE;
  }
  return traits;
}

void dte_free(void *p)
{
  g_free(p);
}

_Static_assert(DTE_COLORSPACE_FILE == (int)DT_COLORSPACE_FILE, "profile types moved");
_Static_assert(DTE_COLORSPACE_SRGB == (int)DT_COLORSPACE_SRGB, "profile types moved");
_Static_assert(DTE_COLORSPACE_LIN_REC2020 == (int)DT_COLORSPACE_LIN_REC2020, "profile types moved");
_Static_assert(DTE_COLORSPACE_EMBEDDED_ICC == (int)DT_COLORSPACE_EMBEDDED_ICC, "profile types moved");
_Static_assert(DTE_COLORSPACE_INFRARED == (int)DT_COLORSPACE_INFRARED, "profile types moved");
_Static_assert(DTE_COLORSPACE_BRG == (int)DT_COLORSPACE_BRG, "profile types moved");
_Static_assert(DTE_COLORSPACE_STANDARD_MATRIX == (int)DT_COLORSPACE_STANDARD_MATRIX,
               "profile types moved");

static void _add_profile(JsonBuilder *b, const int type, const char *filename, const char *name)
{
  json_builder_begin_object(b);
  dte_json_int(b, "type", type);
  dte_json_string(b, "filename", filename);
  dte_json_string(b, "name", name);
  json_builder_end_object(b);
}

static int _profile_pos(const dt_colorspaces_color_profile_t *p,
                        const dt_colorspaces_profile_direction_t direction)
{
  return direction == DT_PROFILE_DIRECTION_IN ? p->in_pos
       : direction == DT_PROFILE_DIRECTION_WORK ? p->work_pos
       : p->out_pos;
}

// darktable's profiles of one direction, in the order of its menus: each
// menu lists a profile at its position for the direction
static void _add_profiles(JsonBuilder *b, const dt_colorspaces_profile_direction_t direction)
{
  int count = 0;
  for(GList *l = darktable.color_profiles->profiles; l; l = g_list_next(l))
    count = MAX(count, _profile_pos(l->data, direction) + 1);
  const dt_colorspaces_color_profile_t **by_pos =
    g_new0(const dt_colorspaces_color_profile_t *, count + 1);
  for(GList *l = darktable.color_profiles->profiles; l; l = g_list_next(l))
  {
    const dt_colorspaces_color_profile_t *p = l->data;
    const int pos = _profile_pos(p, direction);
    if(pos > -1) by_pos[pos] = p;
  }
  for(int i = 0; i < count; i++)
    if(by_pos[i]) _add_profile(b, by_pos[i]->type, by_pos[i]->filename, by_pos[i]->name);
  g_free(by_pos);
}

static char *_profiles_json(const dt_colorspaces_profile_direction_t direction)
{
  if(!_initialized) return NULL;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  _add_profiles(b, direction);
  json_builder_end_array(b);
  return dte_json_finish(b);
}

char *dte_output_profiles_json(void)
{
  return _profiles_json(DT_PROFILE_DIRECTION_OUT);
}

char *dte_work_profiles_json(void)
{
  return _profiles_json(DT_PROFILE_DIRECTION_WORK);
}

static void _add_image_profile(JsonBuilder *b, const dt_colorspaces_color_profile_type_t type)
{
  _add_profile(b, type, "", dt_colorspaces_get_name(type, ""));
}

static gboolean _has_camera_matrix(const char *makermodel, const gboolean ignore_case,
                                   const dt_profiled_colormatrix_t *table, const int count)
{
  for(int k = 0; k < count; k++)
  {
    const char *model = table[k].makermodel;
    if(ignore_case ? !strcasecmp(makermodel, model) : !strcmp(makermodel, model)) return TRUE;
  }
  return FALSE;
}

char *dte_session_input_profiles_json(dte_session *s)
{
  if(!s) return NULL;
  const dt_image_t *storage = &s->dev.image_storage;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);

  // the image's own, as colorin.c update_profile_list() lists them. an
  // embedded ICC: some formats, JPEG among them, carry one
  const dt_image_t *cimg = dt_image_cache_get(storage->id, 'r');
  const gboolean has_dng_look = cimg && cimg->profile_hsm_data;
  if(cimg && cimg->profile) _add_image_profile(b, DT_COLORSPACE_EMBEDDED_ICC);
  dt_image_cache_read_release(cimg);
  const gboolean forward = dt_is_valid_colormatrix(storage->dng_forward_matrix[0]);
  // the matrix some DNGs and EXRs embed
  if(dt_is_valid_colormatrix(storage->d65_color_matrix[0]))
  {
    _add_image_profile(b, DT_COLORSPACE_EMBEDDED_MATRIX);
    if(!forward && has_dng_look) _add_image_profile(b, DT_COLORSPACE_DNG_LOOK);
  }
  if(forward) _add_image_profile(b, DT_COLORSPACE_FORWARD_MATRIX);
  if(dt_is_valid_colormatrix(storage->adobe_XYZ_to_CAM[0][0])
     && !(storage->flags & DT_IMAGE_4BAYER))
    _add_image_profile(b, DT_COLORSPACE_STANDARD_MATRIX);
  // darktable's own matrices for the camera. colorin matches the profiled
  // ones ignoring case and the others exactly
  const char *model = storage->camera_makermodel;
  if(_has_camera_matrix(model, TRUE, dt_profiled_colormatrices,
                        dt_profiled_colormatrix_cnt))
    _add_image_profile(b, DT_COLORSPACE_ENHANCED_MATRIX);
  if(_has_camera_matrix(model, FALSE, dt_vendor_colormatrices,
                        dt_vendor_colormatrix_cnt))
    _add_image_profile(b, DT_COLORSPACE_VENDOR_MATRIX);
  if(_has_camera_matrix(model, FALSE, dt_alternate_colormatrices,
                        dt_alternate_colormatrix_cnt))
    _add_image_profile(b, DT_COLORSPACE_ALTERNATE_MATRIX);

  // then the built-in ones and the ICC files, for every image
  _add_profiles(b, DT_PROFILE_DIRECTION_IN);
  json_builder_end_array(b);
  return dte_json_finish(b);
}

static void _add_doubles(JsonBuilder *b, const char *name, const double *v, const int n)
{
  json_builder_set_member_name(b, name);
  json_builder_begin_array(b);
  // a three-color sensor's fourth camera reference multiplier is infinite
  for(int k = 0; k < n; k++)
    _add_number(b, v[k]);
  json_builder_end_array(b);
}

gboolean dte_camera_matrices(const dt_image_t *img, double XYZ_to_CAM[4][3], double CAM_to_XYZ[3][4])
{
  // temperature.c _prepare_matrices(): the camera's matrix for a raw, sRGB
  // for anything else. a monochrome image has none, and nothing to balance
  memset(XYZ_to_CAM, 0, sizeof(double) * 12);
  memset(CAM_to_XYZ, 0, sizeof(double) * 12);
  gboolean matrix = !(dt_image_monochrome_flags(img) & DT_IMAGE_MONOCHROME);
  if(matrix && !dt_image_is_raw(img))
  {
    const double rgb_to_xyz[3][4] = { { 0.4124564, 0.3575761, 0.1804375, 0 },
                                      { 0.2126729, 0.7151522, 0.0721750, 0 },
                                      { 0.0193339, 0.1191920, 0.9503041, 0 } };
    const double xyz_to_rgb[4][3] = { { 3.2404542, -1.5371385, -0.4985314 },
                                      { -0.9692660, 1.8760108, 0.0415560 },
                                      { 0.0556434, -0.2040259, 1.0572252 },
                                      { 0, 0, 0 } };
    memcpy(XYZ_to_CAM, xyz_to_rgb, sizeof(xyz_to_rgb));
    memcpy(CAM_to_XYZ, rgb_to_xyz, sizeof(rgb_to_xyz));
  }
  else if(matrix)
  {
    float d65_color_matrix[9];
    memcpy(d65_color_matrix, img->d65_color_matrix, sizeof(d65_color_matrix));
    matrix = dt_colorspaces_conversion_matrices_xyz(img->adobe_XYZ_to_CAM, d65_color_matrix,
                                                    XYZ_to_CAM, CAM_to_XYZ);
  }
  return matrix;
}

char *dte_session_white_balance_json(dte_session *s)
{
  if(!s) return NULL;
  const dt_image_t *img = &s->dev.image_storage;
  const dt_dev_chroma_t *chr = &s->dev.chroma;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_object(b);

  // temperature.c reload_defaults() keeps these in dev->chroma, at load
  _add_doubles(b, "as_shot", chr->as_shot, 4);
  _add_doubles(b, "daylight", chr->wb.D65coeffs, 4);

  double XYZ_to_CAM[4][3], CAM_to_XYZ[3][4];
  const gboolean matrix = dte_camera_matrices(img, XYZ_to_CAM, CAM_to_XYZ);
  dte_json_bool(b, "matrix", matrix);
  _add_doubles(b, "xyz_to_cam", &XYZ_to_CAM[0][0], 12);
  _add_doubles(b, "cam_to_xyz", &CAM_to_XYZ[0][0], 12);

  // temperature.c _generate_preset_combo(): the camera's presets, one entry
  // per name, at the positions its menu gives them, which params->preset
  // stores. the menu's four modes come first, then the camera's name as a
  // section heading
  json_builder_set_member_name(b, "presets");
  json_builder_begin_array(b);
  if(!dt_image_is_ldr(img))
  {
    const char *name = NULL;
    int position = 5, found = 0;
    for(int i = 0; i < dt_wb_presets_count() && found < 50; i++)
    {
      const dt_wb_data *p = dt_wb_preset(i);
      if(strcmp(p->make, img->camera_maker) || strcmp(p->model, img->camera_model)) continue;
      if(name && !strcmp(name, p->name)) continue;
      name = p->name;
      json_builder_begin_object(b);
      dte_json_int(b, "position", position++);
      dte_json_string(b, "name", p->name);
      // the tunings follow, in order
      json_builder_set_member_name(b, "tunings");
      json_builder_begin_array(b);
      for(int j = i; j < dt_wb_presets_count(); j++)
      {
        const dt_wb_data *t = dt_wb_preset(j);
        if(strcmp(t->make, p->make) || strcmp(t->model, p->model) || strcmp(t->name, p->name)) break;
        json_builder_begin_object(b);
        dte_json_int(b, "tuning", t->tuning);
        _add_doubles(b, "coeffs", t->channels, 4);
        json_builder_end_object(b);
      }
      json_builder_end_array(b);
      json_builder_end_object(b);
      found++;
    }
  }
  json_builder_end_array(b);

  json_builder_end_object(b);
  return dte_json_finish(b);
}

int dte_session_middle_grey(dte_session *s, const char *op, const int instance, float *values,
                            const int count, const int compensate)
{
  if(!s || !values) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  if(!m) return 1;
  // the working profile follows colorin's params, which the render thread
  // writes under the history mutex
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const dt_iop_order_iccprofile_info_t *const work = dt_ioppr_get_iop_work_profile_info(m, s->dev.iop);
  if(work)
    for(int k = 0; k < count; k++)
      values[k] = compensate ? dt_ioppr_compensate_middle_grey(values[k], work)
                             : dt_ioppr_uncompensate_middle_grey(values[k], work);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return work ? 0 : 1;
}

void dte_session_reprocess(dte_session *s)
{
  if(!s) return;
  g_mutex_lock(&s->lock);
  s->reprocess = TRUE;
  s->generation++;
  g_mutex_unlock(&s->lock);
}

void dte_session_set_crop_editing(dte_session *s, const int on)
{
  if(!s) return;
  g_mutex_lock(&s->lock);
  if(!on != !s->crop_editing)
  {
    s->crop_editing = on != 0;
    s->generation++;
  }
  g_mutex_unlock(&s->lock);
}

static dte_session *_session_of(dt_develop_t *dev)
{
  return (dte_session *)((char *)dev - G_STRUCT_OFFSET(dte_session, dev));
}

// the pipes the canvas shows: crop mode uncrops these only. the preview
// pipe's histograms and an export's pipe keep the crop
static gboolean _is_canvas_pipe(dte_session *s, const dt_dev_pixelpipe_t *pipe)
{
  return pipe == s->dev.full.pipe || pipe == s->draft_port.pipe;
}

// crop's own commit_params, but on the canvas pipes in crop mode with
// the whole image as its box, as crop.c's commit_params does while the
// module has the GUI's focus (crop.c:628-635). dt_iop_has_focus() needs
// a GUI (imageop.c:2875-2881), which the engine has not, so its params
// are changed on their way in instead. the ratio stays: crop reads it only
// on export and thumbnail pipes (modify_roi_out). the piece's hash is of
// the params in the history (dt_iop_commit_params), so the pipes' caches
// are invalidated from crop on when the mode changes (_set_crop_bypass)
static void _commit_crop(dt_iop_module_t *self, dt_iop_params_t *params,
                         dt_dev_pixelpipe_t *pipe, dt_dev_pixelpipe_iop_t *piece)
{
  dte_session *s = _session_of(self->dev);
  if(!_is_canvas_pipe(s, pipe) || !s->crop_bypass)
  {
    self->so->commit_params(self, params, pipe, piece);
    return;
  }
  void *whole = g_malloc(self->params_size);
  memcpy(whole, params, self->params_size);
  static const char *const edges[] = { "cx", "cy", "cw", "ch" };
  for(size_t i = 0; i < G_N_ELEMENTS(edges); i++)
  {
    dt_introspection_field_t *f = _field(self, edges[i]);
    if(f) _write(f, _field_ptr(self, whole, edges[i]), i < 2 ? 0.0 : 1.0);
  }
  self->so->commit_params(self, whole, pipe, piece);
  g_free(whole);
}

// every crop instance, new ones too, commits through _commit_crop.
// history mutex held. the lowest crop's place in the pipe, INT_MAX for none
static int _wrap_crops(dt_develop_t *dev)
{
  int order = INT_MAX;
  for(GList *m = dev->iop; m; m = g_list_next(m))
  {
    dt_iop_module_t *module = m->data;
    if(strcmp(module->op, "crop")) continue;
    module->commit_params = _commit_crop;
    order = MIN(order, module->iop_order);
  }
  return order;
}

// enter or leave crop mode on the canvas pipes: crop is committed again
// and what they cached from it on is dropped, as dt_dev_reprocess_center()
// does for a module that renders differently with the same params
static void _set_crop_bypass(dte_session *s, const gboolean on)
{
  dt_develop_t *dev = &s->dev;
  dt_pthread_mutex_lock(&dev->history_mutex);
  if(on != s->crop_bypass)
  {
    s->crop_bypass = on;
    const int order = _wrap_crops(dev);
    dt_dev_pixelpipe_t *pipes[] = { dev->full.pipe, s->draft_port.pipe };
    for(size_t i = 0; i < G_N_ELEMENTS(pipes) && order != INT_MAX; i++)
    {
      dt_dev_pixelpipe_t *p = pipes[i];
      p->changed |= DT_DEV_PIPE_SYNCH;
      p->cache_obsolete_order = MIN(p->cache_obsolete_order, (uint32_t)order);
    }
  }
  else if(on)
    _wrap_crops(dev);
  dt_pthread_mutex_unlock(&dev->history_mutex);
}

// darktable's hash of the pipe's geometry (dte_frame_geometry()). crop
// mode moves pixels without changing a setting, so it enters the hash
static uint64_t _geometry(dt_develop_t *dev, dt_dev_pixelpipe_t *pipe, const gboolean bypass)
{
  dt_hash_t hash = dt_dev_hash_distort_plus(dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL);
  if(bypass && hash != DT_INVALID_HASH)
  {
    static const char tag[] = "crop mode";
    hash = dt_hash(hash, tag, sizeof(tag));
  }
  return hash;
}

// the full pipe's, as its last pass had it. any thread
static uint64_t _full_geometry(dte_session *s)
{
  return _geometry(&s->dev, s->dev.full.pipe, __atomic_load_n(&s->full_crop_bypass, __ATOMIC_ACQUIRE));
}

// where crop's first instance lies in what the pipe's last pass output,
// at full resolution: its input, and the part its params keep, sent
// through the modules after it, as crop.c's _set_max_clip() does. crop
// itself passes the image through in crop mode, so it is left out
static gboolean _crop_frame(dte_session *s, dt_dev_pixelpipe_t *pipe, double box[4],
                            double bounds[4], double image[8])
{
  dt_develop_t *dev = &s->dev;
  dt_iop_module_t *m = _module(s, "crop", 0);
  if(!m) return FALSE;
  dt_pthread_mutex_lock(&dev->history_mutex);
  const dt_dev_pixelpipe_iop_t *piece = dt_dev_distort_get_iop_pipe(dev, pipe, m);
  const float wp = piece ? piece->buf_in.width : 0.0f;
  const float hp = piece ? piece->buf_in.height : 0.0f;
  float edges[4] = { 0.0f, 0.0f, 1.0f, 1.0f };
  static const char *const names[] = { "cx", "cy", "cw", "ch" };
  for(size_t i = 0; i < G_N_ELEMENTS(names) && piece && piece->enabled; i++)
  {
    dt_introspection_field_t *f = _field(m, names[i]);
    if(f) edges[i] = CLAMPF(_read(f, _field_ptr(m, m->params, names[i])), 0.0f, 1.0f);
  }
  const int order = m->iop_order;
  dt_pthread_mutex_unlock(&dev->history_mutex);
  if(wp < 1.0f || hp < 1.0f) return FALSE;

  float points[8] = { 0.0f, 0.0f, wp, hp,
                      edges[0] * wp, edges[1] * hp, edges[2] * wp, edges[3] * hp };
  if(!dt_dev_distort_transform_plus(dev, pipe, order, DT_DEV_TRANSFORM_DIR_FORW_EXCL, points, 4))
    return FALSE;
  for(int i = 0; i < 4; i++)
  {
    bounds[i] = points[i];
    box[i] = points[4 + i];
  }

  // the corners of what rotation (ashift) is given, through it and the
  // rest of the pipe: where the picture lies among the empty corners a
  // rotation leaves. crop's bounds when there is no rotation
  float corners[8] = { 0.0f, 0.0f, wp, 0.0f, wp, hp, 0.0f, hp };
  int from = order;
  dt_iop_module_t *a = _module(s, "ashift", 0);
  if(a)
  {
    dt_pthread_mutex_lock(&dev->history_mutex);
    const dt_dev_pixelpipe_iop_t *ap = dt_dev_distort_get_iop_pipe(dev, pipe, a);
    const float wa = ap ? ap->buf_in.width : 0.0f;
    const float ha = ap ? ap->buf_in.height : 0.0f;
    dt_pthread_mutex_unlock(&dev->history_mutex);
    if(wa >= 1.0f && ha >= 1.0f)
    {
      const float c[8] = { 0.0f, 0.0f, wa, 0.0f, wa, ha, 0.0f, ha };
      memcpy(corners, c, sizeof(c));
      from = a->iop_order;
    }
  }
  if(!dt_dev_distort_transform_plus(dev, pipe, from,
                                    from == order ? DT_DEV_TRANSFORM_DIR_FORW_EXCL
                                                  : DT_DEV_TRANSFORM_DIR_FORW_INCL,
                                    corners, 4))
    return FALSE;
  // flip mirrors about the last pixel at the scale of the pass it last
  // ran (flip.c _mirror), so the far edge of what it is given lands up to
  // a pixel of that scale before 0, where crop's bounds start. that
  // offset taken away, the corners lie in the image as crop's input does
  float shift[2] = { 0.0f, 0.0f };
  dt_iop_module_t *fm = _module(s, "flip", 0);
  if(fm && from != order && fm->iop_order > from && fm->iop_order < order)
  {
    dt_pthread_mutex_lock(&dev->history_mutex);
    dt_dev_pixelpipe_iop_t *fp = dt_dev_distort_get_iop_pipe(dev, pipe, fm);
    if(fp && fp->enabled && fm->distort_transform && fp->buf_in.width > 0 && fp->buf_in.height > 0)
    {
      float ends[4] = { 0.0f, 0.0f, fp->buf_in.width, fp->buf_in.height };
      fm->distort_transform(fm, fp, ends, 2);
      shift[0] = MIN(ends[0], ends[2]);
      shift[1] = MIN(ends[1], ends[3]);
    }
    dt_pthread_mutex_unlock(&dev->history_mutex);
  }
  for(int i = 0; i < 8; i++) image[i] = corners[i] - shift[i % 2];
  return TRUE;
}

// crop.c _reduce_aligners
static gboolean _reduce_aligners(int *ialign_w, int *ialign_h)
{
  int align_w = MAX(1, abs(*ialign_w));
  int align_h = MAX(1, abs(*ialign_h));
  for(int i = 7; i > 1; i--)
  {
    while(align_w % i == 0 && align_h % i == 0)
    {
      align_w /= i;
      align_h /= i;
    }
  }
  *ialign_w = align_w;
  *ialign_h = align_h;
  return align_w <= 16 && align_h <= 16 && (align_w > 1 || align_h > 1);
}

int dte_session_crop_params(dte_session *s, const double box[4], const int ratio_d, const int ratio_n,
                            double params[4])
{
  if(!s || !box || !params) return 0;
  dt_develop_t *dev = &s->dev;
  dt_iop_module_t *m = _module(s, "crop", 0);
  if(!m) return 0;
  dt_dev_pixelpipe_t *fpipe = dev->full.pipe;
  // what follows is crop.c _commit_box, from the box in what the full
  // pipe outputs back to crop's params
  float points[4] = { box[0], box[1], box[2], box[3] };
  if(!dt_dev_distort_backtransform_plus(dev, fpipe, m->iop_order, DT_DEV_TRANSFORM_DIR_FORW_EXCL,
                                        points, 2))
    return 0;
  dt_pthread_mutex_lock(&dev->history_mutex);
  const dt_dev_pixelpipe_iop_t *piece = dt_dev_distort_get_iop_pipe(dev, fpipe, m);
  // in crop mode crop passes its input through on this pipe
  // (_commit_crop), as it does in darktable while it has the focus: its
  // output is its input
  const int bw = piece ? piece->buf_out.width : 0;
  const int bh = piece ? piece->buf_out.height : 0;
  dt_pthread_mutex_unlock(&dev->history_mutex);
  if(bw < 1 || bh < 1) return 0;

  if(ratio_d != 0 && ratio_n != 0)
  {
    const gboolean landscape = bw >= bh;
    const gboolean flipped = ratio_d < 0;
    const float rd = MAX(1, abs(ratio_d));
    const float rn = MAX(1, ratio_n);
    const float aspect = flipped ? rn / rd : rd / rn;
    float width = points[2] - points[0];
    float height = points[3] - points[1];
    if(width > height) height = landscape ? width / aspect : width * aspect;
    else               width  = landscape ? height * aspect : height / aspect;

    int align_w = flipped == landscape ? ratio_n : ratio_d;
    int align_h = flipped == landscape ? ratio_d : ratio_n;
    const gboolean exact = _reduce_aligners(&align_w, &align_h);
    const int dw = exact ? (int)width % align_w : 0;
    const int dh = exact ? (int)height % align_h : 0;
    points[0] += (float)dw / 2.0f;
    points[1] += (float)dh / 2.0f;
    points[2] = points[0] + width - dw;
    points[3] = points[1] + height - dh;
  }

  // crop.c MIN_CROP_SIZE
  const float min_size = 0.01f;
  params[0] = CLAMPF(points[0] / (float)bw, 0.0f, 1.0f - min_size);
  params[1] = CLAMPF(points[1] / (float)bh, 0.0f, 1.0f - min_size);
  params[2] = CLAMPF(points[2] / (float)bw, min_size, 1.0f);
  params[3] = CLAMPF(points[3] / (float)bh, min_size, 1.0f);
  return 1;
}

void dte_session_cache_bytes(dte_session *s, uint64_t *full, uint64_t *draft)
{
  *full = *draft = 0;
  if(!s) return;
  // the render thread updates it during a pass; a relaxed read is enough
  // for a figure in a report
  *full = __atomic_load_n(&s->dev.full.pipe->cache.allmem, __ATOMIC_RELAXED);
  *draft = __atomic_load_n(&s->draft_port.pipe->cache.allmem, __ATOMIC_RELAXED);
}

void dte_session_free_caches(dte_session *s)
{
  if(!s) return;
  g_mutex_lock(&s->render_lock);
  dt_dev_pixelpipe_t *pipes[] = { s->dev.full.pipe, s->draft_port.pipe };
  for(size_t i = 0; i < G_N_ELEMENTS(pipes); i++)
  {
    dt_dev_pixelpipe_cache_flush(pipes[i]);
    // it frees what the flush only marked
    dt_dev_pixelpipe_cache_checkmem(pipes[i], FALSE);
  }
  g_mutex_unlock(&s->render_lock);
}

static void _add_state(JsonBuilder *b, const char *op, const int instance, const gboolean enabled, const dt_hash_t hash)
{
  json_builder_begin_object(b);
  dte_json_string(b, "op", op);
  dte_json_int(b, "instance", instance);
  dte_json_bool(b, "enabled", enabled);
  // as text: JSON numbers would not hold all 64 bits
  gchar *text = g_strdup_printf("%016" PRIx64, (uint64_t)hash);
  dte_json_string(b, "hash", text);
  g_free(text);
  json_builder_end_object(b);
}

char *dte_session_pipe_json(dte_session *s, const int draft)
{
  if(!s) return NULL;
  g_mutex_lock(&s->render_lock);
  dt_dev_pixelpipe_t *pipe = draft ? s->draft_port.pipe : s->dev.full.pipe;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  for(GList *n = pipe->nodes; n; n = g_list_next(n))
  {
    const dt_dev_pixelpipe_iop_t *piece = n->data;
    _add_state(b, piece->module->op, piece->module->multi_priority, piece->enabled, piece->hash);
  }
  g_mutex_unlock(&s->render_lock);
  json_builder_end_array(b);
  return dte_json_finish(b);
}

char *dte_session_history_json(dte_session *s)
{
  if(!s) return NULL;
  dt_develop_t *dev = &s->dev;
  JsonBuilder *b = json_builder_new();
  json_builder_begin_array(b);
  dt_pthread_mutex_lock(&dev->history_mutex);
  int i = 0;
  for(GList *h = dev->history; h && i < dev->history_end; h = g_list_next(h), i++)
  {
    const dt_dev_history_item_t *item = h->data;
    dt_hash_t hash = dt_hash(DT_INITHASH, item->params, item->module->params_size);
    hash = dt_hash(hash, item->blend_params, sizeof(dt_develop_blend_params_t));
    _add_state(b, item->op_name, item->multi_priority, item->enabled, hash);
  }
  dt_pthread_mutex_unlock(&dev->history_mutex);
  json_builder_end_array(b);
  return dte_json_finish(b);
}

void dte_session_sync(dte_session *s)
{
  if(!s) return;
  g_mutex_lock(&s->render_lock);
  _apply_queued(s);
  g_mutex_unlock(&s->render_lock);
}

uint64_t dte_session_generation(const dte_session *s)
{
  if(!s) return 0;
  g_mutex_lock((GMutex *)&s->lock);
  const uint64_t g = s->generation;
  g_mutex_unlock((GMutex *)&s->lock);
  return g;
}

// the queued changes, oldest first; the queue is left empty. call with
// s->render_lock and s->lock held
static GList *_take_pending(dte_session *s)
{
  GList *pending = s->pending;
  s->pending = NULL;
  s->applying = pending;
  return pending;
}

static gboolean _is_dng_look(const dt_iop_module_t *m, const void *params)
{
  const dt_colorspaces_color_profile_type_t type =
    *(const dt_colorspaces_color_profile_type_t *)m->so->get_p(params, "type");
  return type == DT_COLORSPACE_FORWARD_MATRIX || type == DT_COLORSPACE_DNG_LOOK;
}

// whether a change to colorin's profiles needs every module committed
// again, not colorin's alone: a new working profile, which the modules
// after colorin read when committed (darktable rebuilds the pipe,
// colorin.c _workicc_changed), or the DNG look switched on or off, which
// another module follows (colorin.c _profile_changed)
static gboolean _colorin_synchs(const dt_iop_module_t *m, const char *field, const void *before)
{
  if(strcmp(m->op, "colorin")) return FALSE;
  if(!strcmp(field, "type_work") || !strcmp(field, "filename_work")) return TRUE;
  return !strcmp(field, "type") && _is_dng_look(m, before) != _is_dng_look(m, m->params);
}

// a new instance of m, as dt_iop_gui_duplicate() makes one
// (imageop.c:875-960) without its GUI: m goes into the history first, the
// instance is placed right after it (dt_dev_module_duplicate_ext,
// develop.c:4040), takes the image's defaults or m's settings, and its
// creation is a history item of its own, which switches it on
static void _new_instance(dte_session *s, dt_iop_module_t *m, const gboolean duplicate)
{
  dt_develop_t *dev = &s->dev;
  if(m->flags() & IOP_FLAGS_ONE_INSTANCE) return;
  dt_dev_add_history_item_ext(dev, m, FALSE, FALSE);
  dt_iop_module_t *n = dt_dev_module_duplicate_ext(dev, m, TRUE);
  if(!n) return;
  dt_iop_reload_defaults(n);
  if(duplicate)
  {
    memcpy(n->params, m->params, n->params_size);
    if(n->flags() & IOP_FLAGS_SUPPORTS_BLENDING)
    {
      dt_iop_commit_blend_params(n, m->blend_params, NULL);
      // darktable gives the copy masks of its own (dt_masks_iop_use_same_as),
      // which works on the GUI's develop only; drawn masks are not edited
      // here, so the copy has none rather than sharing m's
      n->blend_params->mask_id = NO_MASKID;
      n->blend_params->blend_mask_id = NO_MASKID;
    }
  }
  dt_dev_add_history_item_ext(dev, n, TRUE, FALSE);
  dev->full.pipe->changed |= DT_DEV_PIPE_REMOVE;
  s->newest = n;
}

// the instance that takes m's place when m is deleted, as
// _gui_delete_callback() picks it (imageop.c:644-662): the next instance
// in the pipe, or else the one before
static dt_iop_module_t *_other_instance(const dt_develop_t *dev, const dt_iop_module_t *m)
{
  dt_iop_module_t *other = NULL;
  gboolean found = FALSE;
  for(GList *l = dev->iop; l; l = g_list_next(l))
  {
    dt_iop_module_t *mod = l->data;
    if(mod == m)
    {
      found = TRUE;
      if(other) break;
    }
    else if(mod->instance == m->instance)
    {
      other = mod;
      if(found) break;
    }
  }
  return other;
}

// remove an instance, as _gui_delete_callback() does (imageop.c:638-732)
// without its GUI: its history items go, as dt_dev_module_remove() takes
// them with a GUI only (develop.c:4146-4163), and instance 0 hands its
// number on to the first other instance in the history, so a module
// always has an instance 0
static void _delete_instance(dte_session *s, dt_iop_module_t *m)
{
  dt_develop_t *dev = &s->dev;
  dt_iop_module_t *next = _other_instance(dev, m);
  if(!next) return;

  int pos = 0;
  for(GList *l = dev->history; l;)
  {
    GList *following = g_list_next(l);
    dt_dev_history_item_t *hist = l->data;
    if(hist->module == m)
    {
      dt_dev_free_history_item(hist);
      dev->history = g_list_delete_link(dev->history, l);
      if(pos < dev->history_end) dev->history_end--;
    }
    else
      pos++;
    l = following;
  }
  dev->iop = g_list_remove(dev->iop, m);

  if(m->multi_priority == 0)
  {
    dt_iop_module_t *first = NULL;
    for(GList *l = dev->history; l && !first; l = g_list_next(l))
    {
      dt_dev_history_item_t *hist = l->data;
      if(hist->module->instance == m->instance) first = hist->module;
    }
    if(!first) first = next;
    // the first keeps its place: darktable renumbers the module only, and
    // it then took the removed one's place in the order list, which is
    // kept by number
    GList *gone = dt_ioppr_get_iop_order_link(dev->iop_order_list, m->op, 0);
    if(gone)
    {
      free(gone->data);
      dev->iop_order_list = g_list_delete_link(dev->iop_order_list, gone);
    }
    GList *kept = dt_ioppr_get_iop_order_link(dev->iop_order_list, first->op, first->multi_priority);
    if(kept) ((dt_iop_order_entry_t *)kept->data)->instance = 0;
    dt_iop_update_multi_priority(first, 0);
    for(GList *l = dev->history; l; l = g_list_next(l))
    {
      dt_dev_history_item_t *hist = l->data;
      if(hist->module == first) hist->multi_priority = 0;
    }
  }
  // the removed instance's place in the order list goes too
  // (iop_order.c:1281)
  dt_ioppr_resync_iop_list(dev);
  dt_ioppr_resync_modules_order(dev);
  _retire(s, m);
  dev->full.pipe->changed |= DT_DEV_PIPE_REMOVE;
}

// name an instance, as the rename entry does (imageop.c:1014-1049,
// dt_iop_update_multi_name) without its GUI: a history item records the
// name. an empty name gives back darktable's own, which adding the item
// sets (develop.c:1343, _dev_auto_module_label_locked). unlike darktable,
// the module is not switched on by it
static void _rename_instance(dte_session *s, dt_iop_module_t *m, const char *text)
{
  gchar *name = g_strstrip(g_strdup(text ? text : ""));
  const gboolean named = *name != '\0';
  if(named != m->multi_name_hand_edited || (named && strcmp(name, m->multi_name)))
  {
    g_strlcpy(m->multi_name, name, sizeof(m->multi_name));
    m->multi_name_hand_edited = named;
    dt_dev_add_history_item_ext(&s->dev, m, FALSE, FALSE);
  }
  g_free(name);
}

// the module an instance moves past: the next one after it in the pipe
// (later) or before it, leaving out those darktable never shows, as the
// module menu takes the next visible module (imageop.c:768-797, and
// _get_multi_show 1112-1145). deprecated ones are not shown here either.
// call with the history mutex held
static dt_iop_module_t *_neighbor(const dt_develop_t *dev, const dt_iop_module_t *m,
                                  const gboolean later)
{
  GList *at = g_list_find(dev->iop, m);
  for(GList *l = at ? (later ? g_list_next(at) : g_list_previous(at)) : NULL; l;
      l = later ? g_list_next(l) : g_list_previous(l))
  {
    dt_iop_module_t *mod = l->data;
    if(!dt_iop_is_hidden(mod) && !(mod->flags() & IOP_FLAGS_DEPRECATED))
      return mod->iop_order != INT_MAX ? mod : NULL;
  }
  return NULL;
}

// whether darktable's rules let m move past its neighbor
static gboolean _can_move(const dt_develop_t *dev, dt_iop_module_t *m, const gboolean later)
{
  dt_iop_module_t *n = _neighbor(dev, m, later);
  return n && (later ? dt_ioppr_check_can_move_after_iop(dev->iop, m, n)
                     : dt_ioppr_check_can_move_before_iop(dev->iop, m, n));
}

// move an instance past its neighbor, as the module menu's move up and
// move down do (imageop.c:798-866) without their GUI: a history item
// records the new place. unlike darktable, it does not switch the module on
static void _move_instance(dte_session *s, dt_iop_module_t *m, const gboolean later)
{
  dt_develop_t *dev = &s->dev;
  if(!_can_move(dev, m, later)) return;
  dt_iop_module_t *n = _neighbor(dev, m, later);
  const gboolean moved = later ? dt_ioppr_move_iop_after(dev, m, n) : dt_ioppr_move_iop_before(dev, m, n);
  if(!moved) return;
  dt_dev_add_history_item_ext(dev, m, FALSE, FALSE);
  dev->full.pipe->changed |= DT_DEV_PIPE_REMOVE;
}

// apply a queued change to a module's instances. call with the history
// mutex held
static void _change_instances(dte_session *s, dt_iop_module_t *m, const _pending_t *p)
{
  switch(p->kind)
  {
    case _KIND_NEW: _new_instance(s, m, p->value != 0.0); break;
    case _KIND_DELETE: _delete_instance(s, m); break;
    case _KIND_RENAME: _rename_instance(s, m, p->text); break;
    case _KIND_MOVE: _move_instance(s, m, p->value != 0.0); break;
    default: break;
  }
  // the pipe is rebuilt: no module's input is worth keeping in particular
  s->edited = NULL;
  s->change = ++s->last_change;
}

int dte_session_new_instance(dte_session *s, const char *op, const int instance, const int duplicate)
{
  if(!s) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  if(!m || (m->flags() & IOP_FLAGS_ONE_INSTANCE)) return 1;
  _queue(s, _KIND_NEW, op, instance, NULL, duplicate ? 1.0 : 0.0, NULL);
  return 0;
}

int dte_session_delete_instance(dte_session *s, const char *op, const int instance)
{
  if(!s) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const gboolean other = m && _other_instance(&s->dev, m);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  if(!other) return 1;
  _queue(s, _KIND_DELETE, op, instance, NULL, 0.0, NULL);
  return 0;
}

int dte_session_rename_instance(dte_session *s, const char *op, const int instance,
                                const char *name)
{
  if(!s || !name) return 1;
  dt_iop_module_t *m = _checked_module(s, op, instance);
  if(!m || strlen(name) >= sizeof(m->multi_name)) return 1;
  _queue(s, _KIND_RENAME, op, instance, NULL, 0.0, name);
  return 0;
}

int dte_session_move_instance(dte_session *s, const char *op, const int instance, const int later)
{
  if(!s) return 1;
  dt_iop_module_t *m = _module(s, op, instance);
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const gboolean can = m && _can_move(&s->dev, m, later != 0);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  if(!can) return 1;
  _queue(s, _KIND_MOVE, op, instance, NULL, later ? 1.0 : 0.0, NULL);
  return 0;
}

static gboolean _names_film_data(const char *field)
{
  return !strcmp(field, "lut_hash") || !strcmp(field, "pack_hash");
}

// write a queued value into the module's params and the history. whether
// every module is to be committed again. call with the history mutex held
static gboolean _write_value(dte_session *s, dt_iop_module_t *m, const _pending_t *p, const dte_film_stamp film)
{
  dt_introspection_field_t *f = p->text ? _text_field(m, p->field) : _field(m, p->field);
  if(!f) return FALSE;
  void *before = g_malloc(m->params_size);
  memcpy(before, m->params, m->params_size);
  if(p->text)
    g_strlcpy(m->so->get_p(m->params, p->field), p->text, f->Array.count);
  else
    _write(f, _field_ptr(m, m->params, p->field), p->value);
  // a value the setting already has, picked again from a menu, would
  // add a history item that changes nothing
  const gboolean same = m->enabled && !memcmp(before, m->params, m->params_size);
  const gboolean synch = !same && _colorin_synchs(m, p->field, before);
  g_free(before);
  if(same) return FALSE;
  if(film.module == m && !_names_film_data(p->field)) dte_spektrafilm_take_stamp(m, film);
  s->change = ++s->last_change;
  s->edited = m;
  // as in darktable, changing a module's setting switches it on
  dt_dev_add_history_item_ext(&s->dev, m, TRUE, FALSE);
  return synch;
}

static void _write_enabled(dte_session *s, dt_iop_module_t *m, const gboolean enabled)
{
  if(m->enabled == enabled) return;
  s->change = ++s->last_change;
  s->edited = m;
  m->enabled = enabled;
  // enable FALSE leaves m->enabled as set here
  dt_dev_add_history_item_ext(&s->dev, m, m->enabled, FALSE);
}

// write queued changes into the modules' params and the history, and free
// them. _apply_pending() says when
static void _write_pending(dte_session *s, GList *pending, const dte_film_stamp film)
{
  dt_develop_t *dev = &s->dev;
  dt_pthread_mutex_lock(&dev->history_mutex);
  // the history marks dev->full's pipe for what it must synchronize
  // (_dev_add_history_item_ext in develop.c): the draft pipe needs the
  // same marks. the ones these changes add are collected apart from those
  // the full pipe still holds, which the draft pipe may already have
  // acted on
  const dt_dev_pixelpipe_change_t held = dev->full.pipe->changed;
  dev->full.pipe->changed = DT_DEV_PIPE_UNCHANGED;
  gboolean synch = FALSE;
  for(GList *l = pending; l; l = g_list_next(l))
  {
    const _pending_t *p = l->data;
    dt_iop_module_t *m = p->op ? _module(s, p->op, p->instance) : NULL;
    // unless it was deleted or undone since
    if(p->op && p->instance == DTE_NEWEST_INSTANCE && s->newest && !strcmp(s->newest->op, p->op)
       && g_list_find(dev->iop, s->newest))
      m = s->newest;
    if(p->op && !m) continue;
    switch(p->kind)
    {
      case _KIND_VALUE: synch |= _write_value(s, m, p, film); break;
      case _KIND_ENABLED: _write_enabled(s, m, p->value != 0.0); break;
      case _KIND_NEW:
      case _KIND_DELETE:
      case _KIND_RENAME:
      case _KIND_MOVE: _change_instances(s, m, p); break;
      case _KIND_CHECKPOINT: _take_checkpoint(s, p->checkpoint); break;
      case _KIND_RESTORE: _restore(s, p->checkpoint); break;
      case _KIND_FORGET:
        g_mutex_lock(&s->lock);
        g_hash_table_remove(s->checkpoints, &p->checkpoint);
        g_mutex_unlock(&s->lock);
        break;
      case _KIND_DISCARD:
        // it writes the library too: not beside a save, which it waits for
        g_mutex_lock(&dte_library_write_lock);
        _read_history_again(s, TRUE);
        s->saved = _UNSAVED;
        g_mutex_unlock(&dte_library_write_lock);
        s->change = ++s->last_change;
        break;
      case _KIND_COPY: dte_copy_from(&s->dev, p->data); break;
      case _KIND_PASTE: _paste(s, p->data); break;
      case _KIND_RELOAD:
        g_mutex_lock(&dte_library_write_lock);
        _read_history_again(s, FALSE);
        g_mutex_unlock(&dte_library_write_lock);
        s->change = ++s->last_change;
        break;
    }
  }
  if(synch) dev->full.pipe->changed |= DT_DEV_PIPE_SYNCH;
  const dt_dev_pixelpipe_change_t added = dev->full.pipe->changed;
  dev->full.pipe->changed = held | added;
  s->draft_port.pipe->changed |= added;
  dev->preview_pipe->changed |= added;
  if(pending) _note_edit(s, FALSE);
  // whoever finds a value here no more reads the edit, which has it
  g_mutex_lock(&s->lock);
  s->applying = NULL;
  g_mutex_unlock(&s->lock);
  dt_pthread_mutex_unlock(&dev->history_mutex);
  g_list_free_full(pending, _pending_free);
}

// write queued changes, as _write_pending(). call with s->render_lock
// held, so no full or draft pass runs meanwhile. a histogram pass may be
// running beside this thread: what adds, removes or reorders modules, or
// restores a checkpoint, waits for it, as darktable's GUI locks its screen
// pipes for those (dt_dev_pixelpipe_stop_and_lock_all: imageop.c,
// libs/history.c). values and switches are written meanwhile, as
// darktable's are. the pipe's mutex comes before the history mutex, as
// there
static void _apply_pending(dte_session *s, GList *pending)
{
  gboolean structural = FALSE;
  dt_iop_module_t *film = NULL;
  for(GList *l = pending; l; l = g_list_next(l))
  {
    const _pending_t *p = l->data;
    structural |= _is_structural(p->kind);
    if(!film && p->kind == _KIND_VALUE && !strcmp(p->op, "spektrafilm")) film = _module(s, p->op, p->instance);
  }
  // before the history mutex: it reads files
  const dte_film_stamp stamp = film ? dte_spektrafilm_stamp(film) : (dte_film_stamp){ 0 };
  if(structural)
  {
    dt_dev_pixelpipe_t *preview = s->dev.preview_pipe;
    dt_pthread_mutex_lock(&preview->mutex);
    _write_pending(s, pending, stamp);
    dt_pthread_mutex_unlock(&preview->mutex);
  }
  else
    _write_pending(s, pending, stamp);
}

// the module whose input a pass keeps in its pipe's cache. on the GPU a
// pipe keeps only dev->history_last_module's, which an edit sets and
// every pass clears (important_input in _dev_pixelpipe_process_rec,
// pixelpipe_hb.c). a drag's drafts keep the edited module's. the full
// pipe renders after the drag, without having seen it, so it keeps the
// output of demosaicscale: the raw stages before it are most of a pass,
// and most edits come after it. call with the history
// mutex held
static dt_iop_module_t *_cache_hint(dte_session *s, const dt_dev_pixelpipe_t *pipe,
                                     const gboolean draft)
{
  dt_iop_module_t *scale = _module(s, "demosaicscale", 0);
  if(draft || !scale || (s->edited && s->edited->iop_order < scale->iop_order))
    return s->edited;
  // the first pass after opening has no nodes yet. without a hint it keeps
  // nothing, and the first drag's settle starts from the raw again (400
  // instead of 210 ms on an ARW at 1800x1200). the modules' switches stand
  // in for the nodes; distorting ones are passed over, as they often pass
  // the image through (flip with nothing to turn), and a later module's
  // input is still the scaled image with them applied
  if(!pipe->nodes)
  {
    dt_iop_module_t *next = NULL;
    for(GList *m = s->dev.iop; m; m = g_list_next(m))
    {
      dt_iop_module_t *module = m->data;
      if(module->iop_order > scale->iop_order && module->enabled
         && !(module->operation_tags() & IOP_TAG_DISTORT)
         && (!next || module->iop_order < next->iop_order))
        next = module;
    }
    return next ? next : s->edited;
  }
  // the next module the pipe runs: one switched on may still pass the
  // image through, as flip does when there is nothing to turn, and those
  // have no input to keep. the nodes are as the previous pass left them
  gboolean after = FALSE;
  for(GList *n = pipe->nodes; n; n = g_list_next(n))
  {
    const dt_dev_pixelpipe_iop_t *piece = n->data;
    if(after && piece->enabled) return piece->module;
    after |= piece->module == scale && piece->enabled;
  }
  return s->edited;
}

// the modules whose input histogram the engine hands out. darktable
// collects it for their graphs on the preview pipe only: their
// commit_params switch it on there and off on every other pipe
// (rgbcurve.c:1754-1762, tonecurve.c:741-744). the engine runs the
// preview pipe for nothing else
static gboolean _keeps_histogram(const dt_iop_module_t *m)
{
  return !strcmp(m->op, "rgbcurve") || !strcmp(m->op, "tonecurve");
}

#define _HISTOGRAM_BINS 256
#define _HISTOGRAM_SIZE (sizeof(uint32_t) * 4 * _HISTOGRAM_BINS)

// the module's own commit_params, which asks the preview pipe's piece for
// its input histogram. without a GUI the pipe collects only what is not
// DT_REQUEST_ONLY_IN_GUI (_collect_histogram_on_CPU, pixelpipe_hb.c), and
// a piece starts as that (dt_dev_pixelpipe_create_nodes)
static void _commit_with_histogram(dt_iop_module_t *self, dt_iop_params_t *params,
                                   dt_dev_pixelpipe_t *pipe, dt_dev_pixelpipe_iop_t *piece)
{
  self->so->commit_params(self, params, pipe, piece);
  if(pipe == self->dev->preview_pipe) piece->request_histogram &= ~DT_REQUEST_ONLY_IN_GUI;
}

// every curve module, new instances too, commits through
// _commit_with_histogram. history mutex held
static void _ask_histograms(dt_develop_t *dev)
{
  for(GList *m = dev->iop; m; m = g_list_next(m))
  {
    dt_iop_module_t *module = m->data;
    if(_keeps_histogram(module) && module->commit_params != _commit_with_histogram)
      module->commit_params = _commit_with_histogram;
  }
}

// after a histogram pass: each curve module's histogram, copied out of
// its piece. a piece whose output came from the cache was not run and
// keeps the histogram it last collected, of the same input, as the pipe's
// region never moves. one switched off has none, as
// darktable's graph draws none; with pipe NULL there are none at all
static void _keep_histograms(dte_session *s, const dt_dev_pixelpipe_t *pipe)
{
  GHashTable *kept = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
  for(GList *n = pipe ? pipe->nodes : NULL; n; n = g_list_next(n))
  {
    const dt_dev_pixelpipe_iop_t *piece = n->data;
    if(!_keeps_histogram(piece->module) || !piece->enabled || !piece->histogram
       || piece->histogram_stats.bins_count != _HISTOGRAM_BINS || piece->histogram_stats.ch != 3)
      continue;
    uint32_t *copy = g_malloc(_HISTOGRAM_SIZE);
    memcpy(copy, piece->histogram, _HISTOGRAM_SIZE);
    g_hash_table_insert(kept, g_strdup_printf("%s:%d", piece->module->op, piece->module->multi_priority), copy);
  }

  g_mutex_lock(&s->lock);
  gboolean changed = g_hash_table_size(kept) != g_hash_table_size(s->histograms);
  GHashTableIter it;
  gpointer key, value;
  g_hash_table_iter_init(&it, kept);
  while(!changed && g_hash_table_iter_next(&it, &key, &value))
  {
    const uint32_t *before = g_hash_table_lookup(s->histograms, key);
    changed = !before || memcmp(before, value, _HISTOGRAM_SIZE);
  }
  GHashTable *old = s->histograms;
  s->histograms = kept;
  g_mutex_unlock(&s->lock);
  g_hash_table_destroy(old);
  if(changed) __atomic_add_fetch(&s->histogram_serial, 1, __ATOMIC_RELEASE);
}

int dte_session_histogram(dte_session *s, const char *op, const int instance, uint32_t *bins)
{
  if(!s || !op || !bins) return -1;
  gchar *key = g_strdup_printf("%s:%d", op, instance);
  g_mutex_lock(&s->lock);
  const uint32_t *h = g_hash_table_lookup(s->histograms, key);
  if(h) memcpy(bins, h, _HISTOGRAM_SIZE);
  g_mutex_unlock(&s->lock);
  g_free(key);
  return h ? 0 : -1;
}

// what a pass of the edit as it stands shows (dte_frame_edit()). history
// mutex held
static uint64_t _shown_edit(const dte_session *s)
{
  return s->change + (s->reprocessed << 48);
}

uint64_t dte_session_histogram_serial(const dte_session *s)
{
  return s ? __atomic_load_n(&s->histogram_serial, __ATOMIC_ACQUIRE) : 0;
}

// a pass of the preview pipe, if the edit changed since its last. without
// overview, only while a curve module is on and no change waits to be
// rendered; with it, whatever is on, and the frame of the whole image it
// left, which may be the last pass's, is handed out. TRUE if it rendered
static gboolean _render_preview(dte_session *s, dte_frame **overview)
{
  // not the render lock: the pass runs beside the full and draft pipes',
  // as darktable's preview job runs on a worker of its own
  // (DT_CTL_WORKER_ZOOM_FILL, dt_dev_process_preview). darktable's GUI
  // edits the history meanwhile under the history mutex, as the render
  // thread does here; what changes the pipe's modules waits for the pass
  // (_apply_pending)
  g_mutex_lock(&s->hist_lock);
  dt_develop_t *dev = &s->dev;
  dt_dev_pixelpipe_t *pipe = dev->preview_pipe;
  // a change queued meanwhile has its frame to render first; the render
  // loop asks again once it settles
  g_mutex_lock(&s->lock);
  const gboolean waiting = s->generation != s->applied;
  g_mutex_unlock(&s->lock);

  dt_pthread_mutex_lock(&dev->history_mutex);
  gboolean wanted = overview != NULL;
  for(GList *m = dev->iop; m && !wanted; m = g_list_next(m))
  {
    const dt_iop_module_t *module = m->data;
    wanted = module->enabled && _keeps_histogram(module);
  }
  const uint64_t edit = _shown_edit(s);
  // what was applied since its last pass has marked it; without marks its
  // histograms are those of the edit as it stands
  const gboolean current = !pipe->loading && pipe->status == DT_DEV_PIXELPIPE_VALID
                           && pipe->changed == DT_DEV_PIPE_UNCHANGED;
  // the full pipe loads the image; a pass started before that renders
  // nothing (dt_dev_process_image_job)
  const gboolean run = wanted && !current && (!waiting || overview) && !dev->full.pipe->loading;
  if(run)
  {
    // the full pipe's first pass, without a GUI, takes the loading mark
    // off the preview pipe too (develop.c, dt_dev_process_image_job), and
    // the preview job then builds no nodes
    if(!pipe->nodes) pipe->loading = TRUE;
    _ask_histograms(dev);
  }
  dt_pthread_mutex_unlock(&dev->history_mutex);

  if(run)
  {
    // the preview job takes its input as DT_MIPMAP_BEST_EFFORT and, when
    // the cache has none yet, renders nothing and has a background job
    // make it (develop.c, dt_dev_process_image_job). made here, from the
    // full image already loaded, the first pass has it
    dt_mipmap_buffer_t buf;
    dt_mipmap_cache_get(&buf, s->imgid, DT_MIPMAP_F, DT_MIPMAP_BLOCKING, 'r');
    if(buf.buf) dt_mipmap_cache_release(&buf);
    // as darktable's preview job, without a viewport. after it, the job
    // records the image's final size from darktable.develop, which is
    // darktable's GUI develop; without a GUI there is none, and it would
    // write a size of 0 into the library on every pass
    // (dt_image_update_final_size). the flag is read there and in
    // _dev_add_history_item(), for the module with the GUI's focus, which
    // without a GUI is none
    dev->history_postpone_invalidate = TRUE;
    dt_dev_process_image_job(dev, NULL, pipe, -1, DT_DEVICE_NONE);
    dev->history_postpone_invalidate = FALSE;
    // only a preview job rebuilds the nodes, and only this thread runs one
    if(pipe->status == DT_DEV_PIXELPIPE_VALID) _keep_histograms(s, pipe);
  }
  // none on: none to show, and the pipe catches up when one is switched on
  else if(!wanted)
    _keep_histograms(s, NULL);

  if(overview && (run || current) && pipe->status == DT_DEV_PIXELPIPE_VALID)
  {
    dt_frame_t *frame = dt_dev_pixelpipe_frame(pipe);
    if(frame)
    {
      dte_frame *out = g_new0(dte_frame, 1);
      out->frame = frame;
      out->edit = edit;
      out->scale = dt_frame_geometry(frame)->scale;
      out->image_width = pipe->processed_width;
      out->image_height = pipe->processed_height;
      *overview = out;
    }
  }
  g_mutex_unlock(&s->hist_lock);
  return run;
}

int dte_session_render_histograms(dte_session *s)
{
  return s ? _render_preview(s, NULL) : 0;
}

dte_frame *dte_session_render_overview(dte_session *s)
{
  dte_frame *overview = NULL;
  if(s) _render_preview(s, &overview);
  return overview;
}

dte_frame *dte_session_render(dte_session *s)
{
  if(!s) return NULL;
  g_mutex_lock(&s->render_lock);
  dt_develop_t *dev = &s->dev;

  g_mutex_lock(&s->lock);
  GList *pending = NULL;
  if(!s->held)
  {
    pending = _take_pending(s);
    s->applied = s->generation;
  }
  // a held batch is not in this pass, and the frame must not claim it
  const uint64_t generation = s->applied;
  const gboolean viewport_changed = s->viewport_changed;
  s->viewport_changed = FALSE;
  const gboolean draft_changed = s->draft_changed;
  s->draft_changed = FALSE;
  const gboolean reprocess = s->reprocess;
  s->reprocess = FALSE;
  const gboolean zoom_changed = s->zoom_changed;
  s->zoom_changed = FALSE;
  const float draft = s->draft;
  const int width = s->width, height = s->height;
  const float zoom_scale = s->zoom_scale, zoom_x = s->zoom_x, zoom_y = s->zoom_y;
  const gboolean crop_editing = s->crop_editing;
  g_mutex_unlock(&s->lock);

  // changes are applied here, between passes: written into the history
  // while a pass runs, they would make dt_dev_process_image_job() restart
  // it, which a continuous slider drag would keep doing (develop.c, the
  // restart at the end of the job)
  _apply_pending(s, pending);
  // after the changes: a crop instance they added is wrapped too
  if(crop_editing || s->crop_bypass) _set_crop_bypass(s, crop_editing);

  // both viewports follow the view, so that either is ready to render it;
  // the draft's is the same view in fewer pixels: a smaller viewport, and
  // a region at a proportionally smaller scale
  if(viewport_changed)
  {
    dev->full.width = dev->full.orig_width = width;
    dev->full.height = dev->full.orig_height = height;
    dev->full.pipe->changed |= DT_DEV_PIPE_ZOOMED;
  }
  if(zoom_changed || viewport_changed) _apply_zoom(&dev->full, zoom_scale, zoom_x, zoom_y);
  dt_dev_viewport_t *draft_port = &s->draft_port;
  if(viewport_changed || draft_changed)
  {
    draft_port->width = draft_port->orig_width = MAX(1, (int)(width * draft));
    draft_port->height = draft_port->orig_height = MAX(1, (int)(height * draft));
    draft_port->pipe->changed |= DT_DEV_PIPE_ZOOMED;
  }
  if(zoom_changed || viewport_changed || draft_changed)
    _follow_zoom(draft_port, &dev->full, draft);

  if(reprocess)
  {
    // as dt_dev_reprocess_center(): every module committed again, every
    // cached output dropped. spektrafilm reloads its pack on commit when
    // a download changed what is installed (_ensure_sim). the preview
    // pipe's marks change under the history mutex: a histogram pass may be
    // synchronizing it
    dt_pthread_mutex_lock(&dev->history_mutex);
    dt_dev_pixelpipe_t *pipes[] = { dev->full.pipe, draft_port->pipe, dev->preview_pipe };
    for(size_t i = 0; i < G_N_ELEMENTS(pipes); i++)
    {
      dt_dev_pixelpipe_t *p = pipes[i];
      p->changed |= DT_DEV_PIPE_SYNCH;
      p->cache_obsolete_order = 0;
    }
    s->reprocessed++;
    dt_pthread_mutex_unlock(&dev->history_mutex);
  }

  // the full pipe renders first, whatever is asked: dt_dev_process_image_job()
  // starts no other pipe while it is loading the image
  dt_dev_viewport_t *port = draft < 1.0f && !dev->full.pipe->loading ? draft_port : &dev->full;
  dt_dev_pixelpipe_t *pipe = port->pipe;
  dt_pthread_mutex_lock(&dev->history_mutex);
  dev->history_last_module = _cache_hint(s, pipe, port == draft_port);
  GArray *before_pass = _piece_rois(pipe);
  const uint64_t edit = _shown_edit(s);
  dt_pthread_mutex_unlock(&dev->history_mutex);
  // the photo may have left memory, and its file its place: a pass would render
  // an image without a size, or nothing
  dt_mipmap_buffer_t raw;
  const gboolean loaded = dte_hold_decoded(s->imgid, &raw);
  dt_pthread_mutex_lock(&pipe->backbuf_mutex);
  dt_frame_t *shown = dt_frame_ref(pipe->frame);
  dt_pthread_mutex_unlock(&pipe->backbuf_mutex);
  if(loaded) dt_dev_process_image_job(dev, port, pipe, -1, DT_DEVICE_NONE);
  dte_release_decoded(&raw);
  // the next pass tries again
  if(!loaded) dte_drop_decoded(s->imgid);
  if(loaded && pipe == dev->full.pipe)
    __atomic_store_n(&s->full_crop_bypass, s->crop_bypass, __ATOMIC_RELEASE);

  dt_pthread_mutex_lock(&pipe->backbuf_mutex);
  dt_frame_t *frame = dt_frame_ref(pipe->frame);
  dt_pthread_mutex_unlock(&pipe->backbuf_mutex);
  // each pass makes one of its own: the last one's is of another edit
  if(frame && frame == shown)
  {
    dt_frame_unref(frame);
    frame = NULL;
  }
  dt_frame_unref(shown);
  dte_frame *out = NULL;
  if(frame)
  {
    out = g_new0(dte_frame, 1);
    _rendered_region(dev, pipe, before_pass, out, frame);
    out->geometry = _geometry(dev, pipe, s->crop_bypass);
    out->orientation = _pass_orientation(pipe);
    out->cropping = s->crop_bypass && _crop_frame(s, pipe, out->box, out->bounds, out->image);
    // what crop's aspect ratios are fitted to. the draft pipe lays it out at
    // full resolution too, and before the full pipe renders again
    _input_size(s, pipe, "crop", 0, &out->crop_input[0], &out->crop_input[1]);
  }
  g_array_free(before_pass, TRUE);
  g_mutex_unlock(&s->render_lock);

  if(!frame) return NULL;
  if(dt_frame_format(frame) != DT_FRAME_FLOAT
     || dt_frame_encoding(frame)->type != DT_COLORSPACE_LIN_REC709)
    dt_print(DT_DEBUG_ALWAYS,
             "[dtengine] frame is not float linear Rec.709 (format %d, encoding %d)",
             dt_frame_format(frame), dt_frame_encoding(frame)->type);

  out->frame = frame;
  out->generation = generation;
  out->edit = edit;
  out->draft = port == draft_port;
  return out;
}

int dte_frame_width(const dte_frame *f)
{
  return f ? dt_frame_geometry(f->frame)->width : 0;
}

int dte_frame_height(const dte_frame *f)
{
  return f ? dt_frame_geometry(f->frame)->height : 0;
}

const float *dte_frame_pixels(const dte_frame *f)
{
  return f && dt_frame_format(f->frame) == DT_FRAME_FLOAT
    ? dt_frame_pixels(f->frame) : NULL;
}

void dte_frame_region(const dte_frame *f, int *x, int *y, float *scale,
                      int *image_width, int *image_height)
{
  *x = f ? f->x : 0;
  *y = f ? f->y : 0;
  *scale = f ? f->scale : 0.0f;
  *image_width = f ? f->image_width : 0;
  *image_height = f ? f->image_height : 0;
}

void dte_frame_origin(const dte_frame *f, double *left, double *top)
{
  *left = f ? f->left : 0.0;
  *top = f ? f->top : 0.0;
}

uint64_t dte_frame_generation(const dte_frame *f)
{
  return f ? f->generation : 0;
}

uint64_t dte_frame_edit(const dte_frame *f)
{
  return f ? f->edit : 0;
}

int dte_frame_is_draft(const dte_frame *f)
{
  return f && f->draft;
}

uint64_t dte_frame_geometry(const dte_frame *f)
{
  return f ? f->geometry : 0;
}

int dte_frame_crop(const dte_frame *f, double box[4], double bounds[4])
{
  if(!f || !f->cropping) return 0;
  memcpy(box, f->box, sizeof(f->box));
  memcpy(bounds, f->bounds, sizeof(f->bounds));
  return 1;
}

int dte_frame_crop_input(const dte_frame *f, int *width, int *height)
{
  if(!f || !width || !height) return 0;
  *width = f->crop_input[0];
  *height = f->crop_input[1];
  return *width > 0 && *height > 0;
}

int dte_frame_crop_image(const dte_frame *f, double image[8])
{
  if(!f || !f->cropping) return 0;
  memcpy(image, f->image, sizeof(f->image));
  return 1;
}

int dte_frame_orientation(const dte_frame *f)
{
  return f ? f->orientation : 0;
}

void dte_session_exposure(const dte_session *s, float *iso, float *focal_length, float *aperture,
                          float *shutter)
{
  const dt_image_t *img = s ? &s->dev.image_storage : NULL;
  *iso = img ? img->exif_iso : 0.0f;
  *focal_length = img ? img->exif_focal_length : 0.0f;
  *aperture = img ? img->exif_aperture : 0.0f;
  *shutter = img ? img->exif_exposure : 0.0f;
}

int dte_session_image_orientation(dte_session *s)
{
  return s ? (int)dt_image_orientation(&s->dev.image_storage) : 0;
}

uint64_t dte_session_geometry(dte_session *s)
{
  if(!s) return 0;
  dt_dev_pixelpipe_t *pipe = s->dev.full.pipe;
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const gboolean built = pipe->nodes != NULL;
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return built ? _full_geometry(s) : 0;
}

// the raw clipping mask takes every GRID-th pixel back through the
// geometry and interpolates the raw positions between them: distortions
// are smooth at that scale (lens, rotation, perspective), and it sends 64
// times fewer points through the modules' backtransforms, which hold the
// history mutex the render thread also takes
#define _CLIP_GRID 8
// grid rows per backtransform call, so that the mutex is let go between
#define _CLIP_GRID_ROWS 16

unsigned char *dte_session_raw_clipping(dte_session *s, int *width, int *height,
                                        uint64_t *geometry)
{
  *width = *height = 0;
  *geometry = 0;
  if(!s || !(dte_session_image_traits(s) & DTE_IMAGE_INTEGER_RAW)) return NULL;
  dt_develop_t *dev = &s->dev;
  dt_dev_pixelpipe_t *pipe = dev->full.pipe;

  const dt_hash_t before = _full_geometry(s);
  // the white point as rawprepare last applied it, which an edit can
  // move; the threshold rawoverexposed.c computes is that, at its default
  // of 1.0
  dt_pthread_mutex_lock(&dev->history_mutex);
  const gboolean built = pipe->nodes != NULL;
  const int w = pipe->processed_width, h = pipe->processed_height;
  uint32_t white = dev->image_storage.raw_white_point;
  for(GList *n = pipe->nodes; n; n = g_list_next(n))
  {
    const dt_dev_pixelpipe_iop_t *piece = n->data;
    if(piece->enabled && !strcmp(piece->module->op, "rawprepare")
       && piece->dsc_out.rawprepare.raw_white_point)
      white = piece->dsc_out.rawprepare.raw_white_point;
  }
  dt_pthread_mutex_unlock(&dev->history_mutex);
  if(!built || before == DT_INVALID_HASH || w <= 0 || h <= 0) return NULL;

  // pixel centers, every _CLIP_GRID pixels, one node past the last pixel
  const int gw = (w - 1) / _CLIP_GRID + 2, gh = (h - 1) / _CLIP_GRID + 2;
  float *grid = dt_alloc_align_float((size_t)gw * gh * 2);
  if(!grid) return NULL;
  for(int j = 0; j < gh; j++)
    for(int i = 0; i < gw; i++)
    {
      grid[2 * ((size_t)j * gw + i)] = i * _CLIP_GRID + 0.5f;
      grid[2 * ((size_t)j * gw + i) + 1] = j * _CLIP_GRID + 0.5f;
    }
  for(int j = 0; j < gh; j += _CLIP_GRID_ROWS)
    dt_dev_distort_backtransform_plus(dev, pipe, 0, DT_DEV_TRANSFORM_DIR_ALL,
                                      grid + 2 * (size_t)j * gw,
                                      (size_t)MIN(_CLIP_GRID_ROWS, gh - j) * gw);

  dt_mipmap_buffer_t buf;
  unsigned char *mask = dte_hold_decoded(s->imgid, &buf) ? g_try_malloc0((size_t)w * h) : NULL;
  if(mask)
  {
    const uint16_t *const raw = (const uint16_t *)buf.buf;
    const int rw = buf.width, rh = buf.height;
    DT_OMP_FOR()
    for(int y = 0; y < h; y++)
    {
      const int gy = y / _CLIP_GRID;
      const float fy = (float)(y - gy * _CLIP_GRID) / _CLIP_GRID;
      const float *row0 = grid + 2 * (size_t)gy * gw, *row1 = row0 + 2 * (size_t)gw;
      unsigned char *out = mask + (size_t)y * w;
      for(int x = 0; x < w; x++)
      {
        const int gx = x / _CLIP_GRID;
        const float fx = (float)(x - gx * _CLIP_GRID) / _CLIP_GRID;
        const float *a = row0 + 2 * gx, *b = row1 + 2 * gx;
        float p[2];
        for(int c = 0; c < 2; c++)
        {
          const float top = a[c] + fx * (a[c + 2] - a[c]);
          const float bottom = b[c] + fx * (b[c + 2] - b[c]);
          p[c] = top + fy * (bottom - top);
        }
        const int rx = (int)floorf(p[0]), ry = (int)floorf(p[1]);
        if(rx < 0 || ry < 0 || rx >= rw || ry >= rh) continue;
        out[x] = raw[(size_t)ry * rw + rx] >= white ? 255 : 0;
      }
    }
  }
  dte_release_decoded(&buf);
  dt_free_align(grid);

  // a pass that changed the geometry meanwhile leaves a mask of the old
  // one, or of a mix of both
  if(mask
     && (_full_geometry(s) != before
         || pipe->processed_width != w || pipe->processed_height != h))
  {
    g_free(mask);
    mask = NULL;
  }
  if(!mask) return NULL;
  *width = w;
  *height = h;
  *geometry = before;
  return mask;
}

void dte_frame_release(dte_frame *f)
{
  if(!f) return;
  dt_frame_unref(f->frame);
  g_free(f);
}

NO_THREAD_SAFETY_ANALYSIS void dte_test_hold_preview(dte_session *s, const int hold)
{
  if(hold)
    dt_pthread_mutex_lock(&s->dev.preview_pipe->mutex);
  else
    dt_pthread_mutex_unlock(&s->dev.preview_pipe->mutex);
}

int dte_test_has_queued(dte_session *s)
{
  g_mutex_lock(&s->lock);
  const gboolean has = s->pending != NULL;
  g_mutex_unlock(&s->lock);
  return has;
}

int dte_test_mask_count(dte_session *s)
{
  dt_pthread_mutex_lock(&s->dev.history_mutex);
  const int count = g_list_length(s->dev.forms);
  dt_pthread_mutex_unlock(&s->dev.history_mutex);
  return count;
}
