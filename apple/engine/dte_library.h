#pragma once

#include "dtengine.h"

#include "common/darktable.h"

#include <glib.h>

/* the library write lock: held for everything the engine writes to
   darktable's library, whichever session or image it is for. every thread
   shares the one database connection, so writes overlapping on it share a
   transaction, and one that fails and rolls back takes the others with it.
   today: a session's save, its metadata and tags, an image's stars, flag
   and labels, the import and first reading of an image, and Reset All. a thread holding it takes no session's render_lock */
extern GMutex dte_library_write_lock;

/* the tag that stands for a pick (dte_marks) */
#define DTE_PICKED "darktable|picked"

#define DTE_RATING_BITS (DT_IMAGE_REJECTED | DT_VIEW_RATINGS_MASK)
/* an image's stars and reject, as its flags have them; -1 without one */
int dte_rating_bits(dt_imgid_t imgid);
/* set them in the library, and leave the sidecar as it is */
void dte_set_rating_bits(dt_imgid_t imgid, int bits);

typedef gboolean (*dte_write)(dt_imgid_t imgid, gconstpointer data);

/* change what the library holds of an image beside its history, all or
   nothing, and then its sidecar. `write` does it, inside a transaction, and
   answers whether the library holds it. call it with the lock held. 0, or
   as dte_session_save(): 1 for the library, which is then as it was, 2 for
   the sidecar */
int dte_image_write(dt_imgid_t imgid, dte_write write, gconstpointer data);
/* the same for a session's image, taking the lock itself. a sidecar that
   could not be written is written by the session's next save */
int dte_session_write(dte_session *session, dte_write write, gconstpointer data);
