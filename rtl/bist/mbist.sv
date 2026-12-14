// -----------------------------------------------------------------------------
// mbist.sv -- memory BIST: a block RAM, injectable memory faults and a March
//             test engine
//
// Memory: 256 words x 16 bit, synchronous read (one RAMB18 on the FPGA).
//
// Algorithms (alg_i), with 0 / 1 = all-zero / all-one data background:
//   0 MATS+    { ⇕(w0); ⇑(r0,w1); ⇓(r1,w0) }                              5N
//   1 March C- { ⇕(w0); ⇑(r0,w1); ⇑(r1,w0); ⇓(r0,w1); ⇓(r1,w0); ⇕(r0) }   10N
//   2 MSCAN    { ⇕(w0); ⇕(r0); ⇕(w1); ⇕(r1) }                              4N
//
// Before every run the engine writes 0 to all words with faults disabled.
// That models a defined power-up state, so a result never depends on what an
// earlier run left in the memory.
//
// Memory fault injection, mfi_cfg_i = {en, type[1:0], val, a[7:0], b[7:0], bit[3:0]}
//   type 0 SAF  stuck-at:   cell (a, bit) always reads 'val'
//   type 1 TF   transition: cell (a, bit) cannot change to 'val'
//   type 2 AF   address decoder: an access to address a reaches word b instead
//   type 3 CFin inversion coupling: a transition of cell (a, bit) towards 'val'
//               inverts cell (b, bit)
//
// Every write is a read-modify-write (2 clocks), so the fault models can see
// the old cell value. A coupling fault adds 2 clocks for the victim write.
//
// Status (status_o):
//   [0] done  [1] fail  [4:2] element of the first failing read
//   [5] op index in that element  [13:6] address  [29:14] data read
//   [45:30] number of failing reads (saturates)  [47:46] algorithm
// -----------------------------------------------------------------------------
module mbist #(
  parameter int AW = 8,
  parameter int DW = 16
) (
  input  logic        clk,
  input  logic        rst_n,
  input  logic        start_i,     // one-clock pulse
  input  logic [1:0]  alg_i,
  input  logic [23:0] mfi_cfg_i,
  output logic [47:0] status_o,
  output logic        busy_o
);

  localparam int N = 1 << AW;

  // ---- fault configuration ----------------------------------------------------------
  logic          f_en, f_val;
  logic [1:0]    f_type;
  logic [AW-1:0] f_a, f_b;
  logic [3:0]    f_bit;
  assign {f_en, f_type, f_val, f_a, f_b, f_bit} = mfi_cfg_i;

  localparam logic [1:0] F_SAF = 2'd0, F_TF = 2'd1, F_AF = 2'd2, F_CF = 2'd3;

  // ---- March element table ----------------------------------------------------------
  // {valid, down, two_ops, op0_write, op0_val, op1_write, op1_val}
  typedef struct packed {
    logic valid, down, two, w0, v0, w1, v1;
  } elem_t;

  function automatic elem_t elem_info(input logic [1:0] alg, input logic [2:0] e);
    elem_t x;
    x = '0;
    unique case (alg)
      2'd0: case (e)                                          // MATS+
        3'd0: x = '{1, 0, 0, 1, 0, 0, 0};                    // ⇕ w0
        3'd1: x = '{1, 0, 1, 0, 0, 1, 1};                    // ⇑ r0 w1
        3'd2: x = '{1, 1, 1, 0, 1, 1, 0};                    // ⇓ r1 w0
        default: ;
      endcase
      2'd1: case (e)                                          // March C-
        3'd0: x = '{1, 0, 0, 1, 0, 0, 0};                    // ⇕ w0
        3'd1: x = '{1, 0, 1, 0, 0, 1, 1};                    // ⇑ r0 w1
        3'd2: x = '{1, 0, 1, 0, 1, 1, 0};                    // ⇑ r1 w0
        3'd3: x = '{1, 1, 1, 0, 0, 1, 1};                    // ⇓ r0 w1
        3'd4: x = '{1, 1, 1, 0, 1, 1, 0};                    // ⇓ r1 w0
        3'd5: x = '{1, 0, 0, 0, 0, 0, 0};                    // ⇕ r0
        default: ;
      endcase
      2'd2: case (e)                                          // MSCAN
        3'd0: x = '{1, 0, 0, 1, 0, 0, 0};                    // ⇕ w0
        3'd1: x = '{1, 0, 0, 0, 0, 0, 0};                    // ⇕ r0
        3'd2: x = '{1, 0, 0, 1, 1, 0, 0};                    // ⇕ w1
        3'd3: x = '{1, 0, 0, 0, 1, 0, 0};                    // ⇕ r1
        default: ;
      endcase
      default: ;
    endcase
    return x;
  endfunction

  // ---- block RAM (synchronous read) -------------------------------------------------
  logic [DW-1:0] mem [N];
  initial for (int i = 0; i < N; i++) mem[i] = '0;

  logic [AW-1:0] ram_addr;
  logic          ram_we;
  logic [DW-1:0] ram_wd, ram_rd;
  always_ff @(posedge clk) begin
    if (ram_we) mem[ram_addr] <= ram_wd;
    ram_rd <= mem[ram_addr];
  end

  // ---- engine -------------------------------------------------------------------------
  typedef enum logic [2:0] {S_IDLE, S_INIT, S_ADDR, S_EXEC, S_CF_ADDR, S_CF_EXEC} state_e;
  state_e        st_q;
  logic [1:0]    alg_q;
  logic [2:0]    elem_q;
  logic          opi_q;
  logic [AW-1:0] idx_q;
  logic          done_q, fail_q;
  logic [2:0]    ff_elem_q;
  logic          ff_op_q;
  logic [AW-1:0] ff_addr_q;
  logic [DW-1:0] ff_data_q;
  logic [15:0]   nfail_q;

  elem_t         ei;
  logic          op_w, op_v;
  logic [AW-1:0] la, pa;
  assign ei   = elem_info(alg_q, elem_q);
  assign op_w = opi_q ? ei.w1 : ei.w0;
  assign op_v = opi_q ? ei.v1 : ei.v0;
  assign la   = ei.down ? AW'(N - 1) - idx_q : idx_q;                       // logical
  assign pa   = (f_en && f_type == F_AF && la == f_a) ? f_b : la;          // physical

  // read data as the faulty memory delivers it
  logic [DW-1:0] rd_f;
  always_comb begin
    rd_f = ram_rd;
    if (f_en && f_type == F_SAF && pa == f_a) rd_f[f_bit] = f_val;
  end

  // data written by a write op, after the fault models
  logic [DW-1:0] wd_f;
  logic          cf_hit;
  always_comb begin
    wd_f = {DW{op_v}};
    if (f_en && f_type == F_SAF && pa == f_a) wd_f[f_bit] = f_val;
    if (f_en && f_type == F_TF && pa == f_a && ram_rd[f_bit] != f_val && wd_f[f_bit] == f_val)
      wd_f[f_bit] = ram_rd[f_bit];
    cf_hit = f_en && f_type == F_CF && pa == f_a &&
             ram_rd[f_bit] != f_val && wd_f[f_bit] == f_val;
  end

  always_comb begin
    ram_we   = 1'b0;
    ram_wd   = wd_f;
    ram_addr = pa;
    unique case (st_q)
      S_INIT:    begin ram_addr = idx_q; ram_we = 1'b1; ram_wd = '0; end
      S_EXEC:    ram_we = op_w;
      S_CF_ADDR: ram_addr = f_b;
      S_CF_EXEC: begin ram_addr = f_b; ram_we = 1'b1;
                       ram_wd = ram_rd ^ (DW'(1) << f_bit); end
      default: ;
    endcase
  end

  // advance to the next operation; returns to S_ADDR or finishes
  task automatic next_op();
    if (!opi_q && ei.two) opi_q <= 1'b1;
    else begin
      opi_q <= 1'b0;
      if (idx_q == AW'(N - 1)) begin
        idx_q <= '0;
        if (!elem_info(alg_q, elem_q + 3'd1).valid) begin
          st_q   <= S_IDLE;
          done_q <= 1'b1;
        end
        elem_q <= elem_q + 3'd1;
      end else idx_q <= idx_q + AW'(1);
    end
  endtask

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      st_q <= S_IDLE; alg_q <= '0; elem_q <= '0; opi_q <= 1'b0; idx_q <= '0;
      done_q <= 1'b0; fail_q <= 1'b0; nfail_q <= '0;
      ff_elem_q <= '0; ff_op_q <= 1'b0; ff_addr_q <= '0; ff_data_q <= '0;
    end else begin
      unique case (st_q)
        S_IDLE: if (start_i) begin
          st_q <= S_INIT; alg_q <= alg_i; elem_q <= '0; opi_q <= 1'b0; idx_q <= '0;
          done_q <= 1'b0; fail_q <= 1'b0; nfail_q <= '0;
          ff_elem_q <= '0; ff_op_q <= 1'b0; ff_addr_q <= '0; ff_data_q <= '0;
        end
        S_INIT: begin
          if (idx_q == AW'(N - 1)) begin idx_q <= '0; st_q <= S_ADDR; end
          else idx_q <= idx_q + AW'(1);
        end
        S_ADDR: st_q <= S_EXEC;
        S_EXEC: begin
          if (!op_w && rd_f != {DW{op_v}}) begin
            if (!fail_q) begin
              ff_elem_q <= elem_q; ff_op_q <= opi_q; ff_addr_q <= la; ff_data_q <= rd_f;
            end
            fail_q <= 1'b1;
            if (nfail_q != '1) nfail_q <= nfail_q + 16'd1;
          end
          if (op_w && cf_hit) st_q <= S_CF_ADDR;
          else begin st_q <= S_ADDR; next_op(); end
        end
        S_CF_ADDR: st_q <= S_CF_EXEC;
        S_CF_EXEC: begin st_q <= S_ADDR; next_op(); end
        default: st_q <= S_IDLE;
      endcase
    end
  end

  assign busy_o   = (st_q != S_IDLE);
  assign status_o = {alg_q, nfail_q, ff_data_q, ff_addr_q, ff_op_q, ff_elem_q, fail_q, done_q};

endmodule
