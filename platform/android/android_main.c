#define _POSIX_C_SOURCE 200809L
// Android NativeActivity host for the Loomis editor.
//
// The NDK glue owns lifecycle/input, EGL/GLES3 supplies the single context shared by the
// Loomis RHI and its ECS UI renderer, and the bundled editor project/font are copied out of
// the APK into app-private storage so the normal editor runtime can read and save them.

#include <android_native_app_glue.h>
#include <android/asset_manager.h>
#include <android/configuration.h>
#include <android/input.h>
#include <android/keycodes.h>
#include <android/log.h>
#include <android/native_activity.h>
#include <android/native_window.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <jni.h>
#include <math.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

#define LOG_TAG "loomis-editor-android"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

extern int loomis_android_editor_init(const char *project_dir, const char *font_path, int width, int height, float dp_ratio);
extern void loomis_android_editor_shutdown(void);
extern void loomis_android_editor_poll(void);
extern void loomis_android_editor_resize(int width, int height);
extern void loomis_android_editor_set_dp_ratio(float ratio);
extern void loomis_android_editor_set_safe_area(int left, int top, int right, int bottom);
extern void loomis_android_editor_render(float dt);
extern int loomis_android_editor_needs_redraw(void);
extern void loomis_android_editor_pointer_move(float x, float y);
extern void loomis_android_editor_pointer_down(float x, float y, int button);
extern void loomis_android_editor_pointer_up(float x, float y, int button);
extern int loomis_android_editor_touch_orbit_begin(float x, float y);
extern void loomis_android_editor_touch_orbit(float x, float y);
extern void loomis_android_editor_touch_orbit_end(void);
extern int loomis_android_editor_touch_begin(float x, float y);
extern void loomis_android_editor_touch_pinch(float prev_mid_x, float prev_mid_y, float next_mid_x, float next_mid_y, float prev_distance, float next_distance);
extern int loomis_android_editor_touch_scroll_begin(float x, float y);
extern void loomis_android_editor_touch_scroll_by(float delta_y);
extern void loomis_android_editor_touch_scroll_end(void);
extern void loomis_android_editor_wheel(float dx, float dy);
extern void loomis_android_editor_key_down(int key, int modifiers);
extern void loomis_android_editor_key_up(int key, int modifiers);
extern void loomis_android_editor_text_utf8(const unsigned char *data, unsigned long length);

struct engine_state {
    EGLDisplay display;
    EGLSurface surface;
    EGLContext context;
    struct android_app *app;
    int width;
    int height;
    int animating;
    int engine_initialized;
    int assets_ready;
    int project_is_imported;
    float dp_ratio;
    double last_time;
    float last_pinch_distance;
    int touch_scroll_active;
    int touch_scroll_moved;
    float touch_scroll_start_y;
    float touch_scroll_last_y;
    int touch_orbit_active;
    int touch_orbit_moved;
    float touch_orbit_start_x;
    float touch_orbit_start_y;
    int touch_gesture_active;
    int touch_multi_ignored;
    float last_pinch_mid_x;
    float last_pinch_mid_y;
    char project_dir[1024];
    char font_path[1024];
    JNIEnv *jni_env;
    pthread_mutex_t input_mutex;
    pthread_mutex_t inset_mutex;
    int pending_inset_left;
    int pending_inset_top;
    int pending_inset_right;
    int pending_inset_bottom;
    int pending_inset_dirty;
    int applied_inset_left;
    int applied_inset_top;
    int applied_inset_right;
    int applied_inset_bottom;
    char pending_text[1024];
    size_t pending_text_len;
    int pending_delete;
};

static struct engine_state *g_state = NULL;

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeSystemInsets(
        JNIEnv *env, jclass clazz, jint left, jint top, jint right, jint bottom) {
    (void)env;
    (void)clazz;
    if (!g_state) return;
    pthread_mutex_lock(&g_state->inset_mutex);
    g_state->pending_inset_left = left > 0 ? (int)left : 0;
    g_state->pending_inset_top = top > 0 ? (int)top : 0;
    g_state->pending_inset_right = right > 0 ? (int)right : 0;
    g_state->pending_inset_bottom = bottom > 0 ? (int)bottom : 0;
    g_state->pending_inset_dirty = 1;
    pthread_mutex_unlock(&g_state->inset_mutex);
}

