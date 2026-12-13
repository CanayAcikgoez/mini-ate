// -----------------------------------------------------------------------------
// mac8_core.sv -- combinational logic of the device under test (DUT)
//
// An 8x8-bit multiply-accumulate unit. This module holds ONLY combinational
// logic: it computes the next state and the primary outputs from the primary
// inputs and the current state. The state register (with scan) lives in
// mac8_scan.sv. Keeping the two apart makes the scan structure explicit.
//
// Primary inputs (PI, 19 bit)
//   a[7:0], b[7:0]  operands
//   op[1:0]         00 hold, 01 mac (acc += a*b), 10 load (acc = a*b), 11 clear
//   en              0 = hold regardless of op
//
// State (29 bit) = {ovf, cnt[7:0], acc[19:0]}
//   acc  20-bit accumulator
//   cnt  number of operations since the last load/clear (wraps)
//   ovf  sticky overflow of acc
//
// Primary outputs (PO, 37 bit) = {acc_zero, prod[15:0], acc[19:0]}
//   prod is the combinational product a*b, so the multiplier can be observed
//   directly at the outputs, not only through the accumulator.
// -----------------------------------------------------------------------------
module mac8_core
#(
  localparam int PI_W = 19,
  localparam int ST_W = 29,
  localparam int PO_W = 37
) (
  input  logic [PI_W-1:0] pi_i,
  input  logic [ST_W-1:0] state_q_i,
  input  logic [9:0]      fi_cfg_i,    // hardware fault injection, 0 = none (see below)
  output logic [ST_W-1:0] state_d_o,
  output logic [PO_W-1:0] po_o
);

  // ---- unpack ---------------------------------------------------------------
  logic [7:0]  a, b;
  logic [1:0]  op;
  logic        en;
  assign {en, op, b, a} = pi_i;

  logic [19:0] acc_q;
  logic [7:0]  cnt_q;
  logic        ovf_q;
  assign {ovf_q, cnt_q, acc_q} = state_q_i;

  // ---- fault-site nets ------------------------------------------------------
  logic [15:0] prod;      // a * b
  logic [20:0] sum;       // acc + prod, with carry
  logic [7:0]  cnt_inc;   // cnt + 1
  logic [3:0]  opdec;     // {clr, load, mac, hold}
  logic        acc_zero;

  // Hardware fault injection (also in synthesis): the tester writes
  // fi_cfg_i = {en, value, site[2:0], bit[4:0]} through the JTAG instruction
  // FI_CFG. With en = 1, bit 'bit' of fault-site net 'site' is forced to
  // 'value' (stuck-at). Site numbers are the same as fi_pkg::fi_site_e.
  // With fi_cfg_i = 0 every net passes unchanged.
  function automatic logic [31:0] hw_fi(input logic [31:0] v, input logic [2:0] site,
                                        input logic [9:0] cfg);
    logic [31:0] r;
    r = v;
    if (cfg[9] && cfg[7:5] == site) r[cfg[4:0]] = cfg[8];
    return r;
  endfunction

  logic [31:0] prod_w, sum_w, cnt_w, opdec_w, zero_w;

`ifdef SYNTHESIS
  always_comb begin
    prod_w  = hw_fi(32'(16'(a) * 16'(b)), 3'd0, fi_cfg_i);
    sum_w   = hw_fi(32'({1'b0, acc_q} + {5'b0, prod_w[15:0]}), 3'd1, fi_cfg_i);
    cnt_w   = hw_fi(32'(cnt_q + 8'd1), 3'd2, fi_cfg_i);
    opdec_w = hw_fi(32'(!en          ? 4'b0001 :
                        (op == 2'b01) ? 4'b0010 :
                        (op == 2'b10) ? 4'b0100 :
                        (op == 2'b11) ? 4'b1000 : 4'b0001), 3'd3, fi_cfg_i);
    zero_w  = hw_fi(32'(acc_q == 20'd0), 3'd4, fi_cfg_i);
  end
`else
  // Simulation: the same nets additionally pass the simulation-only
  // injector fi_pkg, which the testbench sets directly (no JTAG needed).
  import fi_pkg::*;
  always_comb begin
    // 16'() first: inside a cast the product is self-determined, a*b alone
    // would be cut to 8 bit.
    prod_w  = fi(hw_fi(32'(16'(a) * 16'(b)), 3'd0, fi_cfg_i), FI_PROD);
    sum_w   = fi(hw_fi(32'({1'b0, acc_q} + {5'b0, prod_w[15:0]}), 3'd1, fi_cfg_i), FI_SUM);
    cnt_w   = fi(hw_fi(32'(cnt_q + 8'd1), 3'd2, fi_cfg_i), FI_CNTINC);
    opdec_w = fi(hw_fi(32'(!en          ? 4'b0001 :
                           (op == 2'b01) ? 4'b0010 :
                           (op == 2'b10) ? 4'b0100 :
                           (op == 2'b11) ? 4'b1000 : 4'b0001), 3'd3, fi_cfg_i), FI_OPDEC);
    zero_w  = fi(hw_fi(32'(acc_q == 20'd0), 3'd4, fi_cfg_i), FI_ZERO);
  end
`endif
  assign prod     = prod_w[15:0];
  assign sum      = sum_w[20:0];
  assign cnt_inc  = cnt_w[7:0];
  assign opdec    = opdec_w[3:0];
  assign acc_zero = zero_w[0];

  // ---- next state -----------------------------------------------------------
  logic [19:0] acc_d;
  logic [7:0]  cnt_d;
  logic        ovf_d;

  always_comb begin
    acc_d = acc_q;
    cnt_d = cnt_q;
    ovf_d = ovf_q;
    case (1'b1)   // not "unique": an injected fault may break the one-hot code
      opdec[1]: begin                         // mac
        acc_d = sum[19:0];
        cnt_d = cnt_inc;
        ovf_d = ovf_q | sum[20];
      end
      opdec[2]: begin                         // load
        acc_d = {4'b0, prod};
        cnt_d = 8'd1;
        ovf_d = 1'b0;
      end
      opdec[3]: begin                         // clear
        acc_d = '0;
        cnt_d = '0;
        ovf_d = 1'b0;
      end
      default: ;                              // hold
    endcase
  end

  assign state_d_o = {ovf_d, cnt_d, acc_d};
  assign po_o      = {acc_zero, prod, acc_q};

endmodule
