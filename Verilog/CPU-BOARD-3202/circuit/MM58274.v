/**************************************************************************
** ND120 CPU, MM&M                                                       **
** MM58274                                                               **
** The real-time clock chip 34A on sheet 40, as the panel processor      **
** (PANCAL_68705_U3) reads and writes it.                                **
**                                                                       **
** Source: the data sheet Code/RTC/MM58274C.PDF (National, MM58274C):    **
**  - 16 registers of 4 bits (Table I): 0 control, 1 tenths of seconds   **
**    (read only), 2/3 seconds, 4/5 minutes, 6/7 hours, 8/9 days,        **
**    A/B months, C/D years (units/tens, BCD), E day of week, F clock    **
**    setting or interrupt register;                                     **
**  - control register (Table III): written = test, clock start/stop,    **
**    interrupt select, interrupt start/stop (bits 3..0); read = data-   **
**    changed flag (bit 3) and interrupt flag (bit 0), both cleared by   **
**    a read of the control register, bits 2 and 1 read 0;               **
**  - a 10 Hz setting pulse clocks all time registers together and sets  **
**    the data-changed flag; clock stop = 1 halts timing and resets the  **
**    tenths and the divider, 0 starts it again;                         **
**  - clock setting register: leap year counter bits 3:2 (0 = leap year, **
**    counted up as December 31 rolls into January 1), AM/PM bit 1 (0 in **
**    24-hour mode), 12/24-hour bit 0 (1 = 24-hour);                     **
**  - hours 0-23, or 1-12 with AM/PM toggling at 11:59 -> 12:00; days to **
**    28/29/30/31 by the months counter and the leap year counter;       **
**    months 1-12; years to 99, then 00; day of week 1-7, at midnight.  **
**                                                                       **
** NOT MODELLED / NOT KNOWN (each a statement, not a guess):             **
**  - Register widths: the data sheet says registers with fewer than 4   **
**    bits read 0 on the unused ones, but the widths of each register    **
**    are not in the text read; every register here keeps 4 bits.       **
**  - A register holding a value that is not a valid BCD digit (or a    **
**    tens digit past its limit): what the chip counts from there is not **
**    in the data sheet. Here a digit carries only from 9 (units) or at  **
**    the exact limit, otherwise it simply counts on (4 bits).           **
**  - Test mode (fast clocking of the registers) and the interrupt timer **
**    and its output: the panel processor programs neither (it writes   **
**    the test bit only together with clock stop, and 0 to the           **
**    interrupt register). The interrupt register is kept, the interrupt **
**    flag stays 0.                                                      **
**  - "Hours mode and AM/PM cannot be set in the same write": not        **
**    modelled, a write to the clock setting register sets all 4 bits.   **
**  - A register write in the same sysclk as a setting pulse: the write  **
**    wins here.                                                         **
**  - Power-on contents: a real chip keeps them on its battery. Here     **
**    they are the INIT_* parameters (default 1979-01-01 00:00:00,       **
**    3 years after a leap year, 24-hour mode, clock running) - the same **
**    moment as half-day 0 of the ND-100 clock format.                   **
**                                                                       **
** Ronny Hansen                                                          **
***************************************************************************/

