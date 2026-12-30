#pragma once

#include "dtengine.h"

#include "common/darktable.h"
#include "common/exif.h"
#include "common/mipmap_cache.h"
#include "develop/imageop.h"

#include <glib.h>
#include <json-glib/json-glib.h>

/* the library write lock: held for everything the engine writes to
   darktable's library, whichever session or image it is for. every thread
   shares the one database connection, so writes overlapping on it share a
   transaction, and one that fails and rolls back takes the others with it.
   today: a session's save, its metadata and tags, an image's stars, flag
   and labels, the import, adding and first reading of an image, for an
   export too, Reset All, and a photo's way to the Trash and back, with the
   moving of its files. nothing is rendered with it held */
extern GMutex dte_library_write_lock;

/* the order of the locks. a thread that holds one takes only those below it:

   1. a session's hist_lock
   2. a session's render_lock: of one session at a time
   3. its preview pipe's mutex
   4. its history_mutex, which is recursive
   5. dte_library_write_lock
   6. a photo's lock, dt_lock_image(): recursive, and shared by all photos 64
      ids apart
   7. darktable.dev_threadsafe
   8. those held for a moment, with none of the above taken under them: a
      session's `lock`, darktable's metadata_threadsafe and plugin_threadsafe,
      _format_params()'s, the large preview's and the film stocks', and the
      image cache's, and that of the photos in use. taking a photo out waits
      with none held until it is not in use

   - a save has 5 before 4 (_save() in dtengine.c). it has the render_lock then,
     and so has whoever waits for 5 with that history_mutex held (Reset All, in
     _write_pending()): the two never meet. it never waits for 5 with the
     render_lock held, so that a pass waits for no other photo's write
   - a decoded photo (dte_hold_decoded()) is a lock too, for reading. it may be
     held while waiting for any of these, and be waited for with any held but
     the last kind. so with 5 held, nothing drops a decoded photo that another
     thread may have: dt_mipmap_cache_evict_at_size() waits until it is let go
   - history_mutex and 6 and 7 are not taken by a thread that decodes */

/* a member of the object being built */
static inline void dte_json_string(JsonBuilder *b, const char *name, const char *value)
{
  json_builder_set_member_name(b, name);
  json_builder_add_string_value(b, value);
}
static inline void dte_json_int(JsonBuilder *b, const char *name, const gint64 value)
{
  json_builder_set_member_name(b, name);
  json_builder_add_int_value(b, value);
}
static inline void dte_json_bool(JsonBuilder *b, const char *name, const gboolean value)
{
  json_builder_set_member_name(b, name);
  json_builder_add_boolean_value(b, value);
}
/* the text of what was built, to be released with g_free(). it takes the
   builder */
static inline char *dte_json_finish(JsonBuilder *b)
{
  JsonNode *root = json_builder_get_root(b);
  char *json = json_to_string(root, FALSE);
  json_node_unref(root);
  g_object_unref(b);
  return json;
}

/* the film data a spektrafilm edit is made with, to record in it with the
   user's first change: zeros for nothing to record */
typedef struct dte_film_stamp
{
  const dt_iop_module_t *module;
  uint32_t table, pack;
} dte_film_stamp;
/* read it for a module as it stands: from files, so without a lock held that
   the main thread takes */
dte_film_stamp dte_spektrafilm_stamp(const dt_iop_module_t *m);
/* write it into the module's params, unless they name a table by now */
void dte_spektrafilm_take_stamp(dt_iop_module_t *m, dte_film_stamp stamp);

/* the tag that stands for a pick (dte_marks) */
#define DTE_PICKED "darktable|picked"
/* an album's tag is this and its name (dte_albums.c) */
#define DTE_ALBUM "darktable|album|"
/* a tag gets another name: photos in the Trash that have it do too. FALSE: not
   written. call it in a transaction, before the tag has the name */
gboolean dte_trash_rename_tag(int tag, const char *name);

/* a transaction of the facade's: darktable's own do not say whether they were
   written, and a full disk is met no sooner than at the end. FALSE: none was
   begun, or nothing of it is in the library, and either way none is open. the
   in-memory database is of the same connection, and is taken back with it.
   call them with the write lock held */
gboolean dte_begin(void);
gboolean dte_commit(void);
void dte_rollback(void);
/* commit it if all of it went well, or else roll it back. TRUE: it is written */
gboolean dte_end(gboolean ok);
/* SQL of the facade's own, with numbers and names of tables: a user's text is
   bound to a statement instead. FALSE: it failed, and the log says why */
