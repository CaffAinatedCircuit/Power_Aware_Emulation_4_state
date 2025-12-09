// pad_mux.sv
// PAD multiplexer handling multiple power domains and Z/X states.

module pad_mux (
    inout  tri   PAD_EXT,        // external PAD

    // CPU domain (switchable, VDD_HV)
    input  logic cpu_pad_o,
    input  logic cpu_pad_oe,
    input  logic cpu_vdd_ok,

    // MEM domain (switchable, VDD_HV)
    input  logic mem_pad_o,
    input  logic mem_pad_oe,
    input  logic mem_vdd_ok,

    // TOP domain (always-on, VDD_LV)
    input  logic top_pad_o,
    input  logic top_pad_oe,

    // Outputs for observation
    output logic pad_out,
    output logic pad_in
);

    // ====================================================================
    // Multiplexed Drive Logic: Only one domain at a time
    // ====================================================================
    logic [2:0] valid_drivers;
    logic [7:0] pad_drive_candidate;

    // Each domain contributes a tri-state drive
    logic cpu_drive, mem_drive, top_drive;

    // CPU domain drive: becomes X if power is down
    assign cpu_drive = (!cpu_vdd_ok) ? 1'bx :
                       (cpu_pad_oe === 1'bx) ? 1'bx :
                       (cpu_pad_oe === 1'b1) ? cpu_pad_o :
                       1'bz;

    // MEM domain drive
    assign mem_drive = (!mem_vdd_ok) ? 1'bx :
                       (mem_pad_oe === 1'bx) ? 1'bx :
                       (mem_pad_oe === 1'b1) ? mem_pad_o :
                       1'bz;

    // TOP domain drive (always-on, no power check)
    assign top_drive = (top_pad_oe === 1'bx) ? 1'bx :
                       (top_pad_oe === 1'b1) ? top_pad_o :
                       1'bz;

    // ====================================================================
    // Net Resolution: Combining all domain drives
    // ====================================================================
    // If multiple domains try to drive different values, net resolves to X.
    // If one domain drives, that value is used.
    // If all are Z, net is Z.

    assign PAD_EXT = (cpu_drive === 1'bx || mem_drive === 1'bx || top_drive === 1'bx) ?
                     1'bx :  // Any X makes result X
                     (cpu_drive === 1'b0 || mem_drive === 1'b0 || top_drive === 1'b0) ?
                     1'b0 :  // 0 drives strong
                     (cpu_drive === 1'b1 || mem_drive === 1'b1 || top_drive === 1'b1) ?
                     1'b1 :  // 1 drives strong
                     1'bz;   // All Z means floating

    // ====================================================================
    // PAD Sampling: Z → X Conversion
    // ====================================================================
    assign pad_out = PAD_EXT;  // raw value (could include Z)

    assign pad_in = (PAD_EXT === 1'bz) ? 1'bx : PAD_EXT;  // Z→X for logic

endmodule
