#ifndef MULTIBOTPRO_RENKO_V3_CHECKPOINT
#define MULTIBOTPRO_RENKO_V3_CHECKPOINT

#include "MultiBotPro_RenkoV3Core.mqh"

struct SRenkoV3Checkpoint
{
   int version;
   datetime display_origin;
   datetime last_minute;
   long last_tick_msc;
   int ticks_at_last_msc;
   SRenkoV3State engine;
};

// The caller supplies a filename incorporating broker, account, source symbol
// and settings identity. The default file sandbox is private to the terminal.
bool MBP_SaveRenkoV3Checkpoint(const string path, SRenkoV3Checkpoint &state)
{
   const string temporary = path + ".tmp";
   const int file = FileOpen(temporary, FILE_WRITE | FILE_BIN);
   if(file == INVALID_HANDLE)
      return false;
   // Version 3 switches the publisher to source-time Renko bars and removes
   // tick-derived time bars. Force one clean rebuild of older V3 chart data.
   state.version = 3;
   const bool written = FileWriteStruct(file, state) == sizeof(SRenkoV3Checkpoint);
   FileFlush(file);
   FileClose(file);
   return written && FileMove(temporary, 0, path, FILE_REWRITE);
}

bool MBP_LoadRenkoV3Checkpoint(const string path, SRenkoV3Checkpoint &state)
{
   const int file = FileOpen(path, FILE_READ | FILE_BIN);
   if(file == INVALID_HANDLE)
      return false;
   const bool read = FileSize(file) == sizeof(SRenkoV3Checkpoint) &&
                     FileReadStruct(file, state) == sizeof(SRenkoV3Checkpoint);
   FileClose(file);
   return read && state.version == 3 && state.display_origin > 0 &&
          state.last_minute >= 0 && state.last_tick_msc >= 0 &&
          state.ticks_at_last_msc >= 0 &&
          (state.last_tick_msc == 0 ? state.ticks_at_last_msc == 0
                                    : state.ticks_at_last_msc > 0);
}

#endif
