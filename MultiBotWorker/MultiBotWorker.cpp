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
}