module MM58274 #(
    parameter integer TENTH_CYCLES = 10_000_000,  //! sysclk cycles per 100 ms setting pulse
    parameter [7:0] INIT_YEAR   = 8'h79,          //! BCD
    parameter [7:0] INIT_MONTH  = 8'h01,
    parameter [7:0] INIT_DAY    = 8'h01,
    parameter [7:0] INIT_HOUR   = 8'h00,
    parameter [7:0] INIT_MINUTE = 8'h00,
    parameter [7:0] INIT_SECOND = 8'h00,
    parameter [3:0] INIT_SETTING = 4'b1101        //! leap counter 3, AM/PM 0, 24-hour mode
) (
    input            sysclk,
    input      [3:0] ADDR,    //! register (AD3..AD0)
    input      [3:0] WDATA,   //! DB3..DB0 to write
    input            WR,      //! one sysclk: write WDATA to ADDR
    input            RD,      //! one sysclk: a read of ADDR ends (a read of 0 clears the flags)
    output reg [3:0] RDATA    //! register ADDR, read
);

  reg [3:0] r_tenths = 4'd0;
  reg [3:0] r_sec_u  = INIT_SECOND[3:0], r_sec_t = INIT_SECOND[7:4];
  reg [3:0] r_min_u  = INIT_MINUTE[3:0], r_min_t = INIT_MINUTE[7:4];
  reg [3:0] r_hour_u = INIT_HOUR[3:0],   r_hour_t = INIT_HOUR[7:4];
  reg [3:0] r_day_u  = INIT_DAY[3:0],    r_day_t  = INIT_DAY[7:4];
  reg [3:0] r_mon_u  = INIT_MONTH[3:0],  r_mon_t  = INIT_MONTH[7:4];
  reg [3:0] r_year_u = INIT_YEAR[3:0],   r_year_t = INIT_YEAR[7:4];
  reg [3:0] r_dow    = 4'd1;
  reg [1:0] r_leap   = INIT_SETTING[3:2];
  reg       r_pm     = INIT_SETTING[1];
  reg       r_24h    = INIT_SETTING[0];
  reg [3:0] r_int_reg = 4'd0;
  // control register, write side
  reg       r_test = 1'b0, r_stop = 1'b0, r_int_sel = 1'b0, r_int_stop = 1'b1;
  // control register, read side
  reg       r_dcf = 1'b0;
  wire      s_int_flag = 1'b0;          // interrupt timer not modelled

  reg [31:0] r_div = 32'd0;
  wire s_pulse = !r_stop && (r_div == TENTH_CYCLES - 1);

  // ---- read ----
  always @* begin
    case (ADDR)
      4'h0: RDATA = {r_dcf, 2'b00, s_int_flag};
      4'h1: RDATA = r_tenths;
      4'h2: RDATA = r_sec_u;
      4'h3: RDATA = r_sec_t;
      4'h4: RDATA = r_min_u;
      4'h5: RDATA = r_min_t;
      4'h6: RDATA = r_hour_u;
      4'h7: RDATA = r_hour_t;
      4'h8: RDATA = r_day_u;
      4'h9: RDATA = r_day_t;
      4'hA: RDATA = r_mon_u;
      4'hB: RDATA = r_mon_t;
      4'hC: RDATA = r_year_u;
      4'hD: RDATA = r_year_t;
      4'hE: RDATA = r_dow;
      default: RDATA = r_int_sel ? r_int_reg : {r_leap, r_pm & ~r_24h, r_24h};
    endcase
  end

  // days in the month (BCD month), the leap year counter 0 = leap year
  function [7:0] month_days(input [3:0] t, input [3:0] u, input [1:0] leap);
    reg [7:0] m;
    begin
      m = {4'd0, t} * 8'd10 + {4'd0, u};
      case (m)
        8'd4, 8'd6, 8'd9, 8'd11: month_days = 8'h30;
        8'd2:                    month_days = (leap == 2'd0) ? 8'h29 : 8'h28;
        default:                 month_days = 8'h31;
      endcase
    end
  endfunction

  wire [7:0] s_last_day = month_days(r_mon_t, r_mon_u, r_leap);

  always @(posedge sysclk) begin
    // the divider chain: one setting pulse every TENTH_CYCLES while the clock runs
    if (r_stop || s_pulse) r_div <= 32'd0;
    else                   r_div <= r_div + 32'd1;

    if (s_pulse) begin
      r_dcf <= 1'b1;
      if (r_tenths == 4'd9) begin
        r_tenths <= 4'd0;
        // ---- seconds ----
        if (r_sec_u == 4'd9) begin
          r_sec_u <= 4'd0;
          if (r_sec_t == 4'd5) begin
            r_sec_t <= 4'd0;
            // ---- minutes ----
            if (r_min_u == 4'd9) begin
              r_min_u <= 4'd0;
              if (r_min_t == 4'd5) begin
                r_min_t <= 4'd0;
                // ---- hours ----
                if (r_24h) begin
                  if (r_hour_t == 4'd2 && r_hour_u == 4'd3) begin
                    r_hour_t <= 4'd0; r_hour_u <= 4'd0;
                    // ---- midnight: day of week, days ----
                    r_dow <= (r_dow == 4'd7) ? 4'd1 : r_dow + 4'd1;
                    if ({r_day_t, r_day_u} == s_last_day) begin
                      r_day_t <= 4'd0; r_day_u <= 4'd1;
                      // ---- months ----
                      if (r_mon_t == 4'd1 && r_mon_u == 4'd2) begin
                        r_mon_t <= 4'd0; r_mon_u <= 4'd1;
                        r_leap  <= r_leap + 2'd1;
                        // ---- years ----
                        if (r_year_u == 4'd9) begin
                          r_year_u <= 4'd0;
                          r_year_t <= (r_year_t == 4'd9) ? 4'd0 : r_year_t + 4'd1;
                        end else r_year_u <= r_year_u + 4'd1;
                      end else if (r_mon_u == 4'd9) begin
                        r_mon_u <= 4'd0; r_mon_t <= r_mon_t + 4'd1;
                      end else r_mon_u <= r_mon_u + 4'd1;
                    end else if (r_day_u == 4'd9) begin
                      r_day_u <= 4'd0; r_day_t <= r_day_t + 4'd1;
                    end else r_day_u <= r_day_u + 4'd1;
                  end else if (r_hour_u == 4'd9) begin
                    r_hour_u <= 4'd0; r_hour_t <= r_hour_t + 4'd1;
                  end else r_hour_u <= r_hour_u + 4'd1;
                end else begin
                  // 12-hour mode: 1..12; 11:59 -> 12:00 toggles AM/PM, 12:59 -> 1:00
                  if (r_hour_t == 4'd1 && r_hour_u == 4'd2) begin
                    r_hour_t <= 4'd0; r_hour_u <= 4'd1;
                  end else if (r_hour_t == 4'd1 && r_hour_u == 4'd1) begin
                    r_hour_u <= 4'd2;
                    r_pm     <= ~r_pm;
                    if (r_pm) begin              // 11:59 PM -> 12:00 AM: midnight
                      r_dow <= (r_dow == 4'd7) ? 4'd1 : r_dow + 4'd1;
                      if ({r_day_t, r_day_u} == s_last_day) begin
                        r_day_t <= 4'd0; r_day_u <= 4'd1;
                        if (r_mon_t == 4'd1 && r_mon_u == 4'd2) begin
                          r_mon_t <= 4'd0; r_mon_u <= 4'd1;
                          r_leap  <= r_leap + 2'd1;
                          if (r_year_u == 4'd9) begin
                            r_year_u <= 4'd0;
                            r_year_t <= (r_year_t == 4'd9) ? 4'd0 : r_year_t + 4'd1;
                          end else r_year_u <= r_year_u + 4'd1;
                        end else if (r_mon_u == 4'd9) begin
                          r_mon_u <= 4'd0; r_mon_t <= r_mon_t + 4'd1;
                        end else r_mon_u <= r_mon_u + 4'd1;
                      end else if (r_day_u == 4'd9) begin
                        r_day_u <= 4'd0; r_day_t <= r_day_t + 4'd1;
                      end else r_day_u <= r_day_u + 4'd1;
                    end
                  end else if (r_hour_u == 4'd9) begin
                    r_hour_u <= 4'd0; r_hour_t <= r_hour_t + 4'd1;
                  end else r_hour_u <= r_hour_u + 4'd1;
                end
              end else r_min_t <= r_min_t + 4'd1;
            end else r_min_u <= r_min_u + 4'd1;
          end else r_sec_t <= r_sec_t + 4'd1;
        end else r_sec_u <= r_sec_u + 4'd1;
      end else begin
        r_tenths <= r_tenths + 4'd1;
      end
    end

    // a read of the control register clears both flags at the end of the read
    if (RD && ADDR == 4'h0) r_dcf <= 1'b0;

    // writes (after the count: a write in the same cycle wins)
    if (WR) begin
      case (ADDR)
        4'h0: begin
          r_test     <= WDATA[3];
          r_stop     <= WDATA[2];
          r_int_sel  <= WDATA[1];
          r_int_stop <= WDATA[0];
          if (WDATA[2]) r_tenths <= 4'd0;    // clock stop resets the tenths
        end
        4'h1: ;                              // tenths: read only
        4'h2: r_sec_u  <= WDATA;
        4'h3: r_sec_t  <= WDATA;
        4'h4: r_min_u  <= WDATA;
        4'h5: r_min_t  <= WDATA;
        4'h6: r_hour_u <= WDATA;
        4'h7: r_hour_t <= WDATA;
        4'h8: r_day_u  <= WDATA;
        4'h9: r_day_t  <= WDATA;
        4'hA: r_mon_u  <= WDATA;
        4'hB: r_mon_t  <= WDATA;
        4'hC: r_year_u <= WDATA;
        4'hD: r_year_t <= WDATA;
        4'hE: r_dow    <= WDATA;
        default: begin
          if (r_int_sel) r_int_reg <= WDATA;
          else begin
            r_leap <= WDATA[3:2];
            r_pm   <= WDATA[1] & ~WDATA[0];  // AM/PM is 0 in 24-hour mode
            r_24h  <= WDATA[0];
          end
        end
      endcase
    end
  end

  // test mode and the interrupt start/stop are kept but do nothing (see the header)
  wire unused_ok = &{1'b0, r_test, r_int_stop};

endmodule
