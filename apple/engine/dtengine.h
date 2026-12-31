/*
    the C facade the native macOS frontend talks to. it is the only code
    that reaches into darktable's core, so upstream changes are absorbed
    here. the header uses plain C types only, for Swift's importer
*/

#pragma once

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct dte_session dte_session;
typedef struct dte_frame dte_frame;

/* the part of starting darktable that changes process-wide state, which
   other threads read: the environment and the C locale. call it on the
   main thread before dte_init(), with the same configdir. it is quick */
void dte_prepare(const char *configdir);
/* start darktable without a GUI. root is a directory holding
   share/darktable and lib/darktable (a build tree or an app bundle's
   Resources). configdir holds darktablerc and the caches; library is a
   path to library.db, or ":memory:". 0 on success, 2 if another process has
   the library locked, 1 for any other failure. it takes about 1.7 s.
   after dte_prepare() it may run on any thread: it then changes neither
   the environment nor the C locale for good, though lensfun flips
   LC_NUMERIC to "C" and back while it loads its database. without, it
   prepares itself, which is safe on the main thread only. one start: a
   later or concurrent call waits for it and does nothing */
int dte_init(const char *root, const char *configdir, const char *library);
/* dte_init() starts without OpenCL, which is slow to start (it compiles
   its kernels on the first launch); start it with this, from a worker. until
   it returns, pipes render on the CPU. it starts OpenCL once; a later or
   concurrent call waits for that and returns its result. non-zero if
   OpenCL is in use */
int dte_start_opencl(void);
/* how many times OpenCL was initialized: never more than once */
int dte_opencl_inits(void);

/* import and open one image for editing, its history replayed. NULL on
   failure */
dte_session *dte_session_open(const char *path);
/* the same for a photo of the library, by its id: a duplicate too, and as the
   library has it. the sidecar is not read again. NULL for no such photo, or
   one that cannot be decoded now */
dte_session *dte_session_open_photo(int image);
/* apply what is queued, then write the edit to the library and the
   image's XMP sidecar, as darktable's darkroom saves, unless they hold it:
   an image that was only opened gets no sidecar. it waits for a render
   pass in progress; a pass does not wait while it writes. 0 on success, 1
   if the library could not be written, 2 if the sidecar could not: the
   next save writes both again */
int dte_session_save(dte_session *session);
/* save the edit as it was at a checkpoint (dte_session_checkpoint())
   instead of as it stands, which a later save writes. 3 if there is no such
   checkpoint any more */
int dte_session_save_checkpoint(dte_session *session, uint64_t checkpoint);
/* the library's id of the session's image */
int dte_session_image_id(const dte_session *session);
/* save, then release the session */
void dte_session_close(dte_session *session);

/* the session's photo without the user's edit: as darktable starts it, but
   cropped, turned and straightened as the session has it. it is a session of
   its own to render, zoom and close, beside the other, and to look at only:
   it never writes to the library or beside the photo. from a worker: it
   takes some 100 ms. NULL on failure */
dte_session *dte_session_before(dte_session *session);
/* crop and turn a dte_session_before() as the session stands now. non-zero
   if that changed it. it waits for a pass of either */
int dte_session_follow_geometry(dte_session *before, dte_session *session);

/* the size in points * scale the rendered image must fit into */
void dte_session_set_viewport(dte_session *session, int width, int height);

/* what part of the image to render, and how large: scale is viewport
   pixels per pixel of the image as the pipe outputs it (cropped, at full
   resolution), and x, y the image point to center in the viewport, as
   fractions of its width and height. it is clamped to keep the viewport
   on the image where the image is larger. scale <= 0 fits the whole image
   in the viewport, as a session starts. applied at the next pass, as
   set_value's are. any thread */
void dte_session_set_zoom(dte_session *session, float scale, float x, float y);

/* render passes at a fraction (0 < fraction <= 1) of the viewport's
   resolution: the same view, whole image or zoomed region, in fewer
   pixels, as a quick draft while a setting is being dragged. drafts
   render on a pipe of their own, so the full-resolution pipe keeps its
   cache for the frame that follows them; both render the same edit. 1,
   as a session starts, renders at full resolution. applied at the next pass,
   which it does not ask for itself: the caller renders it. any thread */
void dte_session_set_draft(dte_session *session, float fraction);

/* modules are named by their operation (op, "exposure") and instance:
   darktable's multi_priority, 0 for the first instance, as
   dte_session_modules_json() lists it */

/* queue a value for a scalar field of a module's params (float, int,
   bool or enum), found by name through introspection, or for a number in
   a top-level array, named by its path: "name[index]" (negadoctor's
   "Dmin[1]", for one), and through nested arrays and structs
   "name[i][j].member" (tonecurve's "tonecurve[0][2].x"): a number is clamped
   to the field's range, an integer rounded and a bool made 0 or 1, as the
   field will hold it; an enum must be one of its values, and NaN is
   refused. *value is set to what was queued. the module is switched on,
   as darktable does when a setting changes. it takes effect at the start
   of the next render pass, so a pass in progress is never restarted and
   always delivers a frame. any thread. 0 on success */
int dte_session_set_value(dte_session *session, const char *op, int instance,
                          const char *field, double *value);
/* the field's value, a queued one if there is one. 0 on success */
int dte_session_get_value(dte_session *session, const char *op, int instance,
                          const char *field, double *value);
/* queue a value for a text field of a module's params, a char array such
   as colorout's ICC file name. it must fit with its terminator. applied
   as set_value's are. 0 on success */
int dte_session_set_text(dte_session *session, const char *op, int instance,
                         const char *field, const char *text);
/* the text field's value, a queued one if there is one, or NULL if the
   field is not text. for tests. release with dte_free() */
char *dte_session_get_text(dte_session *session, const char *op, int instance,
                           const char *field);
/* queue switching a module on or off. modules darktable keeps on (no
   enable button) cannot be switched off. 0 on success */
int dte_session_set_enabled(dte_session *session, const char *op, int instance, int enabled);
/* hold queued changes back from render passes, until a matching
   dte_session_hold(session, 0): changes queued in between take effect
   together, in one pass, as one edit. a pass that starts meanwhile
   renders the edit as it was. holds nest. any thread */
void dte_session_hold(dte_session *session, int hold);
/* whether it is on, or queued to be. for tests. 0 on success */
int dte_session_get_enabled(dte_session *session, const char *op, int instance, int *enabled);

