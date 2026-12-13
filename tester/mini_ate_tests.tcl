# mini_ate_tests.tcl -- hardware tester for the Mini-ATE DUT (OpenOCD / Jim Tcl)
#
# Runs on the PC, talks to the DUT on the PYNQ-Z1 only through JTAG, like an
# ATE talks to a chip. Mirrors tb/tb_ate_top.sv:
#
#   T1  IDCODE (OpenOCD's own chain scan after TAP reset + explicit IDCODE scan)
#   T2  BYPASS: 1-bit delay
#   T3  scan chain integrity (flush test, 2 x chain length in one shift)
#   T4  N_PAT random scan patterns, response vs. an independent reference model
#   T6  DUT_RESET instruction clears the state register
#   T7  FI_CFG register write / read back
#   T5  fault campaign on hardware: every stuck-at fault on the fault-site
#       nets is switched on through the JTAG instruction FI_CFG, then N_FPAT
#       random patterns (+ 2 top-up patterns) are applied. Output in the same
#       FAULT/CURVE format as the simulation, see compare_faults.ps1.
#
# The pattern generator is the same xorshift32 as in the testbench, drawn in
# the same order, so SEED=1 on hardware applies exactly the simulation's
# patterns.
#
#   openocd -f ft4232h.cfg -c "set N_PAT 200; set N_FPAT 64; set SEED 1" -f mini_ate_tests.tcl
#
# Result lines start with "RESULT", like in the simulation log.

if {![info exists N_PAT]} { set N_PAT 200 }
if {![info exists SEED]}  { set SEED 1 }
if {![info exists N_FPAT]} { set N_FPAT 64 }
if {![info exists KHZ]}   { set KHZ 1000 }
adapter speed $KHZ

set TAP mate.tap
set PI_W 19; set ST_W 29; set PO_W 37
set L [expr {$PI_W + $ST_W + $PO_W}]
set IDCODE 0x1a7e0001
set I_IDCODE 0x1; set I_SCAN 0x2; set I_DUT_RESET 0x3; set I_FI_CFG 0x4; set I_BYPASS 0xf

init

# ---- xorshift32, identical to the testbench --------------------------------
set ::rng_s [expr {$SEED == 0 ? 1 : $SEED & 0xffffffff}]
proc rng32 {} {
    set s $::rng_s
    set s [expr {($s ^ ($s << 13)) & 0xffffffff}]
    set s [expr {$s ^ ($s >> 17)}]
    set s [expr {($s ^ ($s << 5)) & 0xffffffff}]
    set ::rng_s $s
    return $s
}

# ---- bit lists <-> drscan fields --------------------------------------------
# A bit list is in shift order: element 0 goes in first (TDI) and the first
# element of the result came out first (TDO).
proc hexval {h} {
    if {![string match 0x* $h]} { set h 0x$h }
    return [expr {$h}]
}

proc scan_bits {bits} {
    set args {}
    set n [llength $bits]
    for {set i 0} {$i < $n} {incr i 32} {
        set w [expr {$n - $i < 32 ? $n - $i : 32}]
        set v 0
        for {set j 0} {$j < $w} {incr j} {
            set v [expr {$v | ([lindex $bits [expr {$i + $j}]] << $j)}]
        }
        lappend args $w [format 0x%x $v]
    }
    set res [drscan $::TAP {*}$args]
    set out {}
    set i 0
    foreach h $res {
        set w [expr {$n - $i < 32 ? $n - $i : 32}]
        set v [hexval $h]
        for {set j 0} {$j < $w} {incr j} { lappend out [expr {($v >> $j) & 1}] }
        incr i 32
    }
    return $out
}

proc word_bits {v w} {
    set b {}
    for {set j 0} {$j < $w} {incr j} { lappend b [expr {($v >> $j) & 1}] }
    return $b
}

proc bits_word {bits from w} {
    set v 0
    for {set j 0} {$j < $w} {incr j} {
        set v [expr {$v | ([lindex $bits [expr {$from + $j}]] << $j)}]
    }
    return $v
}

# Chain vector -> shift order. The first bit shifted in ends up deepest in the
# chain (po[36], next to TDO), the last one in pi[0] (next to TDI).
proc chain_bits {po st pi} {
    set b {}
    for {set i 36} {$i >= 0} {incr i -1} { lappend b [expr {($po >> $i) & 1}] }
    for {set i 28} {$i >= 0} {incr i -1} { lappend b [expr {($st >> $i) & 1}] }
    for {set i 18} {$i >= 0} {incr i -1} { lappend b [expr {($pi >> $i) & 1}] }
    return $b
}

# Response (shift order) -> {po st pi}. The first bit out is po[36].
proc split_resp {bits} {
    set po 0; set st 0; set pi 0
    for {set j 0} {$j < 37} {incr j} { set po [expr {$po | ([lindex $bits $j] << (36 - $j))}] }
    for {set j 0} {$j < 29} {incr j} { set st [expr {$st | ([lindex $bits [expr {37 + $j}]] << (28 - $j))}] }
    for {set j 0} {$j < 19} {incr j} { set pi [expr {$pi | ([lindex $bits [expr {66 + $j}]] << (18 - $j))}] }
    return [list $po $st $pi]
}

