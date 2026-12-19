// Ironman Lite native plugin (RED4ext)
//
// Does only Windows-level work, so it doesn't depend on game internals beyond RED4ext's
// core scripting registration (which every framework relies on):
//   - Signs ledger entries (HMAC-SHA256) with a key that lives only in this DLL.
//   - Records how the previous game session ended: clean exit, crash, or a freeze followed
//     by the process being killed. The CET side uses this to forgive crashes but not rage-quits.
//
// Script functions (callable from CET as Game.<name>, or from redscript):
//   IronmanLite_Version() -> String
//   IronmanLite_Sign(data: String) -> String       hex HMAC-SHA256
//   IronmanLite_Heartbeat() -> Void                call every frame/tick from CET
//   IronmanLite_LastExit() -> String               "clean" | "crash" | "hang" | "unknown" | "first"
//   IronmanLite_LastBeat() -> String               Unix time of the previous session's last heartbeat, or ""

#include <RED4ext/RED4ext.hpp>
#include <RED4ext/Scripting/Utils.hpp>

#include <Windows.h>
#include <bcrypt.h>

#include <atomic>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <ctime>

#include "KeyMaterial.hpp" // generated at build time; see tools/gen_key.py

namespace
{
constexpr const char* kVersion = "1.1.0";
constexpr uint64_t kHangThresholdMs = 5000;

RED4ext::v1::PluginHandle g_handle = nullptr;
const RED4ext::v1::Sdk* g_sdk = nullptr;

std::filesystem::path g_sessionFile;
std::string g_lastExit = "first";
std::string g_prevLastBeat;           // previous session's last heartbeat (unix seconds), or empty
std::atomic<int64_t> g_lastBeatUnix{0}; // this session's last heartbeat (unix seconds)

std::atomic<uint64_t> g_lastBeat{0};
std::atomic<bool> g_beatSeen{false};
std::atomic<bool> g_hangMarked{false};
std::atomic<bool> g_crashMarked{false};
std::atomic<bool> g_stop{false};
std::thread g_watchdog;
std::mutex g_fileMutex;
PVOID g_veh = nullptr;

void LogInfo(const char* msg)
{
    if (g_sdk && g_sdk->logger)
        g_sdk->logger->Info(g_handle, msg);
}

// ---------------------------------------------------------------------------
// Session file: one small key=value file next to the DLL.
// ---------------------------------------------------------------------------

std::string ReadFileText(const std::filesystem::path& p)
{
    std::ifstream f(p, std::ios::binary);
    if (!f)
        return {};
    std::stringstream ss;
    ss << f.rdbuf();
    return ss.str();
}

bool HasLine(const std::string& text, const char* line)
{
    std::istringstream in(text);
    std::string l;
    while (std::getline(in, l))
    {
        if (!l.empty() && l.back() == '\r')
            l.pop_back();
        if (l == line)
            return true;
    }
    return false;
}

void WriteSession(const char* state)
{
    std::lock_guard lock(g_fileMutex);
    std::ofstream f(g_sessionFile, std::ios::binary | std::ios::trunc);
    f << "state=" << state << "\n";
    if (g_crashMarked)
        f << "crash=1\n";
    if (g_hangMarked)
        f << "hang=1\n";
    if (g_lastBeatUnix > 0)
        f << "beat=" << g_lastBeatUnix.load() << "\n";
    f.flush();
}

// Called from the exception handler: keep it minimal, no allocation-heavy work, no locks.
void AppendCrashMarker()
{
    FILE* f = _wfopen(g_sessionFile.c_str(), L"ab");
    if (f)
    {
        fputs("crash=1\n", f);
        fflush(f);
        fclose(f);
    }
}

std::string ReadValue(const std::string& text, const char* key)
{
    std::istringstream in(text);
    std::string l;
    const std::string prefix = std::string(key) + "=";
    while (std::getline(in, l))
    {
        if (!l.empty() && l.back() == '\r')
            l.pop_back();
        if (l.rfind(prefix, 0) == 0)
            return l.substr(prefix.size());
    }
    return {};
}

std::string ClassifyPrevious(const std::string& text)
{
    if (text.empty())
        return "first";
    if (HasLine(text, "state=clean"))
        return "clean";
    if (HasLine(text, "crash=1"))
        return "crash";
    if (HasLine(text, "hang=1"))
        return "hang";
    return "unknown";
}

// ---------------------------------------------------------------------------
// Crash detection: a vectored handler sees fatal exceptions before the process dies.
// ---------------------------------------------------------------------------

LONG CALLBACK OnException(PEXCEPTION_POINTERS info)
{
    if (!info || !info->ExceptionRecord)
        return EXCEPTION_CONTINUE_SEARCH;

    switch (info->ExceptionRecord->ExceptionCode)
    {
    case EXCEPTION_ACCESS_VIOLATION:
    case EXCEPTION_STACK_OVERFLOW:
    case EXCEPTION_ILLEGAL_INSTRUCTION:
    case EXCEPTION_PRIV_INSTRUCTION:
    case EXCEPTION_IN_PAGE_ERROR:
    case EXCEPTION_INT_DIVIDE_BY_ZERO:
    case EXCEPTION_ARRAY_BOUNDS_EXCEEDED:
        if (!g_crashMarked.exchange(true))
            AppendCrashMarker();
        break;
    default:
        break;
    }
    return EXCEPTION_CONTINUE_SEARCH;
}

// ---------------------------------------------------------------------------
// Freeze detection: if CET's heartbeat stops for 5 s, mark a hang. Cleared when it resumes,
// so only a freeze that ends with the process being killed is left on disk.
// ---------------------------------------------------------------------------

void WatchdogLoop()
{
    int64_t lastWrittenBeat = 0;
    while (!g_stop)
    {
        Sleep(1000);
        if (!g_beatSeen)
            continue;
        // Record when the game was last alive, at most every 2 seconds.
        const int64_t beat = g_lastBeatUnix.load();
        if (beat - lastWrittenBeat >= 2)
        {
            lastWrittenBeat = beat;
            WriteSession("running");
        }
        const uint64_t now = GetTickCount64();
        const uint64_t last = g_lastBeat.load();
        const bool stalled = now > last && (now - last) > kHangThresholdMs;
        if (stalled && !g_hangMarked)
        {
            g_hangMarked = true;
            WriteSession("running");
        }
        else if (!stalled && g_hangMarked)
        {
            g_hangMarked = false;
            WriteSession("running");
        }
    }
}

// ---------------------------------------------------------------------------
// HMAC-SHA256 via Windows CNG.
// ---------------------------------------------------------------------------

std::string HmacHex(const std::string& data)
{
    uint8_t key[sizeof(kKeyMasked)];
    for (size_t i = 0; i < sizeof(kKeyMasked); ++i)
        key[i] = kKeyMasked[i] ^ kKeyMask[i % sizeof(kKeyMask)];

    std::string out;
    BCRYPT_ALG_HANDLE alg = nullptr;
    BCRYPT_HASH_HANDLE hash = nullptr;
    uint8_t digest[32] = {};

    if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, nullptr, BCRYPT_ALG_HANDLE_HMAC_FLAG) == 0)
    {
        if (BCryptCreateHash(alg, &hash, nullptr, 0, key, static_cast<ULONG>(sizeof(key)), 0) == 0)
        {
            BCryptHashData(hash, reinterpret_cast<PUCHAR>(const_cast<char*>(data.data())),
                           static_cast<ULONG>(data.size()), 0);
            if (BCryptFinishHash(hash, digest, sizeof(digest), 0) == 0)
            {
                static const char* hex = "0123456789abcdef";
                out.reserve(64);
                for (uint8_t b : digest)
                {
                    out.push_back(hex[b >> 4]);
                    out.push_back(hex[b & 15]);
                }
            }
            BCryptDestroyHash(hash);
        }
        BCryptCloseAlgorithmProvider(alg, 0);
    }
    SecureZeroMemory(key, sizeof(key));
    return out;
}