/* instances, as darktable's module menu makes them (develop.c,
   dt_dev_module_duplicate_ext; imageop.c, its callbacks). each is queued
   and applied in line with other changes, as one history item or two,
   and a checkpoint taken before it brings back the instances there were.
   0 if queued */
/* a new instance of the module, right after this one in the pipe, at
   its defaults or (duplicate) with this one's settings, switched on. not
   for modules darktable keeps to one instance (can_new_instance) */
int dte_session_new_instance(dte_session *session, const char *op, int instance, int duplicate);
/* the instance that the last dte_session_new_instance() applied by then
   made, for dte_session_set_value(), dte_session_set_enabled() and
   dte_session_rename_instance(): a new instance can be named and set in
   the batch that makes it, before its number is known. of another module,
   or undone since, changes to it are dropped */
enum
{
  DTE_NEWEST_INSTANCE = -1,
};
/* remove an instance, unless it is the module's only one. as in
   darktable, removing instance 0 makes the next instance 0, so that
   every module keeps one: the others keep their numbers */
int dte_session_delete_instance(dte_session *session, const char *op, int instance);
/* name an instance (multi_name). an empty name, or only spaces, gives
   it back darktable's own: its number, or a preset's name */
int dte_session_rename_instance(dte_session *session, const char *op, int instance,
                                const char *name);
/* move an instance past the module after it in the pipe (later), or
   before the one before it, skipping modules darktable never shows, if
   darktable's ordering rules allow it (can_move_later, can_move_earlier) */
int dte_session_move_instance(dte_session *session, const char *op, int instance, int later);
/* apply what is queued now, waiting for a pass in progress, and for a
   batch being queued (dte_session_hold) to end: a module list read after
   it shows what was queued before. call it from a worker */
void dte_session_sync(dte_session *session);

/* undo. a checkpoint marks the edit as it stands once what is queued so
   far is applied: queued in line with changes, it is taken when a pass,
   or a save, reaches it, so it never waits for a render. it keeps the
   whole history then, as darktable's own undo does, and restoring it
   brings that history back: saved after an undo, the history is the one
   the edit had, not one with the undone change reverted on top. returns
   the checkpoint's id. any thread */
uint64_t dte_session_checkpoint(dte_session *session);
/* queue going back to a checkpoint's history. it is applied in line with
   other changes, and a later checkpoint can be restored after it (redo).
   values read back (get_value, modules_json) show a queued restore once
   it is applied. 0 on success, non-zero for an unknown checkpoint */
int dte_session_restore(dte_session *session, uint64_t checkpoint);
/* release a checkpoint that will not be restored, once what is queued
   before is applied: a restore already queued still finds it */
void dte_session_forget(dte_session *session, uint64_t checkpoint);
/* queue discarding the image's history, as darktable's history reset
   does: every module back to what the image starts with, the presets
   darktable applies by itself applied again, one instance of each. it is
   applied in line with other changes; a checkpoint taken before it brings
   the edit back. 0 if queued */
int dte_session_discard_history(dte_session *session);
/* 1 while the edit leaves the image as it starts: as it opened, if the
   library held no edit of it, or as dte_session_discard_history() left
   it. it follows the changes applied so far (dte_session_sync()). any
   thread */
int dte_session_at_defaults(dte_session *session);
/* the history as applied, up to its end, oldest first: a JSON array of
   { op, instance, enabled, hash }, hash being of the item's params and
   blending, in hex. release with dte_free() */
char *dte_session_history_json(dte_session *session);

/* every module in pipeline order, as a JSON array of
     { op, instance, name, multi_name, multi_name_hand_edited, iop_order,
       can_new_instance, can_move_earlier, can_move_later,
       enabled, can_disable, hidden, deprecated,
       fields: [{ name, label, kind: float|int|toggle|choice, min?, max?,
                  default, value, options?: [{ value, label, legacy }] }],
       array_fields: [as fields, one per element, named "name[index]"],
       text_fields: [{ name, label, value, default }],
       other_fields }
   fields are the top-level scalars of the params, array_fields the
   elements of its top-level arrays of up to 16 numbers, and the numbers
   of its nested arrays (of arrays or structs) of up to 128, named by
   path ("tonecurve[0][2].x"), text_fields its char
   arrays; other_fields counts the rest (curves, tables, nested structs)
   and the arrays of numbers too. multi_name is the instance's name,
   multi_name_hand_edited whether it was given one, and iop_order its
   place in darktable's order. values include queued changes; the list
   of instances is the one applied (dte_session_sync()).
   never waits for a render pass. release with dte_free() */
char *dte_session_modules_json(dte_session *session);
void dte_free(void *p);
/* the profiles darktable offers for export, in its menu's order, as a
   JSON array of { type, filename, name }. type is darktable's
   dt_colorspaces_color_profile_type_t; filename is set for an ICC file
   (type DT_COLORSPACE_FILE) only. colorout's type and filename params
   take a pair as is. NULL before dte_init(). release with dte_free() */
char *dte_output_profiles_json(void);
/* the working profiles colorin offers, in its menu's order, as
   dte_output_profiles_json() lists them; colorin's type_work and
   filename_work params take a pair as is. NULL before dte_init().
   release with dte_free() */
char *dte_work_profiles_json(void);
/* the input profiles colorin offers for the open image, in its menu's
   order (colorin.c, update_profile_list): the image's own (an embedded
   ICC, an embedded or DNG forward matrix, the camera matrices darktable
   has for it), then the built-in ones and the ICC files in the color/in
   folders. as dte_output_profiles_json() lists them; colorin's type and
   filename params take a pair as is. NULL without a session. release with
   dte_free() */
char *dte_session_input_profiles_json(dte_session *session);
/* white balance (temperature.c) for the open image, read at load: a JSON
   object
     { as_shot: [4], daylight: [4], matrix, xyz_to_cam: [12], cam_to_xyz: [12],
       presets: [{ position, name, tunings: [{ tuning, coeffs: [4] }] }] }
   as_shot is the camera's multipliers, daylight darktable's camera reference
   (D65), both green-normalized. xyz_to_cam (4x3) and cam_to_xyz (3x4),
   row-major, are what the conversions below take; matrix is false where
   there is none (a monochrome image, or a camera darktable has no matrix
   for), and the conversions then mean nothing. presets are the camera's,
   by name, with each name's tunings in order; position is what temperature's
   preset param stores for it. release with dte_free() */
