#include <stddef.h>
#include <stdint.h>
/* Stubs for the headless editor smoke. The headless build never calls GL, but the
 * renderer symbols are linked in. Android IME/log hooks are platform-provided. */
#ifdef __cplusplus
extern "C" {
#endif

__attribute__((weak)) void loomis_android_ime_show(void) {}
__attribute__((weak)) void loomis_android_ime_hide(void) {}
__attribute__((weak)) void loomis_log(const char* ptr, size_t len) { (void)ptr; (void)len; }

#define G1(name) __attribute__((used)) uint64_t name(uint64_t a, ...) { (void)a; return 0; }
G1(loomis_gl_active_texture_zero)
G1(loomis_gl_attach_shader)
G1(loomis_gl_bind_array_buffer)
G1(loomis_gl_bind_element_array_buffer)
G1(loomis_gl_bind_texture_2d)
G1(loomis_gl_bind_vertex_array)
G1(loomis_gl_clear)
G1(loomis_gl_clear_depth)
G1(loomis_gl_compile_shader)
G1(loomis_gl_create_buffer)
G1(loomis_gl_create_program)
G1(loomis_gl_create_shader)
G1(loomis_gl_create_texture)
G1(loomis_gl_create_vertex_array)
G1(loomis_gl_delete_buffer)
G1(loomis_gl_delete_vertex_array)
G1(loomis_gl_disable_blend)
G1(loomis_gl_disable_cull)
G1(loomis_gl_disable_depth)
G1(loomis_gl_draw_elements_triangles)
G1(loomis_gl_draw_triangles)
G1(loomis_gl_enable_attribute)
G1(loomis_gl_enable_blend)
G1(loomis_gl_enable_cull)
G1(loomis_gl_enable_depth)
G1(loomis_gl_get_integer)
G1(loomis_gl_get_string)
G1(loomis_gl_get_uniform)
G1(loomis_gl_link_program)
G1(loomis_gl_program_linked)
G1(loomis_gl_set_attribute)
G1(loomis_gl_set_scissor)
G1(loomis_gl_set_viewport)
G1(loomis_gl_clear_scissor)
G1(loomis_gl_shader_compiled)
G1(loomis_gl_shader_source)
G1(loomis_gl_texture_nearest_clamp)
G1(loomis_gl_delete_texture)
G1(loomis_gl_allocate_rgba_texture)
G1(loomis_gl_texture_linear_mipmap_clamp)
G1(loomis_gl_generate_mipmap)
G1(loomis_gl_create_framebuffer)
G1(loomis_gl_delete_framebuffer)
G1(loomis_gl_bind_framebuffer)
G1(loomis_gl_attach_color_texture)
G1(loomis_gl_enable_blend_premultiplied_source)
G1(loomis_gl_enable_blend_premultiplied)
G1(loomis_gl_depth_mask)
G1(loomis_gl_uniform_1f)
G1(loomis_gl_uniform_1i)
G1(loomis_gl_uniform_2f)
G1(loomis_gl_uniform_3f)
G1(loomis_gl_uniform_4f)
G1(loomis_gl_uniform_mat4)
G1(loomis_gl_upload_array_buffer)
G1(loomis_gl_upload_element_buffer)
G1(loomis_gl_upload_rgba_texture)
G1(loomis_gl_use_program)
G1(loomis_gl_viewport)
#define G1V(name, value) __attribute__((used)) uint64_t name(uint64_t a, ...) { (void)a; return value; }
G1V(loomis_audio_upload, 1)
G1(loomis_audio_play)
G1V(loomis_audio_play_channel, 1)
G1(loomis_audio_stop)
G1(loomis_audio_set_volume)

#ifdef __cplusplus
}
#endif
