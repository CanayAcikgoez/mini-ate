// -----------------------------------------------------------------------------
// lbist.sv -- logic BIST controller for the 85-bit scan chain
//
// A pseudo-random pattern generator (PRPG, 32-bit LFSR) fills the scan chain,
// one functional clock captures the response, and while the next pattern is
// shifted in, the response is shifted out into a signature register. The
// chain is a single scan path, so the compactor is a serial-input signature
// register (SISR); with several parallel chains it would be a MISR.
//
//   start:  PRPG = SEED, signature = 0
//   shift   CHAIN_W clocks  (pattern 0 in; the old chain content is NOT
//                            compacted, so the result never depends on it)
//   capture 1 clock
//   shift   CHAIN_W clocks  (response 0 out into the SISR, pattern 1 in)
//   ...
//   shift   CHAIN_W clocks  (last response out) -> done
//
// Total: npat * (CHAIN_W + 1) + CHAIN_W clocks of TCK.
//
// Both LFSRs are Galois type with the polynomial x^32 + x^22 + x^2 + x + 1:
//   prpg: out = prpg[0];  prpg = (prpg >> 1) ^ (prpg[0] ? POLY : 0)
//   sisr: sisr = (sisr >> 1) ^ (sisr[0] ? POLY : 0) ^ (in << 31)
// The testers reproduce exactly this in software to predict the signature.
// -----------------------------------------------------------------------------
module lbist #(
  parameter int          CHAIN_W = 85,
  parameter logic [31:0] SEED    = 32'hACE1_2468,
  parameter logic [31:0] POLY    = 32'h8020_0003
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        start_i,      // one-clock pulse
  input  logic [15:0] npat_i,
  input  logic        chain_out_i,  // last cell of the scan chain
  output logic        shift_o,      // drives the chain as Shift-DR would
  output logic        capture_o,    // one functional clock
  output logic        chain_in_o,   // PRPG bit into the first cell
  output logic        busy_o,
  output logic [47:0] status_o      // {patterns done[13:0], signature[31:0], busy, done}
);

  typedef enum logic [1:0] {S_IDLE, S_SHIFT, S_CAPTURE} state_e;
  state_e      st_q;
  logic [31:0] prpg_q, sisr_q;
  logic [15:0] npat_q, k_q;
  logic [6:0]  cnt_q;
  logic        first_q, done_q;

  assign shift_o    = (st_q == S_SHIFT);
  assign capture_o  = (st_q == S_CAPTURE);
  assign chain_in_o = prpg_q[0];
  assign busy_o     = (st_q != S_IDLE);
  assign status_o   = {k_q[13:0], sisr_q, busy_o, done_q};

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q <= S_IDLE; prpg_q <= SEED; sisr_q <= '0; npat_q <= '0; k_q <= '0;
      cnt_q <= '0; first_q <= 1'b1; done_q <= 1'b0;
    end else begin
      unique case (st_q)
        S_IDLE: if (start_i) begin
          st_q <= S_SHIFT; prpg_q <= SEED; sisr_q <= '0; npat_q <= npat_i; k_q <= '0;
          cnt_q <= '0; first_q <= 1'b1; done_q <= 1'b0;
        end
        S_SHIFT: begin
          prpg_q <= (prpg_q >> 1) ^ (prpg_q[0] ? POLY : 32'd0);
          if (!first_q)
            sisr_q <= (sisr_q >> 1) ^ (sisr_q[0] ? POLY : 32'd0) ^ {chain_out_i, 31'd0};
          if (cnt_q == 7'(CHAIN_W - 1)) begin
            cnt_q <= '0;
            if (k_q == npat_q) begin st_q <= S_IDLE; done_q <= 1'b1; end
            else st_q <= S_CAPTURE;
          end else cnt_q <= cnt_q + 7'd1;
        end
        S_CAPTURE: begin
          k_q <= k_q + 16'd1;
          first_q <= 1'b0;
          st_q <= S_SHIFT;
        end
        default: st_q <= S_IDLE;
      endcase
    end
  end

endmodule