char *dte_session_white_balance_json(dte_session *session);
/* the multipliers, green 1, that balance light of a color temperature
   (kelvin) and tint (darktable's: 1 neutral, below 1 magenta, above 1 green),
   as darktable's temperature and tint sliders set them. pure; any thread */
void dte_wb_coefficients(const double xyz_to_cam[12], double temperature, double tint,
                         double coeffs[4]);
/* the inverse: the temperature and tint of multipliers. 0 if the result
   converts back to them; 1 if it was clamped to darktable's range
   (1901-25000 K, tint 0.135-2.326) or no temperature matches */
int dte_wb_temperature(const double cam_to_xyz[12], const double coeffs[4],
                       double *temperature, double *tint);

/* export, as darktable's export module runs it (control_jobs.c,
   _control_export_job_run; imageio/storage/disk.c, store) and
   darktable-cli does: each image's history as saved in the library,
   rendered by dt_imageio_export() on a pipe of its own. save an open
   session first (dte_session_save()) for the export to have its edit.

   settings are a JSON object:
     { format: a name from dte_export_formats_json(),
       quality, depth: bits per channel, as that format lists them,
       max_size: the long edge in pixels, 0 for no limit,
       scale: a factor (0.5 for half the size), 0 for none,
       upscale: whether max_size may enlarge,
       profile_type, profile_filename: as dte_output_profiles_json()
         lists them; -1 for the image's own (colorout's),
       metadata: EXIF, darktable's metadata, tags and history,
       location: the geotag,
       folder, template: the file is folder/template, template being
         darktable's variables ($(FILE_NAME), see common/variables.c),
         without an extension: the format adds its own,
       on_conflict: "unique" (a name with _01 and up), "overwrite" or
         "skip". two photos of one export never share a name: the second
         gets a number, whichever it is. overwriting never replaces the
         photo itself: the file then gets a number too. where it would
         replace another photo of the library or of the export, that image
         fails }
   what is left out takes darktable's defaults. images are paths: an image
   not in the library yet is added to it. nothing is written beside a photo,
   and a file is there only once it is whole. or a photo's id in the library in
   digits, which reaches a duplicate */

/* the formats this build exports to that the frontend offers, in its
   menu's order, as a JSON array
     { name, label, extension,
       quality?: { min, max, default },
       depths: [{ bits, float }], depth }
   quality only for a format that has one, depth being the default. NULL
   before dte_init(). release with dte_free() */
char *dte_export_formats_json(void);
/* the files each image would be written to now, as a JSON array (one
   per image) of arrays of paths, an empty one where it would be skipped:
   the template expanded for it and the conflict policy applied to what
   is on disk, and to the images before it. NULL on bad settings. release with dte_free() */
char *dte_export_names_json(const char *settings, const char *const *paths, int count);

typedef struct dte_export dte_export;
/* an export of count images with settings; NULL on bad settings. they are
   numbered in this order, but `first` is exported first: the one the user may
   go on editing. it reads the library: off the main thread */
dte_export *dte_export_new(const char *settings, const char *const *paths, int count, int first);
/* run it, blocking: call it from a worker. images go one at a time, each with
   the edit the library has at its turn. one that is gone by then fails.
   `exported`, or NULL, is called after each. 0 if each was exported or
   skipped */
typedef void (*dte_exported)(int index, void *data);
int dte_export_run(dte_export *e, dte_exported exported, void *data);
/* the one being exported, by its place in the list; -1 for none. any thread */
int dte_export_at(const dte_export *e);
/* stop before the next image. darktable cannot stop an image's render
   once started: it is finished, and what was there stays. any thread */
void dte_export_cancel(dte_export *e);
/* how many images are done, exported or not. any thread */
int dte_export_done(const dte_export *e);
/* once it ran, a JSON object
     { canceled, images: [{ source, status: exported|skipped|failed|canceled,
                            files: [paths], error?,
                            changed?: it had another edit at its turn than as
                              the export was made }] }
   release with dte_free() */
char *dte_export_result_json(const dte_export *e);
/* one of the images, in `exported`. release with dte_free() */
char *dte_export_image_json(const dte_export *e, int index);
void dte_export_free(dte_export *e);

/* the profile types the frontend names; dtengine.c checks them against
   darktable's */
enum
{
  DTE_COLORSPACE_FILE = 0,  // an ICC file, named by filename
  DTE_COLORSPACE_SRGB = 1,
  DTE_COLORSPACE_LIN_REC2020 = 4,
  DTE_COLORSPACE_INFRARED = 7,
  DTE_COLORSPACE_EMBEDDED_ICC = 9,
  DTE_COLORSPACE_STANDARD_MATRIX = 11,
  DTE_COLORSPACE_BRG = 15,
};

/* the image as it enters a module (op, the instance): float RGBA
   in the module's input color space (the working RGB for most scene-
   referred modules), the whole image, cropped as edited, scaled to fit
   max_size pixels. it renders a pipe of its own, from the edit as applied
   (not what is queued), taking about as long as a first render: call it
   from a worker. the window's renders go on meanwhile. NULL on failure;
   release with dte_free() */
float *dte_session_module_input(dte_session *session, const char *op, int instance,
                                int max_size, int *width, int *height);

/* the size of the image as it enters a module (op, the instance), in
   full-resolution pixels, as the window's last render laid it out: 0 and
   0 before the first render or for a module the pipe does not have. cheap:
   it renders nothing. for tests */
int dte_session_module_input_size(dte_session *session, const char *op, int instance,
                                  int *width, int *height);

/* an area of the module's input, as dte_session_module_input(): the area
   is left, top, right, bottom as fractions of the image the pipe outputs
   (what the window shows), taken back through the modules from this one
   on, as darktable's color pickers take theirs (color_picker.c,
   dt_color_picker_box), and clipped to the input. scaled to fit max_size
   pixels, never enlarged. NULL if the area holds no pixel of the input */
float *dte_session_module_input_area(dte_session *session, const char *op, int instance,
                                     const float area[4], int max_size, int *width,
                                     int *height);

