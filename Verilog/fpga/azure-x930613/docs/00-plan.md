# ND-120 on the Azure FPGA card (X930613-001): design and build notes

The ND-120 for this card exists as Verilog that runs in simulation: the
whole machine boots in Verilator with its console and its disks served
through a simulated PCIe link. No bitstream has been built and nothing has
run on the card: the Quartus project stops on purpose until the PCIe hard
block, the CPU clock PLL and checked pins are there (step V5 below), and
Quartus Prime Standard needs a paid licence to write a bitstream. The
facts about the card itself and their sources are in
[`../README.md`](../README.md).

## Open questions: what is not verified on the card and the host

1. **The host PC.** The card's x16 edge connector is two Gen3 x8 links, so
   the host slot must split into x8+x8 (bifurcation). As an example, the
   ASUS PRIME Z690-P WIFI D4 has its CPU-connected slot
   (`PCIEX16(G5)_1`) listed as supporting **2 (X8+X8)**
   bifurcation in ASUS's own "Intel 600 Series" bifurcation
   table (linked from ASUS support FAQ #1037507; the E19403 user manual
   agrees), and its chipset-connected slots are
   electrically x4-only - not sufficient for this
   card's dual-x8 requirement. ASUS frames bifurcation around their
   Hyper M.2 card, not a generic PCIe device. Whether this card negotiates
   correctly across that split is not tested: electrically it should
   (x8/x8 is standard PCIe).
2. **The card's specs.** There is no primary source beyond what is
   cross-checked in `../README.md`; `ruurdk/pp-sp-reference-design` has an
   FPGA pinout (see Links in `../README.md`).
3. **Quartus Prime Standard.** Quartus
   Lite does not list this Stratix V part. The
   official Docker image `alterafpga/quartus-std:25.1std-all` (5.64 GB),
   queried directly (`get_family_list` in `quartus_sh`), has only
   **Cyclone V** and **MAX 10** device files installed despite the "-all"
   name - zero Stratix V
   parts (`STRATIXV_COUNT: 0`, measured). No `stratixv` tag exists on
   Docker Hub for this image either (only `-all`, `-cyclonev`,
   `-max10`). The native Windows/Linux
   Quartus Prime Standard installer lets you pick device-support
   packages at install time - the standard path to get
   Stratix V; it is not tried here.
4. **Onboard NOR flash size** - not verified (see README). It decides
   whether persistent (power-on) configuration is possible at all, or
   whether every power-up starts with a fresh JTAG load.
