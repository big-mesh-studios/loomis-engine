// Editor-only Luau analysis bridge: completion and live diagnostics.
//
// This is deliberately separate from the VM/compiler bridge used by games. It links
// Luau.Analysis to provide parse/type diagnostics and type-aware autocomplete for the
// built-in code editor without loading the type checker on the game runtime path.

#include <Luau/Autocomplete.h>
#include <Luau/BuiltinDefinitions.h>
#include <Luau/Config.h>
#include <Luau/ConfigResolver.h>
#include <Luau/Error.h>
#include <Luau/FileResolver.h>
#include <Luau/Frontend.h>
#include <Luau/GlobalTypes.h>
#include <Luau/ToString.h>
#include <Luau/Type.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace
{

std::string escapeJson(const std::string& text)
{
    std::string out;
    out.reserve(text.size() + 8);
    static const char* hex = "0123456789abcdef";
    for (unsigned char c : text)
    {
        switch (c)
        {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\b': out += "\\b"; break;
        case '\f': out += "\\f"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (c < 0x20)
            {
                out += "\\u00";
                out += hex[c >> 4];
                out += hex[c & 0xf];
            }
            else
            {
                out += static_cast<char>(c);
            }
            break;
        }
    }
    return out;
}

std::string jsonString(const std::string& text)
{
    return "\"" + escapeJson(text) + "\"";
}

char* copyString(const std::string& text)
{
    char* out = static_cast<char*>(std::malloc(text.size() + 1));
    if (out)
        std::memcpy(out, text.data(), text.size() + 1);
    return out;
}

struct AnalysisFileResolver final : Luau::FileResolver
{
    std::unordered_map<std::string, std::string> sources;
    std::unordered_map<std::string, std::string> specifiers;

    std::optional<Luau::SourceCode> readSource(const Luau::ModuleName& name) override
    {
        auto it = sources.find(name);
        if (it == sources.end())
            return std::nullopt;
        return Luau::SourceCode{it->second, Luau::SourceCode::Module};
    }

    std::optional<Luau::ModuleInfo> resolveModule(
        const Luau::ModuleInfo*,
        Luau::AstExpr* node,
        const Luau::TypeCheckLimits&) override
    {
        auto* literal = node->as<Luau::AstExprConstantString>();
        if (!literal)
            return std::nullopt;
        std::string specifier(literal->value.data, literal->value.size);
        auto it = specifiers.find(specifier);
        if (it == specifiers.end())
            return std::nullopt;
        return Luau::ModuleInfo{it->second, false};
    }
};

struct AnalysisConfigResolver final : Luau::ConfigResolver
{
    Luau::Config config;

    const Luau::Config& getConfig(const Luau::ModuleName&, const Luau::TypeCheckLimits&) const override
    {
        return config;
    }
};

struct AnalysisSession
{
    AnalysisFileResolver resolver;
    AnalysisConfigResolver config;
    std::unique_ptr<Luau::Frontend> frontend;
    Luau::FrontendOptions options;
    std::string definitions;
    std::string lastError;

    AnalysisSession(const char* definitionSource, size_t definitionLength)
    {
        options.retainFullTypeGraphs = true;
        options.forAutocomplete = true;
        options.runLintChecks = false;
        options.moduleTimeLimitSec = 2.0;

        config.config.mode = Luau::Mode::Nonstrict;
        if (definitionLength > 0 && definitionSource)
            definitions.assign(definitionSource, definitionLength);

        frontend = std::make_unique<Luau::Frontend>(Luau::SolverMode::New, &resolver, &config, options);
        Luau::registerBuiltinGlobals(*frontend, frontend->globals, false);
        Luau::registerBuiltinGlobals(*frontend, frontend->globalsForAutocomplete, true);

        if (!definitions.empty())
        {
            auto loadInto = [&](Luau::GlobalTypes& globals, bool forAutocomplete) -> bool
            {
                Luau::LoadDefinitionFileResult loaded = frontend->loadDefinitionFile(
                    globals,
                    globals.globalScope,
                    definitions,
                    "@loomis",
                    false,
                    forAutocomplete);
                if (loaded.success)
                    return true;
                if (loaded.parseResult.errors.size() > 0)
                    lastError = loaded.parseResult.errors[0].what();
                else if (loaded.module && loaded.module->errors.size() > 0)
                    lastError = Luau::toString(loaded.module->errors[0]);
                else
                    lastError = "failed to load Loomis definitions";
                return false;
            };
            if (!loadInto(frontend->globals, false) || !loadInto(frontend->globalsForAutocomplete, true))
                return;
        }

        Luau::freeze(frontend->globals.globalTypes);
        Luau::freeze(frontend->globalsForAutocomplete.globalTypes);
    }

    void markAllDirty()
    {
        for (const auto& entry : resolver.sources)
            frontend->markDirty(entry.first);
    }
};

std::unordered_map<int, std::unique_ptr<AnalysisSession>> g_sessions;
int g_nextSessionId = 1;

AnalysisSession* findSession(int id)
{
    auto it = g_sessions.find(id);
    return it == g_sessions.end() ? nullptr : it->second.get();
}

bool positionInRange(const std::string& source, unsigned line, unsigned column)
{
    unsigned currentLine = 0;
    size_t lineStart = 0;
    for (;;)
    {
        size_t newline = source.find('\n', lineStart);
        bool last = newline == std::string::npos;
        size_t lineEnd = last ? source.size() : newline;
        if (currentLine == line)
        {
            if (lineEnd > lineStart && source[lineEnd - 1] == '\r')
                --lineEnd;
            return column <= lineEnd - lineStart;
        }
        if (last)
            return false;
        lineStart = newline + 1;
        ++currentLine;
    }
}

const char* kindName(const Luau::AutocompleteEntry& entry)
{
    if (entry.type && Luau::get<Luau::FunctionType>(Luau::follow(*entry.type)))
        return "function";
    switch (entry.kind)
    {
    case Luau::AutocompleteEntryKind::Property: return "property";
    case Luau::AutocompleteEntryKind::Binding: return "variable";
    case Luau::AutocompleteEntryKind::Keyword: return "keyword";
    case Luau::AutocompleteEntryKind::String: return "constant";
    case Luau::AutocompleteEntryKind::Type: return "type";
    case Luau::AutocompleteEntryKind::Module: return "module";
    case Luau::AutocompleteEntryKind::RequirePath: return "module";
    case Luau::AutocompleteEntryKind::GeneratedFunction: return "function";
    case Luau::AutocompleteEntryKind::HotComment: return "text";
    }
    return "variable";
}

const char* parenthesesName(Luau::ParenthesesRecommendation recommendation)
{
    switch (recommendation)
    {
    case Luau::ParenthesesRecommendation::None: return "none";
    case Luau::ParenthesesRecommendation::CursorAfter: return "cursorAfter";
    case Luau::ParenthesesRecommendation::CursorInside: return "cursorInside";
    }
    return "none";
}

const char* typeCorrectName(Luau::TypeCorrectKind kind)
{
    switch (kind)
    {
    case Luau::TypeCorrectKind::None: return "none";
    case Luau::TypeCorrectKind::Correct: return "correct";
    case Luau::TypeCorrectKind::CorrectFunctionResult: return "correctFunctionResult";
    }
    return "none";
}

std::string itemsJson(const Luau::AutocompleteResult& result)
{
    std::vector<std::pair<std::string, const Luau::AutocompleteEntry*>> entries;
    entries.reserve(result.entryMap.size());
    for (const auto& entry : result.entryMap)
        entries.emplace_back(entry.first, &entry.second);
    std::sort(entries.begin(), entries.end(), [](const auto& a, const auto& b) { return a.first < b.first; });

    std::string out = "{\"items\":[";
    bool first = true;
    for (const auto& [label, entry] : entries)
    {
        if (!first)
            out += ",";
        first = false;
        out += "{\"label\":";
        out += jsonString(label);
        out += ",\"kind\":";
        out += jsonString(kindName(*entry));
        if (entry->type)
        {
            out += ",\"detail\":";
            out += jsonString(Luau::toString(*entry->type));
        }
        if (entry->insertText)
        {
            out += ",\"insertText\":";
            out += jsonString(*entry->insertText);
        }
        out += ",\"deprecated\":";
        out += entry->deprecated ? "true" : "false";
        out += ",\"parentheses\":";
        out += jsonString(parenthesesName(entry->parens));
        out += ",\"typeCorrect\":";
        out += jsonString(typeCorrectName(entry->typeCorrect));
        out += ",\"replaceDotWithColon\":";
        out += entry->replaceDotWithColon ? "true" : "false";
        out += "}";
    }
    out += "]}";
    return out;
}

std::string errorJson(const std::string& message)
{
    return "{\"error\":" + jsonString(message) + "}";
}

std::string diagnosticsJson(const Luau::CheckResult& result, const std::string& moduleName)
{
    struct Diagnostic
    {
        unsigned line;
        unsigned column;
        unsigned endLine;
        unsigned endColumn;
        int code;
        std::string message;
    };
    std::vector<Diagnostic> diagnostics;
    for (const Luau::TypeError& error : result.errors)
    {
        if (!error.moduleName.empty() && error.moduleName != moduleName)
            continue;
        diagnostics.push_back(Diagnostic{
            error.location.begin.line,
            error.location.begin.column,
            error.location.end.line,
            error.location.end.column,
            error.code(),
            Luau::toString(error),
        });
    }
    std::stable_sort(diagnostics.begin(), diagnostics.end(), [](const Diagnostic& a, const Diagnostic& b)
    {
        if (a.line != b.line)
            return a.line < b.line;
        return a.column < b.column;
    });
    std::string out = "{\"diagnostics\":[";
    bool first = true;
    for (const Diagnostic& diagnostic : diagnostics)
    {
        if (!first)
            out += ",";
        first = false;
        out += "{\"line\":";
        out += std::to_string(diagnostic.line);
        out += ",\"column\":";
        out += std::to_string(diagnostic.column);
        out += ",\"endLine\":";
        out += std::to_string(diagnostic.endLine);
        out += ",\"endColumn\":";
        out += std::to_string(diagnostic.endColumn);
        out += ",\"code\":";
        out += std::to_string(diagnostic.code);
        out += ",\"message\":";
        out += jsonString(diagnostic.message);
        out += "}";
    }
    out += "]}";
    return out;
}

void recordError(AnalysisSession* session, const std::string& message)
{
    if (session)
        session->lastError = message;
}

} // namespace

