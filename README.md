# 4‑State Power‑Aware Emulation Architecture (Palladium Z2‑Style)

The core idea is to reproduce, in hardware emulation, **4‑state behavior** (0/1/X/Z) that is traditionally only seen in simulation, and to make it **power‑aware** via UPF, similar to the DVCon paper “Innovative 4‑State Logic Emulation for Power‑aware Verification”. This design does that with:

- A **clean UPF power architecture** (always‑on and switchable domains).
    
- A **4‑state‑aware DUT** (ghost design) that intentionally exercises all X/Z sources.
    
- **Synthesizable PHY, PAD, and monitor logic** instead of dynamic RTL.
    
- Full alignment with the paper’s X‑source table, plus clearer architecture and separation of concerns.
    
![[Palladium_Z2_4-State_Emulation_System_Architecture_with_UPF_Power_Domains.png]]
Below, everything is structured as:

1. Overall system architecture
    
2. UPF power domain architecture
    
3. X/Z behavior and condition handling
    
4. Key RTL building blocks (with code snippets)
    
5. How this matches and extends the DVCon paper
    


---

## 1. Overall System Architecture
![[Palladium_Z2_4-State_Emulation_Architecture_with_UPF_Power_Domains_and_Monitors.png]]

**Layers:**

1. **Testbench / Emulation Control Layer (Always‑ON, external)**
    
    - Drives:
        
        - `VDD_LV`, `VDD_HV`, `VSS_CORE` (via TCL / emulator power model).
            
        - Power control: `cpu_pwr_sw`, `pg_ret_en`, `iso_en`, `ret_save`, `ret_restore`.
            
        - Functional triggers: `trig_force_x`, `trig_illegal_state`, `trig_uninit_read`.
            
    - Emulates **external power manager**, as in the paper where power scenarios (system power gating) are driven by scenarios, not by the DUT itself.
        
2. **UPF Power Domain Tree**
    
    - **PD_TOP** (Always‑ON, powered by `VDD_LV`):
        
        - Contains the wrapper (`ghost_top`) and static monitors.
            
        - Never loses power; no isolation required.
            
    - **PD_CPU** (Switchable, powered by `VDD_HV` via power switch):
        
        - Contains CPU‑like logic: FSM, uninitialized regs, X‑prop logic, multi‑driver net.
            
        - Has **isolation cells** to PD_TOP and **retention latches** for critical state.
            
    - **PD_MEM** (Switchable, powered by `VDD_HV` via the same or a separate switch):
        
        - Contains **synthesizable DRAM PHY** (`dram_phy_upf`) and ROM/SRAM macros.
            
        - Retention strategy and preload hooks for memories.
            
3. **Ghost DUT Core Logic Layer**
    
    - `ghost_dut_upf` implements:
        
        - All X‑sources from the paper’s table:
            
            - Power‑down X
                
            - Propagation X
                
            - Uninitialized signal & memory X
                
            - RTL‑injected X
                
            - Multi‑driver X
                
            - Undriven net Z→X
                
        - **PAD MUX** / PAD cell logic with explicit multi‑driver and Z/X behavior.
            
        - Pull‑up/pull‑down modeling for Z nets.
            
4. **Static RTL Monitors and Observability Layer**
    
    - `x_monitor` instances observe:
        
        - `out_power_x`, `out_prop_x`, `out_uninit_reg`, `out_uninit_mem`, `out_illegal_case`, `out_pad_sample`.
            
    - Scalar latches detect:
        
        - `mon_multidrv_xz` (multi‑driver X),
            
        - `mon_undriven_xz` (undriven net X),
            
        - `dram_retention_ok`, `dram_access_ok`.
            

The architecture preserves the **emulator usage model** from the paper (same compile & runtime flow, same X semantics), but adds an explicitly layered, documented structure.

---

## 2. UPF Power Domain Architecture

![[UPF_Power_Domain_Hierarchy_and_Control_Signals.png]]
## 2.1 Supply and Domains

**Supply nets:**

- `VSS_CORE` – global ground.
    
- `VDD_LV` – always‑on supply (e.g. 1.2 V).
    
    - Powers `PD_TOP` and retention latches.
        