# ---- reference model, from the specification in mac8_core.sv's header ------
proc ref_model {pi st} {
    set a   [expr {$pi & 0xff}]
    set b   [expr {($pi >> 8) & 0xff}]
    set op  [expr {($pi >> 16) & 0x3}]
    set en  [expr {($pi >> 18) & 0x1}]
    set acc [expr {$st & 0xfffff}]
    set cnt [expr {($st >> 20) & 0xff}]
    set ovf [expr {($st >> 28) & 0x1}]
    set prod [expr {$a * $b}]
    set po [expr {(($acc == 0) << 36) | ($prod << 20) | $acc}]
    set stn $st
    if {$en} {
        switch $op {
            1 {
                set s [expr {$acc + $prod}]
                set stn [expr {(($ovf | (($s >> 20) & 1)) << 28) | ((($cnt + 1) & 0xff) << 20) | ($s & 0xfffff)}]
            }
            2 { set stn [expr {(1 << 20) | $prod}] }
            3 { set stn 0 }
        }
    }
    return [list $stn $po]
}

proc rand_pi {} {
    set p [expr {[rng32] & 0x7ffff}]
    set en [expr {([rng32] % 4) != 0}]
    return [expr {($p & 0x3ffff) | ($en << 18)}]
}
proc rand_st {} { return [expr {[rng32] & 0x1fffffff}] }

set errors 0
proc result {name ok text} {
    if {!$ok} { incr ::errors }
    echo [format "RESULT %s %s %s" $name $text [expr {$ok ? "PASS" : "FAIL"}]]
}

# ---- T1 IDCODE -----------------------------------------------------------------
# OpenOCD has already reset the TAP and checked the IDCODE against
# -expected-id during init (see the "tap/device found" line above).
irscan $TAP $I_IDCODE
set id [bits_word [scan_bits [word_bits 0 32]] 0 32]
result T1 [expr {$id == $IDCODE}] [format "IDCODE read 0x%08x (expected 0x%08x)" $id $IDCODE]

# ---- T2 BYPASS -----------------------------------------------------------------
irscan $TAP $I_BYPASS
set o [scan_bits [concat [word_bits 0xc0ffee11 32] 0]]
set got [bits_word $o 1 32]
result T2 [expr {$got == 0xc0ffee11 && [lindex $o 0] == 0}] \
    [format "BYPASS: out\[32:1\] 0x%08x, out\[0\] %d" $got [lindex $o 0]]

# ---- T3 chain flush ------------------------------------------------------------
irscan $TAP $I_SCAN
set p {}
for {set i 0} {$i < $L} {incr i 32} { set p [concat $p [word_bits [rng32] 32]] }
set p [lrange $p 0 [expr {$L - 1}]]
set np {}
foreach b $p { lappend np [expr {1 - $b}] }
set o [scan_bits [concat $p $np]]
result T3 [expr {[lrange $o $L end] eq $p}] "chain flush, length $L:"

# ---- pattern application ---------------------------------------------------------
# Apply a list of patterns (PI values + state). The response of pattern k is
# unloaded while pattern k+1 is loaded; one extra load unloads the last one.
# Returns {number of mismatching responses, index of the first one or -1}.
proc apply_list {pis sts verbose} {
    set n [llength $pis]
    set n_bad 0; set first_bad -1
    for {set k 0} {$k <= $n} {incr k} {
        if {$k < $n} { set pi [lindex $pis $k]; set st [lindex $sts $k] } else { set pi 0; set st 0 }
        set o [scan_bits [chain_bits 0 $st $pi]]
        if {$k > 0} {
            lassign [ref_model $pi_prev $st_prev] st_n po_n
            lassign [split_resp $o] po_r st_r pi_r
            if {$po_r != $po_n || $st_r != $st_n || $pi_r != $pi_prev} {
                incr n_bad
                if {$first_bad < 0} { set first_bad [expr {$k - 1}] }
                if {$verbose && $n_bad <= 3} {
                    echo [format "  pattern %d mismatch: po %010x/%010x st %08x/%08x pi %05x/%05x (got/exp)" \
                          [expr {$k - 1}] $po_r $po_n $st_r $st_n $pi_r $pi_prev]
                }
            }
        }
        set pi_prev $pi; set st_prev $st
    }
    return [list $n_bad $first_bad]
}

proc run_patterns {n verbose} {
    set pis {}; set sts {}
    for {set k 0} {$k < $n} {incr k} { lappend pis [rand_pi]; lappend sts [rand_st] }
    return [apply_list $pis $sts $verbose]
}

