// -----------------------------------------------------------------------------
// mini_ate_ps_top.sv -- PYNQ overlay top level (phase 2c)
//
// The Zynq ARM cores are the tester. They drive the DUT's JTAG pins through an
// AXI GPIO (bit-banged from Python), see build_ps.tcl:
//
//   jtag_out[0] TCK   jtag_out[1] TMS   jtag_out[2] TDI   jtag_out[3] TRST#
//   jtag_tdo[0] TDO
//
// The DUT is the unchanged ate_dut_top. TCK comes out of a GPIO register and
// goes through a global clock buffer, so it is still the DUT's only clock.
//
//   led[0]  heartbeat from the PL clock (overlay is loaded)
//   led[1]  TRST# level
//   led[2]  TDO driver enabled (Shift-IR/DR), stretched
//   led[3]  off
// -----------------------------------------------------------------------------
module mini_ate_ps_top (
  inout  wire [14:0] DDR_addr,
  inout  wire [2:0]  DDR_ba,
  inout  wire        DDR_cas_n,
  inout  wire        DDR_ck_n,
  inout  wire        DDR_ck_p,
  inout  wire        DDR_cke,
  inout  wire        DDR_cs_n,
  inout  wire [3:0]  DDR_dm,
  inout  wire [31:0] DDR_dq,
  inout  wire [3:0]  DDR_dqs_n,
  inout  wire [3:0]  DDR_dqs_p,
  inout  wire        DDR_odt,
  inout  wire        DDR_ras_n,
  inout  wire        DDR_reset_n,
  inout  wire        DDR_we_n,
  inout  wire        FIXED_IO_ddr_vrn,
  inout  wire        FIXED_IO_ddr_vrp,
  inout  wire [53:0] FIXED_IO_mio,
  inout  wire        FIXED_IO_ps_clk,
  inout  wire        FIXED_IO_ps_porb,
  inout  wire        FIXED_IO_ps_srstb,
  output logic [3:0] led
);

  logic [3:0] jtag_out;
  logic       fclk0;
  logic       tdo, tdo_en;
  logic       tck;

  ps_gpio_wrapper u_ps (
    .DDR_addr, .DDR_ba, .DDR_cas_n, .DDR_ck_n, .DDR_ck_p, .DDR_cke, .DDR_cs_n,
    .DDR_dm, .DDR_dq, .DDR_dqs_n, .DDR_dqs_p, .DDR_odt, .DDR_ras_n, .DDR_reset_n,
    .DDR_we_n, .FIXED_IO_ddr_vrn, .FIXED_IO_ddr_vrp, .FIXED_IO_mio, .FIXED_IO_ps_clk,
    .FIXED_IO_ps_porb, .FIXED_IO_ps_srstb,
    .jtag_out (jtag_out),
    .jtag_tdo (tdo),
    .fclk0    (fclk0)
  );

  BUFG u_tck_bufg (.I(jtag_out[0]), .O(tck));

  ate_dut_top u_dut (
    .tck    (tck),
    .tms    (jtag_out[1]),
    .tdi    (jtag_out[2]),
    .trst_n (jtag_out[3]),
    .tdo    (tdo),
    .tdo_en (tdo_en)
  );

  // ---- status LEDs (PL clock) --------------------------------------------------
  logic [26:0] hb_q = '0;
  always_ff @(posedge fclk0) hb_q <= hb_q + 27'd1;

  logic [1:0]  en_sync_q = '0;
  logic [22:0] en_stretch_q = '0;
  always_ff @(posedge fclk0) begin
    en_sync_q <= {en_sync_q[0], tdo_en};
    if (en_sync_q[1])        en_stretch_q <= '1;
    else if (|en_stretch_q)  en_stretch_q <= en_stretch_q - 23'd1;
  end

  assign led = {1'b0, |en_stretch_q, jtag_out[3], hb_q[26]};

endmodule
