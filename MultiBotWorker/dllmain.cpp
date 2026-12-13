#include <windows.h>
#include <tlhelp32.h>
#include <cwchar>

BOOL APIENTRY DllMain(HMODULE hModule, DWORD  ul_reason_for_call, LPVOID lpReserved)
{
    switch (ul_reason_for_call)
    {
    case DLL_PROCESS_ATTACH:
    case DLL_THREAD_ATTACH:
    case DLL_THREAD_DETACH:
    case DLL_PROCESS_DETACH:
        break;
    }
    return TRUE;
}

#include <memory>
#include <string>
#include <new>

struct ShadowLaunch {
    std::wstring exe, command, directory;
    HMODULE module;
};

static DWORD WINAPI LaunchShadow(LPVOID data)
{
    HMODULE module;
    DWORD result = ERROR_SUCCESS;
    {
        std::unique_ptr<ShadowLaunch> launch(static_cast<ShadowLaunch*>(data));
        module = launch->module;
        STARTUPINFOW startup{};
        startup.cb = sizeof(startup);
        PROCESS_INFORMATION process{};
        if (CreateProcessW(launch->exe.c_str(), launch->command.data(), nullptr, nullptr,
                           FALSE, CREATE_NO_WINDOW, nullptr, launch->directory.c_str(), &startup, &process)) {
            CloseHandle(process.hThread);
            CloseHandle(process.hProcess);
        } else {
            result = GetLastError();
        }
    }
    FreeLibraryAndExitThread(module, result);
}

extern "C" __declspec(dllexport) long long __stdcall MBP_StartShadowMasterW(
    const wchar_t* exe, const wchar_t* config, const wchar_t* directory)
{
    try {
        auto launch = std::make_unique<ShadowLaunch>();
        launch->exe = exe;
        launch->command = L"\"" + launch->exe + L"\" \"" + config + L"\"";
        launch->directory = directory;
        HMODULE module;
        if (!GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS,
                                reinterpret_cast<LPCWSTR>(&LaunchShadow), &module)) return 0;
        launch->module = module;
        auto data = launch.release();
        HANDLE thread = CreateThread(nullptr, 0, LaunchShadow, data, 0, nullptr);
        if (!thread) {
            delete data;
            FreeLibrary(module);
        }
        return reinterpret_cast<long long>(thread);
    } catch (...) {
        return 0;
    }
}

extern "C" __declspec(dllexport) int __stdcall MBP_ShadowLaunchStatus(long long token, bool release)
{
    HANDLE thread = reinterpret_cast<HANDLE>(token);
    if (!release && WaitForSingleObject(thread, 0) == WAIT_TIMEOUT) return -1;
    DWORD code = 0;
    if (!release && !GetExitCodeThread(thread, &code)) code = GetLastError();
    CloseHandle(thread);
    return static_cast<int>(code);
}

// Stop only processes whose full image path matches the supplied executable.
// This prevents one EA instance from killing an unrelated Python process that
// happens to share the ShadowMaster.exe name.
extern "C" __declspec(dllexport) int __stdcall MBP_StopProcessByImagePathW(const wchar_t* exactImagePath)
{
    if (!exactImagePath || !*exactImagePath) return 0;
    HANDLE snapshot = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snapshot == INVALID_HANDLE_VALUE) return 0;
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    int stopped = 0;
    if (Process32FirstW(snapshot, &entry)) {
        do {
            HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE,
                                         FALSE, entry.th32ProcessID);
            if (!process) continue;
            wchar_t imagePath[32768]{};
            DWORD pathLength = static_cast<DWORD>(sizeof(imagePath) / sizeof(imagePath[0]));
            if (QueryFullProcessImageNameW(process, 0, imagePath, &pathLength) &&
                CompareStringOrdinal(imagePath, static_cast<int>(pathLength), exactImagePath, -1, TRUE) == CSTR_EQUAL) {
                if (TerminateProcess(process, 0)) ++stopped;
            }
            CloseHandle(process);
        } while (Process32NextW(snapshot, &entry));
    }
    CloseHandle(snapshot);
    return stopped;
}
