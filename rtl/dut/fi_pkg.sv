// -----------------------------------------------------------------------------
// fi_pkg.sv -- simulation-only fault injection for the device under test
//
// Every net that is a candidate fault site passes through fi_pkg::fi().
// The testbench selects ONE fault at a time (site, bit, stuck value). With no
// fault selected (fi_site = -1) fi() returns its input unchanged.
//
// In synthesis (SYNTHESIS defined) fi_pkg is absent. The hardware has its own
// injector driven over JTAG (instruction FI_CFG, see mac8_core.sv).
// -----------------------------------------------------------------------------
package fi_pkg;

  // Fault sites inside mac8_core (one id per multi-bit net)
  typedef enum int {
    FI_NONE   = -1,
    FI_PROD   = 0,   // 16-bit product a*b
    FI_SUM    = 1,   // 21-bit accumulator sum
    FI_CNTINC = 2,   // 8-bit counter increment
    FI_OPDEC  = 3,   // 4-bit one-hot opcode decode {clr, load, mac, hold}
    FI_ZERO   = 4    // 1-bit acc == 0 flag
  } fi_site_e;

  localparam int FI_NUM_SITES = 5;
  localparam int FI_WIDTH [FI_NUM_SITES] = '{16, 21, 8, 4, 1};

  fi_site_e fi_site = FI_NONE;
  int       fi_bit  = 0;
  bit       fi_val  = 1'b0;

  // Apply the selected stuck-at fault to net 'v' of fault site 'site'.
  function automatic logic [31:0] fi(input logic [31:0] v, input fi_site_e site);
    logic [31:0] r;
    r = v;
    if (site == fi_site) r[fi_bit] = fi_val;
    return r;
  endfunction

  function automatic void fi_clear();
    fi_site = FI_NONE;
  endfunction

  function automatic void fi_set(input fi_site_e site, input int b, input bit val);
    fi_site = site;
    fi_bit  = b;
    fi_val  = val;
  endfunction

endpackage
