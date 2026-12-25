#include "CMpvShim.h"
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static void *get_gl_proc(void *ctx, const char *name) {
    (void)ctx;
    return dlsym(RTLD_DEFAULT, name);
}

mpv_render_context *medina_mpv_render_create(mpv_handle *handle) {
    mpv_opengl_init_params gl = { .get_proc_address = get_gl_proc, .get_proc_address_ctx = NULL };
    mpv_render_param params[] = {
        { MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL },
        { MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl },
        { MPV_RENDER_PARAM_INVALID, NULL }
    };
    mpv_render_context *context = NULL;
    if (mpv_render_context_create(&context, handle, params) < 0) return NULL;
    return context;
}

void medina_mpv_render_set_update_callback(mpv_render_context *context,
                                           mpv_render_update_fn callback,
                                           void *callback_ctx) {
    if (context) mpv_render_context_set_update_callback(context, callback, callback_ctx);
}

int medina_mpv_render_draw(mpv_render_context *context, int width, int height) {
    if (!context || width <= 0 || height <= 0) return 0;
    mpv_opengl_fbo fbo = { .fbo = 0, .w = width, .h = height, .internal_format = 0 };
    int flip_y = 1;
    int block_for_target_time = 0;
    mpv_render_param params[] = {
        { MPV_RENDER_PARAM_OPENGL_FBO, &fbo },
        { MPV_RENDER_PARAM_FLIP_Y, &flip_y },
        { MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block_for_target_time },
        { MPV_RENDER_PARAM_INVALID, NULL }
    };
    uint64_t flags = mpv_render_context_update(context);
    mpv_render_context_render(context, params);
    return (flags & MPV_RENDER_UPDATE_FRAME) != 0;
}

void medina_mpv_enable_timing_events(mpv_handle *handle) {
    if (!handle) return;
    mpv_request_event(handle, MPV_EVENT_FILE_LOADED, 1);
    mpv_request_event(handle, MPV_EVENT_PLAYBACK_RESTART, 1);
    mpv_request_event(handle, MPV_EVENT_END_FILE, 1);
}

int medina_mpv_poll_timing_events(mpv_handle *handle) {
    if (!handle) return 0;
    int flags = 0;
    for (int i = 0; i < 64; ++i) {
        const mpv_event *event = mpv_wait_event(handle, 0);
        if (!event || event->event_id == MPV_EVENT_NONE) break;
        if (event->event_id == MPV_EVENT_FILE_LOADED) flags |= MEDINA_MPV_EVENT_FILE_LOADED;
        if (event->event_id == MPV_EVENT_PLAYBACK_RESTART) flags |= MEDINA_MPV_EVENT_PLAYBACK_RESTART;
        if (event->event_id == MPV_EVENT_END_FILE) {
            const mpv_event_end_file *end = event->data;
            if (end && end->reason == MPV_END_FILE_REASON_EOF) {
                flags |= MEDINA_MPV_EVENT_END_FILE_EOF;
            }
        }
    }
    return flags;
}

void medina_mpv_render_report_swap(mpv_render_context *context) {
    if (context) mpv_render_context_report_swap(context);
}

void medina_mpv_render_free(mpv_render_context *context) {
    if (!context) return;
    mpv_render_context_set_update_callback(context, NULL, NULL);
    mpv_render_context_free(context);
}

int medina_mpv_load(mpv_handle *handle, const char *url) {
    const char *args[] = { "loadfile", url, "replace", NULL };
    return mpv_command(handle, args);
}

int medina_mpv_add_subtitle(mpv_handle *handle, const char *url, const char *name) {
    const char *args[] = { "sub-add", url, "select", name, NULL };
    return mpv_command(handle, args);
}

static void copy_node_string(mpv_node *map, const char *key, char *output, int size) {
    if (!output || size <= 0) return;
    output[0] = '\0';
    if (!map || map->format != MPV_FORMAT_NODE_MAP || !map->u.list) return;
    mpv_node_list *list = map->u.list;
    for (int i = 0; i < list->num; ++i) {
        if (!list->keys[i] || strcmp(list->keys[i], key) != 0) continue;
        if (list->values[i].format == MPV_FORMAT_STRING) {
            snprintf(output, (size_t)size, "%s", list->values[i].u.string ? list->values[i].u.string : "");
        } else if (list->values[i].format == MPV_FORMAT_INT64) {
            snprintf(output, (size_t)size, "%lld", (long long)list->values[i].u.int64);
        }
        return;
    }
}

int medina_mpv_path_matches(mpv_handle *handle, const char *url) {
    char *path = mpv_get_property_string(handle, "path");
    if (!path) return 0;
    int matches = strcmp(path, url) == 0;
    mpv_free(path);
    return matches;
}