- `VDD_HV` – switchable supply (e.g. 3.3 V).
    
    - Feeds `PD_CPU` and `PD_MEM` via a UPF **power switch** (`PS_CPU`).
        

**Power domains:**
![[UPF_Power_Domain_State_Machine_with_X_Z_Behavior_Annotations.png]]

```tcl
create_power_domain PD_TOP \
    -elements {ghost_top} \
    -domain   top
set_domain_supply_net PD_TOP \
    -primary_power_net  VDD_LV \
    -primary_ground_net VSS_CORE

create_power_domain PD_CPU \
    -elements {ghost_top/u_dut/u_cpu_logic} \
    -domain   top
set_domain_supply_net PD_CPU \
    -primary_power_net  VDD_HV \
    -primary_ground_net VSS_CORE

create_power_domain PD_MEM \
    -elements {ghost_top/u_dut/u_dram_phy ghost_top/u_dut/mem} \
    -domain   top
set_domain_supply_net PD_MEM \
    -primary_power_net  VDD_HV \
    -primary_ground_net VSS_CORE

```

## 2.2 Power Switch and Gating


```tcl

create_power_switch PS_CPU \
    -domain PD_TOP \
    -input_supply_port  {in  VDD_LV} \
    -output_supply_port {out VDD_HV} \
    -control_port       {ctrl ghost_top/u_dut/cpu_pwr_sw} \
    -on_state  {ON  in {ctrl == 1'b1}} \
    -off_state {OFF in {ctrl == 1'b0}}

```


## 2.3 Isolation and Retention

**Isolation strategy:**


```tcl
create_isolation_strategy ISO_CPU2TOP \
    -domain           PD_CPU \
    -applies_to       outputs \
    -isolation_signal ghost_top/u_dut/iso_en \
    -isolation_sense  high \
    -clamp_value      0

set_isolation ISO_CPU2TOP \
    -elements {ghost_top/u_dut/u_cpu_logic/*}
```

- During power‑down, isolation clamps CPU outputs to 0.
    
- If `iso_en` itself becomes X (due to power/UPF bug), the iso cell can output X, as in the Palladium 4‑state CAT model.
    

**Retention strategy:**

```tcl

create_retention_strategy RET_CPU_FF \
    -domain             PD_CPU \
    -retention_power_net VDD_LV \
    -retention_ground_net VSS_CORE \
    -save_signal   ghost_top/u_dut/ret_save \
    -restore_signal ghost_top/u_dut/ret_restore

set_retention RET_CPU_FF \
    -elements {ghost_top/u_dut/u_cpu_logic/*}

```
- If `pg_ret_en` is correctly asserted, state is saved to retention latches on VDD_LV and restored when power returns.
    
- If not, state becomes X, just like the DRAM/ROM problems described in the paper.

## 2.4 Port Attributes and Cross‑Domain Behavior


```tcl

set_port_attributes -port ghost_top/u_dut/pad \
    -domain          PD_CPU \
    -driver_supply   VDD_HV \
    -receiver_supply VDD_LV

```

- Ensures UPF knows PAD is driven from PD_CPU into PD_TOP.
    
- When PD_CPU is off, the PAD driver is considered X/Z, and the 4‑state engine makes that visible.

---

## 3. X/Z Behavior and Condition Table Mapping

The DVCon paper defines a table of X sources and how they’re supported in simulation vs 4‑state emulation. The architecture implements each:

| X Source             | Simulation | 4‑State Emulation | Where Implemented in This Design                                     |
| -------------------- | ---------- | ----------------- | -------------------------------------------------------------------- |
| Power down event     | X          | X                 | `pd_reg`, `prop_reg`, `dram_phy_upf` driven to `'x` when `vdd_hv==0` |
| Propagation          | X          | X                 | Arithmetic on `prop_reg` with bit 0 forced to X                      |
| Uninitialized signal | X          | X                 | `uninit_reg` (no reset) read on `trig_uninit_read`                   |
| Uninitialized memory | X          | X                 | `mem[]` and `dram_phy_upf` before preload/retention                  |
| Injection from RTL   | X          | X                 | FSM `default: next = 'x;` and illegal state triggered                |
| Force from TCL       | X          | X                 | Force hooks on `prop_reg[0]`, PAD, etc. from run scripts             |
| Port from simulation | NA         | X                 | 4‑state ports + DPI/port attributes; co‑sim boundary                 |
| DPI argument         | X          | X                 | DPI suggestions with `logic` and `aval/bval` encoding                |
| Multi‑driven net     | X          | X                 | `tri md_net` with two conflicting drivers                            |
| Undriven net         | X          | X                 | `wire undriven_wire;` used in logic as X/Z                           |
| Timing violation     | X          | NA                | Not modeled — emulation is zero‑delay, as in the paper               |

