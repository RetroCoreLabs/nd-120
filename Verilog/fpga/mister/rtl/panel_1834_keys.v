//============================================================================
//! The six keys of the ND operator panel with the LCD (PCB 1834), taken from
//! a PC keyboard: Right Alt held + F1 .. F6.
//!
//!   Right Alt + F1 = STOP              (key 1, the leftmost)
//!   Right Alt + F2 = START / MCL       (key 2)
//!   Right Alt + F3 = STOP / LOAD       (key 3)
//!   Right Alt + F4 = TERMINATE / OPCOM (key 4)
//!   Right Alt + F5 = LOCAL / REM.      (key 5)
//!   Right Alt + F6 = LISTEN ON / OFF   (key 6, the rightmost)
//!
//! A panel key is held for as long as its F key is held, and any number of
//! them can be held together: each has its own bit. Right Alt only has to be
//! down when the F key goes down; letting Right Alt go first does not release
//! the panel key.
//!
//! `claim` is high for a keyboard event that belongs to the panel. The board
//! must keep that event away from the terminal's keyboard decoder, or the
//! terminal sends the F key's own sequence to the machine as well. The Right
//! Alt key itself is never claimed.
//!
//! With `enable` low no event is claimed and no key is held.
//!
//! Scan codes are PS/2 set 2, as MiSTer's hps_io delivers them.
//============================================================================

`default_nettype none

module panel_1834_keys (
    input wire clk,    //! the keyboard's clock
    input wire rst_n,  //! async reset, active low

    input wire enable,  //! 1 = the panel's keys are in use

    input wire       code_valid,     //! one clock per key event
    input wire [7:0] code_data,      //! the scan code
    input wire       code_release,   //! 1 = key up
    input wire       code_extended,  //! 1 = the code came with the E0 prefix

    output reg  [5:0] keys,  //! the six panel keys, 1 = held (bit 0 = STOP, the leftmost)
    output wire       claim  //! this event is the panel's: do not pass it on
);

  //! Which panel key a scan code is, 7 = none. F1..F6 = 05 06 04 0C 03 0B.
  reg [2:0] s_idx;
  always @* begin
    s_idx = 3'd7;
    if (!code_extended) begin
      case (code_data)
        8'h05:   s_idx = 3'd0;
        8'h06:   s_idx = 3'd1;
        8'h04:   s_idx = 3'd2;
        8'h0C:   s_idx = 3'd3;
        8'h03:   s_idx = 3'd4;
        8'h0B:   s_idx = 3'd5;
        default: s_idx = 3'd7;
      endcase
    end
  end
  wire s_is_fkey = (s_idx != 3'd7);
  wire s_is_ralt = code_extended && (code_data == 8'h11);

  reg r_ralt;

  //! A key down is the panel's when Right Alt is down, or when that panel key
  //! is already held (the keyboard repeats a held key). A key up is the
  //! panel's when that panel key is held.
  wire s_held = s_is_fkey && keys[s_idx];
  wire s_take = enable && code_valid && s_is_fkey && (code_release ? s_held : (r_ralt || s_held));
  assign claim = s_take;

  always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      r_ralt <= 1'b0;
      keys   <= 6'd0;
    end else begin
      if (code_valid && s_is_ralt) r_ralt <= !code_release;
      if (!enable) keys <= 6'd0;
      else if (s_take) keys[s_idx] <= !code_release;
    end
  end

endmodule

`default_nettype wire
