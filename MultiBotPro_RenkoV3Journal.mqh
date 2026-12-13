#ifndef MULTIBOTPRO_RENKO_V3_JOURNAL
#define MULTIBOTPRO_RENKO_V3_JOURNAL

#include "MultiBotPro_RenkoV3Core.mqh"

// Fixed-size records allow an exact restart or retry at any brick sequence.
// Readers must limit reads to the sequence advertised by the producer.
bool MBP_WriteRenkoV3Bricks(const string path, SRenkoV3Brick &bricks[], const int count)
{
   if(path == "" || count <= 0 || count > ArraySize(bricks) || bricks[0].sequence <= 0)
      return false;
   const int file = FileOpen(path, FILE_BIN | FILE_READ | FILE_WRITE | FILE_SHARE_READ);
   if(file == INVALID_HANDLE)
      return false;
   const long offset = (bricks[0].sequence - 1) * sizeof(SRenkoV3Brick);
   bool ok = (ulong)offset <= FileSize(file) && FileSeek(file, offset, SEEK_SET);
   for(int i = 0; ok && i < count; ++i)
      ok = bricks[i].sequence == bricks[0].sequence + i &&
           FileWriteStruct(file, bricks[i]) == sizeof(SRenkoV3Brick);
   FileFlush(file);
   FileClose(file);
   return ok;
}

bool MBP_ReadRenkoV3Brick(const string path, const long sequence, SRenkoV3Brick &brick)
{
   if(path == "" || sequence <= 0)
      return false;
   const int file = FileOpen(path, FILE_BIN | FILE_READ | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(file == INVALID_HANDLE)
      return false;
   const long offset = (sequence - 1) * sizeof(SRenkoV3Brick);
   const bool ok = FileSeek(file, offset, SEEK_SET) &&
                   FileReadStruct(file, brick) == sizeof(SRenkoV3Brick) &&
                   brick.sequence == sequence;
   FileClose(file);
   return ok;
}

long MBP_ReadRenkoV3Through(const string path, const long after, const long through)
{
   if(path == "" || after < 0 || through <= after)
      return after;
   const int file = FileOpen(path, FILE_BIN | FILE_READ | FILE_SHARE_READ | FILE_SHARE_WRITE);
   if(file == INVALID_HANDLE)
      return after;
   long consumed = after;
   if(FileSeek(file, after * sizeof(SRenkoV3Brick), SEEK_SET))
   {
      SRenkoV3Brick brick;
      while(consumed < through && FileReadStruct(file, brick) == sizeof(SRenkoV3Brick))
      {
         if(brick.sequence != consumed + 1)
            break;
         consumed = brick.sequence;
      }
   }
   FileClose(file);
   return consumed;
}

#endif
