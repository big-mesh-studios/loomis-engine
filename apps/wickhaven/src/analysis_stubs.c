/* Standalone Wickhaven player stubs for the editor-only Luau analysis bridge.
 *
 * The player shares the editor runtime module, which references these symbols from the
 * code editor, but the standalone player never loads or uses Luau Analysis. Returning
 * zero/null makes the runtime report analysis as unavailable instead of linking the
 * multi-megabyte Analysis static library into the game player.
 */
#include <stddef.h>

int loomis_analysis_create(const char* definitions, int definitions_length) {
    (void)definitions;
    (void)definitions_length;
    return 0;
}

void loomis_analysis_destroy(int session) {
    (void)session;
}

int loomis_analysis_reset(int session) {
    (void)session;
    return 1;
}

int loomis_analysis_set_source(int session, const char* name, int name_length, const char* source, int source_length) {
    (void)session;
    (void)name;
    (void)name_length;
    (void)source;
    (void)source_length;
    return 1;
}

int loomis_analysis_remove_source(int session, const char* name, int name_length) {
    (void)session;
    (void)name;
    (void)name_length;
    return 1;
}

int loomis_analysis_set_specifier(
    int session,
    const char* specifier,
    int specifier_length,
    const char* module,
    int module_length
) {
    (void)session;
    (void)specifier;
    (void)specifier_length;
    (void)module;
    (void)module_length;
    return 1;
}

char* loomis_analysis_check(int session, const char* module, int module_length) {
    (void)session;
    (void)module;
    (void)module_length;
    return NULL;
}

char* loomis_analysis_complete(int session, const char* module, int module_length, int line, int column) {
    (void)session;
    (void)module;
    (void)module_length;
    (void)line;
    (void)column;
    return NULL;
}

void loomis_analysis_free(void* pointer) {
    (void)pointer;
}
