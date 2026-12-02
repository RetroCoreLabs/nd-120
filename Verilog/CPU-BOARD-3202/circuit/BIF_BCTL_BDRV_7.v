/**************************************************************************
** ND120 CPU, MM&M                                                       **
** BIF/BCTL/BDRV                                                         **
** BUS DRIVER                                                            **
** SHEET 7 of 50                                                         **
**                                                                       **
** Last reviewed: 22-MAR-2024                                            **
** Ronny Hansen                                                          **
***************************************************************************/

module BIF_BCTL_BDRV_7 (
    input APR_n,       //! Address Present
    input BDRY25_n,    //! Bus Data Ready (25ns delayed)
    input BDRY50_n,    //! Bus Data Ready (50ns delayed)
    input BINPUT75_n,  //! Bus Input (75ns delayed)
    input CACT_n,      //! CPU Active
    input CBWRITE_n,   //! CPU Bus Write
    input DAP_n,       //! Data Present
    input EIOD_n,      //! Enable I/O Data
    input GNT50_n,     //! Grant (50ns delayed)
    input IBDRY_n,     //! Input Bus Data Ready
    input IBREQ_n,     //! Input Bus Request
    input IOD_n,       //! IO D signal
    input MEM_n,       //! Memory
    input MIS0,        //! Microcode Misc 0 bit
    input REF_n,       //! Refresh
    input SEM_n,       //! Semaphore
    input SSEMA_n,     //! Semaphore
    input TOUT,        //! Timeout

    output BAPR_n,     //! Bus Address Present
    output BDAP_n,     //! Bus Data Present
    output BDRY_n,     //! Bus Data Ready - 74F241 3A 2Y4 driven value (meaningful only while BDRY_OE=1)
    output BDRY_OE,    //! Bus Data Ready - 74F241 3A 2Y4 output enable (TOUT); 0 = let go to the backplane
    output BERROR_n,   //! Bus Error - 74F241 3A 2Y3 driven value (meaningful only while BERROR_OE=1)
    output BERROR_OE,  //! Bus Error - 74F241 3A 2Y3 output enable (TOUT); 0 = let go to the backplane
    output BINACK_n,   //! Bus Input Acknowledge - 74F241 3A 1Y3 driven value (meaningful only while BINACK_OE=1)
    output BINACK_OE,  //! Bus Input Acknowledge - 74F241 3A 1Y3 output enable (EIOD~ low); 0 = let go to the backplane
    output BINPUT_n,   //! Bus Input
    output BIOXE_n,    //! Bus I/O Execute - 74F241 3A 1Y2 driven value (meaningful only while BIOXE_OE=1)
    output BIOXE_OE,   //! Bus I/O Execute - 74F241 3A 1Y2 output enable (EIOD~ low); 0 = let go to the backplane
    output BMEM_n,     //! Bus MEMory Reference 
    output BREF_n,     //! Bus Refresh
    output IOXERR_n,   //! I/O Execute Error
    output MOR_n,      //! Memory Error
    output OUTGRANT_n, //! Output Grant
    output OUTIDENT_n, //! Output Identify
    output SEMRQ_n     //! Semaphore Request
);


