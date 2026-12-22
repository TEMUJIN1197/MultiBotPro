#ifndef __MULTIBOTPRO_SPEEDPROFILE_MQH__
#define __MULTIBOTPRO_SPEEDPROFILE_MQH__
#property strict

//+------------------------------------------------------------------+
//| MultiBotPro Unified 7-Gear Tiered Speed Profile                  |
//| Maps a single InpBotSpeed (1..7, default 3) input onto 6         |
//| importance-grouped cadence tiers, unified with the Resource      |
//| Governor (ORANGE steps down -1 gear, RED steps down -2 gears).   |
//|                                                                  |
//| Tier 0 (Execution, Completed Bars, Open Risk, UI Clicks):        |
//|   NEVER slowed at any gear.                                      |
//| Tier 1 (Core Pump & Active IPC):                                 |
//|   Worker/Coordinator/Slave timers, synthetic pump, handshake,    |
//|   spread check.                                                  |
//| Tier 2 (Live Chart Previews & GDI Redraws):                      |
//|   Intra-bar forming bar preview, ChartRedraw gatekeeper.         |
//| Tier 3 (Dashboard & Periodic Analysis):                          |
//|   Dashboards, blink, account sync, stable ATR, Gov telemetry.    |
//| Tier 4 (Persistence & Heartbeats - capped below failsafe TTLs):  |
//|   Bridge keepalive (<30s), worker hb (<30s), lease (<60s),       |
//|   Renko checkpoints, frame budgets, commission cache.            |
//| Tier 5 (Background Housekeeping):                                |
//|   Housekeeping, ShadowMaster poll, bank save, daily ATR,         |
//|   external process governance, AI poll, steady worker reconcile. |
//+------------------------------------------------------------------+

#ifndef MBP_GOV_PRESSURE_ORANGE
#define MBP_GOV_PRESSURE_ORANGE 2
#endif
#ifndef MBP_GOV_PRESSURE_RED
#define MBP_GOV_PRESSURE_RED    3
#endif
int MBP_Gov_PressureState();

int MBP_Speed_BaseGear()
{
   return MathMax(1, MathMin(7, InpBotSpeed));
}

int MBP_Speed_EffectiveGear(const bool allowGovStepDown = true)
{
   int gear = MBP_Speed_BaseGear();
   if(allowGovStepDown && InpEnableResourceGovernor)
   {
      int p = MBP_Gov_PressureState();
      if(p >= MBP_GOV_PRESSURE_RED)
         gear -= 2;
      else if(p == MBP_GOV_PRESSURE_ORANGE)
         gear -= 1;
      if(gear < 1)
         gear = 1;
   }
   return gear;
}

int MBP_Speed_Pick(const int gear, const int g1, const int g2, const int g3,
                   const int g4, const int g5, const int g6, const int g7)
{
   switch(gear)
   {
      case 1: return g1;
      case 2: return g2;
      case 3: return g3;
      case 4: return g4;
      case 5: return g5;
      case 6: return g6;
      case 7: return g7;
   }
   return g3;
}

// --- Tier 1: Core Pump & Active IPC ---
int  MBP_Speed_WorkerTimerMs()       { return MBP_Speed_Pick(MBP_Speed_BaseGear(), 250, 200, 150, 100, 60, 35, 16); }
int  MBP_Speed_CoordinatorTimerMs()  { return MBP_Speed_Pick(MBP_Speed_BaseGear(), 500, 400, 300, 250, 150, 100, 50); }
int  MBP_Speed_SlaveTimerMs()        { return MBP_Speed_Pick(MBP_Speed_BaseGear(), 500, 400, 300, 250, 150, 100, 50); }
uint MBP_Speed_SyntheticPumpMs()     { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 300, 220, 160, 100, 60, 40, 20); }
int  MBP_Speed_HandshakePollMs()     { return MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 250, 200, 150, 100, 60, 35, 20); }
int  MBP_Speed_SpreadCheckMs()       { return MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 3000, 2000, 1500, 1000, 600, 400, 200); }

// --- Tier 2: Live Chart Previews & GDI Redraws ---
uint MBP_Speed_PreviewPublishMs()    { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 1000, 600, 350, 200, 120, 75, 40); }
uint MBP_Speed_RedrawMinMs()         { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 1000, 600, 350, 200, 120, 60, 33); }
uint MBP_Speed_PreviewRedrawMs()     { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 1000, 600, 350, 250, 150, 80, 33); }

