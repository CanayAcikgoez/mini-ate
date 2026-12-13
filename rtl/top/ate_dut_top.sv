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

  logic scan_shift, scan_capture;
  assign scan_shift   = sel_scan & shift_dr;
  assign scan_capture = sel_scan & capture_dr;

  always_ff @(posedge tck) begin
    if (scan_shift) pi_cells_q <= {pi_cells_q[PI_W-2:0], tdi};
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

  // ---- TDO: changes on the falling edge of TCK (IEEE 1149.1) ----------------
  logic dr_so;
  always_comb begin
    if (sel_idcode)    dr_so = id_q[0];
    else if (sel_scan) dr_so = po_cells_q[PO_W-1];
    else if (sel_fi)   dr_so = fi_sr_q[0];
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