/* what kind of image the session holds: modules offer settings by it */
enum
{
  DTE_IMAGE_RAW = 1 << 0,
  DTE_IMAGE_BAYER = 1 << 1,      // a 2x2 color filter array
  DTE_IMAGE_XTRANS = 1 << 2,     // Fujifilm's 6x6 array
  DTE_IMAGE_BAYER4 = 1 << 3,     // four colors, such as CYGM
  DTE_IMAGE_MONOCHROME = 1 << 4,
  DTE_IMAGE_SRAW = 1 << 5,       // a camera-demosaiced raw
  /* a single-channel 16-bit integer raw, which exposure's automatic
     (deflicker) mode can measure */
  DTE_IMAGE_INTEGER_RAW = 1 << 6,
  /* the camera held exposure back to protect highlights, by any amount,
     and by one whole EV or more */
  DTE_IMAGE_HIGHLIGHT_PRESERVATION = 1 << 7,
  DTE_IMAGE_WHOLE_EV_HIGHLIGHT_PRESERVATION = 1 << 8,
  /* DNG gain maps of a layout rawprepare can apply as a flat field */
  DTE_IMAGE_DNG_GAIN_MAP = 1 << 9,
  /* lens corrections embedded as DNG opcodes, and which of them it has */
  DTE_IMAGE_DNG_LENS_CORRECTION = 1 << 10,
  DTE_IMAGE_DNG_WARP = 1 << 11,
  DTE_IMAGE_DNG_VIGNETTE = 1 << 12,
};
unsigned dte_session_image_traits(dte_session *session);
/* the orientation the camera recorded, as dt_image_orientation_t (0-7):
   what the orientation module's default, autodetect, applies */
int dte_session_image_orientation(dte_session *session);
/* how the camera took it, from its metadata: ISO, focal length in mm,
   f-number and seconds; 0 for one the file does not have */
void dte_session_exposure(const dte_session *session, float *iso, float *focal_length,
                          float *aperture, float *shutter);

/* spektrafilm's data pack (common/spektra_fetch.h): whether the pack an
   edit asks for is installed, and its stocks. an edit names its pack by
   spektrafilm's pack_hash, lut_hash and upsampling_hash params; 0 for
   all three asks for whatever a new edit would use */
enum
{
  DTE_SPEKTRAFILM_PACK_OK = 0,
  // a pack renders, but not the one the edit was made with
  DTE_SPEKTRAFILM_PACK_SUBSTITUTE = 1,
  // none is installed
  DTE_SPEKTRAFILM_PACK_NONE = 2,
  // one is installed, and none of its profiles loads
  DTE_SPEKTRAFILM_PACK_UNREADABLE = 3,
};
/* a JSON object
     { state: ok|substitute|none|unreadable, directory, table,
       stocks: [{ stock, name, hash, printing, positive, bw, target_print,
                  development_times: [minutes] }] }
   directory is the pack's, or for none where one is installed by hand;
   table is the default spectral table's id. it parses every profile, tens
   of ms, the first time and after one of them changed: call it from a
   worker. release with dte_free() */
char *dte_spektrafilm_pack_json(uint32_t pack_hash, uint32_t lut_hash, uint32_t upsampling_hash);
/* the lightest and the darkest tone each stock of that pack renders, a
   paper with a film printed on it, a film scanned (a slide with the point
   corrections its menu sets): a JSON array of { hash, light, dark }, in
   linear luminance, 1 being display white. it simulates every stock, some
   200 ms: call it from a worker. NULL without a pack. release with
   dte_free() */
char *dte_spektrafilm_tones_json(uint32_t pack_hash, uint32_t lut_hash, uint32_t upsampling_hash);
/* the hash spektrafilm's film_hash and paper_hash name a stock by: its
   profile's file name ("kodak_doublex") hashed, so no pack is needed */
uint32_t dte_spektrafilm_stock_hash(const char *stock);
/* start downloading the pack the edit asks for, from darktable's data
   repository on GitHub, in the background. 0 if it started */
int dte_spektrafilm_download(uint32_t pack_hash, uint32_t lut_hash, uint32_t upsampling_hash);
enum
{
  DTE_SPEKTRAFILM_FETCH_IDLE = 0,
  DTE_SPEKTRAFILM_FETCH_RUNNING = 1,
  DTE_SPEKTRAFILM_FETCH_DONE = 2,
  DTE_SPEKTRAFILM_FETCH_FAILED = 3,
};
/* the download's state, a short message and its progress, 0 to 1. any
   thread */
int dte_spektrafilm_download_status(char *message, int size, double *progress);
/* color harmonizer's anchor hue (colorharmonizer.c): the param is a
   darktable UCS hue, 0 to 1; darktable shows and applies it as a RYB hue,
   0 to 1 of the painter's wheel. ryb_hue is the module's own conversion
   (_ucs_to_ryb_fast), ucs_hue its exact inverse. hue_color is the display
   sRGB (0 to 1, encoded) the module paints a UCS hue with. pure; any thread */
float dte_colorharmonizer_ryb_hue(float ucs);
float dte_colorharmonizer_ucs_hue(float ryb);
void dte_colorharmonizer_hue_color(float ucs, float rgb[3]);
/* a curve as darktable's curve modules (tonecurve.c, rgbcurve.c) render
   it: their nodes, count of them (x ascending, 0 to 1), interpolated by
   type (curve_tools.h: 0 cubic spline, 1 centripetal (CATMULL_ROM),
   2 monotonic (MONOTONE_HERMITE)), sampled at resolution points evenly
   spaced from x 0 to 1, both included, into values. flat before the
   first node and after the last, and quantized to 1/65536, as the
   modules' tables are. pure; any thread. 0 on success */
int dte_curve_sample(int type, int count, const float *x, const float *y, int resolution,
                     float *values);
/* rgb curve's "compensate middle gray" (rgbcurve.c gui_changed): map
   count values, in place, from the module's working RGB to Lab
   lightness / 100 (compensate 1), as its nodes are stored while it is on,
   or back (compensate 0), with the working profile the module has now.
   non-zero if it has none */
int dte_session_middle_grey(dte_session *session, const char *op, int instance, float *values,
                            int count, int compensate);

/* render the next pass from scratch, as after new data was installed */
void dte_session_reprocess(dte_session *session);

/* crop mode: while on (1), the canvas pipes (the full-resolution and the
   draft pipe, not the histograms' nor an export's) render the image
   uncropped, as darktable's do while crop has the GUI's focus
   (crop.c commit_params), and their frames carry the crop's box
   (dte_frame_crop()). it writes no history and changes no setting: off
   (0) renders the crop again. it only marks the session, never waiting
   for a pass; the next pass applies it. any thread */
void dte_session_set_crop_editing(dte_session *session, int on);

/* the bytes held by the session's pixelpipe caches, for diagnostics: the
   full-resolution pipe's and the draft pipe's. read without waiting for
   a pass, so possibly a pass old. any thread */
