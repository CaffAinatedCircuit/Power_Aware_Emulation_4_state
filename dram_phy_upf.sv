// dram_phy_upf.sv
// Synthesizable DRAM PHY that properly models retention under power gating.
// This addresses the paper's issue: "DRAM access not possible after wakeup
// due to lack of retention handling in DRAM's RESET."

module dram_phy_upf #(
    parameter ADDR_W = 16,
    parameter DATA_W = 32
) (
    input  logic                clk,
    input  logic                rst_n,

    // Power pins from UPF domains
    input  logic                vdd,        // VDD_HV from UPF power switch
    input  logic                vss,

    // Retention signals from UPF
    input  logic                pg_ret_en,  // retention enable (from UPF save/restore)
    input  logic                rst_ret,    // RESET signal during retention

    // Controller interface
    input  logic                req,
    input  logic                we,
    input  logic [ADDR_W-1:0]   addr,
    input  logic [DATA_W-1:0]   wdata,
    output logic [DATA_W-1:0]   rdata,

    // Status/debug for 4-state emulation
    output logic                retention_ok,
    output logic                access_allowed
);

    logic [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];
    logic [ADDR_W-1:0] saved_addr;
    logic              saved_addr_valid;

    // ====================================================================
    // Power State Machine
    // ====================================================================
    typedef enum logic [1:0] {
        POWER_ON      = 2'b00,
        POWER_GATING  = 2'b01,
        POWER_OFF     = 2'b10,
        POWER_RESTORE = 2'b11
    } pwr_state_t;

    pwr_state_t pstate, pstate_next;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            pstate <= POWER_ON;
        else
            pstate <= pstate_next;
    end

    always_comb begin
        pstate_next = pstate;
        case (pstate)
            POWER_ON:
                if (!vdd) pstate_next = POWER_GATING;

            POWER_GATING:
                if (!pg_ret_en)
                    pstate_next = POWER_OFF;
                else
                    pstate_next = POWER_ON;  // retention active, not really off

            POWER_OFF:
                if (vdd) pstate_next = POWER_RESTORE;

            POWER_RESTORE:
                pstate_next = POWER_ON;
        endcase
    end

    // ====================================================================
    // Retention Logic: Model correct vs. incorrect retention
    // ====================================================================
    logic [ADDR_W-1:0] mem_retained [0:(1<<ADDR_W)-1];
    logic              retention_valid;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            retention_valid <= 1'b0;
            retention_ok <= 1'b0;
        end else if (pstate == POWER_GATING && pg_ret_en === 1'b1) begin
            // Save state before power off
            mem_retained <= mem;
            retention_valid <= 1'b1;
            retention_ok <= 1'b1;
        end else if (pstate == POWER_OFF && !pg_ret_en) begin
            // Power off without retention: memory state becomes X
            integer i;
            for (i = 0; i < (1<<ADDR_W); i++) begin
                mem[i] <= 'x;
            end
            retention_valid <= 1'b0;
            retention_ok <= 1'b0;
        end else if (pstate == POWER_RESTORE && vdd === 1'b1) begin
            // Restore retained state, OR if no retention, mem stays X
            if (retention_valid && pg_ret_en === 1'b1) begin
                mem <= mem_retained;
                retention_ok <= 1'b1;
            end else begin
                // Bug: no retention defined or pg_ret_en corrupted
                retention_ok <= 1'b0;
            end
        end
    end

    // ====================================================================
    // RESET Handling During Retention
    // ====================================================================
    // This is the critical bug from the paper: RESET not properly handled
    // during retention, causing X propagation after wakeup.

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            saved_addr <= '0;
            saved_addr_valid <= 1'b0;
        end else if (!rst_ret && pstate == POWER_GATING && pg_ret_en) begin
            // During retention, RESET is held; save current address register
            saved_addr <= addr;
            saved_addr_valid <= 1'b1;
        end else if (rst_ret && pstate == POWER_RESTORE) begin
            // RESET released after restore; address register restored
            // If retention is broken, address becomes X
            if (!retention_ok)
                saved_addr <= 'x;
        end
    end

    // ====================================================================
    // Data Access
    // ====================================================================
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rdata <= '0;
            access_allowed <= 1'b0;
        end else if (!vdd) begin
            // Power down: no access, output X
            rdata <= 'x;
            access_allowed <= 1'b0;
        end else if (pstate == POWER_RESTORE && !retention_ok) begin
            // Just restored but retention was broken: address may be X
            rdata <= mem[saved_addr];  // If saved_addr is X, read is X
            access_allowed <= 1'b0;
        end else if (req) begin
            if (we)
                mem[addr] <= wdata;
            rdata <= mem[addr];
            access_allowed <= 1'b1;
        end
    end

endmodule
