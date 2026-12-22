#include "MultiBotWorker.h"

#include <cmath>
#include <cstdio>
#include <cwchar>
#include <windows.h>
#include <deque>
#include <mutex>
#include <memory>
#include <array>
#include <algorithm>
#include <unordered_map>


namespace {
struct V3Brick { long long sequence,open,close,high,low,started,completed; };
struct V3Engine {
    std::mutex lock;
    std::deque<std::array<long long,3>> input;
    std::deque<V3Brick> output;
    PTP_WORK work=nullptr;
    long long anchor=0,high=0,low=0,size=0,started=0,sequence=0;
    int direction=1,wicks=0,busy=0,error=0;
};
std::mutex g_v3_lock;
std::unordered_map<long long,std::shared_ptr<V3Engine>> g_v3;
long long g_v3_next=1;
std::shared_ptr<V3Engine> V3Get(long long h) {
    std::lock_guard<std::mutex> guard(g_v3_lock);
    auto i=g_v3.find(h); return i==g_v3.end()?nullptr:i->second;
}
VOID CALLBACK V3Run(PTP_CALLBACK_INSTANCE, PVOID context, PTP_WORK) {
    auto e=*static_cast<std::shared_ptr<V3Engine>*>(context);
    for(;;) {
        std::array<long long,3> q{};
        {
            std::lock_guard<std::mutex> guard(e->lock);
            if(e->input.empty()){e->busy=0;return;}
            q=e->input.front();e->input.pop_front();
        }
        const auto price=q[0],time=q[1],nextSize=q[2];
        if(price<=0||time<=0||nextSize<=0){std::lock_guard<std::mutex> g(e->lock);e->error=1;continue;}
        std::lock_guard<std::mutex> guard(e->lock);
        if(e->size==0){e->anchor=e->high=e->low=price;e->size=nextSize;e->started=time;continue;}
        e->high=(std::max)(e->high,price);e->low=(std::min)(e->low,price);
        int emitted=0;
        while(emitted++<4096) {
            const long long move=(price-e->anchor)*e->direction;
            if(move<e->size && move>-2*e->size) break;
            const bool reversal=move<=-2*e->size;
            const int dir=reversal?-e->direction:e->direction;
            const long long open=reversal?e->anchor+dir*e->size:e->anchor;
            const long long close=open+dir*e->size;
            V3Brick b{++e->sequence,open,close,
              e->wicks?(std::max)(e->high,(std::max)(open,close)):(std::max)(open,close),
              e->wicks?(std::min)(e->low,(std::min)(open,close)):(std::min)(open,close),
              e->started,time};
            e->output.push_back(b);
            e->direction=dir;e->anchor=close;e->high=e->low=close;e->started=time;e->size=nextSize;
            if(emitted>=4096) break;
        }
    }
}

static long long FloorDivMsc(long long a, long long b) {
    long long q = a / b;
    long long r = a % b;
    if (r != 0 && ((r < 0) != (b < 0))) --q;
    return q;
}

static long long BucketStartMsc(long long timeMsc, long long anchorStartMsc, long long periodMsc) {
    return anchorStartMsc + FloorDivMsc(timeMsc - anchorStartMsc, periodMsc) * periodMsc;
}

struct TimeBar8 {
    long long sequence, open, close, high, low, startedMsc, completedMsc, volume;
};

struct CtEngine {
    std::mutex lock;
    std::deque<std::array<long long,3>> input;
    std::deque<TimeBar8> output;
    PTP_WORK work = nullptr;
    long long anchorStartMsc = 0;
    long long periodMsc = 60000;
    long long open = 0, high = 0, low = 0, close = 0;
    long long startedMsc = 0, lastTimeMsc = 0, volume = 0, sequence = 0;
    int hasLive = 0, busy = 0, error = 0;
    bool destroyed = false;
};
std::mutex g_ct_lock;
std::unordered_map<long long, std::shared_ptr<CtEngine>> g_ct;
long long g_ct_next = 1;

std::shared_ptr<CtEngine> CtGet(long long h) {
    std::lock_guard<std::mutex> guard(g_ct_lock);
    auto i = g_ct.find(h);
    return i == g_ct.end() ? nullptr : i->second;
}

VOID CALLBACK CtRun(PTP_CALLBACK_INSTANCE, PVOID context, PTP_WORK) {
    auto* e = static_cast<CtEngine*>(context);
    for (;;) {
        std::array<long long,3> q{};
        {
            std::lock_guard<std::mutex> guard(e->lock);
            if (e->input.empty()) {
                e->busy = 0;
                return;
            }
            q = e->input.front();
            e->input.pop_front();
        }
        const long long price = q[0];
        const long long timeMsc = q[1];
        const long long tickVol = q[2];
        if (price <= 0 || timeMsc <= 0) {
            std::lock_guard<std::mutex> guard(e->lock);
            e->error = 1;
            continue;
        }
        const long long addVol = tickVol > 1 ? tickVol : 1;
        std::lock_guard<std::mutex> guard(e->lock);
        const long long bucketStart = BucketStartMsc(timeMsc, e->anchorStartMsc, e->periodMsc);
        if (!e->hasLive) {
            e->open = e->high = e->low = e->close = price;
            e->volume = addVol;
            e->startedMsc = bucketStart;
            e->lastTimeMsc = timeMsc;
            e->hasLive = 1;
            continue;
        }
        if (timeMsc >= e->startedMsc + e->periodMsc) {
            TimeBar8 bar{++e->sequence, e->open, e->close, e->high, e->low,
                         e->startedMsc, e->lastTimeMsc, e->volume};
            e->output.push_back(bar);
            e->open = e->high = e->low = e->close = price;
            e->volume = addVol;
            e->startedMsc = bucketStart;
            e->lastTimeMsc = timeMsc;
        } else {
            e->high = (std::max)(e->high, price);
            e->low = (std::min)(e->low, price);
            e->close = price;
            e->volume += addVol;
            e->lastTimeMsc = (std::max)(e->lastTimeMsc, timeMsc);
        }
    }
}

struct HaInput {
    int isBar;
    long long open, high, low, close, timeMsc, vol;
};

struct HaEngine {
    std::mutex lock;
    std::deque<HaInput> input;
    std::deque<TimeBar8> output;
    PTP_WORK work = nullptr;
    long long anchorStartMsc = 0;
    long long periodMsc = 60000;
    long long haOpen = 0, haClose = 0, haHigh = 0, haLow = 0;
    long long startedMsc = 0, lastTimeMsc = 0, sequence = 0;
    long long rawOpen = 0, rawHigh = 0, rawLow = 0, rawClose = 0, rawVol = 0;
    double prevHaOpen = 0.0, prevHaClose = 0.0;
    int hasPrevHa = 0;
    int hasLive = 0, busy = 0, error = 0;
    bool destroyed = false;
};
std::mutex g_ha_lock;
std::unordered_map<long long, std::shared_ptr<HaEngine>> g_ha;
long long g_ha_next = 1;

std::shared_ptr<HaEngine> HaGet(long long h) {
    std::lock_guard<std::mutex> guard(g_ha_lock);
    auto i = g_ha.find(h);
    return i == g_ha.end() ? nullptr : i->second;
}

static void ComputeHeikenAshi(const HaEngine& e,
                              long long rawO, long long rawH, long long rawL, long long rawC,
                              double& outHaO, double& outHaC, double& outHaH, double& outHaL) {
    const double o = static_cast<double>(rawO);
    const double h = static_cast<double>(rawH);
    const double l = static_cast<double>(rawL);
    const double c = static_cast<double>(rawC);
    outHaC = (o + h + l + c) * 0.25;
    outHaO = e.hasPrevHa ? (e.prevHaOpen + e.prevHaClose) * 0.5 : (o + c) * 0.5;
    outHaH = (std::max)(h, (std::max)(outHaO, outHaC));
    outHaL = (std::min)(l, (std::min)(outHaO, outHaC));
}

static void UpdateLiveHa(HaEngine& e) {
    double haO = 0.0, haC = 0.0, haH = 0.0, haL = 0.0;
    ComputeHeikenAshi(e, e.rawOpen, e.rawHigh, e.rawLow, e.rawClose, haO, haC, haH, haL);
    e.haOpen = std::llround(haO);
    e.haClose = std::llround(haC);
    e.haHigh = std::llround(haH);
    e.haLow = std::llround(haL);
}

VOID CALLBACK HaRun(PTP_CALLBACK_INSTANCE, PVOID context, PTP_WORK) {
    auto* e = static_cast<HaEngine*>(context);
    for (;;) {
        HaInput item{};
        {
            std::lock_guard<std::mutex> guard(e->lock);
            if (e->input.empty()) {
                e->busy = 0;
                return;
            }
            item = e->input.front();
            e->input.pop_front();
        }
        if (item.timeMsc <= 0 || item.open <= 0 || item.high <= 0 || item.low <= 0 || item.close <= 0) {
            std::lock_guard<std::mutex> guard(e->lock);
            e->error = 1;
            continue;
        }
        const long long normHigh = (std::max)(item.high, (std::max)(item.open, item.close));
        const long long normLow = (std::min)(item.low, (std::min)(item.open, item.close));
        const long long addVol = item.vol > 1 ? item.vol : 1;

        std::lock_guard<std::mutex> guard(e->lock);
        const long long bucketStart = BucketStartMsc(item.timeMsc, e->anchorStartMsc, e->periodMsc);
        if (!e->hasLive) {
            e->rawOpen = item.open;
            e->rawHigh = normHigh;
            e->rawLow = normLow;
            e->rawClose = item.close;
            e->rawVol = addVol;
            e->startedMsc = bucketStart;
            e->lastTimeMsc = item.timeMsc;
            e->hasLive = 1;
            UpdateLiveHa(*e);
            continue;
        }
        if (item.timeMsc >= e->startedMsc + e->periodMsc) {
            double haO = 0.0, haC = 0.0, haH = 0.0, haL = 0.0;
            ComputeHeikenAshi(*e, e->rawOpen, e->rawHigh, e->rawLow, e->rawClose, haO, haC, haH, haL);
            TimeBar8 bar{++e->sequence, std::llround(haO), std::llround(haC),
                         std::llround(haH), std::llround(haL),
                         e->startedMsc, e->lastTimeMsc, e->rawVol};
            e->output.push_back(bar);
            e->prevHaOpen = haO;
            e->prevHaClose = haC;
            e->hasPrevHa = 1;

            e->rawOpen = item.open;
            e->rawHigh = normHigh;
            e->rawLow = normLow;
            e->rawClose = item.close;
            e->rawVol = addVol;
            e->startedMsc = bucketStart;
            e->lastTimeMsc = item.timeMsc;
            UpdateLiveHa(*e);
        } else {
            e->rawHigh = (std::max)(e->rawHigh, normHigh);
            e->rawLow = (std::min)(e->rawLow, normLow);
            e->rawClose = item.close;
            e->rawVol += addVol;
            e->lastTimeMsc = (std::max)(e->lastTimeMsc, item.timeMsc);
            UpdateLiveHa(*e);
        }
    }
}
}

