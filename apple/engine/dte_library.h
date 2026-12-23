#pragma once

#include <glib.h>

/* the library write lock: held for everything the engine writes to
   darktable's library, whichever session or image it is for. every thread
   shares the one database connection, so writes overlapping on it share a
   transaction, and one that fails and rolls back takes the others with it.
   today: a session's save, the import and first reading of an image, and
   Reset All. a thread holding it takes no session's render_lock */
extern GMutex dte_library_write_lock;