int medina_mpv_get_track_count(mpv_handle *handle) {
    mpv_node tracks = {0};
    if (mpv_get_property(handle, "track-list", MPV_FORMAT_NODE, &tracks) < 0) return 0;
    int count = tracks.format == MPV_FORMAT_NODE_ARRAY && tracks.u.list ? tracks.u.list->num : 0;
    mpv_free_node_contents(&tracks);
    return count;
}

int medina_mpv_get_buffered_ranges(mpv_handle *handle, double *ranges, int capacity) {
    if (!handle || !ranges || capacity <= 0) return 0;
    mpv_node state = {0};
    if (mpv_get_property(handle, "demuxer-cache-state", MPV_FORMAT_NODE, &state) < 0) {
        mpv_free_node_contents(&state);
        return 0;
    }

    int count = 0;
    if (state.format == MPV_FORMAT_NODE_MAP && state.u.list) {
        mpv_node *range_list = NULL;
        mpv_node_list *map = state.u.list;
        for (int i = 0; i < map->num; ++i) {
            if (map->keys[i] && strcmp(map->keys[i], "seekable-ranges") == 0) {
                range_list = &map->values[i];
                break;
            }
        }
        if (range_list && range_list->format == MPV_FORMAT_NODE_ARRAY && range_list->u.list) {
            mpv_node_list *items = range_list->u.list;
            for (int i = 0; i < items->num && count < capacity; ++i) {
                mpv_node *item = &items->values[i];
                double start = 0, end = 0;
                int has_start = 0, has_end = 0;
                if (item->format != MPV_FORMAT_NODE_MAP || !item->u.list) continue;
                mpv_node_list *fields = item->u.list;
                for (int j = 0; j < fields->num; ++j) {
                    if (!fields->keys[j]) continue;
                    mpv_node *value = &fields->values[j];
                    double number;
                    if (value->format == MPV_FORMAT_DOUBLE) number = value->u.double_;
                    else if (value->format == MPV_FORMAT_INT64) number = (double)value->u.int64;
                    else continue;
                    if (strcmp(fields->keys[j], "start") == 0) { start = number; has_start = 1; }
                    if (strcmp(fields->keys[j], "end") == 0) { end = number; has_end = 1; }
                }
                if (!has_start || !has_end || !isfinite(start) || !isfinite(end) || end <= start) continue;
                ranges[count * 2] = start;
                ranges[count * 2 + 1] = end;
                ++count;
            }
        }
    }
    mpv_free_node_contents(&state);
    return count;
}

int medina_mpv_get_track(mpv_handle *handle, int index, char *id, int id_size,
                         char *type, int type_size, char *title, int title_size,
                         char *language, int language_size, int *selected) {
    mpv_node tracks = {0};
    if (mpv_get_property(handle, "track-list", MPV_FORMAT_NODE, &tracks) < 0) return 0;
    if (tracks.format != MPV_FORMAT_NODE_ARRAY || !tracks.u.list || index < 0 || index >= tracks.u.list->num) {
        mpv_free_node_contents(&tracks);
        return 0;
    }
    mpv_node *node = &tracks.u.list->values[index];
    copy_node_string(node, "id", id, id_size);
    copy_node_string(node, "type", type, type_size);
    copy_node_string(node, "title", title, title_size);
    copy_node_string(node, "lang", language, language_size);
    if (selected) {
        *selected = 0;
        if (node->format == MPV_FORMAT_NODE_MAP && node->u.list) {
            mpv_node_list *list = node->u.list;
            for (int i = 0; i < list->num; ++i) {
                if (list->keys[i] && strcmp(list->keys[i], "selected") == 0 && list->values[i].format == MPV_FORMAT_FLAG) {
                    *selected = list->values[i].u.flag;
                    break;
                }
            }
        }
    }
    mpv_free_node_contents(&tracks);
    return 1;
}

/* ---- Thumbfast-style thumbnailer ---------------------------------------- */

#include <stdatomic.h>
#include <stdlib.h>
#include <time.h>
#include <stdint.h>

struct medina_thumbnailer {
    mpv_handle *handle;
    int loaded;
    int failed;
    int configured_w;
    int configured_h;
    _Atomic int cancelled;
    char *url;
};

static double thumb_now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec * 1000.0 + ts.tv_nsec / 1e6;
}

static void thumb_stop_stream(struct medina_thumbnailer *t) {
    if (!t || !t->handle) return;
    const char *stop_args[] = { "stop", NULL };
    mpv_command(t->handle, stop_args);
}

/* Waits for a specific event; returns 1 when seen, 0 on timeout, -1 when the
 * source failed to open or the instance shut down, -2 when cancelled. */