// ---------------------------------------------------------------------------
// Script functions
// ---------------------------------------------------------------------------

void Fn_Version(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, RED4ext::CString* aOut, const RED4ext::rtti::IType*)
{
    aFrame->code++;
    if (aOut)
        *aOut = RED4ext::CString(kVersion);
}

void Fn_Sign(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, RED4ext::CString* aOut, const RED4ext::rtti::IType*)
{
    RED4ext::CString data;
    RED4ext::GetParameter(aFrame, &data);
    aFrame->code++;
    if (aOut)
        *aOut = RED4ext::CString(HmacHex(std::string(data.c_str(), data.Length())).c_str());
}

void Fn_Heartbeat(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, void*, const RED4ext::rtti::IType*)
{
    aFrame->code++;
    g_lastBeat = GetTickCount64();
    g_lastBeatUnix = static_cast<int64_t>(std::time(nullptr));
    g_beatSeen = true;
}

void Fn_LastExit(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, RED4ext::CString* aOut, const RED4ext::rtti::IType*)
{
    aFrame->code++;
    if (aOut)
        *aOut = RED4ext::CString(g_lastExit.c_str());
}

void Fn_LastBeat(RED4ext::IScriptable*, RED4ext::CStackFrame* aFrame, RED4ext::CString* aOut, const RED4ext::rtti::IType*)
{
    aFrame->code++;
    if (aOut)
        *aOut = RED4ext::CString(g_prevLastBeat.c_str());
}