gboolean dte_run(const char *format, ...) G_GNUC_PRINTF(1, 2);

/* an image's marks from its flags in the library, whether it has that tag, and
   a bit for each of its labels */
dte_marks dte_marks_of(int flags, gboolean picked, int labels);
/* whether an image has an edit of the user's, by its row `h` of
   main.history_hash: as dt_history_hash_get_status() tells it for one */
#define DTE_IS_EDITED_SQL                                                                                    \
  "(h.current_hash IS NOT NULL AND h.current_hash IS NOT h.basic_hash AND h.current_hash IS NOT h.auto_hash)"

#define DTE_RATING_BITS (DT_IMAGE_REJECTED | DT_VIEW_RATINGS_MASK)
/* an image's stars and reject, as its flags have them; -1 without one */
int dte_rating_bits(dt_imgid_t imgid);
/* set them in the library, and leave the sidecar as it is */
void dte_set_rating_bits(dt_imgid_t imgid, int bits);

/* the size darktable keeps of an edited photo (dt_image_t.final_width), 0, 0
   for not known: in the library only. call it with the write lock held */
void dte_set_final_size(dt_imgid_t imgid, int width, int height);
/* the size of the picture a raw's camera left in it, not turned, where that is
   no tiny one; FALSE for none. it reads the file: hold no lock */
gboolean dte_preview_size(const char *path, int *width, int *height);
/* give a photo just imported the proportions of that picture, if what its
   metadata says is other: a Sony's tells of tiles that go past the sensor.
   decoding it tells its size anew. call it with the write lock held */
void dte_take_preview_size(dt_imgid_t imgid, int width, int height);
/* names the edit the library has of an image; NULL for none. with `users` only
   one of the user's: a photo that was only opened, and got darktable's presets,
   has none still. g_free() it. call it with the write lock held */
gchar *dte_edit_name(dt_imgid_t imgid, gboolean users);

/* darktable decodes a photo with a copy of what the library says of it, and
   writes all of the copy back once done (mipmap_cache.c,
   dt_mipmap_cache_get_with_caller): stars or a reject given meanwhile were
   lost. while a photo's decoded raw is held, nothing decodes it.
   dte_hold_decoded() waits for a decoding under way, or decodes it, and
   answers whether there is an image; dte_release_decoded() follows either
   way. the write lock may be held */
gboolean dte_hold_decoded(dt_imgid_t imgid, dt_mipmap_buffer_t *buf);
void dte_release_decoded(dt_mipmap_buffer_t *buf);
/* instead of it, for one that could not be decoded: the cache would remember
   that, and the file may be put right, or its disk back */
void dte_release_failed(dt_imgid_t imgid, dt_mipmap_buffer_t *buf);
/* it goes from memory, unless it is in use */
void dte_drop_decoded(dt_imgid_t imgid);
/* dt_image_import() for a file of a folder, whose sidecar it reads. NO_IMGID if
   the library cannot be written. call it with the write lock held */
dt_imgid_t dte_library_import(dt_filmid_t folder, const char *path);
/* the library has read this sidecar of the photo's, if it is there: one changed
   later is newer */
void dte_note_sidecar_read(dt_imgid_t imgid, const char *sidecar);
/* the library is without a file that was just imported and is no photo, its
   duplicates, and with `folder` the folder too if it has no other */
void dte_library_take_back(dt_imgid_t imgid, gboolean folder);
/* it is decoded, or being decoded */
gboolean dte_has_decoded(dt_imgid_t imgid);

/* a photo's edit as the library has it, its history replayed, into a develop
   made by dt_dev_init(); or with `starting`, what the photo starts with: its
   defaults and presets, in darktable's order. nothing is written to the
   library or beside the photo. FALSE if it cannot be decoded. it takes the
   write lock for a moment */
gboolean dte_load_edit(struct dt_develop_t *dev, dt_imgid_t imgid, gboolean starting);
/* where a photo's sidecar is, there or not: a duplicate has one of its own.
   g_free() it */
gchar *dte_sidecar_of(dt_imgid_t imgid);
/* around darktable's own reading of a photo's edit (dt_dev_load_image()), which
   writes the edit it read to the library, and may write a sidecar: with the
   write lock held between the two, a photo that had no sidecar left without,
   and the workflow setting put back. nothing is rendered meanwhile */
typedef struct dte_loading
{
  gchar *sidecar, *workflow;
  gboolean had_sidecar;
} dte_loading;
void dte_begin_loading(dte_loading *loading, dt_imgid_t imgid);
void dte_end_loading(dte_loading *loading);
/* the order darktable starts such a photo's modules in */
GList *dte_starting_order(const struct dt_image_t *img);
/* give the develop's history another order; dt_dev_pop_history_items_ext()
   then gives it to the modules. it takes the list */