static int thumb_wait_event(struct medina_thumbnailer *t, mpv_event_id want, double deadline) {
    while (1) {
        if (atomic_load(&t->cancelled)) return -2;
        double remaining = deadline - thumb_now_ms();
        if (remaining <= 0) return 0;
        const mpv_event *event = mpv_wait_event(t->handle, remaining / 1000.0);
        if (atomic_load(&t->cancelled)) return -2;
        if (!event || event->event_id == MPV_EVENT_NONE) continue;
        if (event->event_id == want) return 1;
        if (event->event_id == MPV_EVENT_END_FILE) {
            const mpv_event_end_file *end = event->data;
            if (end && end->reason == MPV_END_FILE_REASON_ERROR) return -1;
        }
        if (event->event_id == MPV_EVENT_SHUTDOWN) return -1;
    }
}

void medina_thumb_cancel(medina_thumbnailer *thumb) {
    struct medina_thumbnailer *t = thumb;
    if (!t) return;
    atomic_store(&t->cancelled, 1);
    if (t->handle) mpv_wakeup(t->handle);
}

static void thumb_opt(mpv_handle *h, const char *k, const char *v) { mpv_set_option_string(h, k, v); }

medina_thumbnailer *medina_thumb_create(const char *url) {
    if (!url) return NULL;
    struct medina_thumbnailer *t = calloc(1, sizeof(*t));
    if (!t) return NULL;
    t->url = strdup(url);
    t->handle = mpv_create();
    if (!t->handle) { medina_thumb_destroy(t); return NULL; }
    mpv_handle *h = t->handle;
    /* Mirrors thumbfast: no config/scripts/audio/subs/video output, paused,
     * keyframe seeks only, software decode with fast paths, a small cache.
     * Frames are read back with screenshot-raw after a downscale filter. */
    thumb_opt(h, "config", "no");
    thumb_opt(h, "terminal", "no");
    thumb_opt(h, "msg-level", "all=no");
    thumb_opt(h, "vo", "null");
    thumb_opt(h, "ao", "null");
    thumb_opt(h, "aid", "no");
    thumb_opt(h, "sid", "no");
    thumb_opt(h, "audio-file-auto", "no");
    thumb_opt(h, "sub-auto", "no");
    thumb_opt(h, "load-scripts", "no");
    thumb_opt(h, "ytdl", "no");
    thumb_opt(h, "osc", "no");
    thumb_opt(h, "input-default-bindings", "no");
    thumb_opt(h, "idle", "yes");
    thumb_opt(h, "pause", "yes");
    thumb_opt(h, "keep-open", "always");
    thumb_opt(h, "hr-seek", "no");
    thumb_opt(h, "hwdec", "no");
    thumb_opt(h, "vd-lavc-threads", "2");
    thumb_opt(h, "vd-lavc-skiploopfilter", "all");
    thumb_opt(h, "vd-lavc-fast", "yes");
    thumb_opt(h, "sws-scaler", "fast-bilinear");
    thumb_opt(h, "sws-allow-zimg", "no");
    thumb_opt(h, "cache", "yes");
    thumb_opt(h, "demuxer-max-bytes", "16MiB");
    thumb_opt(h, "demuxer-max-back-bytes", "4MiB");
    thumb_opt(h, "demuxer-readahead-secs", "0.5");
    thumb_opt(h, "network-timeout", "20");
    if (mpv_initialize(h) < 0) { medina_thumb_destroy(t); return NULL; }
    mpv_request_event(h, MPV_EVENT_FILE_LOADED, 1);
    mpv_request_event(h, MPV_EVENT_PLAYBACK_RESTART, 1);
    mpv_request_event(h, MPV_EVENT_END_FILE, 1);
    return t;
}

static int thumb_configure_scale(struct medina_thumbnailer *t, int max_w, int max_h) {
    if (t->configured_w == max_w && t->configured_h == max_h) return 0;
    char filter[160];
    snprintf(filter, sizeof(filter),
             "lavfi-scale=w=%d:h=%d:force_original_aspect_ratio=decrease:flags=bilinear", max_w, max_h);
    if (mpv_set_property_string(t->handle, "vf", filter) < 0) return -1;
    t->configured_w = max_w;
    t->configured_h = max_h;
    return 0;
}

static int thumb_ensure_loaded(struct medina_thumbnailer *t, double deadline) {
    if (atomic_load(&t->cancelled)) { thumb_stop_stream(t); return MEDINA_THUMB_ERR_CANCELLED; }
    if (t->failed) return MEDINA_THUMB_ERR_OPEN;
    if (t->loaded) return MEDINA_THUMB_OK;
    const char *args[] = { "loadfile", t->url, "replace", NULL };
    if (mpv_command(t->handle, args) < 0) { t->failed = 1; return MEDINA_THUMB_ERR_OPEN; }
    int seen = thumb_wait_event(t, MPV_EVENT_FILE_LOADED, deadline);
    if (seen == -2) { thumb_stop_stream(t); return MEDINA_THUMB_ERR_CANCELLED; }
    if (seen < 0) { t->failed = 1; return MEDINA_THUMB_ERR_OPEN; }
    if (seen == 0) return MEDINA_THUMB_ERR_TIMEOUT;
    char *vid = mpv_get_property_string(t->handle, "vid");
    int has_video = vid && strcmp(vid, "no") != 0;
    if (vid) mpv_free(vid);
    if (!has_video) { t->failed = 1; return MEDINA_THUMB_ERR_NO_VIDEO; }
    t->loaded = 1;
    return MEDINA_THUMB_OK;
}