void RegisterTypes()
{
}

void PostRegisterTypes()
{
    auto rtti = RED4ext::CRTTISystem::Get();
    RED4ext::CBaseFunction::Flags flags = {.isNative = true, .isStatic = true};

    auto add = [&](const char* fullName, const char* shortName, auto fn, const char* ret, const char* param) {
        auto func = RED4ext::CGlobalFunction::Create(fullName, shortName, fn);
        func->flags = flags;
        if (param)
            func->AddParam(param, "data");
        if (ret)
            func->SetReturnType(ret);
        rtti->RegisterFunction(func);
    };

    add("IronmanLite_Version", "IronmanLite_Version", &Fn_Version, "String", nullptr);
    add("IronmanLite_Sign;String", "IronmanLite_Sign", &Fn_Sign, "String", "String");
    add("IronmanLite_Heartbeat", "IronmanLite_Heartbeat", &Fn_Heartbeat, nullptr, nullptr);
    add("IronmanLite_LastExit", "IronmanLite_LastExit", &Fn_LastExit, "String", nullptr);
    add("IronmanLite_LastBeat", "IronmanLite_LastBeat", &Fn_LastBeat, "String", nullptr);
}

std::filesystem::path ModuleDir(HMODULE module)
{
    wchar_t buf[MAX_PATH * 2] = {};
    GetModuleFileNameW(module, buf, static_cast<DWORD>(std::size(buf)));
    return std::filesystem::path(buf).parent_path();
}
} // namespace

RED4EXT_C_EXPORT bool RED4EXT_CALL Main(RED4ext::v1::PluginHandle aHandle, RED4ext::v1::EMainReason aReason,
                                        const RED4ext::v1::Sdk* aSdk)
{
    switch (aReason)
    {
    case RED4ext::v1::EMainReason::Load:
    {
        g_handle = aHandle;
        g_sdk = aSdk;

        g_sessionFile = ModuleDir(aHandle) / "session.txt";
        {
            const std::string previous = ReadFileText(g_sessionFile);
            g_lastExit = ClassifyPrevious(previous);
            g_prevLastBeat = ReadValue(previous, "beat");
        }
        WriteSession("running");

        std::string msg = std::string("Ironman Lite native ") + kVersion + " loaded. Previous session: " + g_lastExit +
                          (kKeyIsDev ? " (DEV KEY)" : "");
        LogInfo(msg.c_str());

        g_veh = AddVectoredExceptionHandler(1, OnException);
        g_watchdog = std::thread(WatchdogLoop);

        auto rtti = RED4ext::CRTTISystem::Get();
        rtti->AddRegisterCallback(RegisterTypes);
        rtti->AddPostRegisterCallback(PostRegisterTypes);
        break;
    }
    case RED4ext::v1::EMainReason::Unload:
    {
        g_stop = true;
        if (g_watchdog.joinable())
            g_watchdog.join();
        if (g_veh)
            RemoveVectoredExceptionHandler(g_veh);
        g_hangMarked = false;
        g_crashMarked = false;
        WriteSession("clean");
        LogInfo("Ironman Lite native unloaded cleanly.");
        break;
    }
    }
    return true;
}

RED4EXT_C_EXPORT void RED4EXT_CALL Query(RED4ext::v1::PluginInfo* aInfo)
{
    aInfo->name = L"IronmanLite";
    aInfo->author = L"Ironman Lite";
    aInfo->version = RED4EXT_V1_SEMVER(1, 1, 0);
    // Doesn't depend on a specific game build, so it keeps loading after patches.
    aInfo->runtime = RED4EXT_V1_RUNTIME_VERSION_INDEPENDENT;
    aInfo->sdk = RED4EXT_V1_SDK_VERSION_CURRENT;
}

RED4EXT_C_EXPORT uint32_t RED4EXT_CALL Supports()
{
    return RED4EXT_API_VERSION_1;
}
