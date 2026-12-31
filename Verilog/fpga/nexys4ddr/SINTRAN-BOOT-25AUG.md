# SINTRAN III boots on the Nexys 4 DDR (25-AUG-2026)

The first SINTRAN boot on this board, with an interactive console login the
same evening.

## Measured result

- 5 of 5 boot cycles (each = full JTAG reprogram, then `20500&` at the OPCOM
  prompt) reach the SINTRAN III banner, "SINTRAN IS RUNNING", and
  "ERS/SINTRAN III Watchdog has started".
- Banner arrives 36-48 s after `20500&`. For comparison the Tang Nano 20K
  measures 29.4 s cold - but the two figures come from different boots
  with different card cache states, so the gap is indicative only.
- Interactive login at the console works (checked by hand, 25-AUG).
- Build: `build.tcl -tclargs clk 16 ilaslim` - CPU clock 16.667 MHz,
  WNS +1.460 ns (timing met), DDR2-backed main RAM with BRAM cache.
- Console: 9600 baud, 7 data bits, even parity. A logger reading the port
  as 8N1 shows the parity bit as a set bit 7 on odd-parity characters -
  that is rendering, not corruption.

## The stale cached word, and the latched hit verdict

In `ddr2/MEM_RAM_49_DDR2.v` the cache-update qualifier must not use the live
hit signal. `hit` compares the LIVE tag-RAM output
against the latched access tag. The tag RAM re-reads every clock from the
live AA bus. When the DDR2 write strobe (`wr_edge`) lands late - stretched
cycles, refresh interleave - AA has already drifted to another line, the tag
compare falsely reads "miss", and with `wr_edge & hit` the cache update is
dropped while DDR2
takes the write. Write-through has no dirty state, so the cache then serves
one stale word forever. Refresh alignment varies per boot, so the
corrupt word differs from boot to boot: quiet spin hangs, ERRFATAL with
varying L registers, or a silent WAIT, all from the same bitstream.

The design latches the hit verdict when the address is checked, and uses the
latched copy for a late write strobe (one flop):

```verilog
reg hit_q;                      // latched at A_CHK
wire whit = wr_edge & ((astate == A_CHK) ? hit : hit_q);
```

## The test

Test 6 "late-CAS write with AA drift" in
`../../../CPU-BOARD-3202/circuit/sim/MEM_RAM_49_DDR2_tb.v`
(run via `make test-ddr2ram` in that sim directory) reproduces the exact
sequence: cached word, late CAS, AA drifted off the column. Without the
latched verdict the test fails (it reads back the stale value); with it the
test passes (4048 accesses, 0 errors). `make test-memchain-ddr2` also passes.

Address split, for anyone extending the tb: word address bits
[19:10] are the ROW - word 0500020 (octal) has row 0240, column 020.

## Limits on this board

- The 5 boot cycles here prove only the boot path. Soak under SINTRAN:
  4 unattended hours at 45.45 MHz on 27-AUG-2026, 8/8 console-attention
  probes answered. SD-card WRITE workloads at speed are not proven.
- SD runs a 1-bit bus (the Tang runs 4-bit).