static int64_t thumb_node_int(mpv_node_list *list, const char *key) {
    for (int i = 0; i < list->num; ++i)
        if (list->keys[i] && strcmp(list->keys[i], key) == 0 && list->values[i].format == MPV_FORMAT_INT64)
            return list->values[i].u.int64;
    return 0;
}

int medina_thumb_render(medina_thumbnailer *thumb, double seconds, int max_w, int max_h,
                        unsigned char *out, int *out_w, int *out_h, double *out_pos, int timeout_ms) {
    struct medina_thumbnailer *t = thumb;
    if (!t || !t->handle || !out || max_w <= 0 || max_h <= 0) return MEDINA_THUMB_ERR_RENDER;
    if (atomic_load(&t->cancelled)) { thumb_stop_stream(t); return MEDINA_THUMB_ERR_CANCELLED; }
    double deadline = thumb_now_ms() + (timeout_ms > 0 ? timeout_ms : 8000);
    if (thumb_configure_scale(t, max_w, max_h) < 0) return MEDINA_THUMB_ERR_RENDER;
    int status = thumb_ensure_loaded(t, deadline);
    if (status != MEDINA_THUMB_OK) return status;

    char target[64];
    snprintf(target, sizeof(target), "%.3f", seconds < 0 ? 0 : seconds);
    const char *seek[] = { "seek", target, "absolute+keyframes", NULL };
    if (mpv_command(t->handle, seek) < 0) return MEDINA_THUMB_ERR_RENDER;
    int seen = thumb_wait_event(t, MPV_EVENT_PLAYBACK_RESTART, deadline);
    if (seen == -2) { thumb_stop_stream(t); return MEDINA_THUMB_ERR_CANCELLED; }
    if (seen < 0) { t->failed = 1; return MEDINA_THUMB_ERR_OPEN; }
    if (seen == 0) return MEDINA_THUMB_ERR_TIMEOUT;

    /* The keyframe actually landed on; callers reuse it for nearby times. */
    if (out_pos) {
        double pos = -1;
        if (mpv_get_property(t->handle, "time-pos", MPV_FORMAT_DOUBLE, &pos) < 0) pos = -1;
        *out_pos = pos;
    }
    /* After a paused seek restarts, the displayed frame is the new one. */
    mpv_node args_node, result;
    mpv_node items[2];
    mpv_node_list list = { .num = 2, .values = items, .keys = NULL };
    items[0].format = MPV_FORMAT_STRING; items[0].u.string = "screenshot-raw";
    items[1].format = MPV_FORMAT_STRING; items[1].u.string = "video";
    args_node.format = MPV_FORMAT_NODE_ARRAY; args_node.u.list = &list;
    if (mpv_command_node(t->handle, &args_node, &result) < 0) return MEDINA_THUMB_ERR_RENDER;
    int rc = MEDINA_THUMB_ERR_RENDER;
    if (result.format == MPV_FORMAT_NODE_MAP && result.u.list) {
        mpv_node_list *map = result.u.list;
        int64_t w = thumb_node_int(map, "w"), h = thumb_node_int(map, "h"), stride = thumb_node_int(map, "stride");
        mpv_byte_array *data = NULL;
        for (int i = 0; i < map->num; ++i)
            if (map->keys[i] && strcmp(map->keys[i], "data") == 0 && map->values[i].format == MPV_FORMAT_BYTE_ARRAY)
                data = map->values[i].u.ba;
        if (data && w > 0 && h > 0 && w <= max_w && h <= max_h && stride >= w * 4
            && (size_t)(stride * h) <= data->size) {
            for (int64_t row = 0; row < h; ++row)
                memcpy(out + row * w * 4, (unsigned char *)data->data + row * stride, (size_t)(w * 4));
            if (out_w) *out_w = (int)w;
            if (out_h) *out_h = (int)h;
            rc = MEDINA_THUMB_OK;
        }
    }
    mpv_free_node_contents(&result);
    return rc;
}

void medina_thumb_destroy(medina_thumbnailer *thumb) {
    struct medina_thumbnailer *t = thumb;
    if (!t) return;
    if (t->handle) mpv_terminate_destroy(t->handle);
    free(t->url);
    free(t);
}