void dte_session_cache_bytes(dte_session *session, uint64_t *full, uint64_t *draft);
/* free those caches: for a session that is kept with nothing to render. the
   next pass fills them again. it waits for one in progress: off the main
   thread */
void dte_session_free_caches(dte_session *session);

/* each node of the full pipe (draft 0) or the draft pipe (draft 1) as it
   was last synchronized from the history, in pipeline order: a JSON array
   of { op, instance, enabled, hash }, hash being darktable's hash of the
   module's committed params and blending (piece->hash), in hex. empty
   before the pipe's first pass. it waits for a pass in progress: for
   tests. release with dte_free() */
char *dte_session_pipe_json(dte_session *session, int draft);

/* the geometry, as dte_frame_geometry() names it, of the full-resolution
   pipe's last pass: what dte_session_raw_clipping() maps through. 0
   before its first pass. any thread */
uint64_t dte_session_geometry(dte_session *session);
/* where the sensor clipped: one byte per pixel of the image as the pipe
   outputs it (cropped, at full resolution, the size frames give as
   image_width x image_height), 255 where the raw photosite it comes from
   is at or above rawprepare's white point and 0 elsewhere, as darktable's
   raw overexposed indicator marks (rawoverexposed.c). each pixel is
   taken back through the full pipe's geometry as its last pass had it;
   geometry tells which that was. it reads the raw, not the pipe's
   output, and renders nothing; a pass may run meanwhile. it takes tens
   of ms: call it from a worker. NULL for an image that is not a 16-bit
   integer raw, before the full pipe's first pass, or if the geometry
   changed while it ran. release with dte_free() */
unsigned char *dte_session_raw_clipping(dte_session *session, int *width, int *height,
                                        uint64_t *geometry);

/* the input histogram of op's instance (tonecurve, rgbcurve) as its
   graph has it in darktable: 256 bins of 4 channels into bins (1024
   counts), the module's input binned in its own space: rgbcurve's
   working RGB 0-1 per channel (middle gray at the center when it
   compensates), tonecurve's Lab, L 0-100 and a, b -128-128
   (histogram.c, _bin_rgb / _bin_Lab). collected over the whole image,
   at every zoom, by dte_session_render_histograms(). copied out under a
   short lock; it never waits for a pass. -1 when there is none: before
   such a pass, or while the module is off */
int dte_session_histogram(dte_session *session, const char *op, int instance, uint32_t *bins);
/* moves whenever a histogram changes. cheap, lock-free, any thread */
uint64_t dte_session_histogram_serial(const dte_session *session);
/* bring the histograms up to date with what was applied: a pass of the
   whole image on darktable's preview pipe, from the small DT_MIPMAP_F
   input, only while a curve module is on and only when the edit changed
   since the last one. it does not take dte_session_render()'s lock and
   runs beside it: call it from a thread of its own once a frame is handed
   on. a change that adds, removes or moves an instance, or restores a
   checkpoint, waits for a pass in progress. 1 if it rendered */
int dte_session_render_histograms(dte_session *session);
/* the whole image as edited, at every zoom, small: the frame of the pass
   dte_session_render_histograms() makes, which it brings up to date too,
   with a curve module on or not, and with changes waiting to be rendered.
   without an edit since the last pass it renders nothing and hands that
   one's frame out again. for measuring the image: its place in the canvas
   (dte_frame_origin()) and its generation are not set. on the thread
   dte_session_render_histograms() is called on. NULL before the full
   pipe's first pass */
dte_frame *dte_session_render_overview(dte_session *session);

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
/* where the frame lies in the image: its top-left pixel (x, y) in the
   image scaled by scale, and the whole image's size unscaled. at fit, x
   and y are 0 and the frame is the whole image */
void dte_frame_region(const dte_frame *frame, int *x, int *y, float *scale,
                      int *image_width, int *image_height);
/* where the frame's top-left corner lies in the whole image, exactly, in
   pixels of the image at full resolution: the frame's pixel (i, j) covers
   it from (left + i / scale, top + j / scale) to (left + (i + 1) / scale,
   top + (j + 1) / scale). frames of one view at different scales, drawn
   so, line up. the region's x / scale does not: a scaled pixel (x, y) is
   darktable's sample at the center of full resolution pixel
   (x, y) / scale, not in the middle of the area it stands for, and a pass
   below full resolution mirrors (flip) about a whole scaled pixel */
void dte_frame_origin(const dte_frame *frame, double *left, double *top);
/* the generation the frame was rendered at */
uint64_t dte_frame_generation(const dte_frame *frame);
/* names what the frame shows, whatever its size and region: two of a
   session's frames with the same number show the same edit. an undo
   brings the number back */
uint64_t dte_frame_edit(const dte_frame *frame);
/* 1 for a frame rendered at a fraction of the resolution
   (dte_session_set_draft()). the first pass of an image never is */
int dte_frame_is_draft(const dte_frame *frame);
/* the geometry the frame was rendered with: darktable's hash of the
   settings of every module that moves pixels (crop, rotation, lens
   correction...). frames, and a raw clipping mask, with the same
   geometry map image points alike */
uint64_t dte_frame_geometry(const dte_frame *frame);
/* how the frame's pass turned and mirrored the image: darktable's
   dt_image_orientation_t (0-7) as the orientation module applied it,
   0 when it was off */
int dte_frame_orientation(const dte_frame *frame);
/* for a frame rendered in crop mode (dte_session_set_crop_editing()),
   where crop's first instance lies in it, in the frame's image
   coordinates (dte_frame_origin()): box, the area it keeps, and bounds,
   the whole image it crops, each as left, top, right, bottom. both are
   crop's input mapped through the modules after it, as darktable's crop
   GUI maps them (crop.c _set_max_clip). with crop off, box is bounds.
   0 for a frame rendered outside crop mode, 1 otherwise */
int dte_frame_crop(const dte_frame *frame, double box[4], double bounds[4]);
/* for a frame rendered in crop mode, the picture's four corners in the
   same coordinates: the corners of what rotation (ashift) is given,
   mapped through it and the modules after it, clockwise from the top
   left of the image as the sensor has it, as x, y pairs. a rotated image
   leaves empty corners inside bounds; without rotation they are bounds'
   corners. 0 for a frame rendered outside crop mode, 1 otherwise */
