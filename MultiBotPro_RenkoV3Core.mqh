#ifndef MULTIBOTPRO_RENKO_V3_CORE
#define MULTIBOTPRO_RENKO_V3_CORE

// Prices and brick sizes are expressed in whole broker trade ticks.
struct SRenkoV3Brick
{
   long sequence;
   long open;
   long close;
   long high;
   long low;
   long started_msc;
   long completed_msc;
};

struct SRenkoV3State
{
   long anchor;
   long high;
   long low;
   long size;
   long started_msc;
   long sequence;
   int direction;
};

class CRenkoV3Core
{
private:
   long m_anchor;
   long m_high;
   long m_low;
   long m_size;
   long m_started_msc;
   long m_sequence;
   int  m_direction;

public:
   CRenkoV3Core() : m_anchor(0), m_high(0), m_low(0), m_size(0),
                  m_started_msc(0), m_sequence(0), m_direction(1) {}

   void Seed(const long price, const long time_msc, const long size, const int direction)
   {
      if(m_size != 0 || price <= 0 || time_msc <= 0 || size <= 0)
         return;
      m_anchor = price;
      m_high = price;
      m_low = price;
      m_size = size;
      m_started_msc = time_msc;
      m_direction = direction;
   }

   void Snapshot(SRenkoV3State &state) const
   {
      state.anchor = m_anchor;
      state.high = m_high;
      state.low = m_low;
      state.size = m_size;
      state.started_msc = m_started_msc;
      state.sequence = m_sequence;
      state.direction = m_direction;
   }

   bool Restore(const SRenkoV3State &state)
   {
      if(state.anchor <= 0 || state.low <= 0 || state.low > state.anchor ||
         state.high < state.anchor || state.size <= 0 || state.sequence < 0 ||
         state.started_msc <= 0 || (state.direction != 1 && state.direction != -1))
         return false;
      m_anchor = state.anchor;
      m_high = state.high;
      m_low = state.low;
      m_size = state.size;
      m_started_msc = state.started_msc;
      m_sequence = state.sequence;
      m_direction = state.direction;
      return true;
   }

   bool Preview(const long price, const bool wicks, SRenkoV3Brick &brick) const
   {
      if(m_size == 0 || price <= 0)
         return false;
      brick.sequence = m_sequence + 1;
      brick.open = m_anchor;
      brick.close = price;
      brick.high = wicks ? MathMax(m_high, price) : MathMax(m_anchor, price);
      brick.low = wicks ? MathMin(m_low, price) : MathMin(m_anchor, price);
      brick.started_msc = m_started_msc;
      brick.completed_msc = 0;
      return true;
   }

   // The caller can drain a large jump over several batches by resubmitting
   // the same quote until this method emits fewer than capacity bricks.
   int ProcessQuote(const long price, const long time_msc, const long next_size,
                    const bool wicks, SRenkoV3Brick &output[], const int capacity)
   {
      if(price <= 0 || time_msc <= 0 || next_size <= 0 || capacity <= 0 ||
         ArraySize(output) < capacity)
         return 0;
      if(m_size == 0)
      {
         Seed(price, time_msc, next_size, 1);
         return 0;
      }
      m_high = MathMax(m_high, price);
      m_low = MathMin(m_low, price);
      int count = 0;
      while(count < capacity)
      {
         const long move = (price - m_anchor) * m_direction;
         if(move < m_size && move > -2 * m_size)
            break;
         const bool reversal = move <= -2 * m_size;
         const int direction = reversal ? -m_direction : m_direction;
         const long open = reversal ? m_anchor + direction * m_size : m_anchor;
         const long close = open + direction * m_size;
         output[count].sequence = ++m_sequence;
         output[count].open = open;
         output[count].close = close;
         output[count].high = wicks ? MathMax(m_high, MathMax(open, close)) : MathMax(open, close);
         output[count].low = wicks ? MathMin(m_low, MathMin(open, close)) : MathMin(open, close);
         output[count].started_msc = m_started_msc;
         output[count].completed_msc = time_msc;
         count++;
         m_direction = direction;
         m_anchor = close;
         m_high = close;
         m_low = close;
         m_started_msc = time_msc;
         m_size = next_size;
      }
      return count;
   }
};

#endif
