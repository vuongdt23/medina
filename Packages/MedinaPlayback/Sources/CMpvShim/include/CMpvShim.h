#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>

#ifdef __cplusplus
extern "C" {
#endif

mpv_render_context *medina_mpv_render_create(mpv_handle *handle);
void medina_mpv_render_set_update_callback(mpv_render_context *context,
                                           mpv_render_update_fn callback,
                                           void *callback_ctx);
int medina_mpv_render_draw(mpv_render_context *context, int width, int height);
void medina_mpv_render_report_swap(mpv_render_context *context);
void medina_mpv_render_free(mpv_render_context *context);
void medina_mpv_enable_timing_events(mpv_handle *handle);
int medina_mpv_poll_timing_events(mpv_handle *handle);
enum {
    MEDINA_MPV_EVENT_FILE_LOADED = 1 << 0,
    MEDINA_MPV_EVENT_PLAYBACK_RESTART = 1 << 1,
    MEDINA_MPV_EVENT_END_FILE_EOF = 1 << 2
};

int medina_mpv_load(mpv_handle *handle, const char *url);
int medina_mpv_add_subtitle(mpv_handle *handle, const char *url, const char *name);
int medina_mpv_path_matches(mpv_handle *handle, const char *url);
int medina_mpv_get_track_count(mpv_handle *handle);
int medina_mpv_get_track(mpv_handle *handle, int index, char *id, int id_size,
                         char *type, int type_size, char *title, int title_size,
                         char *language, int language_size, int *selected);
int medina_mpv_get_buffered_ranges(mpv_handle *handle, double *ranges, int capacity);

/* Thumbfast-style seek preview: a second, headless libmpv instance that
 * keyframe-seeks the same stream and reads one downscaled frame back with
 * screenshot-raw. All calls for one thumbnailer must be serialized. */
typedef struct medina_thumbnailer medina_thumbnailer;
enum {
    MEDINA_THUMB_OK = 0,
    MEDINA_THUMB_ERR_CREATE = -1,
    MEDINA_THUMB_ERR_OPEN = -2,
    MEDINA_THUMB_ERR_TIMEOUT = -3,
    MEDINA_THUMB_ERR_NO_VIDEO = -4,
    MEDINA_THUMB_ERR_RENDER = -5,
    MEDINA_THUMB_ERR_CANCELLED = -6
};
medina_thumbnailer *medina_thumb_create(const char *url);
/* Thread-safe: wakes any blocked open/seek wait so the thumbnailer can abort
 * promptly when playback resumes or the lesson changes. */
void medina_thumb_cancel(medina_thumbnailer *thumb);
/* Opens the source on first use (blocking up to timeout_ms), seeks to the
 * nearest keyframe, and renders into `out` (capacity max_w*max_h*4 bytes,
 * BGRx). The frame is aspect-fit within max_w x max_h; actual size is
 * returned through out_w/out_h, and the keyframe time landed on through
 * out_pos (-1 when unknown). */
int medina_thumb_render(medina_thumbnailer *thumb, double seconds, int max_w, int max_h,
                        unsigned char *out, int *out_w, int *out_h, double *out_pos, int timeout_ms);
void medina_thumb_destroy(medina_thumbnailer *thumb);

#ifdef __cplusplus
}
#endif