static void apply_pending_insets(struct engine_state *state) {
    int left, top, right, bottom, dirty;
    pthread_mutex_lock(&state->inset_mutex);
    dirty = state->pending_inset_dirty;
    left = state->pending_inset_left;
    top = state->pending_inset_top;
    right = state->pending_inset_right;
    bottom = state->pending_inset_bottom;
    state->pending_inset_dirty = 0;
    pthread_mutex_unlock(&state->inset_mutex);
    if (!dirty) return;
    if (left == state->applied_inset_left && top == state->applied_inset_top &&
        right == state->applied_inset_right && bottom == state->applied_inset_bottom) return;
    state->applied_inset_left = left;
    state->applied_inset_top = top;
    state->applied_inset_right = right;
    state->applied_inset_bottom = bottom;
    if (state->engine_initialized) {
        loomis_android_editor_set_safe_area(left, top, right, bottom);
    }
}

static double now_seconds(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static void call_activity_void_method(const char *method_name) {
    if (!g_state || !g_state->jni_env || !g_state->app || !g_state->app->activity) return;
    jobject activity = g_state->app->activity->clazz;
    if (!activity) return;
    JNIEnv *env = g_state->jni_env;
    jclass cls = (*env)->GetObjectClass(env, activity);
    if (!cls) {
        (*env)->ExceptionClear(env);
        return;
    }
    jmethodID method = (*env)->GetMethodID(env, cls, method_name, "()V");
    if (method) {
        (*env)->CallVoidMethod(env, activity, method);
    }
    if ((*env)->ExceptionCheck(env)) {
        (*env)->ExceptionClear(env);
        LOGE("EditorActivity.%s failed", method_name);
    }
    (*env)->DeleteLocalRef(env, cls);
}

static pthread_mutex_t g_folder_pick_mutex = PTHREAD_MUTEX_INITIALIZER;
static int g_folder_pick_result = 0; /* 0 none, 1 picked, 2 canceled, 3 error */
static char g_folder_pick_path[1024];
static char g_folder_pick_error[256];

static void set_folder_pick_result(int result, const char *path, const char *error_text) {
    pthread_mutex_lock(&g_folder_pick_mutex);
    g_folder_pick_result = result;
    snprintf(g_folder_pick_path, sizeof(g_folder_pick_path), "%s", path ? path : "");
    snprintf(g_folder_pick_error, sizeof(g_folder_pick_error), "%s", error_text ? error_text : "");
    pthread_mutex_unlock(&g_folder_pick_mutex);
}

void loomis_android_request_project_folder(void) {
    call_activity_void_method("openProjectFolderPicker");
}

int loomis_android_poll_project_folder(char *path, size_t path_cap, char *error_text, size_t error_cap) {
    int result = 0;
    pthread_mutex_lock(&g_folder_pick_mutex);
    result = g_folder_pick_result;
    if (result != 0) {
        if (path && path_cap > 0) snprintf(path, path_cap, "%s", g_folder_pick_path);
        if (error_text && error_cap > 0) snprintf(error_text, error_cap, "%s", g_folder_pick_error);
        g_folder_pick_result = 0;
        g_folder_pick_path[0] = '\0';
        g_folder_pick_error[0] = '\0';
    }
    pthread_mutex_unlock(&g_folder_pick_mutex);
    return result;
}

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeProjectFolderReady(JNIEnv *env, jclass clazz, jstring path) {
    (void)clazz;
    const char *chars = path ? (*env)->GetStringUTFChars(env, path, NULL) : NULL;
    set_folder_pick_result(1, chars ? chars : "", NULL);
    if (chars) (*env)->ReleaseStringUTFChars(env, path, chars);
}

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeProjectFolderFailed(JNIEnv *env, jclass clazz, jstring message) {
    (void)clazz;
    const char *chars = message ? (*env)->GetStringUTFChars(env, message, NULL) : NULL;
    set_folder_pick_result(3, NULL, chars ? chars : "unknown error");
    if (chars) (*env)->ReleaseStringUTFChars(env, message, chars);
}

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeProjectFolderCancelled(JNIEnv *env, jclass clazz) {
    (void)env;
    (void)clazz;
    set_folder_pick_result(2, NULL, NULL);
}

void loomis_android_ime_show(void) {
    call_activity_void_method("showSoftKeyboard");
}

void loomis_android_ime_hide(void) {
    call_activity_void_method("hideSoftKeyboard");
}

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeCommitText(JNIEnv *env, jclass clazz, jstring text) {
    (void)clazz;
    if (!g_state || !text) return;
    const char *chars = (*env)->GetStringUTFChars(env, text, NULL);
    if (!chars) return;
    const jsize length = (*env)->GetStringUTFLength(env, text);
    pthread_mutex_lock(&g_state->input_mutex);
    size_t available = sizeof(g_state->pending_text) - g_state->pending_text_len;
    size_t copy = (size_t)length < available ? (size_t)length : available;
    if (copy > 0) {
        memcpy(g_state->pending_text + g_state->pending_text_len, chars, copy);
        g_state->pending_text_len += copy;
    }
    pthread_mutex_unlock(&g_state->input_mutex);
    (*env)->ReleaseStringUTFChars(env, text, chars);
}

JNIEXPORT void JNICALL Java_dev_loomis_android_EditorActivity_nativeDeleteBackward(JNIEnv *env, jclass clazz, jint count) {
    (void)env;
    (void)clazz;
    if (!g_state || count <= 0) return;
    pthread_mutex_lock(&g_state->input_mutex);
    g_state->pending_delete += (int)count;
    pthread_mutex_unlock(&g_state->input_mutex);
}

static void flush_native_input(struct engine_state *state) {
    char text[sizeof(state->pending_text)];
    size_t text_len = 0;
    int delete_count = 0;
    pthread_mutex_lock(&state->input_mutex);
    text_len = state->pending_text_len;
    if (text_len > 0) memcpy(text, state->pending_text, text_len);
    state->pending_text_len = 0;
    delete_count = state->pending_delete;
    state->pending_delete = 0;
    pthread_mutex_unlock(&state->input_mutex);
    if (!state->engine_initialized) return;
    if (text_len > 0) loomis_android_editor_text_utf8((const unsigned char *)text, (unsigned long)text_len);
    for (int i = 0; i < delete_count; i++) {
        loomis_android_editor_key_down(1, 0);
        loomis_android_editor_key_up(1, 0);
    }
}

static int path_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0;
}