# Deterministic top-up patterns for the random-pattern-resistant faults, the
# same two as in the testbench:
#   D1: acc = 0, hold                     -> acc_zero must read 1
#   D2: acc = FFFFF, cnt = 5, mac 255*255 -> carry out of the adder
proc run_topup {} {
    return [apply_list [list 0x40000 0x5ffff] [list 0 0x5fffff] 0]
}

proc set_fault {cfg} {
    irscan $::TAP $::I_FI_CFG
    set o [scan_bits [word_bits $cfg 10]]
    irscan $::TAP $::I_SCAN
    return [bits_word $o 0 10]
}

# ---- T4 random patterns vs reference model ----------------------------------------
irscan $TAP $I_SCAN
set t0 [clock milliseconds]
lassign [run_patterns $N_PAT 1] n_bad fb
set dt [expr {[clock milliseconds] - $t0}]
result T4 [expr {$n_bad == 0}] "$N_PAT random scan patterns vs reference model: $n_bad mismatches"
echo [format "INFO T4 %d patterns in %d ms (%.1f patterns/s at adapter speed %s kHz)" \
      $N_PAT $dt [expr {1000.0 * $N_PAT / ($dt > 0 ? $dt : 1)}] $KHZ]

# ---- T7 FI_CFG register write / read back -----------------------------------------
set cfg [expr {(1 << 9) | (0 << 8) | (3 << 5) | 2}]
set_fault $cfg
set back [set_fault 0]
result T7 [expr {$back == $cfg}] [format "FI_CFG write/read back 0x%03x (expected 0x%03x)" $back $cfg]

# ---- T5 fault campaign on hardware ---------------------------------------------------
# Every stuck-at fault on the fault-site nets is switched on through FI_CFG,
# then the same N_FPAT random patterns are applied as in the testbench.
if {$N_FPAT > 0} {
    set sites  {FI_PROD FI_SUM FI_CNTINC FI_OPDEC FI_ZERO}
    set widths {16 21 8 4 1}
    set n_faults 0; set n_det 0; set n_top 0; set n_red 0
    set det_at {}
    set t0 [clock milliseconds]
    for {set s 0} {$s < 5} {incr s} {
        for {set bt 0} {$bt < [lindex $widths $s]} {incr bt} {
            for {set v 0} {$v < 2} {incr v} {
                set_fault [expr {(1 << 9) | ($v << 8) | ($s << 5) | $bt}]
                set ::rng_s [expr {(($SEED ^ 0x5a5a1234) | 1) & 0xffffffff}]
                lassign [run_patterns $N_FPAT 0] nb fb
                incr n_faults
                set how random
                if {$nb > 0} { incr n_det } else {
                    lassign [run_topup] nb2 fb2
                    if {$nb2 > 0} { incr n_top; set how topup } else { set how undetected }
                }
                if {$s == 3 && $bt == 0} { incr n_red; append how _redundant }
                lappend det_at $fb
                echo [format "FAULT %s,%d,sa%d,%s,%d" [lindex $sites $s] $bt $v $how $fb]
            }
        }
    }
    set_fault 0
    set dt [expr {[clock milliseconds] - $t0}]
    echo [format "RESULT T5 fault campaign: %d stuck-at faults, %d detected with %d random patterns -> coverage %.1f %%" \
          $n_faults $n_det $N_FPAT [expr {100.0 * $n_det / $n_faults}]]
    echo [format "RESULT T5 + 2 deterministic top-up patterns: %d more detected -> %.1f %% of all, %.1f %% of %d testable (%d redundant)" \
          $n_top [expr {100.0 * ($n_det + $n_top) / $n_faults}] \
          [expr {100.0 * ($n_det + $n_top) / ($n_faults - $n_red)}] [expr {$n_faults - $n_red}] $n_red]
    foreach cp {1 2 4 8 16 32 64 128 256} {
        if {$cp > $N_FPAT} break
        set c 0
        foreach f $det_at { if {$f >= 0 && $f < $cp} { incr c } }
        echo [format "CURVE %d patterns: %.1f %%" $cp [expr {100.0 * $c / $n_faults}]]
    }
    echo [format "INFO T5 campaign took %d ms" $dt]
    # The DUT must be fault-free again
    lassign [run_patterns 50 1] nb fb
    result T5 [expr {$nb == 0}] "fault switched off again, 50 patterns: $nb mismatches"
}

# ---- T6 DUT_RESET -----------------------------------------------------------------
irscan $TAP $I_SCAN
scan_bits [chain_bits 0 0x1fffffff 0]
irscan $TAP $I_DUT_RESET
irscan $TAP $I_SCAN
lassign [split_resp [scan_bits [chain_bits 0 0 0]]] po_r st_r pi_r
result T6 [expr {$st_r == 0}] [format "DUT_RESET: state after reset 0x%08x" $st_r]

echo [format "MINI_ATE_HW: %s (%d errors)" [expr {$errors == 0 ? "ALL TESTS PASSED" : "FAILED"}] $errors]
shutdown