void dte_order_modules(struct dt_develop_t *dev, GList *order);

/* the library's id of the photo a file is, by whichever way its path goes
   there: /tmp is /private/tmp. call it with the write lock held */
dt_imgid_t dte_photo_at(const char *path);
/* a folder as the library names it, if it has it by another way, or as it is
   given, its real path. g_free() it. call it with the write lock held */
gchar *dte_library_folder(const char *real);
/* when a file was taken and by which camera. FALSE: it does not tell when. it
   reads the disk */
gboolean dte_basic_exif(const char *path, dt_image_basic_exif_t *exif);

typedef gboolean (*dte_write)(dt_imgid_t imgid, gconstpointer data);

/* before the library is written: it will hold more than the sidecar. it reads
   that. call it in a transaction, with the write lock held */
void dte_note_library_ahead(dt_imgid_t imgid);
/* write an image's sidecar from what the library holds of it. TRUE on failure.
   call it with the write lock held */
gboolean dte_write_sidecar(dt_imgid_t imgid);
/* the same to another file, with what else is in the one at `path`. if that says
   all of it already, no file is written */
gboolean dte_write_sidecar_to(dt_imgid_t imgid, const char *path, const char *to);
/* the fields of a sidecar by their exiv2 names, as text; empty for none, or one
   that cannot be read. g_hash_table_destroy() it */
GHashTable *dte_sidecar_fields(const char *path);

/* a photo in use stays in the library, and one on its way out of it, or out, is
   not used: darktable keeps a photo it did not find in its image cache, locked,
   and whoever asks for that one next waits forever (image_cache.c,
   dt_image_cache_read_release()). so whoever has darktable do something with a
   photo asks first, unless with the write lock held and its row seen. an open
   session does so by itself. FALSE: it is not in the library. call it with no
   lock held that taking a photo out needs; dte_end_use() follows only TRUE */
gboolean dte_begin_use(dt_imgid_t imgid);
/* another one, by who has one */
void dte_use_again(dt_imgid_t imgid);
void dte_end_use(dt_imgid_t imgid);

/* change what the library holds of an image beside its history, all or
   nothing, and then its sidecar. `write` does it, inside a transaction, and
   answers whether the library holds it. call it with the lock held. 0, or
   as dte_session_save(): 1 for the library, which is then as it was, 2 for
   the sidecar */
int dte_image_write(dt_imgid_t imgid, dte_write write, gconstpointer data);
/* the same for a session's image, taking the lock itself. a sidecar that
   could not be written is written by the session's next save */
int dte_session_write(dte_session *session, dte_write write, gconstpointer data);

/* a session that saves has the photo open. call it with the write lock held */
gboolean dte_is_open(dt_imgid_t imgid);
/* the library holds this develop's history. darktable's writers do not say
   whether they could write */
gboolean dte_library_holds(dt_imgid_t imgid, const struct dt_develop_t *dev);
/* temperature.c _prepare_matrices(). FALSE: there are none */
gboolean dte_camera_matrices(const struct dt_image_t *img, double XYZ_to_CAM[4][3], double CAM_to_XYZ[3][4]);

/* copied edit settings (dte_copy.c), for a session's part of it. a copy is
   counted, and dte_copied_free() lets go of one */
dte_copied *dte_copied_new(dt_imgid_t imgid);
void dte_copied_use_again(dte_copied *copied);
/* gather a develop's edit. call it with its history mutex held */
void dte_copy_from(struct dt_develop_t *dev, dte_copied *copied);
/* what a photo starts with, where the copy is of another kind of file, raw or
   not: it gets that for what the copy has as it started. NULL: not needed.
   dte_free_develop() it. hold no lock */
struct dt_develop_t *dte_start_for_paste(const dte_copied *copied, dt_imgid_t imgid);
void dte_free_develop(struct dt_develop_t *dev);
/* whether that changed anything. call it with the history mutex held */
gboolean dte_paste_into(struct dt_develop_t *dev, const struct dt_develop_t *start, const dte_copied *copied, unsigned parts);
/* keep the edit the library has, by a number; 0: it could not. and exchange
   one kept for the one it has now, as dte_photo_put_back_edit(). call them with
   the write lock held */
int dte_keep_edit(dt_imgid_t imgid);
int dte_swap_kept_edit(dt_imgid_t imgid, int *kept);