static void copy_asset_file(AAssetManager *manager, const char *asset_path, const char *dest_path, int overwrite) {
    if (!overwrite && path_exists(dest_path)) return;
    AAsset *asset = AAssetManager_open(manager, asset_path, AASSET_MODE_STREAMING);
    if (!asset) return;
    FILE *out = fopen(dest_path, "wb");
    if (!out) {
        AAsset_close(asset);
        LOGE("could not open %s for writing", dest_path);
        return;
    }
    char buffer[16384];
    int count;
    while ((count = AAsset_read(asset, buffer, sizeof(buffer))) > 0) {
        if (fwrite(buffer, 1, (size_t)count, out) != (size_t)count) break;
    }
    fclose(out);
    AAsset_close(asset);
}

static void mkdir_parents(char *path) {
    for (char *p = path + 1; *p != '\0'; ++p) {
        if (*p == '/') {
            *p = '\0';
            mkdir(path, 0755);
            *p = '/';
        }
    }
}

// AAssetDir_getNextFileName() only yields regular files (subdirectories are filtered out by
// the NDK), so the build emits a manifest of project-relative paths that we copy here.
static void copy_asset_manifest(AAssetManager *manager, const char *manifest_asset, const char *asset_prefix, const char *dest_root) {
    AAsset *manifest = AAssetManager_open(manager, manifest_asset, AASSET_MODE_BUFFER);
    if (!manifest) {
        LOGE("could not open asset manifest %s", manifest_asset);
        return;
    }
    const off_t length = AAsset_getLength(manifest);
    if (length <= 0 || length > 4 * 1024 * 1024) {
        AAsset_close(manifest);
        return;
    }
    char *buffer = (char *)malloc((size_t)length + 1);
    if (!buffer) {
        AAsset_close(manifest);
        return;
    }
    int total = 0;
    while (total < length) {
        const int count = AAsset_read(manifest, buffer + total, (size_t)(length - total));
        if (count <= 0) break;
        total += count;
    }
    AAsset_close(manifest);
    buffer[total] = '\0';

    char *line = buffer;
    char *end = buffer + total;
    while (line < end) {
        char *newline = (char *)memchr(line, '\n', (size_t)(end - line));
        size_t line_len = newline ? (size_t)(newline - line) : (size_t)(end - line);
        if (line_len > 0 && line[line_len - 1] == '\r') line_len--;
        if (line_len > 0 && line_len < 512) {
            char relative[512];
            char asset_path[1024];
            char dest_path[1024];
            memcpy(relative, line, line_len);
            relative[line_len] = '\0';
            snprintf(asset_path, sizeof(asset_path), "%s/%s", asset_prefix, relative);
            snprintf(dest_path, sizeof(dest_path), "%s/%s", dest_root, relative);
            mkdir_parents(dest_path);
            copy_asset_file(manager, asset_path, dest_path, 0);
        }
        if (!newline) break;
        line = newline + 1;
    }
    free(buffer);
}