extern "C" {

MULTIBOTWORKER_API int __stdcall TestConnection(int value)
{
    return value * 2;
}

MULTIBOTWORKER_API double __stdcall CalculateGridMath(double startLevel,
                                                       double multiplier,
                                                       int maxLevels)
{
    double result = 0.0;
    for(int i = 0; i < maxLevels; ++i)
        result += startLevel * std::pow(multiplier, i);
    return result;
}

MULTIBOTWORKER_API int __stdcall MBP_BoxBuildPayloadW(const wchar_t* filePath,
                                                      const double* values,
                                                      int valueCount)
{
    if(!filePath || !values || valueCount < 0)
        return 0;
    FILE* file = _wfopen(filePath, L"wb");
    if(!file)
        return 0;
    const size_t written = fwrite(values, sizeof(double),
                                  static_cast<size_t>(valueCount), file);
    fclose(file);
    return written == static_cast<size_t>(valueCount) ? 1 : 0;
}

MULTIBOTWORKER_API int __stdcall MBP_EnsureWorkersW(const wchar_t*, const wchar_t*)
{
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_FileExistsW(const wchar_t* path)
{
    if(!path || !path[0])
        return 0;
    FILE* file = _wfopen(path, L"rb");
    if(!file)
        return 0;
    fclose(file);
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_IsWorkerProcessRunningW(const wchar_t*,
                                                              const wchar_t*,
                                                              const wchar_t*)
{
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_QueryWorkerStatusW(const wchar_t*,
                                                         const wchar_t*,
                                                         const wchar_t*,
                                                         int)
{
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_StopWorkersW(const wchar_t* runtimeRoot,
                                                   const wchar_t* workerRole)
{
    if(workerRole && _wcsicmp(workerRole, L"ShadowMaster") == 0 &&
       runtimeRoot && runtimeRoot[0])
        return MBP_StopProcessByImagePathW(runtimeRoot);
    return 1;
}


MULTIBOTWORKER_API long long __stdcall MBP_RenkoV3Create(long long anchor,long long high,long long low,long long size,long long startedMsc,long long sequence,int direction,int wicks) {
    if((direction!=1&&direction!=-1)||size<0||sequence<0)return 0;
    try {
        auto e=std::make_shared<V3Engine>();e->anchor=anchor;e->high=high;e->low=low;e->size=size;e->started=startedMsc;e->sequence=sequence;e->direction=direction;e->wicks=wicks?1:0;
        e->work=CreateThreadpoolWork(V3Run,new std::shared_ptr<V3Engine>(e),nullptr);if(!e->work)return 0;
        std::lock_guard<std::mutex> g(g_v3_lock);long long id=g_v3_next++;g_v3.emplace(id,e);return id;
    } catch(...) {return 0;}
}
MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Submit(long long h,const long long* rows,int count) {
    auto e=V3Get(h);if(!e||!rows||count<=0||count>65536)return 0;
    {std::lock_guard<std::mutex> g(e->lock);if(e->input.size()+count>131072)return 0;for(int i=0;i<count;i++)e->input.push_back({rows[i*3],rows[i*3+1],rows[i*3+2]});if(e->busy)return 1;e->busy=1;}
    SubmitThreadpoolWork(e->work);return 1;
}
MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Poll(long long h) {
    auto e=V3Get(h);if(!e)return -1;std::lock_guard<std::mutex> g(e->lock);return e->error?-1:(e->busy?0:1);
}
MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Drain(long long h,long long* out,int cap) {
    auto e=V3Get(h);if(!e||!out||cap<=0)return -1;std::lock_guard<std::mutex> g(e->lock);
    int n=(int)(std::min)(e->output.size(),(size_t)cap);for(int i=0;i<n;i++){auto b=e->output.front();e->output.pop_front();long long* r=out+i*7;r[0]=b.sequence;r[1]=b.open;r[2]=b.close;r[3]=b.high;r[4]=b.low;r[5]=b.started;r[6]=b.completed;}return n;
}
MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Snapshot(long long h,long long* s) {
    auto e=V3Get(h);if(!e||!s)return 0;std::lock_guard<std::mutex> g(e->lock);if(e->busy||!e->input.empty())return 0;
    s[0]=e->anchor;s[1]=e->high;s[2]=e->low;s[3]=e->size;s[4]=e->started;s[5]=e->sequence;s[6]=e->direction;s[7]=e->error;return 1;
}
MULTIBOTWORKER_API int __stdcall MBP_RenkoV3Destroy(long long h) {
    std::shared_ptr<V3Engine> e;{std::lock_guard<std::mutex> g(g_v3_lock);auto i=g_v3.find(h);if(i==g_v3.end())return 0;e=i->second;g_v3.erase(i);}
    WaitForThreadpoolWorkCallbacks(e->work,TRUE);CloseThreadpoolWork(e->work);return 1;
}

MULTIBOTWORKER_API long long __stdcall MBP_CustomTimeCreate(long long anchorStartMsc, long long periodMsc) {
    if (anchorStartMsc < 0 || periodMsc < 1000) return 0;
    try {
        auto e = std::make_shared<CtEngine>();
        e->anchorStartMsc = anchorStartMsc;
        e->periodMsc = periodMsc;
        e->work = CreateThreadpoolWork(CtRun, e.get(), nullptr);
        if (!e->work) return 0;
        std::lock_guard<std::mutex> g(g_ct_lock);
        long long id = g_ct_next++;
        g_ct.emplace(id, e);
        return id;
    } catch (...) {
        return 0;
    }
}

MULTIBOTWORKER_API int __stdcall MBP_CustomTimeSubmit(long long handle, const long long* rows, int count) {
    auto e = CtGet(handle);
    if (!e || !rows || count <= 0 || count > 65536) return 0;
    try {
        std::lock_guard<std::mutex> g(e->lock);
        if (e->destroyed) return 0;
        if (e->input.size() + static_cast<size_t>(count) > 262144) return 0;
        for (int i = 0; i < count; ++i) {
            e->input.push_back({rows[i * 3], rows[i * 3 + 1], rows[i * 3 + 2]});
        }
        if (e->busy) return 1;
        e->busy = 1;
        SubmitThreadpoolWork(e->work);
        return 1;
    } catch (...) {
        return 0;
    }
}

MULTIBOTWORKER_API int __stdcall MBP_CustomTimePoll(long long handle) {
    auto e = CtGet(handle);
    if (!e) return -1;
    std::lock_guard<std::mutex> g(e->lock);
    return e->error ? -1 : (e->busy ? 0 : 1);
}

MULTIBOTWORKER_API int __stdcall MBP_CustomTimeDrain(long long handle, long long* out, int cap) {
    auto e = CtGet(handle);
    if (!e || !out || cap <= 0) return -1;
    std::lock_guard<std::mutex> g(e->lock);
    int n = static_cast<int>((std::min)(e->output.size(), static_cast<size_t>(cap)));
    for (int i = 0; i < n; ++i) {
        const TimeBar8 b = e->output.front();
        e->output.pop_front();
        long long* r = out + i * 8;
        r[0] = b.sequence;
        r[1] = b.open;
        r[2] = b.close;
        r[3] = b.high;
        r[4] = b.low;
        r[5] = b.startedMsc;
        r[6] = b.completedMsc;
        r[7] = b.volume;
    }
    return n;
}

MULTIBOTWORKER_API int __stdcall MBP_CustomTimeSnapshot(long long handle, long long* state10) {
    auto e = CtGet(handle);
    if (!e || !state10) return 0;
    std::lock_guard<std::mutex> g(e->lock);
    if (e->busy || !e->input.empty()) return 0;
    state10[0] = e->hasLive;
    state10[1] = e->open;
    state10[2] = e->close;
    state10[3] = e->high;
    state10[4] = e->low;
    state10[5] = e->startedMsc;
    state10[6] = e->lastTimeMsc;
    state10[7] = e->volume;
    state10[8] = e->sequence;
    state10[9] = e->error;
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_CustomTimeDestroy(long long handle) {
    std::shared_ptr<CtEngine> e;
    {
        std::lock_guard<std::mutex> g(g_ct_lock);
        auto i = g_ct.find(handle);
        if (i == g_ct.end()) return 0;
        e = i->second;
        g_ct.erase(i);
    }
    {
        std::lock_guard<std::mutex> g(e->lock);
        e->destroyed = true;
    }
    if (e->work) {
        WaitForThreadpoolWorkCallbacks(e->work, TRUE);
        CloseThreadpoolWork(e->work);
        e->work = nullptr;
    }
    return 1;
}

MULTIBOTWORKER_API long long __stdcall MBP_HeikenAshiCreate(long long anchorStartMsc, long long periodMsc) {
    if (anchorStartMsc < 0 || periodMsc < 1000) return 0;
    try {
        auto e = std::make_shared<HaEngine>();
        e->anchorStartMsc = anchorStartMsc;
        e->periodMsc = periodMsc;
        e->work = CreateThreadpoolWork(HaRun, e.get(), nullptr);
        if (!e->work) return 0;
        std::lock_guard<std::mutex> g(g_ha_lock);
        long long id = g_ha_next++;
        g_ha.emplace(id, e);
        return id;
    } catch (...) {
        return 0;
    }
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSubmit(long long handle, const long long* rows, int count) {
    auto e = HaGet(handle);
    if (!e || !rows || count <= 0 || count > 65536) return 0;
    try {
        std::lock_guard<std::mutex> g(e->lock);
        if (e->destroyed) return 0;
        if (e->input.size() + static_cast<size_t>(count) > 262144) return 0;
        for (int i = 0; i < count; ++i) {
            const long long price = rows[i * 3];
            const long long timeMsc = rows[i * 3 + 1];
            const long long vol = rows[i * 3 + 2];
            e->input.push_back({0, price, price, price, price, timeMsc, vol});
        }
        if (e->busy) return 1;
        e->busy = 1;
        SubmitThreadpoolWork(e->work);
        return 1;
    } catch (...) {
        return 0;
    }
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSubmitBars(long long handle, const long long* rows, int count) {
    auto e = HaGet(handle);
    if (!e || !rows || count <= 0 || count > 65536) return 0;
    try {
        std::lock_guard<std::mutex> g(e->lock);
        if (e->destroyed) return 0;
        if (e->input.size() + static_cast<size_t>(count) > 262144) return 0;
        for (int i = 0; i < count; ++i) {
            const long long o = rows[i * 6];
            const long long h = rows[i * 6 + 1];
            const long long l = rows[i * 6 + 2];
            const long long c = rows[i * 6 + 3];
            const long long timeMsc = rows[i * 6 + 4];
            const long long vol = rows[i * 6 + 5];
            e->input.push_back({1, o, h, l, c, timeMsc, vol});
        }
        if (e->busy) return 1;
        e->busy = 1;
        SubmitThreadpoolWork(e->work);
        return 1;
    } catch (...) {
        return 0;
    }
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiPoll(long long handle) {
    auto e = HaGet(handle);
    if (!e) return -1;
    std::lock_guard<std::mutex> g(e->lock);
    return e->error ? -1 : (e->busy ? 0 : 1);
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiDrain(long long handle, long long* out, int cap) {
    auto e = HaGet(handle);
    if (!e || !out || cap <= 0) return -1;
    std::lock_guard<std::mutex> g(e->lock);
    int n = static_cast<int>((std::min)(e->output.size(), static_cast<size_t>(cap)));
    for (int i = 0; i < n; ++i) {
        const TimeBar8 b = e->output.front();
        e->output.pop_front();
        long long* r = out + i * 8;
        r[0] = b.sequence;
        r[1] = b.open;
        r[2] = b.close;
        r[3] = b.high;
        r[4] = b.low;
        r[5] = b.startedMsc;
        r[6] = b.completedMsc;
        r[7] = b.volume;
    }
    return n;
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiSnapshot(long long handle, long long* state18) {
    auto e = HaGet(handle);
    if (!e || !state18) return 0;
    std::lock_guard<std::mutex> g(e->lock);
    if (e->busy || !e->input.empty()) return 0;
    state18[0] = e->hasLive;
    state18[1] = e->haOpen;
    state18[2] = e->haClose;
    state18[3] = e->haHigh;
    state18[4] = e->haLow;
    state18[5] = e->startedMsc;
    state18[6] = e->lastTimeMsc;
    state18[7] = e->rawVol;
    state18[8] = e->sequence;
    state18[9] = e->error;
    state18[10] = e->hasPrevHa;
    state18[11] = e->hasPrevHa ? std::llround(e->prevHaOpen) : 0;
    state18[12] = e->hasPrevHa ? std::llround(e->prevHaClose) : 0;
    state18[13] = e->rawOpen;
    state18[14] = e->rawHigh;
    state18[15] = e->rawLow;
    state18[16] = e->rawClose;
    state18[17] = e->rawVol;
    return 1;
}

MULTIBOTWORKER_API int __stdcall MBP_HeikenAshiDestroy(long long handle) {
    std::shared_ptr<HaEngine> e;
    {
        std::lock_guard<std::mutex> g(g_ha_lock);
        auto i = g_ha.find(handle);
        if (i == g_ha.end()) return 0;
        e = i->second;
        g_ha.erase(i);
    }
    {
        std::lock_guard<std::mutex> g(e->lock);
        e->destroyed = true;
    }
    if (e->work) {
        WaitForThreadpoolWorkCallbacks(e->work, TRUE);
        CloseThreadpoolWork(e->work);
        e->work = nullptr;
    }
    return 1;
}
}