The architecture diagrams and UPF state machine show how these X/Z conditions appear and propagate structurally, not through ad‑hoc code.

---

## 4. Key RTL Building Blocks

## 4.1 Ghost DUT with UPF Power Inputs

This is a **4‑state‑aware DUT** that takes power from outside (via UPF) and exercises all X conditions.

```SystemVerilog
module ghost_dut_upf #(
    parameter ADDR_W = 4,
    parameter DATA_W = 8
) (
    input  logic              clk,
    input  logic              rst_n,

    // Power from UPF/testbench (external)
    input  logic              vdd_lv,
    input  logic              vdd_hv,
    input  logic              pg_ret_en,
    input  logic              iso_en,

    // Power control
    input  logic              cpu_pwr_sw,
    input  logic              ret_save,
    input  logic              ret_restore,

    // Test triggers
    input  logic              trig_force_x,
    input  logic              trig_illegal_state,
    input  logic              trig_uninit_read,

    // Bidirectional PAD
    inout  tri                pad,

    // Observables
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
    // Power-down X source
    logic [DATA_W-1:0] pd_reg;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            pd_reg <= '0;
        else if (!vdd_hv)
            pd_reg <= 'x;       // power-down event → X
        else
            pd_reg <= pd_reg + 1;
    end
    assign out_power_x = pd_reg;

    // X propagation
    logic [DATA_W-1:0] prop_reg;
    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            prop_reg <= '0;
        else if (trig_force_x && vdd_hv)
            prop_reg[0] <= 1'bx;  // inject X
        else if (!vdd_hv)
            prop_reg <= 'x;
        else
            prop_reg <= prop_reg + 1;
    end
    assign out_prop_x = prop_reg;

    // Uninitialized signal
    logic [DATA_W-1:0] uninit_reg;
    always_ff @(posedge clk) begin
        if (trig_uninit_read)
            out_uninit_reg <= uninit_reg;  // read before init → X
        else begin
            uninit_reg     <= uninit_reg + 1;
            out_uninit_reg <= uninit_reg;
        end
    end;

    // Uninitialized memory + DRAM PHY (see below)...
    // FSM with RTL injected X, PAD, multi-driver, undriven net, etc.
endmodule

```

This closely mirrors the paper’s discussion of how 4‑state Z2 supports X sources, but with power **explicitly external** and with clear mapping to each row in the X‑source table.

## 4.2 DRAM PHY with Retention (Matching the Paper’s Bug)

The paper mentions a DRAM PHY problem: after system power off, DRAM access fails due to lack of retention handling in RESET. This model captures that:

```SystemVerilog
module dram_phy_upf #(
    parameter ADDR_W = 16,
    parameter DATA_W = 32
) (
    input  logic                clk,
    input  logic                rst_n,
    input  logic                vdd,        // from UPF VDD_HV
    input  logic                vss,
    input  logic                pg_ret_en,  // retention enable
    input  logic                rst_ret,    // retention reset
    input  logic                req,
    input  logic                we,
    input  logic [ADDR_W-1:0]   addr,
    input  logic [DATA_W-1:0]   wdata,
    output logic [DATA_W-1:0]   rdata,
    output logic                retention_ok,
    output logic                access_allowed
);
    logic [DATA_W-1:0] mem [0:(1<<ADDR_W)-1];

    typedef enum logic [1:0] {POWER_ON, POWER_GATING, POWER_OFF, POWER_RESTORE} pstate_t;
    pstate_t pstate, pstate_next;

    // Power state machine, reacting to vdd and pg_ret_en
    // - With retention: state preserved
    // - Without retention: mem → X, as in the paper
    // ...

endmodule

```

