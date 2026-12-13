"""Compare actual V3 history logic and production core in broker ticks. Requires g++."""
from pathlib import Path
import subprocess, tempfile
root = Path(__file__).resolve().parent
ref = (root/'renko_large_optimized_v3.mq5').read_text(encoding='utf-8-sig')
live = ref[ref.index('bool ProcessRenkoLiveTick('):]
live = live[:live.index('\n}')+2]
ref = ref[ref.index('bool ProcessRenkoHistoryTick('):ref.index('bool ProcessRenkoLiveTick(')]
core = (root/'MultiBotPro_RenkoV3Core.mqh').read_text(encoding='utf-8-sig')
core = core.replace('SRenkoV3Brick &output[]', 'SRenkoV3Brick (&output)[7]')
code = r"""
#include <algorithm>
#include <cassert>
#include <iostream>
#include <random>
#include <vector>
#define MathMax std::max
#define MathMin std::min
#define ArraySize(a) (sizeof(a)/sizeof(a[0]))
using datetime=long;
long TickVolBuffer,LastCommittedBarTime;
double RenkoAnchorPrice,g_LastClosePrice,RenkoBoxHigh,RenkoBoxLow,CurrentBlockSizePoint;
bool IsTrendUp;
constexpr double _Point=1.0;
double NormalizePrice(double x){return x;}
long TimeCurrent(){return 1;}
int box;
double CalculateBlockSize(long){return box;}
std::vector<std::pair<long,long>> expected;
void PushRenkoBarBuffered(double o,double c,double,double,long,long){expected.emplace_back(o,c);}
long g_BrickStartTime;
double g_LiveBarOpen,g_PendingLivePrice; long g_PendingLiveTime; bool g_LiveBrickDirty;
void PushCompletedBrick(long,double o,double c,double,double,long){expected.emplace_back(o,c);}
""" + ref + live + "\n" + core + r"""
int main(){
 std::mt19937 rng(431);
 long total=0;
 for(auto process:{ProcessRenkoHistoryTick,ProcessRenkoLiveTick}) for(int size:{1,3,10,57}) for(int direction:{-1,1}){
   box=size;
   IsTrendUp=direction>0;
   RenkoAnchorPrice=0;
   CRenkoV3Core engine;
   engine.Seed(100000,1,size,direction);
   process(100000,1,1);
   SRenkoV3Brick out[7];
   long seq=0;
   for(int t=2;t<10002;t++){
     long price=100000+int(rng()%601)-300;
     expected.clear();
     process(price,t,1);
     int n,i=0;
     do{
       n=engine.ProcessQuote(price,t,size,false,out,7);
       for(int j=0;j<n;j++){
         auto b=out[j];
         auto e=expected.at(i++);
         assert(b.open==e.first && b.close==e.second && b.sequence==++seq);
         assert(b.high-b.low==size && b.completed_msc==t);
       }
     }while(n==7);
     assert(i==expected.size());
     total+=i;
     if(t%97==0){
       SRenkoV3State s; engine.Snapshot(s);
       engine=CRenkoV3Core(); assert(engine.Restore(s));
     }
   }
 }
 std::cout<<"160000 quotes matched V3 history and live logic, "<<total<<" bricks\n";
}
"""
with tempfile.TemporaryDirectory() as tmp:
    src=Path(tmp)/'check.cpp'
    src.write_text(code, encoding='utf8')
    exe=src.with_suffix('.exe')
    subprocess.run(['g++','-std=c++17','-O2','-static',str(src),'-o',str(exe)],check=True)
    subprocess.run([str(exe)],check=True)