5. **The community JTAG tooling** (`ruurdk/storey-peak`,
   j-marjanovic's FT232H-as-JTAG work) is not tried here.

## Building the bitstream

- The Quartus Prime Standard project in this folder targets a
  standard-catalog stand-in for the real custom marking `5SGSKF40I3LNAC`.
  **The stand-in is `5SGSMD5K2F40I3L`** (in `nd120_azure.qsf`) - the
  slower speed grade, so timing that passes has margin on the real chip.
  It is not checked against the card. The background: the reference design's `.qsf` uses
  `5SGSMD5K1F40C1` (speed grade 1, commercial), devops.lol chose
  `5SGSMD5K2F40I3L` (speed grade 3, industrial - the same `I3L` ending as
  the real marking).
  Comparison and why speed grade 3 is the safer timing choice:
  [`01-prior-work.md`](01-prior-work.md), "The two stand-in parts compared".
- **Second PCIe hard IP is deliberately disabled by Quartus's stock
  device database for this part** (confirmed, `ruurdk/sv_second_pcie_hip`
  README) - Microsoft had it fused/flagged off. Getting the full
  bifurcated x8+x8 (not just one x8 link) requires an `LD_PRELOAD` shim
  that patches a symbol in `libddb_dev.so` to force global ID `1174964`
  ("forbidden PCIe block") to report enabled, then launching Quartus
  itself under that preload. Source + working C code:
  <https://github.com/ruurdk/sv_second_pcie_hip> (Linux) /
  `sv_second_pcie_hip_windows` (Windows variant, not tried here). The
  patch is not tried here either.
- **THE BITSTREAM NEEDS A PAID LICENCE - no free route was found.**
  Quartus works in two stages: (1) synthesis, fitting and timing, which
  show whether the design fits and is fast enough; (2) the Assembler,
  which writes the *programming files* - the `.sof` the Programmer loads
  over JTAG, and `.pof`/`.jic` for flash. Without stage 2 there is nothing
  to load into the card. What the sources say:
  - Altera's own download page: Quartus Prime Standard "requires a paid
    license" and is the edition that lists Stratix V. Lite (free) stops at
    Cyclone V / MAX 10 / Cyclone 10; Pro's free mode covers Cyclone 10 GX
    only.
  - Price: the Standard-only licence (`SW-QUARTUS-SE-FIX`, the old
    "USD 2,995" figure) was replaced by one bundled part, **SW-ONE-QUARTUS**
    (Standard + Pro + the Questa simulator), USD 3,645 "subject to change",
    per Intel's product change notice PCN118401. Fixed (one machine)
    or floating is chosen after buying. No rule was found that stops a
    private person from buying it.
  - The software itself is a free download (Standard 25.1, Windows and
    Linux, with Stratix V device support). Only the licence costs money.
  - The 30-day evaluation does stage 1 but not stage 2 (see below).
  - None of the hobbyist write-ups for this card (devops.lol, j-marjanovic,
    `ruurdk/storey-peak`) say which licence they used. devops.lol only says
    "installed Quartus Prime Standard edition, as Lite and Pro don't
    support this Stratix V part".
  - No free hobbyist licence for Standard was found, and no way to make a
    `.sof` without one.
  - Evaluation mode refuses with "Can't generate programming files because
    you are currently using the Quartus II software in Evaluation Mode"
    (warning 292011, forum quote). The `_time_limited.sof` files some
    people get are OpenCore Plus - a trial of an IP core inside an
    otherwise licensed design - and do not help with an unlicensed device.
  - **Academic programme:** only faculty and staff of a university,
    college or non-profit research institute can join, with an academic
    e-mail address; students cannot be members, and the licence is for
    non-commercial use. No route for alumni, self-learners or hobbyists
    was found. Whether it covers Stratix V programming files was not
    confirmed. (An Intel forum post says academics can also ask
    Microsoft's academic programme for the Catapult boards themselves.)
  - **Dev-kit licences:** Stratix V kits shipped with a one-year
    "Development Kit Edition" licence. Buyers of second-hand kits report
    that the licence form rejects their kit's serial number. Whether such
    a licence works for another board than the kit's own was not found.
  - **Old licences:** a bought licence keeps working for every Quartus
    released before its maintenance end date (Intel staff); one with an
    expiry date in the file stops on that date. It is tied to the buyer's
    account; no official second-hand transfer was found.
  - **Old free Web Edition:** forum answers say it never supported any
    Stratix part. The last Quartus with Stratix V is said to be
    Standard 20.1 (forum post) - not checked against the 25.1 download,
    which lists Stratix V.
  - **Open source:** no Stratix V bitstream documentation project (like
    Mistral for Cyclone V) was found; Intel calls the format proprietary.
  - **Not found at all:** cloud machines with Quartus already licensed,
    a build-for-hire service, a monthly or short-term licence, a startup
    or hobbyist price after the Altera spin-off.
  - **Other routes looked at:**
    - Intel DevCloud (remote machines with licensed tools) was shut down
      on 31-OCT-2024, and had Arria 10 / Stratix 10 only, no Stratix V.
    - An Azure Marketplace image with Quartus **Pro** existed (bring your
      own licence, or pay as you go); nothing shows it ever covered
      Standard or Stratix V, or that it still exists. Nothing found for
      AWS, Nimbix or Plunify.
    - Altera's free licences today: Lite, Pro for Cyclone 10 GX, Agilex 5
      E-Series and Agilex 3, the Questa Starter simulator. No Stratix V,
      no hobbyist or open-source programme.
    - Evaluation extensions: Altera staff say it "cannot be extended". A
      forum mention of a "90-Day Evaluation License" was not confirmed,
      and nothing says it can write programming files.
    - Kit licences are "valid only for one year"; kits sold today (e.g.
      Arria 10 SoC) carry Pro licences, which cannot target Stratix V.
    - Microsoft's Catapult academic programme (around 2015) gave
      researchers free time on Stratix V Catapult machines at TACC (UT
      Austin), "plus a development kit and tools", by a one-page proposal
      to catapult@microsoft.com. Not found: whether it still runs, takes
      people outside a university, or lets a `.sof` be taken away.
    - Not tried: asking a distributor (Arrow, Macnica) for a quote or a
      shorter licence.

  - **Reverse engineering / open-source tools: nothing for Stratix V.**
    - No project documents the bitstream of Stratix V, Stratix IV, Arria V
      or Arria 10. Mistral ([github.com/Ravenslofty/mistral](https://github.com/Ravenslofty/mistral),
      [docs](https://prjmistral.readthedocs.io/en/latest/cyclonev_fpga.html))
      covers Cyclone V only and says nothing about other families. Whether
      Arria V or Stratix V share Cyclone V's layout is not known either way.
    - The nearest academic work is a 2013 paper that recovered the Stratix
      II bitstream ENCRYPTION key ([doi 10.1145/2435264.2435282](https://unpaywall.org/10.1145%2F2435264.2435282)),
      not the fabric layout. A Cyclone IV project credits Mistral's method
      ([Cyclone_CRAM_Mapper](https://github.com/14sea/Cyclone_CRAM_Mapper)).
    - nextpnr lists no Stratix or Arria ([README](https://foss-fpga-tools.googlesource.com/third_party/nextpnr/+show/HEAD/README.md)).
    - Hybrid flow (yosys synthesis, Quartus place-and-route) does not
      help: an Intel article (the page now
      redirects to a 404) says every Quartus process checks the licence,
      naming Analysis & Synthesis, the Assembler and the timing analyser
      ([000083874](https://www.intel.com/content/www/us/en/support/programmable/articles/000083874.html)).
    - Changing RAM contents without recompiling (`quartus_cdb
      --update_mif`) ends with the Assembler writing the `.sof` again
      ([Intel doc](https://intel.com/content/www/us/en/docs/programmable/683325/18-1/update-memory-contents-without-recompiling.html)),
      so it needs the licence too (expected, not stated by a source).
    - What IS free: the stand-alone Programmer, incl. "Convert Programming
      Files" (`quartus_cpf`, `.sof` -> `.rbf`/`.jic`)
      ([stand-alone Programmer](https://www.intel.com/content/www/us/en/docs/programmable/683528/18-1/stand-alone-programmer.html),
      [quartus_cpf](https://www.intel.com/content/www/us/en/docs/programmable/683039/25-1/quartus-cpf-command-line-tool.html),
      [Macnica FAQ](https://www.macnica.co.jp/en/business/semiconductor/support/faqs/intel/91873/)).
      So once ONE licensed build exists, loading it and converting it for
      flash needs no licence. Not checked: that the stand-alone
      Programmer handles Stratix V.

  - What the people who programmed these cards did, in detail (devices
    chosen, tools, pin and clock facts, problems): `01-prior-work.md`. None
    of them says which licence they used.
  - A Docker container does not change any of this; the licence rules are
    the same inside it.

  **Consequence for this board:** for a hobbyist without a licence, the
  card can be SIMULATED and its design checked for fit and timing (the
  evaluation), but a bitstream cannot be produced. Every other board in
  this repo builds with free tools; this one does not. Getting a
  bitstream needs a bought licence (SW-ONE-QUARTUS, about USD 3,645),
  an academic licence held by a university staff member, or someone who
  already holds a licence running the final step. The sources for every
  point above are in the Links table of [`../README.md`](../README.md).
- **The 30-day evaluation**, from an
  official Altera distributor's FAQ (Macnica), not from Altera's own page:
  *"A free 30-day evaluation of all the features of Quartus
  Prime Standard Edition"* - the evaluation
  unlocks the full feature set, not just synthesis/fitter/timing. The
  only thing blocked: *"generation of files for programming is not
  supported"* (no `.sof`/`.pof`/`.jic` output). **"The evaluation
  function cannot be reused on the same computer"** - the 30-day clock
  is a one-time thing per machine.
  Not confirmed: whether device-family selection or the second-HIP
  `LD_PRELOAD` unlock are themselves licence-gated - no source
  states this either way.
  None of the primary hobbyist sources (j-marjanovic's blog
  series, devops.lol) mention licensing anywhere, so it is not known
  whether they used a paid licence, a
  work licence, or ran unlicensed.
- **There is no open-source alternative to Quartus for this
  chip.** Of Yosys's two Intel/Altera synthesis backends,
  `synth_intel` covers only MAX 10/Cyclone 10 LP/Cyclone
  IV(E); `synth_intel_alm` (the modern ALM-architecture backend) covers
  **Cyclone V only** - Stratix V isn't in either device list, and neither
  backend has an open-source place-and-route step behind it (no
  `nextpnr` integration for Altera, unlike the Tang Nano's
  yosys+nextpnr+apicula Gowin flow). None of the
  hobbyist sources use or mention an open-source alternative -
  OpenOCD appears only as the FT232H JTAG initializer, not a
  synthesis/PnR substitute. LiteX is a SoC
  build-automation framework, not a synthesis/PnR replacement - its own
  Altera backend still calls out to Quartus, so it doesn't avoid the
  licensing requirement either. **Quartus Prime Standard is the
  only road to synthesizing anything for this chip.**
- **Quartus versions** seen in use by the hobbyist repos:
  `$HOME/altera/15.0/quartus/linux64` and
  `/opt/intelFPGA/19.1/quartus/linux64` paths appear in
  `jtag-quartus-ft232h`'s README - so 15.0 and 19.1 are versions known to
  work for them, not necessarily the newest 25.1.
- The shared Verilog tree is used unchanged
  (`Verilog/DELILAH-CPU/`, `Verilog/CPU-BOARD-3202/`, etc.) - only the
  board-specific top level and the Quartus IP instantiation live here, the same
  split every other board folder follows.
- Two vendor-specific hard blocks on this board
  have no counterpart on any other board in this repo: the **PCIe hard IP** (Gen3 x8;
  only one of the two bifurcated links needs to be brought up first) and
  a **DDR3 EMIF/UniPHY core** for the 9-chip, 72-bit ECC memory (see
  README for the chip list). Neither is generated; the ND-120 build does
  not use the DDR3 (`02-ddr3.md`).

## Flash (load the bitstream)

Not tried here: there is no bitstream to load.

- Quartus does not recognize the onboard FTDI FT232H as a USB-Blaster
  out of the box. The recipe from
  `ruurdk/jtag-quartus-ft232h`'s own README (Linux): (1) run **OpenOCD
  once** to initialize the FT232H's MPSSE mode
  (`openocd -f interface/ftdi/um232h.cfg -c "adapter speed 2000;
  transport select jtag; jtag newtap auto0 tap -irlen 10 -expected-id
  0x029070dd; init; exit;"`), which also confirms the JTAG IDCODE
  `0x029070dd` matches this Stratix V part; (2) build and copy
  `libjtag_hw_otma.so` into Quartus's `linux64` plugin directory; (3) add
  a udev rule (vendor `0403`, product `6014`) so the USB device is
  accessible without root. A Windows variant
  (`jtag-quartus-ft232h-windows`) exists too.
- A JTAG `.sof` load is **volatile** - gone at power-cycle, same as
  every other board here. Whether a persistent (power-on) config path
  exists depends on open question 4 above (flash size not verified).

## Console over PCIe

This board has no UART. Every other
target in this repo uses a direct UART; on this card OPCOM's usual direct-UART path
has nowhere to attach (see the GPIO note in the README), so the console
rides PCIe:

- FPGA side: a small register block behind the PCIe hard IP's BAR
  (`rtl/nd_pcie_console.v`, step V1; the register layout is in the file
  header).
- Host side: a small Windows/Linux program that maps the BAR and
  bridges it to a terminal (a telnet port a terminal program such as
  RetroTerm can open). It is not written (step V6).
- The `corundum` project (referenced in corundum#213, which documents
  this exact card) has a PCIe driver stack for Storey
  Peak-class cards.

## Design choices

- **Console over PCIe.** The PC reads and writes a small register block
  behind a PCIe BAR; a small PC program turns it into a telnet port.
  There is no serial wire through the QSFP cage.
- **Main memory: 2 MB in block RAM - the board is built as the 2 MB
  variant of the 3202D.** Real boards came with 2, 4 or 6 MB (the size
  display described in `CPU-BOARD-3202/circuit/MEM_ADEC_45.v`); the repo's
  address-decode PALs are the 4 MB programming. Block RAM cannot hold 4 MB
  safely (about 1,920 of the stand-in part's 2,014 RAM blocks, a claimed
  figure), and a memory smaller than what the board answers for wraps high
  addresses onto low memory - which forbids SINTRAN (as on the Nexys and
  the MiSTer). So the decode answers for 2 MB only (`ND120_ONBOARD_2MB` in
  `PAL/PAL_44445B.v`, `PAL/PAL_44446B.v` and their `_D` copies) and the
  block RAM holds all of it: one bank of 1M words
  (`ND120_BLOCKRAM_ADDR_BITS=20`, `ND120_BLOCKRAM_BANK_SLOTS=1`), about
  1,024 RAM blocks. **The 2 MB equations are DERIVED, not from a PAL dump**:
  each address term of the decode covers one 2 MB block (the original
  listing's own chopped comments say so), and the 2 MB form keeps the
  first. Checked by `PAL/sim test-44445b-d-2mb` / `test-44446b-d-2mb`
  against an independent golden model. Whether the custom part has the
  stand-in's RAM is not checked. The card's DDR3 is not used.
- **Disks are served by the PC.** Same split as the MiSTer: the
  MiSTer's `nd_storage_hps.v` / `nd_storage_mister_devices.v` answer the ND
  floppy, Winchester and tape controllers unchanged; on the MiSTer the ARM
  serves the image files through `hps_io`'s block interface, here the PC
  serves them through a PCIe block that presents the same interface.

Every vendor block (PLL, PCIe hard IP) sits behind a thin
wrapper module with a plain simulation model, so everything below runs in
iverilog/Verilator without Quartus.

## What exists and how to test it (steps V1-V6)

| Step | File(s) | What | Test |
|---|---|---|---|
| V1 | `rtl/nd_pcie_console.v` | The console block: two byte queues and a status register behind the PCIe BAR. | `make -C sim test-console` |
| V2 | `rtl/nd_pcie_storage.v` | The disk block: presents the MiSTer block interface to the ND storage devices, served by the PC. | `make -C sim test-storage` |
| V3 | `rtl/pcie_bar_bus.v`, `rtl/pcie_hip_wrap.v` | The 4 KB window split (console at 0o0000, disks at 0o1000) and the PCIe wrapper. | `make -C sim test-bar` |
| V4 | `rtl/nd120_azure_top.v` | The machine top. | `make -C sim vtest`, `make -C sim vtest-disk` |
| V5 | `nd120_azure.qpf`/`.qsf`/`.sdc`, `files.qip` | The Quartus project (file list `files.qip` shared with the Verilator test; the board is in `Verilog/HIERARCHY.md`). Not built: the PCIe hard block `nd120_azure_pcie_ip` (the project stops on its absence, on purpose), a PLL from the 125 MHz oscillator for clk_cpu, and pins checked against the card (the known ones are in the `.qsf`, commented out). | a Quartus compile and fit report - needs the paid licence |
| V6 | PC program | Maps the BAR; console -> telnet port; serves image files to V2. Not written. | needs the card |

The register layouts of V1-V3 are in the file headers; their tests
(`make -C sim all`) are in the global suite.

**The whole machine boots in Verilator** (`rtl/nd120_azure_top.v`,
`make -C sim vtest`, about 2 minutes, a system gate in `make test-full`):
MOPC's `#` arrives through the PCIe console, and a RETURN typed through
it gets a new `#`.

- **A floppy boot through the PC works** (`make -C sim vtest-disk`, also in
  `make test-full`): the bench serves the runSim floppy gate's image on
  slot 0, types `1560&` through the PCIe console, and the CPU's floppy
  controller reads block 0 from the PC; the boot program lands at 0o2000
  and runs (0o77 stored at 0o2012). Serving zeros instead makes it fail.
  Not tested on this top: the Winchester, the tape, any WRITE to an
  image, and a SINTRAN boot (it needs a full SINTRAN image served by the PC
  and minutes of simulated time).
- The 2 MB limit is checked in the PAL tests, not by the machine test:
  MOPC does not touch memory above 2 MB.
- `pcie_hip_wrap.v` has only its simulation version working
  (`ND120_AZURE_SIM_PCIE`). The real-card version names
  `nd120_azure_pcie_ip`, the Quartus-generated PCIe block of V5; without
  it a real-card build stops with "module not found". Its port names are
  not checked against a generated module.
- The disk test proves the block against a simulated PC that follows the
  register recipe. Whether a real PC program (V6) can poll fast enough is
  not measured; nd_storage_hps has no timeout, so a slow PC only makes the
  disks slow.
- The console queue's 512 bytes are a choice, not a measurement. If the PC
  falls behind, ERRS[0] says bytes were lost.
