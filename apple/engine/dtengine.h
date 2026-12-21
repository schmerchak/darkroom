/*
    the C facade the native macOS frontend talks to. it is the only code
    that reaches into darktable's core, so upstream changes are absorbed
    here. the header uses plain C types only, for Swift's importer
*/

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dte_session dte_session;
typedef struct dte_frame dte_frame;

/* start darktable without a GUI. root is a directory holding
   share/darktable and lib/darktable (a build tree or an app bundle's
   Resources). configdir holds darktablerc and the caches; library is a
   path to library.db, or ":memory:". 0 on success. a second call does
   nothing */
int dte_init(const char *root, const char *configdir, const char *library);
/* dte_init() changes process-wide state (setlocale, the environment),
   which is unsafe while other threads run: call it on the main thread.
   it starts without OpenCL, which is slow to start (it compiles its
   kernels on the first launch); start it with this, from a worker. until
   it returns, pipes render on the CPU. it starts OpenCL once; a later or
   concurrent call waits for that and returns its result. non-zero if
   OpenCL is in use */
int dte_start_opencl(void);
void dte_shutdown(void);

/* import and open one image for editing, its history replayed. NULL on
   failure */
dte_session *dte_session_open(const char *path);
/* write the edit back to the library and release the session */
void dte_session_close(dte_session *session);

/* the size in points * scale the rendered image must fit into */
void dte_session_set_viewport(dte_session *session, int width, int height);

/* queue a float field of a module's params, found by name through
   introspection; the module is enabled. it takes effect at the start of
   the next render pass, so a pass in progress is never restarted and
   always delivers a frame. any thread. 0 on success */
int dte_session_set_float(dte_session *session, const char *op,
                          const char *field, float value);
/* the field's value, a queued one if there is one. 0 on success */
int dte_session_get_float(dte_session *session, const char *op,
                          const char *field, float *value);
/* the field's $MIN, $MAX and $DEFAULT. 0 on success */
int dte_session_float_range(dte_session *session, const char *op,
                            const char *field, float *min, float *max,
                            float *def);

/* apply what was queued and render one pass, blocking. one render at a
   time per session; call it from a worker thread. NULL on failure */
dte_frame *dte_session_render(dte_session *session);
/* a counter that moves with every queued change: a caller compares it
   with the one it rendered to know whether another pass is needed */
uint64_t dte_session_generation(const dte_session *session);

/* a frame: float RGBA in extended linear sRGB (Rec.709 primaries),
   1.0 at reference white */
int dte_frame_width(const dte_frame *frame);
int dte_frame_height(const dte_frame *frame);
const float *dte_frame_pixels(const dte_frame *frame);
/* the generation the frame was rendered at */
uint64_t dte_frame_generation(const dte_frame *frame);
void dte_frame_release(dte_frame *frame);

#ifdef __cplusplus
}
#endif
