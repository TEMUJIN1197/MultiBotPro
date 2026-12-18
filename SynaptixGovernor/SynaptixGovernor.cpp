#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX

#include <windows.h>
#include <tlhelp32.h>
#include <psapi.h>

#include <algorithm>
#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace
{
constexpr uint32_t SRG_MAGIC_VERSION = 0x53524702u;
constexpr uint32_t SRG_MACHINE_MAGIC = 0x53524D02u;
constexpr int SRG_MAX_CHART_SLOTS = 32;

enum SrgPressureState : uint32_t
{
    SRG_PRESSURE_GREEN  = 0,
    SRG_PRESSURE_YELLOW = 1,
    SRG_PRESSURE_ORANGE = 2,
    SRG_PRESSURE_RED    = 3
};

struct alignas(64) SynaptixControlPlane
{
    uint32_t version;
    uint32_t pressureState;
    uint32_t cpuPct;
    uint32_t ramPct;
    uint32_t mt5WorkingSetMB;
    uint32_t ioQueueDepth;
    uint64_t uiPriorityUntilMs;
    uint64_t safetyPriorityUntilMs;
    uint32_t shadowMasterThrottlePct;
    uint32_t activeFrameBudgetUs;
    uint32_t manualMode; // 0=AUTO, 1=ECO, 2=TURBO
    uint32_t cpuThreshY;
    uint32_t cpuThreshO;
    uint32_t cpuThreshR;
    uint32_t ramThreshY;
    uint32_t ramThreshO;
    uint32_t ramThreshR;
    uint32_t crossTerminalSync;
    struct ChartSlot
    {
        int64_t  chartId;
        uint32_t lastTickUs;
        uint32_t lastTimerUs;
        uint32_t openTradeCount;
        uint32_t pendingTasks;
        uint64_t heartbeatMs;
        uint32_t slowStreak;
        uint32_t degraded;
    } charts[SRG_MAX_CHART_SLOTS];
};

struct alignas(64) SynaptixMachinePlane
{
    uint32_t version;
    uint32_t crossSyncEnabled;
    uint64_t slaveExecPriorityUntilMs;
    uint64_t masterSafetyPriorityUntilMs;
    uint32_t worstCpuPct;
    uint32_t worstRamPct;
};

struct AppendTask
{
    std::wstring path;
    std::string  line;
};

#ifndef JOB_OBJECT_CPU_RATE_CONTROL_ENABLE
#define JOB_OBJECT_CPU_RATE_CONTROL_ENABLE   0x1
#endif
#ifndef JOB_OBJECT_CPU_RATE_CONTROL_HARD_CAP
#define JOB_OBJECT_CPU_RATE_CONTROL_HARD_CAP 0x4
#endif

constexpr JOBOBJECTINFOCLASS SRG_JobObjectCpuRateControlInfo =
    static_cast<JOBOBJECTINFOCLASS>(15);

struct SrgJobCpuRateControlInfo
{
    DWORD ControlFlags;
    DWORD CpuRate;
};

std::mutex              g_ctrlMutex;
int                     g_refCount = 0;
HANDLE                  g_mapHandle = nullptr;
SynaptixControlPlane*   g_plane = nullptr;
HANDLE                  g_machineMapHandle = nullptr;
SynaptixMachinePlane*   g_machinePlane = nullptr;
HANDLE                  g_jobHandle = nullptr;
std::wstring            g_instanceTag;
std::wstring            g_stateJsonPath;
std::atomic<bool>       g_stopWorker{false};
std::condition_variable g_workerCv;
std::thread             g_workerThread;

std::mutex                          g_ioMutex;
std::map<std::wstring, std::pair<std::wstring, std::string>> g_coalescedWrites;
std::deque<AppendTask>              g_appendQueue;

FILETIME g_prevIdleTime{};
FILETIME g_prevKernelTime{};
FILETIME g_prevUserTime{};
bool     g_hasPrevCpuSample = false;

int      g_calmStreak = 0;
uint32_t g_lastWrittenJsonPressure = 0xFFFFFFFFu;
uint32_t g_lastWrittenJsonThrottle = 0xFFFFFFFFu;
uint64_t g_lastJsonWriteMs = 0;
uint32_t g_lastAppliedJobRate = 0;
uint64_t g_lastProcessGovernMs = 0;

uint64_t NowMs()
{
    return GetTickCount64();
}

uint64_t FileTimeToUInt64(const FILETIME& ft)
{
    ULARGE_INTEGER u;
    u.LowPart  = ft.dwLowDateTime;
    u.HighPart = ft.dwHighDateTime;
    return u.QuadPart;
}

std::string WideToUtf8(const wchar_t* wstr)
{
    if (!wstr || !wstr[0]) return std::string();
    int len = WideCharToMultiByte(CP_UTF8, 0, wstr, -1, nullptr, 0, nullptr, nullptr);
    if (len <= 1) return std::string();
    std::string out(static_cast<size_t>(len - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, wstr, -1, &out[0], len, nullptr, nullptr);
    return out;
}

std::wstring SanitizeName(const wchar_t* raw)
{
    if (!raw || !raw[0]) return L"DEFAULT";
    std::wstring out;
    for (const wchar_t* p = raw; *p; ++p)
    {
        wchar_t c = *p;
        if ((c >= L'A' && c <= L'Z') || (c >= L'a' && c <= L'z') ||
            (c >= L'0' && c <= L'9') || c == L'_' || c == L'-')
        {
            out.push_back(c);
        }
        else
        {
            out.push_back(L'_');
        }
    }
    if (out.empty()) out = L"DEFAULT";
    if (out.size() > 48) out.resize(48);
    return out;
}

uint32_t SampleSystemCpuPct()
{
    FILETIME idleTime{}, kernelTime{}, userTime{};
    if (!GetSystemTimes(&idleTime, &kernelTime, &userTime))
        return 0;

    uint64_t idle   = FileTimeToUInt64(idleTime);
    uint64_t kernel = FileTimeToUInt64(kernelTime);
    uint64_t user   = FileTimeToUInt64(userTime);

    uint32_t pct = 0;
    if (g_hasPrevCpuSample)
    {
        uint64_t dIdle   = idle   - FileTimeToUInt64(g_prevIdleTime);
        uint64_t dKernel = kernel - FileTimeToUInt64(g_prevKernelTime);
        uint64_t dUser   = user   - FileTimeToUInt64(g_prevUserTime);
        uint64_t total   = dKernel + dUser;
        if (total > 0 && total >= dIdle)
        {
            uint64_t busy = total - dIdle;
            pct = static_cast<uint32_t>((busy * 100ULL) / total);
            if (pct > 100u) pct = 100u;
        }
    }

    g_prevIdleTime   = idleTime;
    g_prevKernelTime = kernelTime;
    g_prevUserTime   = userTime;
    g_hasPrevCpuSample = true;
    return pct;
}

uint32_t SampleSystemRamPct()
{
    MEMORYSTATUSEX ms{};
    ms.dwLength = sizeof(ms);
    if (!GlobalMemoryStatusEx(&ms))
        return 0;
    return static_cast<uint32_t>(std::min<DWORD>(100, ms.dwMemoryLoad));
}

uint32_t SampleProcessWorkingSetMB()
{
    PROCESS_MEMORY_COUNTERS pmc{};
    pmc.cb = sizeof(pmc);
    if (!GetProcessMemoryInfo(GetCurrentProcess(), &pmc, sizeof(pmc)))
        return 0;
    return static_cast<uint32_t>(pmc.WorkingSetSize / (1024ULL * 1024ULL));
}

bool AtomicWriteFileUtf8(const std::wstring& path, const std::string& content)
{
    if (path.empty()) return false;
    std::wstring tmpPath = path + L".srg.tmp";

    HANDLE h = CreateFileW(
        tmpPath.c_str(),
        GENERIC_WRITE,
        FILE_SHARE_READ,
        nullptr,
        CREATE_ALWAYS,
        FILE_ATTRIBUTE_NORMAL,
        nullptr);

    if (h == INVALID_HANDLE_VALUE)
        return false;

    DWORD written = 0;
    const DWORD totalBytes = static_cast<DWORD>(content.size());
    BOOL ok = TRUE;
    if (totalBytes > 0)
        ok = WriteFile(h, content.data(), totalBytes, &written, nullptr);
    CloseHandle(h);

    if (!ok || written != totalBytes)
    {
        DeleteFileW(tmpPath.c_str());
        return false;
    }

    if (!MoveFileExW(tmpPath.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
    {
        DeleteFileW(tmpPath.c_str());
        return false;
    }
    return true;
}

void FlushAsyncIoQueues()
{
    std::map<std::wstring, std::pair<std::wstring, std::string>> localWrites;
    std::deque<AppendTask> localAppends;
    {
        std::lock_guard<std::mutex> lock(g_ioMutex);
        localWrites.swap(g_coalescedWrites);
        localAppends.swap(g_appendQueue);
    }

    for (const auto& kv : localWrites)
    {
        AtomicWriteFileUtf8(kv.second.first, kv.second.second);
    }

    if (!localAppends.empty())
    {
        std::map<std::wstring, std::string> batchedAppends;
        for (const auto& item : localAppends)
        {
            std::string& buf = batchedAppends[item.path];
            buf += item.line;
            if (buf.empty() || buf.back() != '\n')
                buf.push_back('\n');
        }
        for (const auto& kv : batchedAppends)
        {
            HANDLE h = CreateFileW(
                kv.first.c_str(),
                FILE_APPEND_DATA,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                nullptr,
                OPEN_ALWAYS,
                FILE_ATTRIBUTE_NORMAL,
                nullptr);
            if (h != INVALID_HANDLE_VALUE)
            {
                DWORD written = 0;
                WriteFile(h, kv.second.data(), static_cast<DWORD>(kv.second.size()), &written, nullptr);
                CloseHandle(h);
            }
        }
    }
}

void PublishGovernorStateJsonIfChanged(bool force)
{
    if (!g_plane || g_stateJsonPath.empty())
        return;

    uint32_t pressure = g_plane->pressureState;
    uint32_t throttle = g_plane->shadowMasterThrottlePct;
    uint64_t now = NowMs();

    if (!force &&
        pressure == g_lastWrittenJsonPressure &&
        throttle == g_lastWrittenJsonThrottle &&
        (now - g_lastJsonWriteMs) < 5000ULL)
    {
        return;
    }

    g_lastWrittenJsonPressure = pressure;
    g_lastWrittenJsonThrottle = throttle;
    g_lastJsonWriteMs = now;

    char buf[512];
    std::snprintf(
        buf,
        sizeof(buf),
        "{\r\n"
        "  \"version\": 2,\r\n"
        "  \"pressure_state\": %u,\r\n"
        "  \"cpu_pct\": %u,\r\n"
        "  \"ram_pct\": %u,\r\n"
        "  \"mt5_ram_mb\": %u,\r\n"
        "  \"shadow_throttle_pct\": %u,\r\n"
        "  \"frame_budget_us\": %u,\r\n"
        "  \"manual_mode\": %u,\r\n"
        "  \"updated_ms\": %llu\r\n"
        "}\r\n",
        pressure,
        g_plane->cpuPct,
        g_plane->ramPct,
        g_plane->mt5WorkingSetMB,
        throttle,
        g_plane->activeFrameBudgetUs,
        g_plane->manualMode,
        static_cast<unsigned long long>(now));

    AtomicWriteFileUtf8(g_stateJsonPath, std::string(buf));
}

int GovernProcessByNameInternal(const wchar_t* exeName, int cpuRatePct, int memoryLimitMB)
{
    if (!exeName || !exeName[0])
        return 0;

    int clampedPct = std::max(5, std::min(100, cpuRatePct));
    DWORD targetCpuRate = static_cast<DWORD>(clampedPct * 100);

    if (!g_jobHandle)
    {
        std::wstring jobName = L"Local\\SynaptixGovJob_" + (g_instanceTag.empty() ? L"DEFAULT" : g_instanceTag);
        g_jobHandle = CreateJobObjectW(nullptr, jobName.c_str());
    }

    if (g_jobHandle && targetCpuRate != g_lastAppliedJobRate)
    {
        SrgJobCpuRateControlInfo cpuInfo{};
        cpuInfo.ControlFlags = JOB_OBJECT_CPU_RATE_CONTROL_ENABLE | JOB_OBJECT_CPU_RATE_CONTROL_HARD_CAP;
        cpuInfo.CpuRate = targetCpuRate;
        if (SetInformationJobObject(g_jobHandle, SRG_JobObjectCpuRateControlInfo, &cpuInfo, sizeof(cpuInfo)))
        {
            g_lastAppliedJobRate = targetCpuRate;
        }
    }

    if (g_jobHandle && memoryLimitMB > 0)
    {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION limitInfo{};
        limitInfo.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY;
        limitInfo.ProcessMemoryLimit = static_cast<SIZE_T>(memoryLimitMB) * 1024ULL * 1024ULL;
        SetInformationJobObject(g_jobHandle, JobObjectExtendedLimitInformation, &limitInfo, sizeof(limitInfo));
    }

    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE)
        return 0;

    int managed = 0;
    PROCESSENTRY32W pe{};
    pe.dwSize = sizeof(pe);
    if (Process32FirstW(snap, &pe))
    {
        do
        {
            if (_wcsicmp(pe.szExeFile, exeName) == 0)
            {
                HANDLE hProc = OpenProcess(
                    PROCESS_SET_QUOTA | PROCESS_SET_INFORMATION | PROCESS_QUERY_LIMITED_INFORMATION,
                    FALSE,
                    pe.th32ProcessID);
                if (hProc)
                {
                    if (g_jobHandle)
                    {
                        BOOL inJob = FALSE;
                        if (!IsProcessInJob(hProc, g_jobHandle, &inJob) || !inJob)
                        {
                            AssignProcessToJobObject(g_jobHandle, hProc);
                        }
                    }

                    DWORD prioClass = (clampedPct <= 15) ? IDLE_PRIORITY_CLASS : BELOW_NORMAL_PRIORITY_CLASS;
                    SetPriorityClass(hProc, prioClass);
                    CloseHandle(hProc);
                    managed++;
                }
            }
        } while (Process32NextW(snap, &pe));
    }

    CloseHandle(snap);
    return managed;
}

bool IsSlaveExecLeaseActiveInternal(uint64_t now)
{
    if (!g_plane || g_plane->crossTerminalSync == 0u || !g_machinePlane)
        return false;
    if (g_machinePlane->crossSyncEnabled == 0u)
        return false;
    return (g_machinePlane->slaveExecPriorityUntilMs > now);
}

void UpdateTelemetrySample()
{
    if (!g_plane)
        return;

    uint64_t now = NowMs();
    uint32_t cpu = SampleSystemCpuPct();
    uint32_t ram = SampleSystemRamPct();
    uint32_t mt5Mb = SampleProcessWorkingSetMB();

    uint32_t qDepth = 0;
    {
        std::lock_guard<std::mutex> lock(g_ioMutex);
        qDepth = static_cast<uint32_t>(g_coalescedWrites.size() + g_appendQueue.size());
    }

    // Isolate single slow charts so one lagging chart does not degrade every healthy worker
    uint32_t healthyMaxHandlerUs = 0;
    uint32_t allMaxHandlerUs = 0;
    int degradedActiveCount = 0;
    for (int i = 0; i < SRG_MAX_CHART_SLOTS; ++i)
    {
        const auto& slot = g_plane->charts[i];
        if (slot.chartId != 0 && now >= slot.heartbeatMs && (now - slot.heartbeatMs) <= 5000ULL)
        {
            uint32_t hUs = std::max(slot.lastTickUs, slot.lastTimerUs);
            allMaxHandlerUs = std::max(allMaxHandlerUs, hUs);
            if (slot.degraded != 0u)
                degradedActiveCount++;
            else
                healthyMaxHandlerUs = std::max(healthyMaxHandlerUs, hUs);
        }
    }
    uint32_t maxHandlerUs = (degradedActiveCount >= 2) ? allMaxHandlerUs : healthyMaxHandlerUs;

    bool uiLeaseActive        = (g_plane->uiPriorityUntilMs > now);
    bool safetyLeaseActive    = (g_plane->safetyPriorityUntilMs > now);
    bool slaveExecLeaseActive = IsSlaveExecLeaseActiveInternal(now);

    uint32_t cpuY = (g_plane->cpuThreshY > 0u) ? g_plane->cpuThreshY : 65u;
    uint32_t cpuO = (g_plane->cpuThreshO > 0u) ? g_plane->cpuThreshO : 82u;
    uint32_t cpuR = (g_plane->cpuThreshR > 0u) ? g_plane->cpuThreshR : 94u;
    uint32_t ramY = (g_plane->ramThreshY > 0u) ? g_plane->ramThreshY : 78u;
    uint32_t ramO = (g_plane->ramThreshO > 0u) ? g_plane->ramThreshO : 88u;
    uint32_t ramR = (g_plane->ramThreshR > 0u) ? g_plane->ramThreshR : 95u;

    uint32_t rawState = SRG_PRESSURE_GREEN;
    if (uiLeaseActive || safetyLeaseActive || cpu >= cpuR || ram >= ramR || maxHandlerUs >= 150000u)
        rawState = SRG_PRESSURE_RED;
    else if (slaveExecLeaseActive || cpu >= cpuO || ram >= ramO || maxHandlerUs >= 60000u || qDepth >= 60u)
        rawState = SRG_PRESSURE_ORANGE;
    else if (cpu >= cpuY || ram >= ramY || maxHandlerUs >= 20000u || qDepth >= 20u)
        rawState = SRG_PRESSURE_YELLOW;

    uint32_t manualMode = g_plane->manualMode;
    if (manualMode == 1u) // ECO
        rawState = std::max(rawState, static_cast<uint32_t>(SRG_PRESSURE_ORANGE));
    else if (manualMode == 2u && !uiLeaseActive && !safetyLeaseActive && !slaveExecLeaseActive) // TURBO
        rawState = std::min(rawState, static_cast<uint32_t>(SRG_PRESSURE_YELLOW));

    uint32_t curState = g_plane->pressureState;
    uint32_t nextState = curState;
    if (rawState >= curState)
    {
        nextState = rawState;
        g_calmStreak = 0;
    }
    else
    {
        g_calmStreak++;
        if (g_calmStreak >= 3)
        {
            nextState = (curState > 0u) ? (curState - 1u) : 0u;
            g_calmStreak = 0;
        }
    }

    uint32_t budgetUs = 12000u;
    uint32_t shadowPct = 60u;
    switch (nextState)
    {
    case SRG_PRESSURE_GREEN:
        budgetUs = (manualMode == 2u) ? 16000u : 12000u;
        shadowPct = (manualMode == 2u) ? 90u : 60u;
        break;
    case SRG_PRESSURE_YELLOW:
        budgetUs = 6000u;
        shadowPct = 30u;
        break;
    case SRG_PRESSURE_ORANGE:
        budgetUs = 3000u;
        shadowPct = 10u;
        break;
    case SRG_PRESSURE_RED:
    default:
        budgetUs = 2000u;
        shadowPct = 0u;
        break;
    }

    if (slaveExecLeaseActive)
    {
        budgetUs = std::min(budgetUs, 2000u);
        shadowPct = 0u;
    }

    g_plane->cpuPct = cpu;
    g_plane->ramPct = ram;
    g_plane->mt5WorkingSetMB = mt5Mb;
    g_plane->ioQueueDepth = qDepth;
    g_plane->pressureState = nextState;
    g_plane->activeFrameBudgetUs = budgetUs;
    g_plane->shadowMasterThrottlePct = shadowPct;

    if (g_machinePlane)
    {
        g_machinePlane->worstCpuPct = cpu;
        g_machinePlane->worstRamPct = ram;
    }

    if (g_stopWorker.load())
        return;

    PublishGovernorStateJsonIfChanged(false);

    if (g_stopWorker.load())
        return;

    if (now - g_lastProcessGovernMs >= 2000ULL)
    {
        g_lastProcessGovernMs = now;
        int cap = (shadowPct == 0u) ? 5 : static_cast<int>(shadowPct);
        GovernProcessByNameInternal(L"ShadowMaster.exe", cap, 1024);
    }
}

void GovernorWorkerLoop()
{
    while (!g_stopWorker.load())
    {
        UpdateTelemetrySample();
        FlushAsyncIoQueues();

        std::unique_lock<std::mutex> lock(g_ctrlMutex);
        g_workerCv.wait_for(lock, std::chrono::milliseconds(200), []() {
            return g_stopWorker.load();
        });
    }
}

} // namespace

extern "C" {

__declspec(dllexport) int __stdcall SRG_InitW(const wchar_t* instanceTag, const wchar_t* stateJsonPath)
{
    std::lock_guard<std::mutex> lock(g_ctrlMutex);

    std::wstring cleanTag = SanitizeName(instanceTag);
    if (stateJsonPath && stateJsonPath[0])
        g_stateJsonPath = stateJsonPath;

    if (g_refCount > 0 && g_plane)
    {
        g_refCount++;
        return 1;
    }

    g_instanceTag = cleanTag;
    std::wstring mapName = L"Local\\SynaptixGovernor_" + cleanTag;
    g_mapHandle = CreateFileMappingW(
        INVALID_HANDLE_VALUE,
        nullptr,
        PAGE_READWRITE,
        0,
        sizeof(SynaptixControlPlane),
        mapName.c_str());

    if (!g_mapHandle)
        return 0;

    bool alreadyExists = (GetLastError() == ERROR_ALREADY_EXISTS);
    g_plane = static_cast<SynaptixControlPlane*>(
        MapViewOfFile(g_mapHandle, FILE_MAP_ALL_ACCESS, 0, 0, sizeof(SynaptixControlPlane)));

    if (!g_plane)
    {
        CloseHandle(g_mapHandle);
        g_mapHandle = nullptr;
        return 0;
    }

    if (!alreadyExists || g_plane->version != SRG_MAGIC_VERSION)
    {
        std::memset(g_plane, 0, sizeof(SynaptixControlPlane));
        g_plane->version = SRG_MAGIC_VERSION;
        g_plane->pressureState = SRG_PRESSURE_GREEN;
        g_plane->shadowMasterThrottlePct = 60u;
        g_plane->activeFrameBudgetUs = 12000u;
        g_plane->cpuThreshY = 65u;
        g_plane->cpuThreshO = 82u;
        g_plane->cpuThreshR = 94u;
        g_plane->ramThreshY = 78u;
        g_plane->ramThreshO = 88u;
        g_plane->ramThreshR = 95u;
        g_plane->crossTerminalSync = 1u;
    }

    g_machineMapHandle = CreateFileMappingW(
        INVALID_HANDLE_VALUE,
        nullptr,
        PAGE_READWRITE,
        0,
        sizeof(SynaptixMachinePlane),
        L"Local\\SynaptixGovernor_Machine");
    if (g_machineMapHandle)
    {
        bool machExists = (GetLastError() == ERROR_ALREADY_EXISTS);
        g_machinePlane = static_cast<SynaptixMachinePlane*>(
            MapViewOfFile(g_machineMapHandle, FILE_MAP_ALL_ACCESS, 0, 0, sizeof(SynaptixMachinePlane)));
        if (g_machinePlane && (!machExists || g_machinePlane->version != SRG_MACHINE_MAGIC))
        {
            std::memset(g_machinePlane, 0, sizeof(SynaptixMachinePlane));
            g_machinePlane->version = SRG_MACHINE_MAGIC;
            g_machinePlane->crossSyncEnabled = 1u;
        }
    }

    g_hasPrevCpuSample = false;
    SampleSystemCpuPct();
    PublishGovernorStateJsonIfChanged(true);

    g_stopWorker.store(false);
    g_workerThread = std::thread(GovernorWorkerLoop);
    g_refCount = 1;
    return 1;
}

__declspec(dllexport) void __stdcall SRG_Shutdown()
{
    std::thread localThread;
    {
        std::lock_guard<std::mutex> lock(g_ctrlMutex);
        if (g_refCount <= 0)
            return;
        g_refCount--;
        if (g_refCount > 0)
            return;

        g_stopWorker.store(true);
        g_workerCv.notify_all();
        if (g_workerThread.joinable())
            localThread = std::move(g_workerThread);
    }

    if (localThread.joinable())
        localThread.join();

    FlushAsyncIoQueues();

    std::lock_guard<std::mutex> lock(g_ctrlMutex);
    if (g_jobHandle)
    {
        CloseHandle(g_jobHandle);
        g_jobHandle = nullptr;
        g_lastAppliedJobRate = 0;
    }
    if (g_machinePlane)
    {
        UnmapViewOfFile(g_machinePlane);
        g_machinePlane = nullptr;
    }
    if (g_machineMapHandle)
    {
        CloseHandle(g_machineMapHandle);
        g_machineMapHandle = nullptr;
    }
    if (g_plane)
    {
        UnmapViewOfFile(g_plane);
        g_plane = nullptr;
    }
    if (g_mapHandle)
    {
        CloseHandle(g_mapHandle);
        g_mapHandle = nullptr;
    }
}

__declspec(dllexport) int __stdcall SRG_ConfigureThresholds(int cpuY, int cpuO, int cpuR, int ramY, int ramO, int ramR)
{
    if (!g_plane) return 0;
    uint32_t cY = static_cast<uint32_t>(std::max(30, std::min(99, cpuY)));
    uint32_t cO = static_cast<uint32_t>(std::max<int>(cY, std::min(99, cpuO)));
    uint32_t cR = static_cast<uint32_t>(std::max<int>(cO, std::min(99, cpuR)));

    uint32_t rY = static_cast<uint32_t>(std::max(30, std::min(99, ramY)));
    uint32_t rO = static_cast<uint32_t>(std::max<int>(rY, std::min(99, ramO)));
    uint32_t rR = static_cast<uint32_t>(std::max<int>(rO, std::min(99, ramR)));

    g_plane->cpuThreshY = cY;
    g_plane->cpuThreshO = cO;
    g_plane->cpuThreshR = cR;
    g_plane->ramThreshY = rY;
    g_plane->ramThreshO = rO;
    g_plane->ramThreshR = rR;
    return 1;
}

__declspec(dllexport) int __stdcall SRG_SetCrossTerminalSync(int enabled)
{
    if (!g_plane) return 0;
    uint32_t flag = (enabled != 0) ? 1u : 0u;
    g_plane->crossTerminalSync = flag;
    if (g_machinePlane)
        g_machinePlane->crossSyncEnabled = flag;
    return 1;
}

__declspec(dllexport) int __stdcall SRG_RaiseSlaveExecLease(int durationMs)
{
    if (!g_plane || !g_machinePlane) return 0;
    int clamped = std::max(50, std::min(10000, durationMs));
    uint64_t deadline = NowMs() + static_cast<uint64_t>(clamped);
    if (deadline > g_machinePlane->slaveExecPriorityUntilMs)
        g_machinePlane->slaveExecPriorityUntilMs = deadline;
    return 1;
}

__declspec(dllexport) int __stdcall SRG_RaisePriorityLease(int leaseKind, int durationMs)
{
    if (!g_plane) return 0;
    int clamped = std::max(50, std::min(15000, durationMs));
    uint64_t deadline = NowMs() + static_cast<uint64_t>(clamped);
    if (leaseKind == 0)
    {
        if (deadline > g_plane->uiPriorityUntilMs)
            g_plane->uiPriorityUntilMs = deadline;
    }
    else
    {
        if (deadline > g_plane->safetyPriorityUntilMs)
            g_plane->safetyPriorityUntilMs = deadline;
        if (g_machinePlane && deadline > g_machinePlane->masterSafetyPriorityUntilMs)
            g_machinePlane->masterSafetyPriorityUntilMs = deadline;
    }
    if (g_plane->pressureState < SRG_PRESSURE_RED)
    {
        g_plane->pressureState = SRG_PRESSURE_RED;
        g_plane->activeFrameBudgetUs = 2000u;
        g_plane->shadowMasterThrottlePct = 0u;
    }
    return 1;
}

__declspec(dllexport) int __stdcall SRG_ReportChartMetrics(long long chartId, int tickUs, int timerUs, int openTrades, int pendingTasks)
{
    if (!g_plane || chartId == 0)
        return 0;

    uint64_t now = NowMs();
    int emptyIdx = -1;
    int oldestIdx = 0;
    uint64_t oldestHb = UINT64_MAX;

    for (int i = 0; i < SRG_MAX_CHART_SLOTS; ++i)
    {
        if (g_plane->charts[i].chartId == chartId)
        {
            emptyIdx = i;
            break;
        }
        if (g_plane->charts[i].chartId == 0 && emptyIdx < 0)
            emptyIdx = i;
        if (g_plane->charts[i].heartbeatMs < oldestHb)
        {
            oldestHb = g_plane->charts[i].heartbeatMs;
            oldestIdx = i;
        }
    }

    int slotIdx = (emptyIdx >= 0) ? emptyIdx : oldestIdx;
    auto& s = g_plane->charts[slotIdx];
    bool isNewSlot = (s.chartId != chartId);
    s.chartId = chartId;
    if (isNewSlot)
    {
        s.lastTickUs = 0;
        s.lastTimerUs = 0;
        s.slowStreak = 0;
        s.degraded = 0;
    }

    int reportedUs = 0;
    if (tickUs >= 0)
    {
        s.lastTickUs = static_cast<uint32_t>(tickUs);
        reportedUs = std::max(reportedUs, tickUs);
    }
    if (timerUs >= 0)
    {
        s.lastTimerUs = static_cast<uint32_t>(timerUs);
        reportedUs = std::max(reportedUs, timerUs);
    }

    if (reportedUs >= 250000)
        s.slowStreak = std::min<uint32_t>(10u, s.slowStreak + 1u);
    else if (s.slowStreak > 0u)
        s.slowStreak--;
    s.degraded = (s.slowStreak >= 3u) ? 1u : 0u;

    s.openTradeCount = static_cast<uint32_t>(std::max(0, openTrades));
    s.pendingTasks   = static_cast<uint32_t>(std::max(0, pendingTasks));
    s.heartbeatMs    = now;
    return 1;
}

__declspec(dllexport) int __stdcall SRG_IsChartDegraded(long long chartId)
{
    if (!g_plane || chartId == 0)
        return 0;
    for (int i = 0; i < SRG_MAX_CHART_SLOTS; ++i)
    {
        if (g_plane->charts[i].chartId == chartId)
            return (g_plane->charts[i].degraded != 0u) ? 1 : 0;
    }
    return 0;
}

__declspec(dllexport) int __stdcall SRG_GetTelemetry(int* outBuf, int bufLen)
{
    if (!g_plane || !outBuf || bufLen <= 0)
        return 0;

    uint64_t now = NowMs();
    int vals[10] = {
        static_cast<int>(g_plane->pressureState),
        static_cast<int>(g_plane->cpuPct),
        static_cast<int>(g_plane->ramPct),
        static_cast<int>(g_plane->mt5WorkingSetMB),
        static_cast<int>(g_plane->ioQueueDepth),
        static_cast<int>(g_plane->activeFrameBudgetUs),
        static_cast<int>(g_plane->shadowMasterThrottlePct),
        (g_plane->uiPriorityUntilMs > now) ? 1 : 0,
        (g_plane->safetyPriorityUntilMs > now) ? 1 : 0,
        IsSlaveExecLeaseActiveInternal(now) ? 1 : 0
    };

    int n = std::min(bufLen, 10);
    for (int i = 0; i < n; ++i)
        outBuf[i] = vals[i];
    return n;
}

__declspec(dllexport) int __stdcall SRG_SetManualMode(int mode)
{
    if (!g_plane) return 0;
    if (mode < 0 || mode > 2) return 0;
    g_plane->manualMode = static_cast<uint32_t>(mode);
    return 1;
}

__declspec(dllexport) int __stdcall SRG_QueueCoalescedWriteW(const wchar_t* key, const wchar_t* filePath, const wchar_t* content)
{
    if (!key || !key[0] || !filePath || !filePath[0])
        return 0;

    std::string utf8 = WideToUtf8(content ? content : L"");
    std::lock_guard<std::mutex> lock(g_ioMutex);
    g_coalescedWrites[std::wstring(key)] = std::make_pair(std::wstring(filePath), std::move(utf8));
    if (g_plane)
        g_plane->ioQueueDepth = static_cast<uint32_t>(g_coalescedWrites.size() + g_appendQueue.size());
    return 1;
}

__declspec(dllexport) int __stdcall SRG_QueueAsyncAppendW(const wchar_t* filePath, const wchar_t* line)
{
    if (!filePath || !filePath[0] || !line)
        return 0;

    AppendTask task;
    task.path = std::wstring(filePath);
    task.line = WideToUtf8(line);

    std::lock_guard<std::mutex> lock(g_ioMutex);
    if (g_appendQueue.size() >= 2048)
        g_appendQueue.pop_front();
    g_appendQueue.push_back(std::move(task));
    if (g_plane)
        g_plane->ioQueueDepth = static_cast<uint32_t>(g_coalescedWrites.size() + g_appendQueue.size());
    return 1;
}

__declspec(dllexport) int __stdcall SRG_GovernShadowMasterW(const wchar_t* exeName, int memoryCapMB)
{
    if (!g_plane) return 0;
    int cap = (g_plane->shadowMasterThrottlePct == 0u) ? 5 : static_cast<int>(g_plane->shadowMasterThrottlePct);
    std::lock_guard<std::mutex> lock(g_ctrlMutex);
    return GovernProcessByNameInternal(exeName ? exeName : L"ShadowMaster.exe", cap, memoryCapMB);
}

} // extern "C"
