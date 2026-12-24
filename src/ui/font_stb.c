// Self-contained TrueType bridge for the engine UI text pipeline.
//
// The engine cannot use @cImport under Zig 0.17, so this translation unit wraps
// stb_truetype behind a tiny C ABI. It avoids libc/libm so the same object compiles for
// native, WebAssembly freestanding, and Android targets. Temporary allocations are routed
// back to the Zig allocator through loomis_stbtt_malloc/free.

typedef __SIZE_TYPE__ loomis_size_t;
typedef __SIZE_TYPE__ size_t;
#ifndef NULL
#define NULL ((void*)0)
#endif

extern void* loomis_stbtt_malloc(loomis_size_t size);
extern void loomis_stbtt_free(void* pointer);

static void* stbtt_memcpy(void* destination, const void* source, loomis_size_t count) {
    unsigned char* out = (unsigned char*)destination;
    const unsigned char* in = (const unsigned char*)source;
    for (loomis_size_t i = 0; i < count; ++i) out[i] = in[i];
    return destination;
}

static void* stbtt_memset(void* destination, int value, loomis_size_t count) {
    unsigned char* out = (unsigned char*)destination;
    for (loomis_size_t i = 0; i < count; ++i) out[i] = (unsigned char)value;
    return destination;
}

static loomis_size_t stbtt_strlen(const char* text) {
    loomis_size_t length = 0;
    while (text && text[length]) length += 1;
    return length;
}

static float stbtt_powf(float base, float exponent) {
    if (exponent == 1.0f) return base;
    if (exponent == 2.0f) return base * base;
    if (exponent == 3.0f) return base * base * base;
    // The only non-trivial exponent stb_truetype uses is 1/3 in its SDF root solver.
    if (base == 0.0f) return 0.0f;
    const float sign = base < 0.0f ? -1.0f : 1.0f;
    const float magnitude = base < 0.0f ? -base : base;
    float guess = magnitude > 1.0f ? magnitude : 1.0f;
    for (int i = 0; i < 16; ++i) {
        guess = (2.0f * guess + magnitude / (guess * guess)) / 3.0f;
    }
    return sign * guess;
}

static float stbtt_fmodf(float x, float y) {
    if (y == 0.0f) return 0.0f;
    const int quotient = (int)(x / y);
    return x - (float)quotient * y;
}

static float stbtt_acosf(float x) {
    // Not reached by glyph rasterisation; a coarse approximation keeps the linker self-contained.
    if (x <= -1.0f) return 3.14159265f;
    if (x >= 1.0f) return 0.0f;
    return 1.57079633f - x * (1.0f + x * x * 0.16666667f);
}

static float stbtt_cosf(float x) {
    float term = 1.0f;
    float sum = 1.0f;
    const float x2 = x * x;
    for (int i = 1; i <= 8; ++i) {
        term *= -x2 / (float)((2 * i - 1) * (2 * i));
        sum += term;
    }
    return sum;
}

#define STBTT_ifloor(x) ((int)__builtin_floorf((float)(x)))
#define STBTT_iceil(x) ((int)__builtin_ceilf((float)(x)))
#define STBTT_sqrt(x) __builtin_sqrtf((float)(x))
#define STBTT_fabs(x) __builtin_fabsf((float)(x))
#define STBTT_pow(x, y) stbtt_powf((float)(x), (float)(y))
#define STBTT_fmod(x, y) stbtt_fmodf((float)(x), (float)(y))
#define STBTT_cos(x) stbtt_cosf((float)(x))
#define STBTT_acos(x) stbtt_acosf((float)(x))
#define STBTT_malloc(size, userdata) ((void)(userdata), loomis_stbtt_malloc((loomis_size_t)(size)))
#define STBTT_free(pointer, userdata) ((void)(userdata), loomis_stbtt_free((void*)(pointer)))
#define STBTT_assert(condition) ((void)(condition))
#define STBTT_strlen(text) stbtt_strlen(text)
#define STBTT_memcpy stbtt_memcpy
#define STBTT_memset stbtt_memset
#define memcpy stbtt_memcpy
#define memset stbtt_memset

