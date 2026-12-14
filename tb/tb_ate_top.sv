`timescale 1ns/1ps
// -----------------------------------------------------------------------------
// tb_ate_top.sv -- the "tester" in simulation
//
// Drives ate_dut_top only through its JTAG pins, like a real ATE / the PYNQ
// later. Contains an independent reference model of the MAC unit (written
// from the specification, not copied from the RTL).
//
//   T1  IDCODE after reset
//   T2  BYPASS: 1-bit delay
//   T3  scan chain integrity (flush test, 2 x chain length in one shift)
//   T4  N_PAT random scan patterns, response vs. reference model
//   T5  fault campaign: every stuck-at fault on the fault-site nets
//       (fi_pkg), N_FPAT random patterns each -> fault coverage, and the
//       pattern index of first detection (coverage curve)
//   T6  DUT_RESET instruction clears the state register
//   T7  the T5 campaign again, with every fault set over JTAG (FI_CFG, the
//       hardware injector): each fault must give the same result as in T5
//   T8  memory BIST: 3 March algorithms x 10 memory faults vs. theory
//   T9  logic BIST: signature vs. software model, fault coverage of LBIST
//
// Plusargs: +N_PAT=<n> (default 200), +N_FPAT=<n> (default 64), +SEED=<n>
// Result lines start with "RESULT", the coverage curve with "CURVE",
// one line per fault with "FAULT" (CSV-like, for the documentation).
// -----------------------------------------------------------------------------
module tb_ate_top;

  import fi_pkg::*;

  localparam int    PI_W = 19, ST_W = 29, PO_W = 37;
  localparam int    L    = PI_W + ST_W + PO_W;     // 85
  localparam real   TCK_NS = 20.0;                 // 50 MHz TCK in simulation
  localparam logic [31:0] IDCODE = 32'h1A7E_0001;

  localparam logic [3:0] I_IDCODE = 4'b0001, I_SCAN = 4'b0010,
                         I_DUT_RESET = 4'b0011, I_FI_CFG = 4'b0100,
                         I_BYPASS = 4'b1111;

  // ---- DUT ---------------------------------------------------------------------
  logic tck = 0, tms = 1, tdi = 0, trst_n = 0;
  logic tdo, tdo_en;

  ate_dut_top dut (.tck, .tms, .tdi, .trst_n, .tdo, .tdo_en);

  int errors = 0;
  int unsigned seed;

  // T5 result per fault (class without the "_redundant" suffix, first
  // detecting pattern), for the comparison in T7
  string t5_how [$];
  int    t5_fb  [$];

  // xorshift32 (Marsaglia). Own generator instead of $urandom: XSim does not
  // support seeding $urandom, and the Python tester on the PYNQ can produce
  // exactly the same pattern sequence from the same seed.
  logic [31:0] rng_s = 32'h1;
  function automatic logic [31:0] rng32();
    rng_s ^= rng_s << 13;
    rng_s ^= rng_s >> 17;
    rng_s ^= rng_s << 5;
    return rng_s;
  endfunction

  // ---- JTAG master ---------------------------------------------------------------
  // One TCK period: drive TMS/TDI while TCK is low, sample TDO just before
  // the rising edge (TDO changes on the falling edge).
  task automatic tick(input bit tms_v, input bit tdi_v, output bit tdo_v);
    tms = tms_v;
    tdi = tdi_v;
    #(TCK_NS / 2);
    tdo_v = tdo;
    tck = 1;
    #(TCK_NS / 2);
    tck = 0;
  endtask

  task automatic tick0(input bit tms_v);
    bit d;
    tick(tms_v, 1'b0, d);
  endtask

  // Test-Logic-Reset (5 x TMS=1), then Run-Test/Idle
  task automatic tap_reset();
    repeat (5) tick0(1);
    tick0(0);
  endtask

  // From Run-Test/Idle: shift 'len' bits LSB first, return to Run-Test/Idle.
  task automatic shift_ir(input logic [3:0] ir);
    bit d;
    tick0(1); tick0(1); tick0(0); tick0(0);      // Sel-DR, Sel-IR, Cap-IR, Shift-IR
    for (int i = 0; i < 4; i++) tick(i == 3, ir[i], d);
    tick0(1); tick0(0);                          // Update-IR, RTI
  endtask

  localparam int MAXL = 2 * L + 8;
  task automatic shift_dr(input int len, input logic [MAXL-1:0] din,
                          output logic [MAXL-1:0] dout);
    bit d;
    dout = '0;
    tick0(1); tick0(0); tick0(0);                // Sel-DR, Cap-DR, Shift-DR
    for (int i = 0; i < len; i++) begin
      tick(i == len - 1, din[i], d);
      dout[i] = d;
    end
    tick0(1); tick0(0);                          // Update-DR, RTI
  endtask

  // chain vector C[p], p = position counted from TDI, <-> shift order
  function automatic logic [L-1:0] rev(input logic [L-1:0] v);
    for (int i = 0; i < L; i++) rev[i] = v[L-1-i];
  endfunction

  function automatic logic [L-1:0] chain(input logic [PO_W-1:0] po,
                                         input logic [ST_W-1:0] st,
                                         input logic [PI_W-1:0] pi);
    return {po, st, pi};
  endfunction

  // ---- reference model (from the spec in mac8_core.sv's header) -------------------
  function automatic void ref_model(input logic [PI_W-1:0] pi, input logic [ST_W-1:0] st,
                                    output logic [ST_W-1:0] st_n, output logic [PO_W-1:0] po);
    logic [7:0]  a, b, cnt;
    logic [1:0]  op;
    logic        en, ovf;
    logic [19:0] acc;
    logic [15:0] prod;
    logic [20:0] s;
    {en, op, b, a}  = pi;
    {ovf, cnt, acc} = st;
    prod = a * b;
    po   = {(acc == 0), prod, acc};
    st_n = st;
    if (en) begin
      case (op)
        2'b01: begin s = acc + prod; st_n = {ovf | s[20], cnt + 8'd1, s[19:0]}; end
        2'b10: st_n = {1'b0, 8'd1, 4'b0, prod};
        2'b11: st_n = '0;
        default: ;
      endcase
    end
  endfunction

  function automatic logic [PI_W-1:0] rand_pi();
    logic [PI_W-1:0] p;
    p = rng32(); p[18] = (rng32() % 4) != 0;   // en mostly 1
    return p;
  endfunction

  function automatic logic [ST_W-1:0] rand_st();
    return rng32();
  endfunction

  // Apply a list of patterns (PI values + state) through the scan chain.
  // Returns the number of mismatching responses and the index of the first
  // mismatch (-1 if none). The response of pattern k is unloaded while
  // pattern k+1 is loaded; one extra dummy load at the end unloads the last.
  task automatic apply_list(input logic [PI_W-1:0] pis[$], input logic [ST_W-1:0] sts[$],
                            output int n_bad, output int first_bad, input bit verbose);
    logic [MAXL-1:0] o;
    logic [L-1:0]    c, r, exp_r;
    logic [PI_W-1:0] pi_prev;
    logic [ST_W-1:0] st_prev, st_n;
    logic [PO_W-1:0] po_n;
    int n;
    n = pis.size();
    n_bad = 0; first_bad = -1;
    for (int k = 0; k <= n; k++) begin
      logic [PI_W-1:0] pi;
      logic [ST_W-1:0] st;
      pi = (k < n) ? pis[k] : '0;
      st = (k < n) ? sts[k] : '0;
      c  = chain('0, st, pi);
      shift_dr(L, MAXL'(rev(c)), o);       // capture of pattern k-1 happened at the start
      if (k > 0) begin
        r = rev(o[L-1:0]);
        ref_model(pi_prev, st_prev, st_n, po_n);
        exp_r = chain(po_n, st_n, pi_prev);
        if (r !== exp_r) begin
          n_bad++;
          if (first_bad < 0) first_bad = k - 1;
          if (verbose && n_bad <= 3)
            $display("  pattern %0d mismatch: got %h exp %h", k - 1, r, exp_r);
        end
      end
      pi_prev = pi;
      st_prev = st;
    end
  endtask

  // n random patterns (pseudo-random, reproducible via +SEED)
  task automatic run_patterns(input int n, output int n_bad, output int first_bad,
                              input bit verbose);
    logic [PI_W-1:0] pis[$];
    logic [ST_W-1:0] sts[$];
    for (int k = 0; k < n; k++) begin
      pis.push_back(rand_pi());
      sts.push_back(rand_st());
    end
    apply_list(pis, sts, n_bad, first_bad, verbose);
  endtask

  // Deterministic "top-up" patterns for the random-pattern-resistant faults
  // (what an ATPG tool would add after random patterns). Built by hand:
  //   D1: acc = 0, hold        -> acc_zero must read 1        (FI_ZERO sa0)
  //   D2: acc = FFFFF, ovf = 0, mac 255*255 -> carry out      (FI_SUM[20] sa0)
  task automatic run_topup(output int n_bad, output int first_bad);
    logic [PI_W-1:0] pis[$];
    logic [ST_W-1:0] sts[$];
    pis.push_back({1'b1, 2'b00, 8'h00, 8'h00});            // en, hold, b, a
    sts.push_back({1'b0, 8'h00, 20'h00000});               // ovf, cnt, acc
    pis.push_back({1'b1, 2'b01, 8'hFF, 8'hFF});            // en, mac, 255*255
    sts.push_back({1'b0, 8'h05, 20'hFFFFF});
    apply_list(pis, sts, n_bad, first_bad, 1'b0);
  endtask

  // ---- BIST helpers (phase 3) ------------------------------------------------------------
  localparam logic [3:0] I_MBIST = 4'b0101, I_MFI_CFG = 4'b0110, I_LBIST = 4'b0111;
  localparam logic [31:0] LB_SEED = 32'hACE1_2468, LB_POLY = 32'h8020_0003;
  typedef struct { string name; logic [23:0] cfg; bit exp [3]; } mf_t;

  task automatic set_mfi(input logic [23:0] cfg);
    logic [MAXL-1:0] d, o;
    d = '0; d[23:0] = cfg;
    shift_ir(I_MFI_CFG);
    shift_dr(24, d, o);
  endtask

  // start a memory BIST run, give it 6000 clocks in Run-Test/Idle, read the status
  task automatic mbist_run(input logic [1:0] alg, output logic [47:0] st);
    logic [MAXL-1:0] d, o;
    shift_ir(I_MBIST);
    d = '0; d[0] = 1'b1; d[2:1] = alg;
    shift_dr(48, d, o);
    repeat (6000) tick0(0);
    shift_dr(48, '0, o);
    st = o[47:0];
  endtask

  task automatic set_fi_cfg(input logic [9:0] cfg);
    logic [MAXL-1:0] d, o;
    d = '0; d[9:0] = cfg;
    shift_ir(I_FI_CFG);
    shift_dr(10, d, o);
  endtask

  task automatic lbist_run(input int npat, output logic [31:0] sig, output bit done);
    logic [MAXL-1:0] d, o;
    shift_ir(I_LBIST);
    d = '0; d[0] = 1'b1; d[16:1] = npat[15:0];
    shift_dr(48, d, o);
    repeat (npat * (L + 1) + L + 4) tick0(0);
    shift_dr(48, '0, o);
    done = o[0];
    sig  = o[33:2];
  endtask

  // Software model of the logic BIST: PRPG -> chain -> capture -> SISR, using
  // the reference model for every capture. Chain position p counted from TDI:
  // p 0..18 = PI cells, 19..47 = state bits 0..28, 48..84 = PO cells 0..36.
  function automatic logic [31:0] lbist_model(input int npat);
    logic [31:0] prpg, sisr;
    logic [L-1:0] ch;
    logic [ST_W-1:0] st_n;
    logic [PO_W-1:0] po_n;
    bit out, in;
    prpg = LB_SEED; sisr = '0; ch = '0;
    for (int k = 0; k <= npat; k++) begin
      for (int c = 0; c < L; c++) begin
        out  = ch[L-1];
        in   = prpg[0];
        prpg = (prpg >> 1) ^ (prpg[0] ? LB_POLY : 32'd0);
        if (k > 0) sisr = (sisr >> 1) ^ (sisr[0] ? LB_POLY : 32'd0) ^ {out, 31'd0};
        ch = {ch[L-2:0], in};
      end
      if (k == npat) break;
      ref_model(ch[PI_W-1:0], ch[PI_W +: ST_W], st_n, po_n);
      ch[PI_W +: ST_W]        = st_n;
      ch[PI_W + ST_W +: PO_W] = po_n;
    end
    return sisr;
  endfunction

  // ---- tests ---------------------------------------------------------------------------
  initial begin
    logic [MAXL-1:0] o, din;
    int n_pat, n_fpat, nb, fb;
    n_pat = 200; n_fpat = 64; seed = 1;
    void'($value$plusargs("N_PAT=%d", n_pat));
    void'($value$plusargs("N_FPAT=%d", n_fpat));
    void'($value$plusargs("SEED=%d", seed));
    rng_s = (seed == 0) ? 32'h1 : seed;
    fi_clear();

    #(3 * TCK_NS) trst_n = 1;
    tap_reset();

    // T1 ----------------------------------------------------------------------
    shift_dr(32, '0, o);
    $display("RESULT T1 IDCODE read 0x%08h (expected 0x%08h) %s", o[31:0], IDCODE,
             o[31:0] == IDCODE ? "PASS" : "FAIL");
    if (o[31:0] != IDCODE) errors++;

    // T2 ----------------------------------------------------------------------
    shift_ir(I_BYPASS);
    din = '0; din[31:0] = 32'hC0FF_EE11;
    shift_dr(33, din, o);
    $display("RESULT T2 BYPASS: out[32:1] 0x%08h, out[0] %0b %s", o[32:1], o[0],
             (o[32:1] == 32'hC0FF_EE11 && o[0] == 1'b0) ? "PASS" : "FAIL");
    if (!(o[32:1] == 32'hC0FF_EE11 && o[0] == 1'b0)) errors++;

    // T3 ----------------------------------------------------------------------
    shift_ir(I_SCAN);
    begin
      logic [L-1:0] p;
      for (int i = 0; i < L; i += 32) p[i +: 32] = rng32();
      din = '0;
      din[L-1:0]   = p;          // first L bits: the pattern
      din[2*L-1:L] = ~p;         // second L bits push it through
      shift_dr(2 * L, din, o);
      $display("RESULT T3 chain flush, length %0d: %s", L,
               o[2*L-1:L] == p ? "PASS" : "FAIL");
      if (o[2*L-1:L] != p) errors++;
    end

    // T4 ----------------------------------------------------------------------
    run_patterns(n_pat, nb, fb, 1'b1);
    $display("RESULT T4 %0d random scan patterns vs reference model: %0d mismatches %s",
             n_pat, nb, nb == 0 ? "PASS" : "FAIL");
    if (nb != 0) errors++;

    // T5 ----------------------------------------------------------------------
    begin
      int n_faults, n_det, n_det_top, n_redundant;
      int curve_pts [7];
      int det_at [$];
      n_faults = 0; n_det = 0; n_det_top = 0; n_redundant = 0;
      curve_pts = '{1, 2, 4, 8, 16, 32, 64};
      for (int s = 0; s < FI_NUM_SITES; s++) begin
        for (int bt = 0; bt < FI_WIDTH[s]; bt++) begin
          for (int v = 0; v < 2; v++) begin
            fi_site_e site;
            string    how;
            site = fi_site_e'(s);
            fi_set(site, bt, v[0]);
            rng_s = (seed ^ 32'h5A5A_1234) | 32'h1;   // same pattern set for every fault
            run_patterns(n_fpat, nb, fb, 1'b0);
            n_faults++;
            how = "random";
            if (nb > 0) n_det++;
            else begin
              int nb2, fb2;
              run_topup(nb2, fb2);
              if (nb2 > 0) begin n_det_top++; how = "topup"; end
              else how = "undetected";
            end
            t5_how.push_back(how);
            t5_fb.push_back(fb);
            // FI_OPDEC bit 0 (hold decode) drives no logic: redundant, untestable
            if (site == FI_OPDEC && bt == 0) begin n_redundant++; how = {how, "_redundant"}; end
            det_at.push_back(fb);
            $display("FAULT %s,%0d,sa%0d,%s,%0d", site.name(), bt, v, how, fb);
          end
        end
      end
      fi_clear();
      $display("RESULT T5 fault campaign: %0d stuck-at faults, %0d detected with %0d random patterns -> coverage %0.1f %%",
               n_faults, n_det, n_fpat, 100.0 * n_det / n_faults);
      $display("RESULT T5 + 2 deterministic top-up patterns: %0d more detected -> %0.1f %% of all, %0.1f %% of %0d testable (%0d redundant)",
               n_det_top, 100.0 * (n_det + n_det_top) / n_faults,
               100.0 * (n_det + n_det_top) / (n_faults - n_redundant), n_faults - n_redundant, n_redundant);
      foreach (curve_pts[i]) begin
        int c;
        c = 0;
        if (curve_pts[i] > n_fpat) break;
        foreach (det_at[j]) if (det_at[j] >= 0 && det_at[j] < curve_pts[i]) c++;
        $display("CURVE %0d patterns: %0.1f %%", curve_pts[i], 100.0 * c / n_faults);
      end
    end

    // T7 ----------------------------------------------------------------------
    // The same fault campaign, but every fault is set through the JTAG
    // instruction FI_CFG (the hardware injector in mac8_core), exactly as the
    // FPGA tester does it. Each fault must give the same result as with fi_pkg.
    begin
      int idx, n_agree, n_faults7, nb2, fb2;
      logic [MAXL-1:0] d2, o2;
      logic [9:0] cfg;
      string how7;
      fi_clear();
      idx = 0; n_agree = 0; n_faults7 = 0;
      // write/read back
      cfg = {1'b1, 1'b0, 3'd3, 5'd2};
      d2 = '0; d2[9:0] = cfg;
      shift_ir(I_FI_CFG);
      shift_dr(10, d2, o2);
      shift_dr(10, '0, o2);                     // reads cfg back, writes 0
      $display("RESULT T7 FI_CFG write/read back 0x%03h (expected 0x%03h) %s", o2[9:0], cfg,
               o2[9:0] == cfg ? "PASS" : "FAIL");
      if (o2[9:0] != cfg) errors++;
      for (int s = 0; s < FI_NUM_SITES; s++) begin
        for (int bt = 0; bt < FI_WIDTH[s]; bt++) begin
          for (int v = 0; v < 2; v++) begin
            cfg = {1'b1, v[0], 3'(s), 5'(bt)};
            d2 = '0; d2[9:0] = cfg;
            shift_ir(I_FI_CFG);
            shift_dr(10, d2, o2);
            shift_ir(I_SCAN);
            rng_s = (seed ^ 32'h5A5A_1234) | 32'h1;
            run_patterns(n_fpat, nb, fb, 1'b0);
            how7 = "random";
            if (nb == 0) begin
              run_topup(nb2, fb2);
              how7 = (nb2 > 0) ? "topup" : "undetected";
            end
            n_faults7++;
            if (how7 == t5_how[idx] && fb == t5_fb[idx]) n_agree++;
            else $display("  T7 fault %0d: JTAG %s/%0d, fi_pkg %s/%0d", idx, how7, fb,
                          t5_how[idx], t5_fb[idx]);
            idx++;
          end
        end
      end
      shift_ir(I_FI_CFG);
      shift_dr(10, '0, o2);                     // fault off
      $display("RESULT T7 JTAG fault injection: %0d of %0d faults give the same result as fi_pkg %s",
               n_agree, n_faults7, n_agree == n_faults7 ? "PASS" : "FAIL");
      if (n_agree != n_faults7) errors++;
    end

    // T8 ----------------------------------------------------------------------
    // Memory BIST: every algorithm against every memory fault model. The
    // expected detection matrix comes from March test theory (see the
    // documentation); the run must reproduce it exactly.
    begin
      // cfg = {en, type[1:0], val, a[7:0], b[7:0], bit[3:0]}
      mf_t mf [10];
      string alg_name [3];
      string res;
      logic [47:0] st;
      int n_ok, n_det [3];
      alg_name = '{"MATS+", "MARCH_C-", "MSCAN"};
      //                                 en type  val  a        b        bit      MATS+ C-  MSCAN
      mf[0] = '{"SAF0_17.3",       {1'b1, 2'd0, 1'b0, 8'd17,  8'd0,   4'd3},  '{1, 1, 1}};
      mf[1] = '{"SAF1_200.15",     {1'b1, 2'd0, 1'b1, 8'd200, 8'd0,   4'd15}, '{1, 1, 1}};
      mf[2] = '{"TF_UP_5.0",       {1'b1, 2'd1, 1'b1, 8'd5,   8'd0,   4'd0},  '{1, 1, 1}};
      mf[3] = '{"TF_DOWN_99.7",    {1'b1, 2'd1, 1'b0, 8'd99,  8'd0,   4'd7},  '{0, 1, 0}};
      mf[4] = '{"AF_10to20",       {1'b1, 2'd2, 1'b0, 8'd10,  8'd20,  4'd0},  '{1, 1, 0}};
      mf[5] = '{"AF_200to50",      {1'b1, 2'd2, 1'b0, 8'd200, 8'd50,  4'd0},  '{1, 1, 0}};
      mf[6] = '{"CF_UP_30to40.2",  {1'b1, 2'd3, 1'b1, 8'd30,  8'd40,  4'd2},  '{1, 1, 0}};
      mf[7] = '{"CF_UP_40to30.2",  {1'b1, 2'd3, 1'b1, 8'd40,  8'd30,  4'd2},  '{1, 1, 1}};
      mf[8] = '{"CF_DOWN_60to70.5",{1'b1, 2'd3, 1'b0, 8'd60,  8'd70,  4'd5},  '{0, 1, 0}};
      mf[9] = '{"CF_DOWN_70to60.5",{1'b1, 2'd3, 1'b0, 8'd70,  8'd60,  4'd5},  '{1, 1, 0}};

      // fault-free memory: every algorithm must pass
      set_mfi('0);
      for (int a = 0; a < 3; a++) begin
        mbist_run(a[1:0], st);
        $display("RESULT T8 %s fault-free: done %0b fail %0b %s", alg_name[a], st[0], st[1],
                 (st[0] && !st[1]) ? "PASS" : "FAIL");
        if (!(st[0] && !st[1])) errors++;
      end
      // MFI_CFG read back
      begin
        logic [MAXL-1:0] d, o;
        d = '0; d[23:0] = mf[9].cfg;
        shift_ir(I_MFI_CFG);
        shift_dr(24, d, o);
        shift_dr(24, '0, o);
        $display("RESULT T8 MFI_CFG write/read back 0x%06h (expected 0x%06h) %s", o[23:0],
                 mf[9].cfg, o[23:0] == mf[9].cfg ? "PASS" : "FAIL");
        if (o[23:0] != mf[9].cfg) errors++;
      end
      n_ok = 0; n_det = '{0, 0, 0};
      foreach (mf[f]) begin
        for (int a = 0; a < 3; a++) begin
          set_mfi(mf[f].cfg);
          mbist_run(a[1:0], st);
          if (st[1]) res = "detected"; else res = "escaped";
          $display("MFAULT %s,%s,%s,elem%0d,addr%0d,nfail%0d", mf[f].name, alg_name[a],
                   res, st[4:2], st[13:6], st[45:30]);
          if (st[1]) n_det[a]++;
          if (st[0] && st[1] == mf[f].exp[a]) n_ok++;
          else $display("  T8 %s / %s: got %0b, theory says %0b", mf[f].name, alg_name[a],
                        st[1], mf[f].exp[a]);
        end
      end
      set_mfi('0);
      $display("RESULT T8 memory faults detected: MATS+ %0d/10, March C- %0d/10, MSCAN %0d/10",
               n_det[0], n_det[1], n_det[2]);
      $display("RESULT T8 detection matrix vs. March test theory: %0d of 30 cells agree %s",
               n_ok, n_ok == 30 ? "PASS" : "FAIL");
      if (n_ok != 30) errors++;
    end

    // T9 ----------------------------------------------------------------------
    // Logic BIST: signature against the software model, then the logic fault
    // campaign (FI_CFG faults) with LBIST instead of tester patterns.
    begin
      int lb_n [3];
      logic [31:0] gold [3], sig;
      bit done;
      int n_det [3], n_faults;
      lb_n = '{16, 64, 256};
      set_fi_cfg('0);
      foreach (lb_n[i]) begin
        gold[i] = lbist_model(lb_n[i]);
        lbist_run(lb_n[i], sig, done);
        $display("RESULT T9 LBIST %0d patterns: signature 0x%08h, model 0x%08h, done %0b %s",
                 lb_n[i], sig, gold[i], done, (done && sig == gold[i]) ? "PASS" : "FAIL");
        if (!(done && sig == gold[i])) errors++;
      end
      n_det = '{0, 0, 0}; n_faults = 0;
      for (int s = 0; s < FI_NUM_SITES; s++) begin
        for (int bt = 0; bt < FI_WIDTH[s]; bt++) begin
          for (int v = 0; v < 2; v++) begin
            bit det [3];
            fi_site_e site_v;
            site_v = fi_site_e'(s);
            set_fi_cfg({1'b1, v[0], 3'(s), 5'(bt)});
            foreach (lb_n[i]) begin
              lbist_run(lb_n[i], sig, done);
              det[i] = (sig != gold[i]);
              if (det[i]) n_det[i]++;
            end
            n_faults++;
            $display("LFAULT %s,%0d,sa%0d,%0d,%0d,%0d", site_v.name(), bt, v, det[0], det[1], det[2]);
          end
        end
      end
      set_fi_cfg('0);
      foreach (lb_n[i])
        $display("RESULT T9 LBIST coverage with %0d patterns: %0d of %0d faults (%0.1f %%)",
                 lb_n[i], n_det[i], n_faults, 100.0 * n_det[i] / n_faults);
    end

    // T6 ----------------------------------------------------------------------
    begin
      logic [L-1:0]    c, r;
      logic [ST_W-1:0] st_after;
      c = chain('0, {ST_W{1'b1}}, '0);
      shift_ir(I_SCAN);
      shift_dr(L, MAXL'(rev(c)), o);          // state = all ones
      shift_ir(I_DUT_RESET);                    // reset active while this IR is selected
      shift_ir(I_SCAN);
      shift_dr(L, '0, o);                        // capture with pi = 0 (hold), then unload
      // after reset the state is 0; the capture with en=0 keeps it 0
      r = rev(o[L-1:0]);
      st_after = r[PI_W +: ST_W];
      $display("RESULT T6 DUT_RESET: state after reset 0x%08h %s", st_after,
               st_after == '0 ? "PASS" : "FAIL");
      if (st_after != '0) errors++;
    end

    $display("TB_ATE_TOP: %s (%0d errors)", errors == 0 ? "ALL TESTS PASSED" : "FAILED", errors);
    $finish;
  end

  initial begin
    #(2s);
    $fatal(1, "watchdog");
  end

endmodule
