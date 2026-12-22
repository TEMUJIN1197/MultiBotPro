#pragma once

#ifdef MULTIBOTWORKER_EXPORTS
#define MULTIBOTWORKER_API __declspec(dllexport)
#else
#define MULTIBOTWORKER_API __declspec(dllimport)
#endif

extern "C" {
    // Core utility exports.
    MULTIBOTWORKER_API int __stdcall TestConnection(int value);
    MULTIBOTWORKER_API double __stdcall CalculateGridMath(double startLevel, double multiplier, int maxLevels);

    // Renko V3 asynchronous per-symbol compute API.
    // Input triples are [price_ticks, time_msc, size_ticks].
    MULTIBOTWORKER_API long long __stdcall MBP_RenkoV3Create(long long anchor, long long high, long long low, long long size, long long startedMsc, long long sequence, int direction, int wicks);
    MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Submit(long long handle, const long long* records, int count);
    MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Poll(long long handle);
    // Output rows have 7 longs: sequence, open, close, high, low, started_msc, completed_msc.
    MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Drain(long long handle, long long* output, int capacity);
    MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Snapshot(long long handle, long long* state8);
    MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Destroy(long long handle);

    // Custom Timeframe asynchronous per-symbol compute API.
    // Input triples are [priceTicks, timeMsc, tickVol].
    MULTIBOTWORKER_API long long __stdcall MBP_CustomTimeCreate(long long anchorStartMsc, long long periodMsc);
    MULTIBOTWORKER_API int __stdcall MBP_CustomTimeSubmit(long long handle, const long long* rows, int count);
    MULTIBOTWORKER_API int __stdcall MBP_CustomTimePoll(long long handle);
    // Output rows have 8 longs: sequence, open, close, high, low, startedMsc, completedMsc, volume.
    MULTIBOTWORKER_API int __stdcall MBP_CustomTimeDrain(long long handle, long long* out, int cap);
    // Snapshot writes 10 longs: hasLive, open, close, high, low, startedMsc, lastTimeMsc, volume, sequence, error.
    MULTIBOTWORKER_API int __stdcall MBP_CustomTimeSnapshot(long long handle, long long* state10);
    MULTIBOTWORKER_API int __stdcall MBP_CustomTimeDestroy(long long handle);

    // Heiken Ashi asynchronous per-symbol compute API.
    // Tick rows: 3 longs [priceTicks, timeMsc, tickVol].
    // Bar rows: 6 longs [open, high, low, close, timeMsc, tickVol].
    MULTIBOTWORKER_API long long __stdcall MBP_HeikenAshiCreate(long long anchorStartMsc, long long periodMsc);
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSubmit(long long handle, const long long* rows, int count);
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSubmitBars(long long handle, const long long* rows, int count);
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiPoll(long long handle);
    // Output rows have 8 longs: sequence, haOpen, haClose, haHigh, haLow, startedMsc, completedMsc, volume.
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiDrain(long long handle, long long* out, int cap);
    // Snapshot writes 18 longs: hasLive, haOpen, haClose, haHigh, haLow, startedMsc, lastTimeMsc, volume,
    // sequence, error, hasPrevHA, prevHaOpenTicks, prevHaCloseTicks, rawOpen, rawHigh, rawLow, rawClose, rawVol.
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSnapshot(long long handle, long long* state18);
    MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiDestroy(long long handle);

    // Worker-runtime helpers.
    MULTIBOTWORKER_API int __stdcall MBP_BoxBuildPayloadW(const wchar_t* filePath, const double* values, int valueCount);
    MULTIBOTWORKER_API int __stdcall MBP_EnsureWorkersW(const wchar_t* runtimeRoot, const wchar_t* requestedBackend);
    MULTIBOTWORKER_API int __stdcall MBP_FileExistsW(const wchar_t* path);
    MULTIBOTWORKER_API int __stdcall MBP_IsWorkerProcessRunningW(const wchar_t* workerRole, const wchar_t* sessionKey, const wchar_t* reserved);
    MULTIBOTWORKER_API int __stdcall MBP_QueryWorkerStatusW(const wchar_t* runtimeRoot, const wchar_t* workerRole, const wchar_t* sessionKey, int timeoutMs);
    MULTIBOTWORKER_API int __stdcall MBP_StopWorkersW(const wchar_t* runtimeRoot, const wchar_t* workerRole);
    MULTIBOTWORKER_API int __stdcall MBP_StopProcessByImagePathW(const wchar_t* exactImagePath);
}