static void prepare_assets(struct engine_state *state) {
    if (state->assets_ready) return;
    const char *internal = state->app->activity->internalDataPath;
    if (!internal || !internal[0]) {
        LOGE("internalDataPath unavailable");
        return;
    }
    mkdir(internal, 0755);
    char imported_dir[1024];
    char imported_manifest[1200];
    snprintf(imported_dir, sizeof(imported_dir), "%s/opened_project", internal);
    snprintf(imported_manifest, sizeof(imported_manifest), "%s/loomis.project", imported_dir);
    struct stat imported_stat;
    const int has_imported = stat(imported_manifest, &imported_stat) == 0 && S_ISREG(imported_stat.st_mode);
    state->project_is_imported = has_imported;
    if (has_imported) {
        snprintf(state->project_dir, sizeof(state->project_dir), "%s", imported_dir);
    } else {
        snprintf(state->project_dir, sizeof(state->project_dir), "%s/project", internal);
    }
    snprintf(state->font_path, sizeof(state->font_path), "%s/LatoLatin-Regular.ttf", internal);
    AAssetManager *manager = state->app->activity->assetManager;
    if (manager) {
        if (!has_imported) {
            copy_asset_manifest(manager, "project.manifest", "project", state->project_dir);
        }
        copy_asset_file(manager, "LatoLatin-Regular.ttf", state->font_path, 1);
    } else {
        LOGE("asset manager unavailable");
    }
    state->assets_ready = 1;
    LOGI("editor project at %s%s", state->project_dir, has_imported ? " (imported)" : "");
}

static float current_dp_ratio(struct android_app *app) {
    if (!app || !app->config) return 1.0f;
    int32_t density = AConfiguration_getDensity(app->config);
    if (density <= 0) return 1.0f;
    float ratio = (float)density / 160.0f;
    if (ratio < 0.5f) ratio = 0.5f;
    if (ratio > 4.0f) ratio = 4.0f;
    return ratio;
}

