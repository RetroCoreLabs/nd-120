# ND-120 datapath latch inventory

A map of the transparent latches in the CPU datapath, and how they are
modelled.

## The latch model

`L8`/`L4`/`LATCH` are REAL transparent latches: combinational
`always @(*) if(L) reg=D` in latch mode, synthesizable `assign Q = L ? D : reg`
(mux over a sysclk-held FF) in FF mode.

A model that samples the latch enable on `sysclk`
(`always @(posedge sysclk) if(L) reg<=D`) is wrong: it samples the enable on
an unrelated clock and races the data in zero-delay sim. With that model the
console baud word reads as o5670 on an FPGA and as a stale o5660 in the
simulator, and the CPU self-test reaches STERR 18 times. With the
transparent model the self-test has 0 STERR visits in both modes and the FF
address sequence is byte-identical to the latch one.

## Datapath latches (L8 / L4 / LATCH)

### CGA_MIC — microcode / control (4)
| Latch | Register / role | Enable | Data → Output | File |
|---|---|---|---|---|
| `L8 IRLATCH` | Instruction Register | `s_ldirv` (LDIRV) | `s_cd_15_0[6:0]` → `s_ir_6_0` | `DELILAH-CPU/CGA_MIC/circuit/CGA_MIC.v` |
| `L8 WL_HI` | MASEL next-addr W (hi) | `s_mclk_n` | `s_rep_12_0[12:5]` → `s_w_12_0_out` | `DELILAH-CPU/CGA_MIC/circuit/CGA_MIC_MASEL.v` |
| `L8 WL_LO` | MASEL next-addr W (lo) | `s_mclk_n` | `s_rep_12_0[4:0]` → `s_w_12_0_out` | `DELILAH-CPU/CGA_MIC/circuit/CGA_MIC_MASEL.v` |
| `LATCH CSEL_LATCH` | Condition select (ALUCLK/CSEL) | (see file) | → `s_cond_n_out` | `DELILAH-CPU/CGA_MIC/circuit/CGA_MIC_CSEL.v` |

### CGA_MAC — memory address (6)
| Latch | Role | File |
|---|---|---|
| `L8 L_HI` / `L8 L_LO` | APOS address calc | `DELILAH-CPU/CGA_MAC/circuit/CGA_MAC_APOS_CALCA.v` |
| `L8 PCR_HI` / `L4 PCR_LO` | PCR register | `DELILAH-CPU/CGA_MAC/circuit/CGA_MAC_SEGPT_PCR.v` |
| `L8 SEG_L` | Segment | `DELILAH-CPU/CGA_MAC/circuit/CGA_MAC_SEGPT_SEG.v` |
| `L4 XPT_L` | XPT | `DELILAH-CPU/CGA_MAC/circuit/CGA_MAC_SEGPT_XPT.v` |

### CGA_WRF — write register file (4)
| Latch | Role | File |
|---|---|---|
| `L8 L_15_8` / `L8 L_7_0` | LR16 register | `DELILAH-CPU/CGA_WRF/circuit/CGA_WRF_RBLOCK_LR16.v` |
| `L8 L_PR_7_0` / `L8 L_PR_8_15` | PREG | `DELILAH-CPU/CGA_WRF/circuit/CGA_WRF_RBLOCK_PREG.v` |

## Latch primitives (Shared/ndlib)
- `L8.v`, `L4.v` — 8/4-bit transparent latch (model above).
- `LATCH.v` — 1-bit transparent latch (model above).

## Plus 9 `USE_TRANSPARENT_LATCHES` sites (latch↔FF conditional, separate from above)
8 PALs — `PAL_44302B, 44303B, 44304E, 44310D, 44401B, 45001B, 45008B, 45009B` — and
`Shared/support/AM29841.v`. `ND120_TOP.v` derives `USE_TRANSPARENT_LATCHES =
VERILATOR_SIM && !FPGA_FF_MODE`. NOTE: the PALs are hand-converted PALASM golden
source — do NOT edit them directly; any latch/FF change goes through their existing
`USE_TRANSPARENT_LATCHES` guard.