// --- Tier 3: Dashboard & Periodic Analysis ---
uint MBP_Speed_DashboardMs()         { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 3000, 2000, 1500, 1000, 600, 350, 200); }
uint MBP_Speed_WorkerDashboardMs()   { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 3000, 2500, 2000, 1200, 800, 500, 300); }
uint MBP_Speed_HeartbeatBlinkMs()    { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 2000, 1500, 1200, 1000, 750, 500, 300); }
uint MBP_Speed_AccountSyncMs()       { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 3000, 2000, 1500, 1000, 600, 350, 200); }
uint MBP_Speed_StableAtrMs()         { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 2500, 2000, 1500, 1000, 600, 350, 200); }
uint MBP_Speed_GovTelemetryMs()      { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 1500, 1000, 750, 500, 300, 200, 100); }
uint MBP_Speed_GovDegradedMs()       { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 2500, 2000, 1500, 1000, 600, 400, 250); }
uint MBP_Speed_FlatPosSyncMs()       { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 4000, 3000, 2500, 2000, 1200, 800, 500); }

// --- Tier 4: IPC, Persistence & Heartbeats (capped safely below failsafe TTLs) ---
uint MBP_Speed_BridgeKeepaliveMs()   { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 8000, 6000, 5000, 5000, 2500, 1500, 500); }
uint MBP_Speed_SlaveFileReadMs()     { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 4000, 3000, 2500, 2000, 1200, 800, 500); }
uint MBP_Speed_WorkerHeartbeatMs()   { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 2000, 1500, 1200, 1000, 750, 500, 250); }
uint MBP_Speed_WorkerHbFileMs()      { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 10000, 10000, 10000, 10000, 5000, 3000, 2000); }
uint MBP_Speed_WorkerHbSqliteMs()    { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 20000, 18000, 15000, 15000, 10000, 6000, 4000); }
uint MBP_Speed_InstanceLeaseMs()     { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 25000, 25000, 25000, 25000, 15000, 10000, 5000); }
uint MBP_Speed_ReadyHeartbeatMs()    { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 5000, 4000, 3500, 3000, 2000, 1500, 1000); }
uint MBP_Speed_RenkoCheckpointBrickMs(){ return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 90000, 60000, 45000, 30000, 20000, 10000, 5000); }
uint MBP_Speed_RenkoCheckpointTickMs() { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 300000, 240000, 180000, 120000, 60000, 45000, 30000); }
int  MBP_Speed_CoordFrameBudgetMs()  { return MBP_Speed_Pick(MBP_Speed_BaseGear(), 4, 5, 6, 8, 12, 18, 25); }
int  MBP_Speed_WorkerFrameBudgetMs() { return MBP_Speed_Pick(MBP_Speed_BaseGear(), 6, 8, 10, 12, 18, 25, 40); }
uint MBP_Speed_CommissionCacheMs()   { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 120000, 90000, 75000, 60000, 45000, 30000, 15000); }

// --- Tier 5: Background Housekeeping ---
uint MBP_Speed_HousekeepingMs()      { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 30000, 20000, 15000, 10000, 5000, 3000, 1000); }
uint MBP_Speed_ShadowPollMs()        { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 120000, 90000, 60000, 60000, 30000, 15000, 10000); }
uint MBP_Speed_BankSaveMs()          { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 180000, 120000, 90000, 60000, 30000, 20000, 10000); }
uint MBP_Speed_DailyAtrMs()          { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 30000, 20000, 15000, 10000, 6000, 4000, 2000); }
uint MBP_Speed_GovExternalMs()       { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 20000, 15000, 12000, 10000, 6000, 4000, 2000); }
uint MBP_Speed_AiPollMs()            { return (uint)MBP_Speed_Pick(MBP_Speed_BaseGear(), 5000, 4000, 3000, 2000, 1500, 1000, 500); }
uint MBP_Speed_CoordEnsureSteadyMs() { return (uint)MBP_Speed_Pick(MBP_Speed_EffectiveGear(), 8000, 6000, 5000, 5000, 3500, 2500, 2000); }

#endif // __MULTIBOTPRO_SPEEDPROFILE_MQH__