static void destroy_egl(struct engine_state *state) {
    if (state->engine_initialized) {
        loomis_android_editor_shutdown();
        state->engine_initialized = 0;
    }
    if (state->display != EGL_NO_DISPLAY) {
        eglMakeCurrent(state->display, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
        if (state->surface != EGL_NO_SURFACE) eglDestroySurface(state->display, state->surface);
        if (state->context != EGL_NO_CONTEXT) eglDestroyContext(state->display, state->context);
        eglTerminate(state->display);
    }
    state->display = EGL_NO_DISPLAY;
    state->surface = EGL_NO_SURFACE;
    state->context = EGL_NO_CONTEXT;
}

static int create_egl(struct engine_state *state) {
    state->display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
    if (state->display == EGL_NO_DISPLAY) {
        LOGE("eglGetDisplay failed");
        return 0;
    }
    if (!eglInitialize(state->display, NULL, NULL)) {
        LOGE("eglInitialize failed: 0x%x", eglGetError());
        return 0;
    }
    const EGLint config_attribs[] = {
        EGL_RENDERABLE_TYPE, 0x0040 /* EGL_OPENGL_ES3_BIT */,
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RED_SIZE, 8,
        EGL_GREEN_SIZE, 8,
        EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,
        EGL_DEPTH_SIZE, 24,
        EGL_STENCIL_SIZE, 8,
        EGL_NONE,
    };
    EGLConfig config = NULL;
    EGLint config_count = 0;
    if (!eglChooseConfig(state->display, config_attribs, &config, 1, &config_count) || config_count == 0) {
        LOGE("eglChooseConfig failed: 0x%x", eglGetError());
        return 0;
    }
    // The editor and its shared RHI UI renderer target OpenGL ES 3.0.
    const EGLint context_attribs[] = {
        EGL_CONTEXT_CLIENT_VERSION, 3,
        EGL_NONE,
    };
    state->context = eglCreateContext(state->display, config, EGL_NO_CONTEXT, context_attribs);
    if (state->context == EGL_NO_CONTEXT) {
        LOGE("eglCreateContext failed: 0x%x", eglGetError());
        return 0;
    }
    state->surface = eglCreateWindowSurface(state->display, config, (EGLNativeWindowType)state->app->window, NULL);
    if (state->surface == EGL_NO_SURFACE) {
        LOGE("eglCreateWindowSurface failed: 0x%x", eglGetError());
        return 0;
    }
    if (!eglMakeCurrent(state->display, state->surface, state->surface, state->context)) {
        LOGE("eglMakeCurrent failed: 0x%x", eglGetError());
        return 0;
    }
    eglSwapInterval(state->display, 1);
    state->width = ANativeWindow_getWidth(state->app->window);
    state->height = ANativeWindow_getHeight(state->app->window);
    if (state->width <= 0) state->width = 1280;
    if (state->height <= 0) state->height = 720;
    state->dp_ratio = current_dp_ratio(state->app);
    prepare_assets(state);
    int init_ok = loomis_android_editor_init(state->project_dir, state->font_path, state->width, state->height, state->dp_ratio);
    if (!init_ok && state->project_is_imported) {
        LOGE("imported project failed to load; falling back to bundled project");
        char manifest[1200];
        snprintf(manifest, sizeof(manifest), "%s/loomis.project", state->project_dir);
        remove(manifest);
        state->assets_ready = 0;
        prepare_assets(state);
        init_ok = loomis_android_editor_init(state->project_dir, state->font_path, state->width, state->height, state->dp_ratio);
    }
    if (!init_ok) {
        LOGE("loomis_android_editor_init failed");
        return 0;
    }
    state->engine_initialized = 1;
    apply_pending_insets(state);
    state->last_time = now_seconds();
    LOGI("EGL/GLES3 editor context ready (%dx%d, dpr=%.2f, insets=%d,%d,%d,%d), GL=%s", state->width, state->height, state->dp_ratio,
        state->applied_inset_left, state->applied_inset_top, state->applied_inset_right, state->applied_inset_bottom,
        (const char *)glGetString(GL_VERSION));
    return 1;
}

static void handle_cmd(struct android_app *app, int32_t cmd) {
    struct engine_state *state = (struct engine_state *)app->userData;
    switch (cmd) {
        case APP_CMD_INIT_WINDOW:
            if (app->window != NULL && !state->engine_initialized) {
                if (create_egl(state)) state->animating = 1;
            }
            break;
        case APP_CMD_TERM_WINDOW:
            state->animating = 0;
            destroy_egl(state);
            break;
        case APP_CMD_GAINED_FOCUS:
            state->animating = 1;
            break;
        case APP_CMD_LOST_FOCUS:
            state->animating = 0;
            break;
        case APP_CMD_CONFIG_CHANGED: {
            float ratio = current_dp_ratio(app);
            if (fabsf(ratio - state->dp_ratio) > 0.001f) {
                state->dp_ratio = ratio;
                if (state->engine_initialized) loomis_android_editor_set_dp_ratio(ratio);
            }
            break;
        }
        case APP_CMD_WINDOW_RESIZED:
            if (app->window != NULL) {
                int width = ANativeWindow_getWidth(app->window);
                int height = ANativeWindow_getHeight(app->window);
                if (width > 0 && height > 0) {
                    state->width = width;
                    state->height = height;
                    if (state->engine_initialized) loomis_android_editor_resize(width, height);
                }
            }
            break;
        default:
            break;
    }
}

static int map_keycode(int32_t keycode) {
    switch (keycode) {
        case AKEYCODE_DEL: return 1;
        case AKEYCODE_TAB: return 2;
        case AKEYCODE_ENTER:
        case AKEYCODE_NUMPAD_ENTER: return 3;
        case AKEYCODE_ESCAPE: return 4;
        case AKEYCODE_DPAD_LEFT: return 5;
        case AKEYCODE_DPAD_RIGHT: return 6;
        case AKEYCODE_DPAD_UP: return 7;
        case AKEYCODE_DPAD_DOWN: return 8;
        case AKEYCODE_MOVE_HOME: return 9;
        case AKEYCODE_MOVE_END: return 10;
        case AKEYCODE_FORWARD_DEL: return 11;
        default: break;
    }
    if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z) {
        return 32 + (keycode - AKEYCODE_A);
    }
    return 0;
}

