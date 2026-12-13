// -----------------------------------------------------------------------------
// mini_ate_z1_top.sv -- PYNQ-Z1 top level for the Mini-ATE device under test
//
// The DUT (ate_dut_top) is reached only through its JTAG pins, exactly as in
// simulation. An external JTAG adapter (FT4232H channel B, OpenOCD) on the
// PMOD headers is the tester. TCK is the only clock of the DUT.
//
// The 125 MHz board clock only drives a heartbeat LED, so one can see that the
// bitstream is loaded. It never touches the DUT.
//
//   led[0]  heartbeat (about 1 Hz)            -> bitstream is running
//   led[1]  TRST# level (on = not in reset)
//   led[2]  TDO driver enabled (Shift-IR/DR), stretched so it is visible
//   led[3]  off
// -----------------------------------------------------------------------------
module mini_ate_z1_top (
  input  logic       clk_in,      // 125 MHz board clock (H16)
  input  logic       jtag_tck,
  input  logic       jtag_tms,
  input  logic       jtag_tdi,
  input  logic       jtag_trst,   // active low (TRST#)
  output logic       jtag_tdo,
  output logic [3:0] led
);

  logic tdo, tdo_en;

  ate_dut_top u_dut (
    .tck    (jtag_tck),
    .tms    (jtag_tms),
    .tdi    (jtag_tdi),
    .trst_n (jtag_trst),
    .tdo    (tdo),
    .tdo_en (tdo_en)
  );

  // TDO is always driven: a single tester on the line, no daisy chain.
  assign jtag_tdo = tdo;

  // ---- status LEDs (board clock domain) -------------------------------------
  logic [26:0] hb_q = '0;
  always_ff @(posedge clk_in) hb_q <= hb_q + 27'd1;

  logic [1:0]  en_sync_q = '0;
  logic [22:0] en_stretch_q = '0;
  always_ff @(posedge clk_in) begin
    en_sync_q <= {en_sync_q[0], tdo_en};
    if (en_sync_q[1])        en_stretch_q <= '1;
    else if (|en_stretch_q)  en_stretch_q <= en_stretch_q - 23'd1;
  end

  assign led = {1'b0, |en_stretch_q, jtag_trst, hb_q[26]};

endmodule