extern "C" {

int loomis_analysis_create(const char* definitions, int definitionsLength)
{
    try
    {
        if (definitionsLength < 0)
            return 0;
        auto session = std::make_unique<AnalysisSession>(definitions, static_cast<size_t>(definitionsLength));
        if (!session->lastError.empty())
            return 0;
        int id = g_nextSessionId++;
        g_sessions[id] = std::move(session);
        return id;
    }
    catch (...)
    {
        return 0;
    }
}

void loomis_analysis_destroy(int id)
{
    g_sessions.erase(id);
}

int loomis_analysis_reset(int id)
{
    try
    {
        AnalysisSession* session = findSession(id);
        if (!session)
            return 1;
        session->frontend->clear();
        session->resolver.sources.clear();
        session->resolver.specifiers.clear();
        session->lastError.clear();
        return 0;
    }
    catch (const std::exception& error)
    {
        recordError(findSession(id), error.what());
        return 1;
    }
    catch (...)
    {
        recordError(findSession(id), "unknown error in loomis_analysis_reset");
        return 1;
    }
}

int loomis_analysis_set_source(int id, const char* name, int nameLength, const char* source, int length)
{
    try
    {
        AnalysisSession* session = findSession(id);
        if (!session || !name || nameLength <= 0 || (!source && length > 0) || length < 0)
            return 1;
        std::string moduleName(name, static_cast<size_t>(nameLength));
        if (length > 0)
            session->resolver.sources[moduleName].assign(source, static_cast<size_t>(length));
        else
            session->resolver.sources[moduleName].clear();
        session->frontend->markDirty(moduleName);
        return 0;
    }
    catch (const std::exception& error)
    {
        recordError(findSession(id), error.what());
        return 1;
    }
    catch (...)
    {
        recordError(findSession(id), "unknown error in loomis_analysis_set_source");
        return 1;
    }
}

int loomis_analysis_remove_source(int id, const char* name, int nameLength)
{
    try
    {
        AnalysisSession* session = findSession(id);
        if (!session || !name || nameLength <= 0)
            return 1;
        std::string moduleName(name, static_cast<size_t>(nameLength));
        session->frontend->markDirty(moduleName);
        session->resolver.sources.erase(moduleName);
        return 0;
    }
    catch (const std::exception& error)
    {
        recordError(findSession(id), error.what());
        return 1;
    }
    catch (...)
    {
        recordError(findSession(id), "unknown error in loomis_analysis_remove_source");
        return 1;
    }
}

int loomis_analysis_set_specifier(
    int id,
    const char* specifier,
    int specifierLength,
    const char* module,
    int moduleLength)
{
    try
    {
        AnalysisSession* session = findSession(id);
        if (!session || !specifier || specifierLength <= 0 || !module || moduleLength <= 0)
            return 1;
        session->resolver.specifiers[std::string(specifier, static_cast<size_t>(specifierLength))] =
            std::string(module, static_cast<size_t>(moduleLength));
        session->markAllDirty();
        return 0;
    }
    catch (const std::exception& error)
    {
        recordError(findSession(id), error.what());
        return 1;
    }
    catch (...)
    {
        recordError(findSession(id), "unknown error in loomis_analysis_set_specifier");
        return 1;
    }
}

char* loomis_analysis_check(int id, const char* module, int moduleLength)
{
    AnalysisSession* session = findSession(id);
    try
    {
        if (!session || !module || moduleLength <= 0)
            return copyString("{\"diagnostics\":[]}");
        std::string moduleName(module, static_cast<size_t>(moduleLength));
        auto sourceIt = session->resolver.sources.find(moduleName);
        if (sourceIt == session->resolver.sources.end())
            return copyString("{\"diagnostics\":[]}");
        Luau::CheckResult result = session->frontend->check(moduleName, session->options);
        return copyString(diagnosticsJson(result, moduleName));
    }
    catch (const std::exception& error)
    {
        recordError(session, error.what());
        return copyString(errorJson(error.what()));
    }
    catch (...)
    {
        recordError(session, "unknown error in loomis_analysis_check");
        return copyString(errorJson("unknown error in loomis_analysis_check"));
    }
}

char* loomis_analysis_complete(int id, const char* module, int moduleLength, int line, int column)
{
    AnalysisSession* session = findSession(id);
    try
    {
        if (!session || !module || moduleLength <= 0 || line < 0 || column < 0)
            return copyString("{\"items\":[]}");
        std::string moduleName(module, static_cast<size_t>(moduleLength));
        auto sourceIt = session->resolver.sources.find(moduleName);
        if (sourceIt == session->resolver.sources.end())
            return copyString("{\"items\":[]}");
        if (!positionInRange(sourceIt->second, static_cast<unsigned>(line), static_cast<unsigned>(column)))
            return copyString("{\"items\":[]}");

        session->frontend->check(moduleName, session->options);
        Luau::AutocompleteResult result = Luau::autocomplete(
            *session->frontend,
            moduleName,
            Luau::Position{static_cast<unsigned>(line), static_cast<unsigned>(column)},
            nullptr);
        return copyString(itemsJson(result));
    }
    catch (const std::exception& error)
    {
        recordError(session, error.what());
        return copyString(errorJson(error.what()));
    }
    catch (...)
    {
        recordError(session, "unknown error in loomis_analysis_complete");
        return copyString(errorJson("unknown error in loomis_analysis_complete"));
    }
}

void loomis_analysis_free(void* pointer)
{
    std::free(pointer);
}

} // extern "C"