int dte_frame_crop_image(const dte_frame *frame, double image[8]);
/* crop's input, in full-resolution pixels, as the pass that made the
   frame laid it out: the size its aspect ratios are fitted to. a draft
   pass lays it out as the full pipe will. in crop mode too, where crop
   passes it through. 0 without crop, 1 otherwise */
int dte_frame_crop_input(const dte_frame *frame, int *width, int *height);
/* crop mode: a box drawn on the canvas, in the image coordinates of
   dte_frame_crop()'s box (left, top, right, bottom), taken back to crop's
   params cx, cy, cw, ch, as darktable's crop GUI does when a drag ends
   (crop.c _commit_box): mapped back through the modules after crop, held
   to the ratio ratio_d:ratio_n (crop's params; 0 for none) and aligned to
   it, kept inside the image. it sets nothing. it takes the history lock,
   which a pass takes briefly: call it off the main thread. 1 on success,
   0 before the full pipe has rendered or without crop */
int dte_session_crop_params(dte_session *session, const double box[4], int ratio_d, int ratio_n,
                            double params[4]);
void dte_frame_release(dte_frame *frame);

/* what the library and the file's own EXIF say of the session's image, as
   a JSON object (dte_free() it): how it was taken, its size, dates as
   "YYYY:MM:DD HH:MM:SS" as the camera wrote them ("captured") or in
   seconds since 1970 ("imported", "exported"), its place in degrees, the
   text fields it has a value in ("texts": key, name, value), and its
   "tags", whole paths with "|" between their levels, without darktable's
   own. what is not known is left out. it waits for a write to the library:
   call it off the main thread */
char *dte_session_metadata_json(dte_session *session);
/* set one of darktable's text fields, by its XMP key ("Xmp.dc.title"), in
   the library and the image's sidecar; an empty value removes it. spaces
   around the text go, and characters XML cannot hold. 0 on success, as
   dte_session_save() on failure, and -1 for no such field. off the main
   thread: it writes files */
int dte_session_set_text_field(dte_session *session, const char *key, const char *value);
/* attach a tag to the image or take it off, in the library and the
   sidecar. a new tag is made. the image's other tags stay. as
   dte_session_set_text_field(), with -1 for a tag darktable cannot keep:
   empty, with a comma, too long, or one of its own ("darktable|...") */
int dte_session_set_tag(dte_session *session, const char *tag, int attached);
/* the tags on any image of the library, a JSON array of names, the most
   used first; without darktable's own */
char *dte_tags_json(void);

enum { DTE_FLAG_NONE = 0, DTE_FLAG_PICK = 1, DTE_FLAG_REJECT = 2 };

/* what an image was given while culling */
typedef struct dte_marks
{
  /* 0 to 5. a rejected image keeps its stars in the library, but not in the
     sidecar, which has one value for both */
  int stars;
  /* darktable has no pick: it is a tag, "darktable|picked". an image that
     is picked and rejected both, which darktable can make, is rejected */
  int flag;
  /* color labels, a bit each: red, yellow, green, blue, purple */
  int labels;
} dte_marks;

/* an image's marks, by its id in the library. 1, or 0 for no such image.
   it waits for a write to the library: off the main thread */
int dte_image_marks(int image, dte_marks *marks);
/* give an image these marks, in the library and the sidecar. what it has
   already is not touched. 0 on success, as dte_session_save() on failure,
   and -1 for no such image or marks. off the main thread */
int dte_image_set_marks(int image, const dte_marks *marks);

/* a folder of the library that has photos (darktable's film roll) */
typedef struct dte_folder
{
  int id;
  /* how many photos the library has of it */
  int count;
  char *path;
} dte_folder;

/* the library's folders, by path. it waits for a write to the library: off
   the main thread, as everything below. release with dte_folders_free() */
dte_folder *dte_library_folders(int *count);
void dte_folders_free(dte_folder *folders, int count);
/* the ids of all photos, in no order. dte_free() them */
int *dte_library_ids(int *count);

/* which photos: all, those picked, those rejected, those added since a time
   (seconds since 1970), those of an album, by its id, those with so many
   stars or more, or those captured in a year (2026) or a month (202612), by the
   camera's clock. rejected photos are in all of them but the picked and the
   rated */
enum { DTE_PHOTOS_ALL = 0, DTE_PHOTOS_PICKED = 1, DTE_PHOTOS_REJECTED = 2, DTE_PHOTOS_ADDED_SINCE = 3,
       DTE_PHOTOS_ALBUM = 4, DTE_PHOTOS_RATED = 5, DTE_PHOTOS_YEAR = 6, DTE_PHOTOS_MONTH = 7 };
/* by time of capture, file name, time added, or stars, a rejected photo
   below one without any. as darktable sorts: those that are equal by name,
   in the same direction, then a photo's duplicates in their order */
enum { DTE_SORT_CAPTURED = 0, DTE_SORT_NAME = 1, DTE_SORT_ADDED = 2, DTE_SORT_STARS = 3 };
/* a time the library does not have */
#define DTE_NO_TIME (-1e18)

typedef struct dte_photo
{
  int id;
  /* its dte_folder's id */
  int folder;
  /* 0, or a duplicate's number */
  int version;
  dte_marks marks;
  /* has an edit of the user's */
  int edited;
  /* seconds since 1970. a camera tells no time zone: what its clock showed,
     as if that was UTC */
  double captured;
  double added;
  /* its width over its height, turned and cropped as the edit has it; 0 if the
     library does not know. as long as `measured` is 0 there is an edit that
     may crop it, and this is of the whole photo: dte_photo_measure() */
  double aspect;
  int measured;
  /* the file's */
  char *name;
} dte_photo;

/* the photos of a source, sorted. `value` is the source's time, id, stars, year or month.
   NULL for no such source or sort. release with dte_photos_free() */
dte_photo *dte_library_photos(int source, int64_t value, int sort, int descending, int *count);
/* the same of some of the library's folders together, by their ids */
dte_photo *dte_library_photos_of(const int *folders, int folder_count, int sort, int descending, int *count);
void dte_photos_free(dte_photo *photos, int count);
/* one photo's `captured`; DTE_NO_TIME for no such photo too */
double dte_photo_captured(int image);
/* how many photos the sources have that are no folder; `added_since` those
   added since a time, `rated` those with 1 star or more, with 2, to 5 */
typedef struct dte_counts
{
  int all, picked, rejected, added_since;
  int rated[5];
} dte_counts;
dte_counts dte_library_counts(int64_t since);

