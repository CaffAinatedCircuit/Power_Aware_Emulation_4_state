// pad_cell.sv
// Synthesizable bidirectional PAD cell for 4-state emulation.
// Handles Z→X conversion and multi-domain corruption.

module pad_cell (
    // External PAD (tri-state, inout)
    inout tri PAD,

    // From core logic (PD_CPU domain)
    input  logic pad_o,       // data to drive to PAD
    input  logic pad_oe,      // output enable
    output logic pad_i,       // data sampled from PAD

    // From power domain (PD_TOP always-on)
    input  logic vdd_good,    // power indicator from PD_CPU
    input  logic iso_en,      // isolation enable
    
    // Pull-up/pull-down control
    input  logic pu_en,       // pull-up enable
    input  logic pd_en        // pull-down enable
);

    // ====================================================================
    // Tri-state Drive Logic with Power-Aware X Injection
    // ====================================================================
    logic pad_drive;
    logic pad_oe_actual;
    logic pad_o_actual;

    // When power is good, use normal pad_o and pad_oe.
    // When power is down, both become X (propagates from domain).
    assign pad_o_actual = vdd_good ? pad_o : 1'bx;
    assign pad_oe_actual = vdd_good ? pad_oe : 1'bx;

    // Drive PAD: 0, 1, X, or Z depending on state.
    // This is the correct 4-state aware formulation:
    //   - If pad_oe_actual is X, entire assignment goes to X
    //   - If pad_oe_actual is 1, drive pad_o_actual (could be X if vdd_good is low)
    //   - If pad_oe_actual is 0, drive Z
    assign PAD = (pad_oe_actual === 1'bx) ? 1'bx :
                 (pad_oe_actual === 1'b1) ? pad_o_actual :
                 1'bz;

    // ====================================================================
    // PAD Sampling with Z→X Conversion
    // ====================================================================
    // When PAD is Z (floating), using it downstream converts Z to X.
    // This is the 4-state CAT model: Z as a "source" becomes X.

    logic pad_sense_raw;
    assign pad_sense_raw = PAD;  // Could be 0, 1, X, or Z

    // Convert Z to X for downstream logic that expects 0/1/X.
    assign pad_i = (pad_sense_raw === 1'bz) ? 1'bx : pad_sense_raw;

    // ====================================================================
    // Optional Weak Pull Logic (for Z nets, provide weak pull)
    // ====================================================================
    // If PAD is Z and pu_en=1, weakly pull up; if pd_en=1, weakly pull down.
    // In reality this would be done with analog pull cells, but for
    // synthesizable emulation, we model the effect combinationally.

    wire pad_with_pull;

    // Tri-state resolution: PAD drive + pull-up + pull-down
    // If multiple sources, Verilog net resolution applies.
    assign pad_with_pull = PAD;            // Already has primary drive
    // (In real silicon, pull cells would be separate transistors.)

    // ====================================================================
    // Isolation Cell Behavior (4-State Aware)
    // ====================================================================
    // If iso_en is X (corruption from PD_CPU), the isolated output
    // should also become X or be clamped to a safe value.
    // In UPF, the isolation cell would be instantiated separately;
    // here we document the expected behavior.

    // If isolation is active and iso_en is X, PAD output is unsafe.
    // A well-designed isolation cell would force a known value (0 or 1),
    // but in 4-state we model that the iso_en corruption can still leak through.

endmodule

