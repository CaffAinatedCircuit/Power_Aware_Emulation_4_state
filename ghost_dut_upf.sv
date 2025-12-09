// ghost_dut_upf.sv
// DUT with explicit UPF power domain signals passed in (not internally generated).

module ghost_dut_upf #(
    parameter ADDR_W = 4,
    parameter DATA_W = 8
) (
    input  logic              clk,
    input  logic              rst_n,

    // ====================================================================
    // Power Signals from UPF (External Power Model in Testbench)
    // ====================================================================
    // These come from TCL power model, not generated inside DUT.
    input  logic              vdd_lv,       // Always-on supply (PD_TOP)
    input  logic              vdd_hv,       // Switchable supply (PD_CPU, PD_MEM)
    input  logic              pg_ret_en,    // Retention enable from power mgmt
    input  logic              iso_en,       // Isolation cell enable

    // Power-aware control signals
    input  logic              cpu_pwr_sw,   // Power switch control
    input  logic              ret_save,     // Retention save signal
    input  logic              ret_restore,  // Retention restore signal

    // Test/trigger signals
    input  logic              trig_force_x,
    input  logic              trig_illegal_state,
    input  logic              trig_uninit_read,

    // PAD (bidirectional)
    inout  tri                pad,

    // Observable outputs
    output logic [DATA_W-1:0] out_power_x,
    output logic [DATA_W-1:0] out_prop_x,
    output logic [DATA_W-1:0] out_uninit_reg,
    output logic [DATA_W-1:0] out_uninit_mem,
    output logic [DATA_W-1:0] out_illegal_case,
    output logic [DATA_W-1:0] out_pad_sample,
    output logic              out_multidrv_x,
    output logic              out_undriven_x,
    output logic              dram_retention_ok,
    output logic              dram_access_ok
);

    // ====================================================================
    // 1) Power-Down Event: Registers respond to external VDD_HV
    // ====================================================================
    // vdd_hv comes from UPF power model external to DUT.
    // When vdd_hv goes low, all PD_CPU registers become X.
    logic [DATA_W-1:0] pd_reg;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pd_reg <= '0;
        end else if (!vdd_hv) begin
            // VDD_HV from UPF is low: domain powered off, state → X
            pd_reg <= 'x;
        end else begin
            pd_reg <= pd_reg + 1;
        end
    end

    assign out_power_x = pd_reg;

    // ====================================================================
    // 2) X Propagation with externally controlled triggers
    // ====================================================================
    logic [DATA_W-1:0] prop_reg;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            prop_reg <= '0;
        end else if (trig_force_x && vdd_hv) begin
            // trig_force_x can inject X in PD_CPU when power is present
            prop_reg[0] <= 1'bx;
        end else if (!vdd_hv) begin
            // If power drops, entire reg becomes X
            prop_reg <= 'x;
        end else begin
            prop_reg <= prop_reg + 1;
        end
    end

    assign out_prop_x = prop_reg;

    // ====================================================================
    // 3) Uninitialized signal
    // ====================================================================
    logic [DATA_W-1:0] uninit_reg;

    always_ff @(posedge clk) begin
        if (trig_uninit_read) begin
            out_uninit_reg <= uninit_reg;
        end else begin
            uninit_reg     <= uninit_reg + 1;
            out_uninit_reg <= uninit_reg;
        end
    end

    // ====================================================================
    // 4) Uninitialized memory (via DRAM PHY with UPF support)
    // ====================================================================
    logic mem_req, mem_we;
    logic [ADDR_W-1:0] mem_addr;
    logic [DATA_W-1:0] mem_wdata, mem_rdata;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mem_addr <= '0;
            mem_we <= 1'b0;
            mem_req <= 1'b1;
        end else if (trig_uninit_read) begin
            mem_we <= 1'b0;
        end else begin
            mem_addr <= mem_addr + 1'b1;
            mem_we <= 1'b1;
            mem_wdata <= mem_addr;
        end
    end

    dram_phy_upf #(
        .ADDR_W(ADDR_W),
        .DATA_W(DATA_W)
    ) u_dram_phy (
        .clk          (clk),
        .rst_n        (rst_n),
        .vdd          (vdd_hv),           // Passes VDD_HV from UPF
        .vss          (1'b0),
        .pg_ret_en    (pg_ret_en),        // Retention enable from UPF
        .rst_ret      (1'b0),
        .req          (mem_req),
        .we           (mem_we),
        .addr         (mem_addr),
        .wdata        (mem_wdata),
        .rdata        (mem_rdata),
        .retention_ok (dram_retention_ok),
        .access_allowed (dram_access_ok)
    );

    assign out_uninit_mem = mem_rdata;

    // ====================================================================
    // 5) RTL Injection: Illegal case still present
    // ====================================================================
    typedef enum logic [1:0] {
        S_IDLE = 2'b00,
        S_RUN  = 2'b01,
        S_END  = 2'b10
    } state_t;

    state_t state, next;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            state <= S_IDLE;
        else
            state <= next;
    end

    always_comb begin
        next = state;
        unique case (state)
            S_IDLE: next = S_RUN;
            S_RUN : next = S_END;
            S_END : next = S_END;
            default: next = 'x;
        endcase

        if (trig_illegal_state)
            next = 2'b11;
    end

    assign out_illegal_case = { {(DATA_W-2){1'b0}}, state };

    // ====================================================================
    // 6) PAD: Synthesizable PAD cell with power awareness
    // ====================================================================
    logic pad_oe;
    logic pad_o;

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pad_oe <= 1'b0;
            pad_o  <= 1'b0;
        end else begin
            pad_oe <= (state == S_RUN) && vdd_hv;  // OE controlled by both state and power
            pad_o  <= ~pad_o;
        end
    end

    // PAD drive: explicit Z/X handling
    assign pad = (vdd_hv === 1'bx) ? 1'bx :   // If VDD_HV corrupted, PAD corrupted
                 (pad_oe === 1'bx) ? 1'bx :    // If OE corrupted, PAD corrupted
                 (pad_oe === 1'b1) ? pad_o :
                 1'bz;

    logic pad_i;
    assign pad_i = (pad === 1'bz) ? 1'bx : pad;
    assign out_pad_sample = { {(DATA_W-1){1'b0}}, pad_i };

    // ====================================================================
    // 7) Multi-driven net (unchanged)
    // ====================================================================
    tri md_net;
    assign md_net = (state == S_RUN) ? 1'b0 : 1'bz;
    assign md_net = trig_force_x     ? 1'b1 : 1'bz;
    assign out_multidrv_x = (md_net === 1'bx);

    // ====================================================================
    // 8) Undriven net (unchanged)
    // ====================================================================
    wire undriven_wire;
    assign out_undriven_x = (undriven_wire === 1'bx) || (undriven_wire === 1'bz);

endmodule
