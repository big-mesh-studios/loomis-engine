#define _POSIX_C_SOURCE 200809L
// Minimal Android NativeActivity host for the Loomis RHI demo.
// Uses NDK's android_native_app_glue for lifecycle/input plumbing and EGL/GLES3 for rendering.

#include <android_native_app_glue.h>
#include <android/log.h>
#include <EGL/egl.h>
#include <GLES3/gl3.h>
#include <string.h>
#include <time.h>

#define LOG_TAG "loomis-android"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

extern int loomis_android_init(void);
extern void loomis_android_shutdown(void);
extern void loomis_android_resize(int width, int height);
extern void loomis_android_render(float time_seconds);

struct engine_state {
    EGLDisplay display;
    EGLSurface surface;
    EGLContext context;
    struct android_app *app;
    int width;
    int height;
    int animating;
    int engine_initialized;
    struct timespec start_time;
};

static double now_seconds(struct engine_state *state) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    double seconds = (double)(ts.tv_sec - state->start_time.tv_sec) +
                     (double)(ts.tv_nsec - state->start_time.tv_nsec) * 1e-9;
    return seconds < 0.0 ? 0.0 : seconds;
}

static void destroy_egl(struct engine_state *state) {
    if (state->engine_initialized) {
        loomis_android_shutdown();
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
    loomis_android_resize(state->width, state->height);
    if (!loomis_android_init()) {
        LOGE("loomis_android_init failed");
        return 0;
    }
    state->engine_initialized = 1;
    LOGI("EGL/GLES3 context ready (%dx%d), GL=%s", state->width, state->height, (const char *)glGetString(GL_VERSION));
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
        case APP_CMD_WINDOW_RESIZED:
            if (app->window != NULL) {
                int width = ANativeWindow_getWidth(app->window);
                int height = ANativeWindow_getHeight(app->window);
                if (width > 0 && height > 0) {
                    state->width = width;
                    state->height = height;
                    loomis_android_resize(width, height);
                }
            }
            break;
        default:
            break;
    }
}

static int32_t handle_input(struct android_app *app, AInputEvent *event) {
    (void)app;
    (void)event;
    return 0;
}

void android_main(struct android_app *app) {
    struct engine_state state;
    memset(&state, 0, sizeof(state));
    state.display = EGL_NO_DISPLAY;
    state.surface = EGL_NO_SURFACE;
    state.context = EGL_NO_CONTEXT;
    state.app = app;
    clock_gettime(CLOCK_MONOTONIC, &state.start_time);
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
        if (state.animating && state.surface != EGL_NO_SURFACE && state.engine_initialized) {
            if (eglMakeCurrent(state.display, state.surface, state.surface, state.context)) {
                loomis_android_render((float)now_seconds(&state));
                eglSwapBuffers(state.display, state.surface);
            }
        }
    }
    destroy_egl(&state);
}