static int map_modifiers(int32_t meta) {
    int modifiers = 0;
    if (meta & AMETA_CTRL_ON) modifiers |= 1;
    if (meta & AMETA_SHIFT_ON) modifiers |= 2;
    if (meta & AMETA_ALT_ON) modifiers |= 4;
    if (meta & AMETA_META_ON) modifiers |= 8;
    return modifiers;
}

static int keycode_to_ascii(int32_t keycode, int shift) {
    if (keycode >= AKEYCODE_A && keycode <= AKEYCODE_Z) {
        int base = shift ? 'A' : 'a';
        return base + (keycode - AKEYCODE_A);
    }
    if (keycode >= AKEYCODE_0 && keycode <= AKEYCODE_9) {
        static const char shifted[] = ")!@#$%^&*(";
        int index = keycode - AKEYCODE_0;
        return shift ? shifted[index] : ('0' + index);
    }
    if (keycode >= AKEYCODE_NUMPAD_0 && keycode <= AKEYCODE_NUMPAD_9) {
        return '0' + (keycode - AKEYCODE_NUMPAD_0);
    }
    switch (keycode) {
        case AKEYCODE_SPACE: return ' ';
        case AKEYCODE_MINUS: return shift ? '_' : '-';
        case AKEYCODE_EQUALS: return shift ? '+' : '=';
        case AKEYCODE_LEFT_BRACKET: return shift ? '{' : '[';
        case AKEYCODE_RIGHT_BRACKET: return shift ? '}' : ']';
        case AKEYCODE_BACKSLASH: return shift ? '|' : '\\';
        case AKEYCODE_SEMICOLON: return shift ? ':' : ';';
        case AKEYCODE_APOSTROPHE: return shift ? '"' : '\'';
        case AKEYCODE_GRAVE: return shift ? '~' : '`';
        case AKEYCODE_COMMA: return shift ? '<' : ',';
        case AKEYCODE_PERIOD: return shift ? '>' : '.';
        case AKEYCODE_SLASH: return shift ? '?' : '/';
        default: return 0;
    }
}