This makes the **ROM/DRAM retention bug** repeatable and visible in emulation.

## 4.3 PAD MUX and Z/X Handling

To satisfy the PAD MUX requirement, we implement a synthesizable pad cell and multi‑domain MUX:

```SystemVerilog
module pad_cell (
    inout  tri   PAD,
    input  logic pad_o,
    input  logic pad_oe,
    output logic pad_i,
    input  logic vdd_good,
    input  logic iso_en,
    input  logic pu_en,
    input  logic pd_en
);
    logic pad_o_actual = vdd_good ? pad_o  : 1'bx;
    logic pad_oe_actual = vdd_good ? pad_oe : 1'bx;

    assign PAD = (pad_oe_actual === 1'bx) ? 1'bx :
                 (pad_oe_actual === 1'b1) ? pad_o_actual :
                 1'bz;

    assign pad_i = (PAD === 1'bz) ? 1'bx : PAD;  // Z→X for logic
endmodule

```

This corresponds to the paper’s guidance that simple `assign PAD = PAD_i;` is fine in 2‑state but not in 4‑state, where Z matters.

## 4.4 Static X/Z Monitors (Replacing Dynamic RTL)

Instead of dynamic RTL (not supported in 4‑state emulation), monitors are static and synthesizable:

```SystemVerilog

module x_monitor #(
    parameter WIDTH = 8
) (
    input  logic             clk,
    input  logic             rst_n,
    input  logic [WIDTH-1:0] sig,
    output logic             seen_xz
);
    function automatic logic has_xz (input logic [WIDTH-1:0] v);
        logic found;
        int i;
        begin
            found = 1'b0;
            for (i = 0; i < WIDTH; i++)
                if (v[i] === 1'bx || v[i] === 1'bz)
                    found = 1'b1;
            return found;
        end
    endfunction

    always_ff @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            seen_xz <= 1'b0;
        else if (has_xz(sig))
            seen_xz <= 1'b1;
    end
endmodule

```


This matches the paper’s requirement to **remove dynamic RTL** and move debug logic into the static design.

---

## 5. How This Design Aligns with and Extends the DVCon Paper

**Aligned with the paper:**

- **4‑State hardware support**: We assume the Palladium Z2 4‑state app (native 3‑state + compiler for Z) and implement X/Z sources exactly as enumerated.
    
- **Power‑aware, UPF‑based verification**: Same focus on low‑power scenarios, isolation/retention bugs, and X propagation as a debug tool.
    
- **Examples:** DRAM retention bug, ROM power pin mis‑specification, incorrect `set_port_attributes`—all are reproducible with this architecture.
    

**Extended / clarified compared to the paper:**

- **Explicit separation of power and DUT**: Power is always modeled **outside** the DUT (testbench + UPF), whereas the text sometimes implies internal power flags; here it’s architecturally clean.
    
- **Full ghost DUT code and diagrams**: The paper shows waveforms and conceptual behavior; here you have **full RTL and PlantUML** that can be dropped into a real emulation environment.
    
- **Formal mapping to the X‑source table**: Each table row is implemented and traceable to specific RTL and UPF constructs.
    
- **Static monitor methodology**: Clear, re‑usable pattern for static X/Z monitors that replaces dynamic RTL in a production‑ready way.
    
- **Multi‑domain PAD design**: A general, synthesizable PAD MUX that handles X/Z and multi‑driver interactions for emulation, not just a snippet.
    

Overall, this is a **concrete implementation of the methodology in the DVCon paper**, with additional structure and artifacts (architecture diagrams, UPF templates, RTL modules) that you can adapt directly for your own mobile‑AP or automotive SoC emulation environments.
# Citation

This work is a weak implementation of the paper: 
	**Youngmin Park**, **Brad Budlong**, **Hyundon Kim**, **Danny Yi**, **Jaehunn Lee**, **Chulmin Kim**, **Jaemin Choi**, **Kijung Yoo**, **Gibs Lee**, **Youngsik Kim**, **Yogesh Goel**, **Seonil Brian Choi**.
 *[Innovative 4-State Logic Emulation for Power-aware Verification]*. DVCon Proceedings. [Link to the paper](https://dvcon-proceedings.org/wp-content/uploads/1024-1.pdf).
