"""Exercise the production MQL publisher using an in-memory MT5 adapter."""
from pathlib import Path
import subprocess, tempfile
root=Path(__file__).resolve().parent
pub=(root/'MultiBotPro_RenkoV3Publisher.mqh').read_text(encoding='utf-8-sig')
pub=pub[pub.index('class CRenkoV3Publisher'):pub.index('#endif')]
for name in ['m_rates','m_tail','m_retry']:
    pub=pub.replace('MqlRates '+name+'[]','vector<MqlRates> '+name)
pub=pub.replace('const SRenkoV3Brick &bricks[]','const vector<SRenkoV3Brick> &bricks')
code=r"""
#include <cassert>
#include <vector>
#include <map>
#include <iostream>
using namespace std;
using datetime=long;
struct MqlRates{long time;double open,high,low,close;long tick_volume;};
struct MqlTick{long time,time_msc;double bid,ask;int flags;};
struct SRenkoV3Brick{long sequence,open,close,high,low,started_msc,completed_msc;};
#define ZeroMemory(x) x={}
#define MathMin(a,b) min<long>(a,b)
#define MathMax(a,b) max<long>(a,b)
#define ArraySize(x) int(x.size())
enum{PERIOD_M1,TICK_FLAG_BID=1,TICK_FLAG_ASK=2};
int ArrayResize(vector<MqlRates>& v,int n,int reserve=0){v.resize(n);return n;}
map<long,MqlRates> bars;
MqlTick quote;
bool fail=false;
int CopyRates(string,int,long t,int n,vector<MqlRates>& v){
 auto i=bars.upper_bound(t); v.resize(n);
 for(int k=n;k--;){if(i==bars.begin())return -1;v[k]=(--i)->second;}return n;
}
template<class T> int CustomRatesUpdate(string,T& v,int n){
 for(int i=0;i<n;i++)bars[v[i].time]=v[i];return n;
}
int CustomRatesDelete(string,long a,long b){bars.erase(bars.lower_bound(a),bars.upper_bound(b));return 1;}
int CustomRatesReplace(string s,long a,long b,vector<MqlRates>& v,int n){
 CustomRatesDelete(s,a,b); if(fail)return -1;return CustomRatesUpdate(s,v,n);
}
int CustomTicksAdd(string,MqlTick* t,int){quote=t[0];bars[quote.time]={quote.time};return 1;}
""" + pub + r"""
int main(){
 CRenkoV3Publisher p;p.Bind("ETHUSD_v3",1,900000,0);
 long t=1000020,seq=0;
 for(int j=0;j<150;j++){
   long end=t+(j%5==0?600:1);
   vector<SRenkoV3Brick> b;
   for(int i=0;i<(j%4)+1;i++){
     seq++; b.push_back({seq,seq,seq+1,seq+1,seq,(i?end:t)*1000,end*1000});
   }
   if(j==2){fail=true;assert(!p.Publish(b,b.size()));fail=false;}
   assert(p.Publish(b,b.size()));
   assert(p.PublishPreview({seq+1,seq+1,seq+1,seq+1,seq+1,end*1000,0},{end,end*1000,120,121,3},true));
   assert(quote.bid==120 && quote.ask==121 && quote.time<=end);
   assert(bars.size()==seq+1);
   long i=0;for(auto& x:bars){assert(x.first%60==0 && x.first<=end);assert(x.second.open==++i);}
   t=end;
 }
 cout<<"PASS: "<<seq<<" ordered bars, overlapping timestamps, partial write retry, quotes, no future bars\n";
}
"""
with tempfile.TemporaryDirectory() as tmp:
    src=Path(tmp)/'publisher.cpp'
    src.write_text(code,encoding='utf8')
    exe=src.with_suffix('.exe')
    subprocess.run(['g++','-std=c++17','-O2','-static',str(src),'-o',str(exe)],check=True)
    subprocess.run([str(exe)],check=True)