static int32_t handle_input(struct android_app *app, AInputEvent *event) {
    struct engine_state *state = (struct engine_state *)app->userData;
    if (!state->engine_initialized) return 0;
    const int32_t type = AInputEvent_getType(event);
    if (type == AINPUT_EVENT_TYPE_MOTION) {
        const int32_t action = AMotionEvent_getAction(event) & AMOTION_EVENT_ACTION_MASK;
        const size_t pointer_count = AMotionEvent_getPointerCount(event);
        const float x = AMotionEvent_getX(event, 0);
        const float y = AMotionEvent_getY(event, 0);
        switch (action) {
            case AMOTION_EVENT_ACTION_DOWN:
                state->last_pinch_distance = 0.0f;
                state->touch_gesture_active = 0;
                state->touch_multi_ignored = 0;
                state->touch_scroll_active = loomis_android_editor_touch_scroll_begin(x, y);
                state->touch_scroll_moved = 0;
                state->touch_scroll_start_y = y;
                state->touch_scroll_last_y = y;
                if (state->touch_scroll_active) return 1;
                state->touch_orbit_active = loomis_android_editor_touch_orbit_begin(x, y);
                state->touch_orbit_moved = 0;
                state->touch_orbit_start_x = x;
                state->touch_orbit_start_y = y;
                if (state->touch_orbit_active) return 1;
                loomis_android_editor_pointer_move(x, y);
                loomis_android_editor_pointer_down(x, y, 0);
                return 1;
            case AMOTION_EVENT_ACTION_POINTER_DOWN: {
                int had_pointer_down = !state->touch_scroll_active && !state->touch_orbit_active;
                if (state->touch_scroll_active) {
                    loomis_android_editor_touch_scroll_end();
                    state->touch_scroll_active = 0;
                }
                if (state->touch_orbit_active) {
                    loomis_android_editor_touch_orbit_end();
                    state->touch_orbit_active = 0;
                }
                if (pointer_count >= 2) {
                    float dx = AMotionEvent_getX(event, 0) - AMotionEvent_getX(event, 1);
                    float dy = AMotionEvent_getY(event, 0) - AMotionEvent_getY(event, 1);
                    state->last_pinch_distance = sqrtf(dx * dx + dy * dy);
                    state->last_pinch_mid_x = (AMotionEvent_getX(event, 0) + AMotionEvent_getX(event, 1)) * 0.5f;
                    state->last_pinch_mid_y = (AMotionEvent_getY(event, 0) + AMotionEvent_getY(event, 1)) * 0.5f;
                    if (loomis_android_editor_touch_begin(state->last_pinch_mid_x, state->last_pinch_mid_y)) {
                        state->touch_gesture_active = 1;
                        state->touch_multi_ignored = 0;
                        if (had_pointer_down) loomis_android_editor_pointer_up(x, y, 0);
                    } else {
                        state->touch_gesture_active = 0;
                        state->touch_multi_ignored = 1;
                        if (had_pointer_down) loomis_android_editor_pointer_up(x, y, 0);
                    }
                }
                return 1;
            }
            case AMOTION_EVENT_ACTION_MOVE:
                if (pointer_count >= 2) {
                    if (!state->touch_gesture_active) return 1;
                    float dx = AMotionEvent_getX(event, 0) - AMotionEvent_getX(event, 1);
                    float dy = AMotionEvent_getY(event, 0) - AMotionEvent_getY(event, 1);
                    float distance = sqrtf(dx * dx + dy * dy);
                    float mid_x = (AMotionEvent_getX(event, 0) + AMotionEvent_getX(event, 1)) * 0.5f;
                    float mid_y = (AMotionEvent_getY(event, 0) + AMotionEvent_getY(event, 1)) * 0.5f;
                    if (state->last_pinch_distance > 0.0f)
                        loomis_android_editor_touch_pinch(state->last_pinch_mid_x, state->last_pinch_mid_y, mid_x, mid_y, state->last_pinch_distance, distance);
                    state->last_pinch_distance = distance;
                    state->last_pinch_mid_x = mid_x;
                    state->last_pinch_mid_y = mid_y;
                } else {
                    if (state->touch_scroll_active) {
                        if (!state->touch_scroll_moved && fabsf(y - state->touch_scroll_start_y) < 6.0f) return 1;
                        state->touch_scroll_moved = 1;
                        loomis_android_editor_touch_scroll_by(y - state->touch_scroll_last_y);
                        state->touch_scroll_last_y = y;
                    } else if (state->touch_orbit_active) {
                        if (!state->touch_orbit_moved && hypotf(x - state->touch_orbit_start_x, y - state->touch_orbit_start_y) < 6.0f) return 1;
                        state->touch_orbit_moved = 1;
                        loomis_android_editor_touch_orbit(x, y);
                    } else {
                        loomis_android_editor_pointer_move(x, y);
                    }
                }
                return 1;
            case AMOTION_EVENT_ACTION_UP:
                if (state->touch_gesture_active) {
                    state->touch_gesture_active = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_multi_ignored) {
                    state->touch_multi_ignored = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_scroll_active) {
                    loomis_android_editor_touch_scroll_end();
                    if (!state->touch_scroll_moved) {
                        loomis_android_editor_pointer_down(x, y, 0);
                        loomis_android_editor_pointer_up(x, y, 0);
                    }
                    state->touch_scroll_active = 0;
                    state->touch_scroll_moved = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_orbit_active) {
                    loomis_android_editor_touch_orbit_end();
                    if (!state->touch_orbit_moved) {
                        loomis_android_editor_pointer_down(x, y, 0);
                        loomis_android_editor_pointer_up(x, y, 0);
                    }
                    state->touch_orbit_active = 0;
                    state->touch_orbit_moved = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                loomis_android_editor_pointer_move(x, y);
                loomis_android_editor_pointer_up(x, y, 0);
                state->last_pinch_distance = 0.0f;
                return 1;
            case AMOTION_EVENT_ACTION_POINTER_UP: {
                return 1;
            }
            case AMOTION_EVENT_ACTION_CANCEL:
                if (state->touch_gesture_active) {
                    state->touch_gesture_active = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_multi_ignored) {
                    state->touch_multi_ignored = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_scroll_active) {
                    loomis_android_editor_touch_scroll_end();
                    state->touch_scroll_active = 0;
                    state->touch_scroll_moved = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                if (state->touch_orbit_active) {
                    loomis_android_editor_touch_orbit_end();
                    state->touch_orbit_active = 0;
                    state->touch_orbit_moved = 0;
                    state->last_pinch_distance = 0.0f;
                    return 1;
                }
                loomis_android_editor_pointer_up(x, y, 0);
                state->last_pinch_distance = 0.0f;
                return 1;
            default:
                return 0;
        }
    }
    if (type == AINPUT_EVENT_TYPE_KEY) {
        const int32_t keycode = AKeyEvent_getKeyCode(event);
        const int32_t action = AKeyEvent_getAction(event);
        const int shift = (AKeyEvent_getMetaState(event) & AMETA_SHIFT_ON) ? 1 : 0;
        const int modifiers = map_modifiers(AKeyEvent_getMetaState(event));
        const int mapped = map_keycode(keycode);
        if (action == AKEY_EVENT_ACTION_DOWN) {
            const int ascii = keycode_to_ascii(keycode, shift);
            if (ascii >= 32 && ascii < 127 && (modifiers & (1 | 8)) == 0) {
                unsigned char byte = (unsigned char)ascii;
                loomis_android_editor_text_utf8(&byte, 1);
            }
            if (mapped != 0) loomis_android_editor_key_down(mapped, modifiers);
            return 1;
        }
        if (action == AKEY_EVENT_ACTION_UP) {
            if (mapped != 0) loomis_android_editor_key_up(mapped, modifiers);
            return 1;
        }
    }
    return 0;
}

void android_main(struct android_app *app) {
    struct engine_state state;
    memset(&state, 0, sizeof(state));
    state.display = EGL_NO_DISPLAY;
    state.surface = EGL_NO_SURFACE;
    state.context = EGL_NO_CONTEXT;
    state.app = app;
    pthread_mutex_init(&state.input_mutex, NULL);
    pthread_mutex_init(&state.inset_mutex, NULL);
    state.applied_inset_left = -1;
    state.applied_inset_top = -1;
    state.applied_inset_right = -1;
    state.applied_inset_bottom = -1;
    JavaVM *jvm = app->activity ? app->activity->vm : NULL;
    if (jvm) {
        if ((*jvm)->GetEnv(jvm, (void **)&state.jni_env, JNI_VERSION_1_6) != JNI_OK) {
            if ((*jvm)->AttachCurrentThread(jvm, (void **)&state.jni_env, NULL) != JNI_OK) {
                state.jni_env = NULL;
            }
        }
    }
    g_state = &state;
    app->userData = &state;
    app->onAppCmd = handle_cmd;
    app->onInputEvent = handle_input;

    while (1) {
        int events;
        struct android_poll_source *source;
        const int timeout = (state.animating && state.surface != EGL_NO_SURFACE) ? 0 : -1;
        int ident = ALooper_pollOnce(timeout, NULL, &events, (void **)&source);
        if (ident >= 0) {
            if (source != NULL) source->process(app, source);
            if (app->destroyRequested != 0) break;
        }
        apply_pending_insets(&state);
        flush_native_input(&state);
        if (state.engine_initialized) loomis_android_editor_poll();
        if (state.animating && state.surface != EGL_NO_SURFACE && state.engine_initialized) {
            if (eglMakeCurrent(state.display, state.surface, state.surface, state.context)) {
                const double now = now_seconds();
                float dt = (float)(now - state.last_time);
                state.last_time = now;
                if (dt < 0.0f) dt = 0.0f;
                if (dt > 0.1f) dt = 0.1f;
                loomis_android_editor_render(dt);
                eglSwapBuffers(state.display, state.surface);
            }
        }
    }
    destroy_egl(&state);
    g_state = NULL;
    if (state.jni_env && jvm) {
        (*jvm)->DetachCurrentThread(jvm);
    }
    pthread_mutex_destroy(&state.input_mutex);
    pthread_mutex_destroy(&state.inset_mutex);
}
