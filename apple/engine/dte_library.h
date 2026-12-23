#pragma once

#include "dtengine.h"

#include "common/darktable.h"

#include <glib.h>

/* the library write lock: held for everything the engine writes to
   darktable's library, whichever session or image it is for. every thread
   shares the one database connection, so writes overlapping on it share a
   transaction, and one that fails and rolls back takes the others with it.
   today: a session's save, its metadata and tags, the import and first
   reading of an image, and Reset All. a thread holding it takes no session's render_lock */
extern GMutex dte_library_write_lock;

/* the image a session is open for */
dt_imgid_t dte_session_image_id(const dte_session *session);
/* change what the library holds of a session's image beside its history,
   all or nothing, and then its sidecar. `write` does it, inside a
   transaction and with the lock held, and answers whether the library
   holds it. 0, or as dte_session_save(): 1 for the library, which is then
   as it was, 2 for the sidecar, which the session's next save writes */
int dte_session_write(dte_session *session, gboolean (*write)(dt_imgid_t imgid, gconstpointer data),
                      gconstpointer data);