#define STB_TRUETYPE_IMPLEMENTATION
#include "../../third_party/stb_truetype.h"

typedef struct LoomisFont {
    stbtt_fontinfo info;
} LoomisFont;

LoomisFont* loomis_font_create(const unsigned char* data, int length) {
    if (!data || length <= 0) return 0;
    LoomisFont* font = (LoomisFont*)loomis_stbtt_malloc(sizeof(LoomisFont));
    if (!font) return 0;
    const int offset = stbtt_GetFontOffsetForIndex(data, 0);
    if (offset < 0 || !stbtt_InitFont(&font->info, data, offset)) {
        loomis_stbtt_free(font);
        return 0;
    }
    return font;
}

void loomis_font_destroy(LoomisFont* font) {
    if (font) loomis_stbtt_free(font);
}

int loomis_font_metrics(LoomisFont* font, float pixel_height, float* ascent, float* descent, float* line_gap) {
    if (!font) return 0;
    const float scale = stbtt_ScaleForPixelHeight(&font->info, pixel_height);
    int raw_ascent = 0;
    int raw_descent = 0;
    int raw_gap = 0;
    stbtt_GetFontVMetrics(&font->info, &raw_ascent, &raw_descent, &raw_gap);
    if (ascent) *ascent = (float)raw_ascent * scale;
    if (descent) *descent = (float)raw_descent * scale;
    if (line_gap) *line_gap = (float)raw_gap * scale;
    return 1;
}

int loomis_font_glyph_metrics(
    LoomisFont* font,
    float pixel_height,
    unsigned int codepoint,
    float* advance,
    int* x0,
    int* y0,
    int* x1,
    int* y1
) {
    if (!font) return 0;
    const float scale = stbtt_ScaleForPixelHeight(&font->info, pixel_height);
    const int glyph = stbtt_FindGlyphIndex(&font->info, (int)codepoint);
    int raw_advance = 0;
    int raw_lsb = 0;
    stbtt_GetGlyphHMetrics(&font->info, glyph, &raw_advance, &raw_lsb);
    if (advance) *advance = (float)raw_advance * scale;
    int box_x0 = 0;
    int box_y0 = 0;
    int box_x1 = 0;
    int box_y1 = 0;
    stbtt_GetGlyphBitmapBox(&font->info, glyph, scale, scale, &box_x0, &box_y0, &box_x1, &box_y1);
    if (x0) *x0 = box_x0;
    if (y0) *y0 = box_y0;
    if (x1) *x1 = box_x1;
    if (y1) *y1 = box_y1;
    return 1;
}

float loomis_font_kerning(LoomisFont* font, float pixel_height, unsigned int first, unsigned int second) {
    if (!font) return 0.0f;
    const int glyph_a = stbtt_FindGlyphIndex(&font->info, (int)first);
    const int glyph_b = stbtt_FindGlyphIndex(&font->info, (int)second);
    const float scale = stbtt_ScaleForPixelHeight(&font->info, pixel_height);
    return (float)stbtt_GetGlyphKernAdvance(&font->info, glyph_a, glyph_b) * scale;
}

int loomis_font_render_glyph(
    LoomisFont* font,
    float pixel_height,
    unsigned int codepoint,
    unsigned char* output,
    int stride
) {
    if (!font || !output) return 0;
    const float scale = stbtt_ScaleForPixelHeight(&font->info, pixel_height);
    const int glyph = stbtt_FindGlyphIndex(&font->info, (int)codepoint);
    int x0 = 0;
    int y0 = 0;
    int x1 = 0;
    int y1 = 0;
    stbtt_GetGlyphBitmapBox(&font->info, glyph, scale, scale, &x0, &y0, &x1, &y1);
    const int width = x1 - x0;
    const int height = y1 - y0;
    if (width <= 0 || height <= 0) return 1;
    stbtt_MakeGlyphBitmap(&font->info, output, width, height, stride, scale, scale, glyph);
    return 1;
}
