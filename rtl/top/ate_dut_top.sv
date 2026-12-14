// -----------------------------------------------------------------------------
// ate_dut_top.sv -- the chip as the tester sees it: DUT + scan + JTAG
//
// Only the four JTAG pins (plus optional TRST) reach the outside world. All
// test access goes through the TAP. Everything runs on TCK.
//
// Instructions (IR_W = 4)
//   0001 IDCODE     32-bit ID register (selected after reset)
//   0010 SCAN       test chain: PI cells -> DUT scan chain -> PO cells
//   0011 DUT_RESET  holds the DUT state register in reset while active
//   0100 FI_CFG     10-bit fault injection register {en, value, site[2:0], bit[4:0]}
//                   Capture-DR reads the active setting, Update-DR applies the
//                   shifted one. Cleared by TRST# and Test-Logic-Reset, so a
//                   TAP reset always returns to the fault-free DUT.
//   0101 MBIST      48-bit memory BIST register (rtl/bist/mbist.sv). Update-DR
//                   with bit 0 = 1 starts algorithm bits [2:1]; Capture-DR
//                   reads the status. The BIST runs on TCK, so the tester
//                   gives it clocks in Run-Test/Idle (RUNBIST style).
//   0110 MFI_CFG    24-bit memory fault injection register (mbist.sv),
//                   cleared like FI_CFG
//   0111 LBIST      48-bit logic BIST register (rtl/bist/lbist.sv). Update-DR
//                   with bit 0 = 1 starts npat = bits [16:1] patterns;
//                   Capture-DR reads {patterns done, signature, busy, done}.
//                   While it runs, the LBIST controller drives the scan chain.
//   1111 BYPASS     1-bit bypass register
//   others          behave like BYPASS
//
// Test chain for SCAN (length CHAIN_W = PI_W + ST_W + PO_W = 85)
//
//   TDI -> pi_cells[0] ... pi_cells[18] -> DUT si .. so -> po_cells[0] ... po_cells[36] -> TDO
//
//   Shift-DR   : the whole chain shifts one bit per TCK (DUT with se = 1)
//   Capture-DR : ONE functional clock for the DUT (se = 0, state <= next state
//                computed from the PI cells) and the PO cells capture the DUT
//                outputs. The PI cells keep their value.
//
// So one scan test pattern is: Shift-DR (load PI values + state), Capture-DR
// (apply one clock), Shift-DR (unload response while loading the next one).
// The PI cells drive the DUT inputs directly while shifting. That is allowed:
// the DUT state register only moves as a shift register then, and the PO
// cells ignore the DUT outputs outside Capture-DR.
// -----------------------------------------------------------------------------
module ate_dut_top #(
  parameter logic [31:0] IDCODE = 32'h1A7E_0001  // ver 1, part 0xA7E0, no JEDEC mfr, LSB 1
) (
  input  logic tck,
  input  logic tms,
  input  logic tdi,
  input  logic trst_n,
  output logic tdo,
  output logic tdo_en
);

  localparam int PI_W    = 19;
  localparam int ST_W    = 29;
  localparam int PO_W    = 37;
  localparam int CHAIN_W = PI_W + ST_W + PO_W;

  localparam logic [3:0] I_IDCODE    = 4'b0001;
  localparam logic [3:0] I_SCAN      = 4'b0010;
  localparam logic [3:0] I_DUT_RESET = 4'b0011;
  localparam logic [3:0] I_FI_CFG    = 4'b0100;
  localparam logic [3:0] I_MBIST     = 4'b0101;
  localparam logic [3:0] I_MFI_CFG   = 4'b0110;
  localparam logic [3:0] I_LBIST     = 4'b0111;
  localparam logic [3:0] I_BYPASS    = 4'b1111;

  // ---- TAP -------------------------------------------------------------------
  logic [3:0] ir;
  logic       ir_so, tlr, rti, capture_dr, shift_dr, update_dr, shift_ir;
  logic [3:0] tap_state;

  jtag_tap #(.IR_W(4), .IR_RESET(I_IDCODE)) u_tap (
    .tck          (tck),
    .tms          (tms),
    .tdi          (tdi),
    .trst_n       (trst_n),
    .ir_o         (ir),
    .ir_so_o      (ir_so),
    .tlr_o        (tlr),
    .rti_o        (rti),
    .capture_dr_o (capture_dr),
    .shift_dr_o   (shift_dr),
    .update_dr_o  (update_dr),
    .shift_ir_o   (shift_ir),
    .state_o      (tap_state)
  );

  logic sel_idcode, sel_scan, sel_dutrst, sel_fi;
  assign sel_idcode = (ir == I_IDCODE);
  assign sel_scan   = (ir == I_SCAN);
  assign sel_dutrst = (ir == I_DUT_RESET);
  assign sel_fi     = (ir == I_FI_CFG);

  // ---- FI_CFG: fault injection register ------------------------------------
  logic [9:0] fi_sr_q;    // shift stage
  logic [9:0] fi_cfg_q;   // active setting (update stage)
  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) begin
      fi_sr_q  <= '0;
      fi_cfg_q <= '0;
    end else if (tlr) begin
      fi_cfg_q <= '0;
    end else if (sel_fi) begin
      if (capture_dr)     fi_sr_q  <= fi_cfg_q;
      else if (shift_dr)  fi_sr_q  <= {tdi, fi_sr_q[9:1]};
      else if (update_dr) fi_cfg_q <= fi_sr_q;
    end
  end

  // ---- MFI_CFG: memory fault injection register ------------------------------
  logic sel_mbist, sel_mfi, sel_lbist;
  assign sel_mbist = (ir == I_MBIST);
  assign sel_mfi   = (ir == I_MFI_CFG);
  assign sel_lbist = (ir == I_LBIST);

  logic [23:0] mfi_sr_q, mfi_cfg_q;
  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) begin
      mfi_sr_q  <= '0;
      mfi_cfg_q <= '0;
    end else if (tlr) begin
      mfi_cfg_q <= '0;
    end else if (sel_mfi) begin
      if (capture_dr)     mfi_sr_q  <= mfi_cfg_q;
      else if (shift_dr)  mfi_sr_q  <= {tdi, mfi_sr_q[23:1]};
      else if (update_dr) mfi_cfg_q <= mfi_sr_q;
    end
  end

  // ---- MBIST ------------------------------------------------------------------------
  logic [47:0] mbist_sr_q, mbist_status;
  logic        mbist_start_q, mbist_busy;
  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) begin
      mbist_sr_q    <= '0;
      mbist_start_q <= 1'b0;
    end else begin
      mbist_start_q <= sel_mbist & update_dr & mbist_sr_q[0];
      if (sel_mbist) begin
        if (capture_dr)    mbist_sr_q <= mbist_status;
        else if (shift_dr) mbist_sr_q <= {tdi, mbist_sr_q[47:1]};
      end
    end
  end

  mbist u_mbist (
    .clk       (tck),
    .rst_n     (trst_n),
    .start_i   (mbist_start_q),
    .alg_i     (mbist_sr_q[2:1]),
    .mfi_cfg_i (mfi_cfg_q),
    .status_o  (mbist_status),
    .busy_o    (mbist_busy)
  );

  // ---- LBIST register ------------------------------------------------------------------
  logic [47:0] lbist_sr_q, lbist_status;
  logic        lbist_start_q, lbist_busy, lb_shift, lb_capture, lb_chain_in;
  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) begin
      lbist_sr_q    <= '0;
      lbist_start_q <= 1'b0;
    end else begin
      lbist_start_q <= sel_lbist & update_dr & lbist_sr_q[0];
      if (sel_lbist) begin
        if (capture_dr)    lbist_sr_q <= lbist_status;
        else if (shift_dr) lbist_sr_q <= {tdi, lbist_sr_q[47:1]};
      end
    end
  end

  // ---- BYPASS ----------------------------------------------------------------
  logic bypass_q;
  always_ff @(posedge tck) begin
    if (capture_dr)    bypass_q <= 1'b0;
    else if (shift_dr) bypass_q <= tdi;
  end

  // ---- IDCODE ----------------------------------------------------------------
  logic [31:0] id_q;
  always_ff @(posedge tck) begin
    if (sel_idcode) begin
      if (capture_dr)    id_q <= IDCODE;
      else if (shift_dr) id_q <= {tdi, id_q[31:1]};
    end
  end

  // ---- SCAN: PI cells, DUT, PO cells ----------------------------------------------
  logic [PI_W-1:0] pi_cells_q;
  logic [PO_W-1:0] po_cells_q;
  logic [PO_W-1:0] dut_po;
  logic [ST_W-1:0] dut_state;
  logic            dut_so;

  // The chain is driven either by the TAP (instruction SCAN) or by the LBIST
  // controller (instruction LBIST, after its start). Never both: while LBIST
  // runs, the IR holds LBIST and sel_scan is 0.
  logic scan_shift, scan_capture, chain_in;
  assign scan_shift   = (sel_scan & shift_dr)   | lb_shift;
  assign scan_capture = (sel_scan & capture_dr) | lb_capture;
  assign chain_in     = lbist_busy ? lb_chain_in : tdi;

  always_ff @(posedge tck) begin
    if (scan_shift) pi_cells_q <= {pi_cells_q[PI_W-2:0], chain_in};
  end

  logic dut_rst_n;
  assign dut_rst_n = trst_n & ~sel_dutrst;

  mac8_scan u_dut (
    .clk     (tck),
    .rst_n   (dut_rst_n),
    .ce      (scan_shift | scan_capture),
    .se      (scan_shift),
    .si      (pi_cells_q[PI_W-1]),
    .so      (dut_so),
    .pi_i    (pi_cells_q),
    .fi_cfg_i(fi_cfg_q),
    .po_o    (dut_po),
    .state_o (dut_state)
  );

  always_ff @(posedge tck) begin
    if (scan_capture)    po_cells_q <= dut_po;
    else if (scan_shift) po_cells_q <= {po_cells_q[PO_W-2:0], dut_so};
  end

  lbist u_lbist (
    .clk         (tck),
    .rst_n       (trst_n),
    .start_i     (lbist_start_q),
    .npat_i      (lbist_sr_q[16:1]),
    .chain_out_i (po_cells_q[PO_W-1]),
    .shift_o     (lb_shift),
    .capture_o   (lb_capture),
    .chain_in_o  (lb_chain_in),
    .busy_o      (lbist_busy),
    .status_o    (lbist_status)
  );

  // ---- TDO: changes on the falling edge of TCK (IEEE 1149.1) ----------------
  logic dr_so;
  always_comb begin
    if (sel_idcode)    dr_so = id_q[0];
    else if (sel_scan) dr_so = po_cells_q[PO_W-1];
    else if (sel_fi)    dr_so = fi_sr_q[0];
    else if (sel_mbist) dr_so = mbist_sr_q[0];
    else if (sel_mfi)   dr_so = mfi_sr_q[0];
    else if (sel_lbist) dr_so = lbist_sr_q[0];
    else               dr_so = bypass_q;      // BYPASS, DUT_RESET, unknown
  end

  always_ff @(negedge tck or negedge trst_n) begin
    if (!trst_n) begin
      tdo    <= 1'b0;
      tdo_en <= 1'b0;
    end else begin
      tdo    <= shift_ir ? ir_so : dr_so;
      tdo_en <= shift_ir | shift_dr;
    end
  end

endmodule