/* a month that photos were captured in, and how many. those without a time are
   in none */
typedef struct dte_month
{
  int year, month, count;
} dte_month;
/* the latest first. release with dte_months_free() */
dte_month *dte_library_months(int *count);
void dte_months_free(dte_month *months);

/* an album: a tag of darktable's, "darktable|album|Name". `count`: its photos */
typedef struct dte_album
{
  int id;
  char *name;
  int count;
} dte_album;
/* in no order. dte_albums_free() them */
dte_album *dte_library_albums(int *count);
void dte_albums_free(dte_album *albums, int count);
enum { DTE_ALBUM_FAILED = 0,  /* the library could not be written, or not the name */
       DTE_ALBUM_DONE = 1,
       DTE_ALBUM_GONE = 2,    /* there is no such album */
       DTE_ALBUM_TAKEN = 3 }; /* another one has the name */
/* each is one change of the library, whole or not at all, and leaves the
   sidecars to dte_photo_write_sidecar(). from a worker. photos the library does
   not have are passed over; the ones that changed are dte_free()d.
   `number`: the one it had, for an album that was deleted; or 0 */
int dte_album_make(const char *name, int number, const int *photos, int count, int *album);
int dte_album_rename(int album, const char *name, int **photos, int *count);
/* `photos`: those that were in it */
int dte_album_delete(int album, int **photos, int *count);
/* photos put in, or taken out */
int dte_album_change(int album, const int *photos, int count, int in, int **changed, int *changed_count);
/* the photo's sidecar, if the library has more. 0 on success. from a worker */
int dte_photo_write_sidecar(int image);

/* adding a photo to the library where it is: what became of it */
enum { DTE_ADD_FAILED = 0,   /* the library could not be written */
       DTE_ADD_ADDED = 1,
       DTE_ADD_KNOWN = 2,    /* it has it, and keeps it as it is */
       DTE_ADD_NO_PHOTO = 3, /* not one darktable can read */
       DTE_ADD_NO_ACCESS = 4,
       DTE_ADD_MISSING = 5 };
/* add a photo, with what a sidecar beside it says. nothing is written beside
   it, and none of it is in the library if the app is killed on the way.
   `image` and `folder`: its id and its dte_folder's, or 0. from a worker: some
   ms, and 100 for a file whose kind only decoding tells */
int dte_library_add(const char *path, int *image, int *folder);
/* whether darktable reads files of such a name */
int dte_is_photo_name(const char *name);
/* when a photo was taken, as its camera wrote it: "2026:12:24 23:59:59". 0 if
   it does not tell. from a worker */
#define DTE_TIME_LENGTH 20
int dte_capture_time(const char *path, char *time);

/* taking a photo's file out of the library: what became of it */
enum { DTE_OUT_FAILED = 0,  /* the library could not be written */
       DTE_OUT_DONE = 1,
       DTE_OUT_GONE = 2,    /* the library does not have it, or kept nothing of it */
       DTE_OUT_MISSING = 3, /* there is no such file to be moved */
       DTE_OUT_UNSAVED = 4, /* its sidecar lacks what the library has, and could not be written */
       DTE_OUT_SHARED = 5,  /* one of its sidecars may be another photo's */
       DTE_OUT_USED = 6,    /* another photo's edit shows it as an overlay */
       DTE_OUT_REFUSED = 7, /* `move` did */
       DTE_OUT_KNOWN = 8,   /* the library has the file again */
       DTE_OUT_BUSY = 9 };  /* it was in use for ten seconds on end: a session, an export */
/* moves the files, all or none. 0 if it did. with `undo` it takes back what it
   did last: the library could not be written. nothing else is written to the
   library meanwhile, so that it must not ask the engine for anything */
typedef int (*dte_move_files)(void *data, int undo, const char *const *paths, int count);
/* take the file of a photo out of the library, with all its versions, once
   their sidecars have what the library has of them. `move` gets the files that
   go with it, itself last; NULL: they stay, and with `anyway` it goes also if
   its edits cannot be saved beside it. a sidecar that another application wrote
   is kept beside the one with the library's edits (*.other.xmp), until it is put
   back. `ids`: the photos the library had of it, dte_free() it. until the app
   ends it can be put back. anything but
   DTE_OUT_DONE has changed nothing. from a worker: it waits for the disk, and
   until no session is open of them and nothing renders them */
int dte_photo_take_out(int image, int anyway, dte_move_files move, void *data, int **ids, int *count);
/* and put it back, all of `ids`, as it was. `move` gets no paths */
int dte_photo_put_back(const int *ids, int count, dte_move_files move, void *data);

/* whether a file is the one a photo was made of, by when it was taken and the
   camera: 1, or 0 if not or it cannot be told. from a worker: it reads the
   file's first part */
int dte_is_file_of(int image, const char *path);
/* a photo whose file was moved outside the app */
typedef struct dte_relocated
{
  /* for dte_photo_relocate_back() */
  int number;
  /* the photo that has the edits now: another one if it had none, and one that
     was at that place already has */
  int image;
  /* photos that left the library, as another of the file has all they had */
  int *gone;
  int count;
} dte_relocated;
/* a photo's file is at `path` now, with all its versions. if the library has
   that one too the two become one photo, or versions of it where both have
   something of their own. no photo's file is touched; sidecars are written
   there, and one that says something else is kept as *.other.xmp. `other`: it
   may be another picture, whose metadata is read. `waits`: for as long as
   dte_photo_take_out() for a photo in use; 0: nobody asked for it, and it is
   _BUSY at once. DTE_OUT_DONE, _MISSING if
   there is no such photo file, _KNOWN if its own is where it was, or as
   dte_photo_take_out(). dte_free() `gone`. from a worker, as that one */
int dte_photo_relocate(int image, const char *path, int other, int waits, dte_relocated *relocated);
/* the library is as it was before, but for what was edited since */
int dte_photo_relocate_back(int number);

/* for tests: change the library with SQL. 0 on success. only one in memory,
   never a user's, which has a file */
int dte_library_exec(const char *sql);

/* works out how large a photo's edit leaves it, as nothing but the edit tells,
   and has the library keep it (darktable's images.output_width and _height)
   until a save changes that. its width over its height, or 0 if it cannot be
   decoded. from a worker: unless the library has it, it decodes the photo,
   some 100 ms if it is not in memory, and renders nothing */
double dte_photo_measure(int image);

/* what a photo looks like, for a thumbnail kept elsewhere: one of the same
   path, edit and orientation is still right */
