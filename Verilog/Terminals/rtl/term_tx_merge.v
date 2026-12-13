//============================================================================
//! term_tx_merge - the keyboard and the terminal's own replies onto one
//! transmit line.
//!
//! The TDV 2200 sends two kinds of bytes to the host on the same line: what
//! the keyboard produces, and what the terminal answers itself (the CSI 6 n
//! cursor report, terminal_ctrl_tdv.v reply_*). This puts both into one
//! console_uart_tx, one byte at a time, never two in the same clock.
//!
//!   - key_valid is the one-clock pulse of key_tdv2200 (or key_vt100). The
//!     expander pulses only after it saw key_ready high, and that byte is
//!     always taken: a key byte wins the clock.
//!   - reply_valid is held until reply_ready. The reply goes out on a clock
//!     with the UART idle and no key byte; while it waits, key_ready is low,
//!     so the expander holds its next byte back.
//!
//! Which of the two the 9 S itself sends first when both are waiting was
//! not read; the 9 S sends a reply from inside the escape-sequence routine
//! (U32 842A waits for its transmitter), so in practice the two do not meet.
//! All signals in one clock domain.
//============================================================================

`default_nettype none

module term_tx_merge (
    input  wire       key_valid,    //! one clock, from the key expander
    input  wire [7:0] key_data,
    output wire       key_ready,    //! to the key expander's out_ready

    input  wire       reply_valid,  //! held until reply_ready
    input  wire [7:0] reply_data,
    output wire       reply_ready,

    output wire       tx_valid,     //! to console_uart_tx byte_valid
    output wire [7:0] tx_data,
    input  wire       tx_ready      //! console_uart_tx ready (idle)
);

  assign key_ready   = tx_ready && !reply_valid;
  assign reply_ready = tx_ready && !key_valid;
  assign tx_valid    = key_valid || (reply_valid && tx_ready);
  assign tx_data     = key_valid ? key_data : reply_data;

endmodule

`default_nettype wire
