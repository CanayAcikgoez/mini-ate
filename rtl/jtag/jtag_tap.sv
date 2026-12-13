// -----------------------------------------------------------------------------
// jtag_tap.sv -- IEEE 1149.1 Test Access Port controller with instruction reg.
//
// 16-state TAP state machine, clocked by TCK, steered by TMS. Provides the
// one-hot "we are in state X" signals the data registers need, plus the
// instruction register (IR).
//
//   * IR length IR_W (default 4). Capture-IR loads ...01 (mandatory LSBs).
//   * IR shifts LSB first (TDI -> MSB, LSB -> TDO).
//   * Test-Logic-Reset loads IR_RESET (IDCODE, as the standard recommends).
//   * The IR output changes in Update-IR (rising TCK edge, same edge the TAP
//     leaves Update-IR). Fine for this design: nothing samples the
//     instruction in that state.
//   * trst_n: optional asynchronous reset (active low).
// -----------------------------------------------------------------------------
module jtag_tap #(
  parameter int              IR_W     = 4,
  parameter logic [IR_W-1:0] IR_RESET = 4'b0001
) (
  input  logic            tck,
  input  logic            tms,
  input  logic            tdi,
  input  logic            trst_n,

  output logic [IR_W-1:0] ir_o,          // current instruction
  output logic            ir_so_o,       // IR serial out (for the TDO mux)

  output logic            tlr_o,         // Test-Logic-Reset
  output logic            rti_o,         // Run-Test/Idle
  output logic            capture_dr_o,
  output logic            shift_dr_o,
  output logic            update_dr_o,
  output logic            shift_ir_o,
  output logic [3:0]      state_o        // for debug / waveform
);

  typedef enum logic [3:0] {
    TEST_LOGIC_RESET = 4'h0,
    RUN_TEST_IDLE    = 4'h1,
    SELECT_DR_SCAN   = 4'h2,
    CAPTURE_DR       = 4'h3,
    SHIFT_DR         = 4'h4,
    EXIT1_DR         = 4'h5,
    PAUSE_DR         = 4'h6,
    EXIT2_DR         = 4'h7,
    UPDATE_DR        = 4'h8,
    SELECT_IR_SCAN   = 4'h9,
    CAPTURE_IR       = 4'hA,
    SHIFT_IR         = 4'hB,
    EXIT1_IR         = 4'hC,
    PAUSE_IR         = 4'hD,
    EXIT2_IR         = 4'hE,
    UPDATE_IR        = 4'hF
  } tap_state_e;

  tap_state_e state_q, state_d;

  // ---- state transitions (IEEE 1149.1 Fig. 6-1) ----------------------------
  always_comb begin
    unique case (state_q)
      TEST_LOGIC_RESET: state_d = tms ? TEST_LOGIC_RESET : RUN_TEST_IDLE;
      RUN_TEST_IDLE:    state_d = tms ? SELECT_DR_SCAN   : RUN_TEST_IDLE;
      SELECT_DR_SCAN:   state_d = tms ? SELECT_IR_SCAN   : CAPTURE_DR;
      CAPTURE_DR:       state_d = tms ? EXIT1_DR         : SHIFT_DR;
      SHIFT_DR:         state_d = tms ? EXIT1_DR         : SHIFT_DR;
      EXIT1_DR:         state_d = tms ? UPDATE_DR        : PAUSE_DR;
      PAUSE_DR:         state_d = tms ? EXIT2_DR         : PAUSE_DR;
      EXIT2_DR:         state_d = tms ? UPDATE_DR        : SHIFT_DR;
      UPDATE_DR:        state_d = tms ? SELECT_DR_SCAN   : RUN_TEST_IDLE;
      SELECT_IR_SCAN:   state_d = tms ? TEST_LOGIC_RESET : CAPTURE_IR;
      CAPTURE_IR:       state_d = tms ? EXIT1_IR         : SHIFT_IR;
      SHIFT_IR:         state_d = tms ? EXIT1_IR         : SHIFT_IR;
      EXIT1_IR:         state_d = tms ? UPDATE_IR        : PAUSE_IR;
      PAUSE_IR:         state_d = tms ? EXIT2_IR         : PAUSE_IR;
      EXIT2_IR:         state_d = tms ? UPDATE_IR        : SHIFT_IR;
      UPDATE_IR:        state_d = tms ? SELECT_DR_SCAN   : RUN_TEST_IDLE;
      default:          state_d = TEST_LOGIC_RESET;
    endcase
  end

  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) state_q <= TEST_LOGIC_RESET;
    else         state_q <= state_d;
  end

  // ---- instruction register -------------------------------------------------
  logic [IR_W-1:0] ir_sr_q;   // shift stage
  logic [IR_W-1:0] ir_q;      // instruction (update stage)

  always_ff @(posedge tck or negedge trst_n) begin
    if (!trst_n) begin
      ir_sr_q <= '0;
      ir_q    <= IR_RESET;
    end else begin
      unique case (state_q)
        TEST_LOGIC_RESET: ir_q    <= IR_RESET;
        CAPTURE_IR:       ir_sr_q <= {{(IR_W-2){1'b0}}, 2'b01};
        SHIFT_IR:         ir_sr_q <= {tdi, ir_sr_q[IR_W-1:1]};
        UPDATE_IR:        ir_q    <= ir_sr_q;
        default: ;
      endcase
    end
  end

  assign ir_o    = ir_q;
  assign ir_so_o = ir_sr_q[0];

  assign tlr_o        = (state_q == TEST_LOGIC_RESET);
  assign rti_o        = (state_q == RUN_TEST_IDLE);
  assign capture_dr_o = (state_q == CAPTURE_DR);
  assign shift_dr_o   = (state_q == SHIFT_DR);
  assign update_dr_o  = (state_q == UPDATE_DR);
  assign shift_ir_o   = (state_q == SHIFT_IR);
  assign state_o      = state_q;

endmodule