typedef struct dte_look
{
  char *path;
  /* names the edit the library has; NULL for a photo without one */
  char *edit;
  /* how the file is to be turned, darktable's dt_image_orientation_t */
  int orientation;
  /* its embedded preview does not show it: dte_photo_render() */
  int render;
  /* how large the photo is in full with its edit, or where that has not been
     worked out, uncropped and not turned; 0, 0 if the library does not know
     yet */
  int width, height;
} dte_look;

/* 1, or 0 for no such photo. release with dte_look_free() */
int dte_photo_look(int image, dte_look *look);
void dte_look_free(dte_look *look);
/* the largest picture a camera left in a file, encoded, most often a JPEG,
   and not turned. NULL without one. release with dte_free() */
unsigned char *dte_embedded_preview(const char *path, size_t *size);
/* the photo with its edit as the library has it, no side longer than `size`:
   Display P3, four bytes a pixel, the fourth unused. it decodes the photo and
   runs a pipe of its own, on the GPU if there is one: one at a time, while
   the canvas has nothing to render. it writes nothing. NULL if it cannot be
   decoded. release with dte_free() */
unsigned char *dte_photo_render(int image, int size, int *width, int *height);
/* the same for a large preview: extended linear sRGB, four floats a pixel. NULL
   also if dte_preview_stop() ended it */
float *dte_photo_render_large(int image, int size, int *width, int *height);
/* ends the large preview being rendered after the module it is at, and keeps
   the next ones from starting, until it is called with 0. does not wait */
void dte_preview_stop(int stop);

/* decode a photo that is likely to be opened next, so that opening it finds it
   in memory. from a worker. 0 if it cannot be decoded */
int dte_photo_prepare(int image);
/* whether a photo is decoded in memory, or being decoded. with `forget` it is
   dropped first, unless it is in use */
int dte_image_decoded(int image, int forget);

/* edit settings copied from one photo, to paste into others. the copy keeps
   them itself: what becomes of the photo later does not change it */
typedef struct dte_copied dte_copied;
/* which of them: as the Adjust panel names its groups */
enum { DTE_PART_LIGHT = 1, DTE_PART_WHITE_BALANCE = 2, DTE_PART_PRESENCE = 4, DTE_PART_FILM = 8, DTE_PART_CROP = 16,
       DTE_PART_OTHER = 32 };
/* a session's edit with all queued so far. it does not wait: the copy is made
   in line with the changes, and dte_copied_ready() tells when */
dte_copied *dte_session_copy_edit(dte_session *session);
/* of a photo that is not open, from the library. from a worker: it decodes the
   photo. NULL if it cannot */
dte_copied *dte_photo_copy_edit(int image);
/* completes a copy, once its session was synced. from a worker. 0: there is
   nothing in it */
int dte_copied_ready(dte_copied *copied);
void dte_copied_free(dte_copied *copied);
/* the modules among these parts that are on but not pasted, as their mask or
   their strokes are drawn on that photo: a JSON array of names. dte_free() it */
char *dte_copied_left_out_json(const dte_copied *copied, unsigned parts);

enum { DTE_PASTE_DONE = 0,
       DTE_PASTE_UNCHANGED = 1,  /* it had these settings */
       DTE_PASTE_GONE = 2,       /* the library does not have the photo */
       DTE_PASTE_UNREADABLE = 3, /* it cannot be decoded */
       DTE_PASTE_IN_USE = 4,     /* a session has it, or it was changed meanwhile: try again */
       DTE_PASTE_NOT_SAVED = 5,  /* the library could not be written */
       DTE_PASTE_NO_SIDECAR = 6 }; /* done, but for the sidecar */
/* give a photo the copied settings of these parts, and what it had otherwise.
   `kept`: names the edit it had, for dte_photo_put_back_edit(), until the app
   ends or dte_forget_edit(); 0 where nothing was done. each is whole or
   nothing. for a photo that is not open, from a worker */
int dte_photo_paste(int image, const dte_copied *copied, unsigned parts, int *kept);
/* the same into a session: prepared on a worker, queued right after a
   checkpoint, in line with the changes, and finished on a worker, which saves it
   and lets go of it. it has to be finished, also if it was not queued. where it
   could not be saved, the session is back at the checkpoint */
typedef struct dte_paste dte_paste;
dte_paste *dte_session_prepare_paste(dte_session *session, dte_copied *copied, unsigned parts);
void dte_session_queue_paste(dte_session *session, dte_paste *paste);
int dte_session_finish_paste(dte_session *session, dte_paste *paste, uint64_t before, int *kept);
/* the session went back to before the paste by dte_session_restore(), or to
   after it: save that, and keep the edit it had at the checkpoint instead of
   `kept`. from a worker */
int dte_session_exchange_kept(dte_session *session, uint64_t before, int *kept);
/* give a photo a kept edit back. `kept` then names the one it had now, so that
   the next call undoes this one. where it fails, `kept` stays. the second for
   a session opened since */
int dte_photo_put_back_edit(int image, int *kept);
int dte_session_put_back(dte_session *session, int *kept);
void dte_forget_edit(int kept);

/* for tests (dte_testing.c) */
/* with 1, count the writes of photos' edits to the library that are made
   without the library's write lock; with 0, stop. how many there were */
int dte_test_unlocked_writes(int count);
/* call `start`, which has another thread read a photo's edit, with the photo's
   lock held as darktable's own loading holds it. 1 if that loading could then
   go on, 0 if the two would wait for each other */
int dte_test_loading_goes_on(int image, void (*start)(void *), void *data);
/* with 1, hold the pipe that a histogram pass holds; with 0, on the same
   thread, let it go. changes to modules wait for it (_apply_pending()) */
void dte_test_hold_preview(dte_session *session, int hold);
/* whether changes are queued that no thread has taken to apply */
int dte_test_has_queued(dte_session *session);
/* how many drawn masks the edit has */
int dte_test_mask_count(dte_session *session);
/* with 1, hold a decoded photo as a pass does; with 0, on the same thread, let
   it go */
void dte_test_hold_decoded(int image, int hold);
/* everything the library has of a photo, in whichever table names photos.
   empty for none. release with dte_free() */
char *dte_test_rows(int image);
/* with 1, no write to the library arrives: SQLite takes it back as it is
   committed, by itself, as on a full disk. with 0, they do again */
void dte_test_fail_commits(int fail);

#ifdef __cplusplus
}
#endif