// ND-06.016.01.PDF page 140
//
// BMEM_N serves two important functions.
// It enables the memory system for further operations and ”freezes” the DMA request status on the DMA controllers
// (0=Read from MEM to BUS)
//
// The ”freezing” of the DMA request status is done to ensure a stabilized test condition for the INGRANT/OUTGRANT search chain.
// (It might happen that a DMA controller activates its request simultaneously with the reception of INGRANT.)
// That is, leading edge of BMEM_n is the last chance for a DMA request to be served by the current INGRANT/OUTGRANT search.


  /*******************************************************************************
   ** The wires are defined here                                                 **
   *******************************************************************************/
  wire s_iod_n;
  wire s_eiod_n;
  wire s_outident_n;
  wire s_bioxe_n;
  wire s_binack_n;
  wire s_ioxerr_n;
  wire s_mor_n;
  wire s_bdry_n;
  wire s_ibdry_n;
  wire s_sem_n;
  wire s_cbwrite_n;

  wire s_out_8g_6;
  wire s_gnt50;
  wire s_gnd;
  wire s_mis0_n;
  wire s_dap_n;
  wire s_ssema_n;
  wire s_cact_n;
  wire s_bmem_n;
  wire s_mem_n;
  wire s_out_2a_8;
  wire s_berror_n;
  wire s_gnt50_n;
  wire s_out_2b_8;
  wire s_ibreq;
  wire s_out_8g_3;
  wire s_ref_n;
  wire s_apr_n;
  wire s_ibreq_n;
  wire s_bdry25_n;
  wire s_bdry50_n;
  wire s_bdap_n;
  wire s_binput75_n;
  wire s_out_2b_3;
  wire s_tout;
  wire s_dap;
  wire s_out_9d_10;
  wire s_mis0;
  wire s_out_2b_6;
  wire s_1g_oe;  // 74F241 3A 1G (pin 1, active low) = EIOD~: 1 = the 1Y outputs drive
  wire s_2g_oe;  // 74F241 3A 2G (pin 19, active high) = TOUT: 1 = the 2Y outputs drive

  /*******************************************************************************
   ** Here all input connections are defined                                     **
   *******************************************************************************/
  assign s_apr_n      = APR_n;
  assign s_bdry25_n   = BDRY25_n;
  assign s_bdry50_n   = BDRY50_n;
  assign s_binput75_n = BINPUT75_n;
  assign s_cact_n     = CACT_n;
  assign s_cbwrite_n  = CBWRITE_n;
  assign s_dap_n      = DAP_n;
  assign s_gnt50_n    = GNT50_n;
  assign s_ibdry_n    = IBDRY_n;
  assign s_ibreq_n    = IBREQ_n;
  assign s_iod_n      = IOD_n;
  assign s_eiod_n     = EIOD_n;
  assign s_mem_n      = MEM_n;
  assign s_mis0       = MIS0;
  assign s_ref_n      = REF_n;
  assign s_sem_n      = SEM_n;
  assign s_ssema_n    = SSEMA_n;
  assign s_tout       = TOUT;

  /*******************************************************************************
   ** Here all output connections are defined                                    **
   *******************************************************************************/
  assign BAPR_n       = s_apr_n;
  assign BDAP_n       = s_bdap_n;
  assign BDRY_n       = s_bdry_n;
  assign BERROR_n     = s_berror_n;
  assign BINACK_n     = s_binack_n;
  assign BINPUT_n     = s_cbwrite_n;
  assign BIOXE_n      = s_bioxe_n;
  assign BIOXE_OE     = s_1g_oe;
  assign BINACK_OE    = s_1g_oe;
  assign BERROR_OE    = s_2g_oe;
  assign BDRY_OE      = s_2g_oe;
  assign BMEM_n       = s_bmem_n;
  assign BREF_n       = s_ref_n;
  assign IOXERR_n     = s_ioxerr_n;
  assign MOR_n        = s_mor_n;
  assign OUTGRANT_n   = s_out_2b_8;
  assign OUTIDENT_n   = s_outident_n;
  assign SEMRQ_n      = s_out_2a_8;

  /*******************************************************************************
   ** Here all in-lined components are defined                                   **
   *******************************************************************************/

  // Ground
  assign s_gnd        = 1'b0;

  // Signal inverters
  assign s_gnt50      = ~s_gnt50_n;
  assign s_mis0_n     = ~s_mis0;
  assign s_ibreq      = ~s_ibreq_n;
  assign s_dap        = ~s_dap_n;

  /*******************************************************************************
   ** Here all normal components are defined                                     **
   *******************************************************************************/
  OR_GATE #(
      .BubblesMask(2'b11)
  ) GATES_1 (
      .input1(s_out_2b_3),
      .input2(s_sem_n),
      .result(s_out_2b_6)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_2 (
      .input1(s_cbwrite_n),
      .input2(s_out_9d_10),
      .result(s_out_2a_8)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_3 (
      .input1(s_out_2b_6),
      .input2(s_gnt50),
      .result(s_out_2b_8)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_4 (
      .input1(s_ibreq),
      .input2(s_iod_n),
      .result(s_out_8g_3)
  );

  OR_GATE #(
      .BubblesMask(2'b11)
  ) GATES_5 (
      .input1(s_out_8g_3),
      .input2(s_mem_n),
      .result(s_out_8g_6)
  );

  AND_GATE #(
      .BubblesMask(2'b11)
  ) GATES_6 (
      .input1(s_ssema_n),
      .input2(s_cact_n),
      .result(s_out_9d_10)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_7 (
      .input1(s_dap),
      .input2(s_bdry50_n),
      .result(s_bdap_n)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_8 (
      .input1(s_ibdry_n),
      .input2(s_out_8g_6),
      .result(s_bmem_n)
  );

  NAND_GATE #(
      .BubblesMask(2'b00)
  ) GATES_9 (
      .input1(s_bdry25_n),
      .input2(s_bdry50_n),
      .result(s_out_2b_3)
  );


  /*******************************************************************************
   ** Here all sub-circuits are defined                                          **
   *******************************************************************************/

   // Refactored away the 74F241 CHIP 3A into logic

  // 74F241 3A, as drawn on sheet 7 (pins read from the 600 dpi scan):
  //   1G pin 1 = EIOD~ (active low)     2G pin 19 = TOUT (active high)
  //   1A1 2  -> 1Y1 18 OUTIDENT~        2A1 11 IOD~  -> 2Y1 9 IOXERR~
  //   1A2 4  -> 1Y2 16 BIOXE~           2A2 13 MEM~  -> 2Y2 7 MOR~
  //   1A3 6  BINPUT75~ -> 1Y3 14 BINACK~ 2A3 15 GND  -> 2Y3 5 BERROR~
  //   1A4 8  -> 1Y4 12 not connected    2A4 17 = the BERROR~ net -> 2Y4 3 BDRY~
  assign s_1g_oe = ~s_eiod_n;
  assign s_2g_oe = s_tout;

  // OUTIDENT~, IOXERR~ and MOR~ ARE pulled up on the CPU board itself: RN3 pin 10,
  // RN13 pin 6 and RN13 pin 7 (sheet 7; packs 4610X-101-102, read as 1 kOhm bussed
  // to the supply - decode not checked against a datasheet). So a let-go line reads
  // 1 on the board, and that pull-up belongs here.
  assign s_outident_n = s_1g_oe ? s_mis0   : 1'b1;  // RN3 pin 10 pull-up
  assign s_ioxerr_n   = s_2g_oe ? s_iod_n  : 1'b1;  // RN13 pin 6 pull-up
  assign s_mor_n      = s_2g_oe ? s_mem_n  : 1'b1;  // RN13 pin 7 pull-up

  // BIOXE~, BINACK~, BERROR~ and BDRY~ have NO pull-up on the CPU board (sheets 4
  // and 7 show none). These give out the driven value; the matching *_OE output
  // says whether the 74F241 drives at all. The level of a let-go line comes from
  // the BACKPLANE terminator, modelled in ONE place: Shared/support/
  // ND_BUS_TERMINATOR.v, used in ND120_CORE.v. See docs/nd-bus-termination.md.
  assign s_bioxe_n  = s_mis0_n;      // 1A2
  assign s_binack_n = s_binput75_n;  // 1A3
  assign s_berror_n = s_gnd;         // 2A3 is tied to ground
  // 2A4 reads the BERROR~ net. While 2G drives, 2Y3 drives that net to 0, so
  // 2Y4 drives 0 as well. While 2G is off, 2Y4 is off and its input is unused.
  // So the 2Y4 driven value is the 2Y3 driven value.
  assign s_bdry_n   = s_berror_n;



endmodule
