// -----------------------------------------------------------------------------
// mac8_scan.sv -- DUT with full-scan state register
//
// Every state flip-flop gets a scan multiplexer (mux-D scan cell):
//
//   se = 0 : state <= state_d            (functional / capture cycle)
//   se = 1 : state <= {state[N-2:0], si} (shift one position, scan in at bit 0)
//
// so = state[N-1]. The register only moves when ce = 1, so the test
// controller decides exactly which clock edges are shift or capture cycles.
// This is the RTL equivalent of what a scan-insertion tool (e.g. DFT Compiler)
// does on the netlist.
// -----------------------------------------------------------------------------
module mac8_scan #(
  localparam int PI_W = 19,
  localparam int ST_W = 29,
  localparam int PO_W = 37
) (
  input  logic            clk,
  input  logic            rst_n,     // asynchronous, active low
  input  logic            ce,        // clock enable for the state register
  input  logic            se,        // scan enable
  input  logic            si,        // scan in
  output logic            so,        // scan out
  input  logic [PI_W-1:0] pi_i,
  input  logic [9:0]      fi_cfg_i,  // hardware fault injection (mac8_core), 0 = none
  output logic [PO_W-1:0] po_o,
  output logic [ST_W-1:0] state_o    // for debug / the testbench only
);

  logic [ST_W-1:0] state_q, state_d;

  mac8_core u_core (
    .pi_i      (pi_i),
    .state_q_i (state_q),
    .fi_cfg_i  (fi_cfg_i),
    .state_d_o (state_d),
    .po_o      (po_o)
  );

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n)      state_q <= '0;
    else if (ce) begin
      if (se)        state_q <= {state_q[ST_W-2:0], si};
      else           state_q <= state_d;
    end
  end

  assign so      = state_q[ST_W-1];
  assign state_o = state_q;

endmodule
