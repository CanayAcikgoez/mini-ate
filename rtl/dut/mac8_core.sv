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

`ifdef SYNTHESIS
  assign prod     = a * b;
  assign sum      = {1'b0, acc_q} + {5'b0, prod};
  assign cnt_inc  = cnt_q + 8'd1;
  assign opdec    = !en          ? 4'b0001 :
                    (op == 2'b01) ? 4'b0010 :
                    (op == 2'b10) ? 4'b0100 :
                    (op == 2'b11) ? 4'b1000 : 4'b0001;
  assign acc_zero = (acc_q == 20'd0);
`else
  // Same logic, every net routed through the fault injector.
  import fi_pkg::*;
  logic [31:0] prod_w, sum_w, cnt_w, opdec_w, zero_w;
  always_comb begin
    // 16'() first: inside a cast the product is self-determined, a*b alone
    // would be cut to 8 bit.
    prod_w  = fi(32'(16'(a) * 16'(b)), FI_PROD);
    sum_w   = fi(32'({1'b0, acc_q} + {5'b0, prod_w[15:0]}), FI_SUM);
    cnt_w   = fi(32'(cnt_q + 8'd1), FI_CNTINC);
    opdec_w = fi(32'(!en          ? 4'b0001 :
                     (op == 2'b01) ? 4'b0010 :
                     (op == 2'b10) ? 4'b0100 :
                     (op == 2'b11) ? 4'b1000 : 4'b0001), FI_OPDEC);
    zero_w  = fi(32'(acc_q == 20'd0), FI_ZERO);
  end
  assign prod     = prod_w[15:0];
  assign sum      = sum_w[20:0];
  assign cnt_inc  = cnt_w[7:0];
  assign opdec    = opdec_w[3:0];
  assign acc_zero = zero_w[0];
`endif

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
