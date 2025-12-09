# upf_ghost.tcl
# Professional UPF for 4-state emulation with two power domains.
# This handles X/Z states during power transitions.

# ============================================================================
# 1) Create Supply Ports and Supply Nets
# ============================================================================
create_supply_port VDD_LV    -domain default
create_supply_port VDD_HV    -domain default
create_supply_port VSS_CORE  -domain default

create_supply_net  VDD_LV    -domain default
create_supply_net  VDD_HV    -domain default
create_supply_net  VSS_CORE  -domain default

# ============================================================================
# 2) Define Power Domains: Top (Always-On) and CPU (Switchable)
# ============================================================================

# PD_TOP: Always-on domain powered by VDD_LV (always present)
create_power_domain PD_TOP \
    -elements {ghost_top ghost_top/u_dut} \
    -domain   top

set_domain_supply_net PD_TOP \
    -primary_power_net  VDD_LV \
    -primary_ground_net VSS_CORE

# PD_CPU: Switchable domain powered by VDD_HV (can be gated)
create_power_domain PD_CPU \
    -elements {ghost_top/u_dut/u_cpu_logic} \
    -domain   top

set_domain_supply_net PD_CPU \
    -primary_power_net  VDD_HV \
    -primary_ground_net VSS_CORE

# PD_MEM: Memory domain (could be same as CPU or separate)
create_power_domain PD_MEM \
    -elements {ghost_top/u_dut/u_dram_phy ghost_top/u_dut/mem} \
    -domain   top

set_domain_supply_net PD_MEM \
    -primary_power_net  VDD_HV \
    -primary_ground_net VSS_CORE

# ============================================================================
# 3) Power Switch: Model VDD_HV gating
# ============================================================================
# In 4-state emulation with two domains, the switch itself is
# external (in testbench), but UPF declares its existence.

create_power_switch PS_CPU \
    -domain PD_TOP \
    -input_supply_port  {in  VDD_LV} \
    -output_supply_port {out VDD_HV} \
    -control_port       {ctrl ghost_top/u_dut/cpu_pwr_sw} \
    -on_state  {PSW_ON  in {ctrl == 1'b1}} \
    -off_state {PSW_OFF in {ctrl == 1'b0}}

# ============================================================================
# 4) Isolation Cells: Block domain X from propagating to always-on
# ============================================================================
# When PD_CPU is powered off, isolation cells clamp outputs to known value.
# BUT in 4-state emulation, the isolation cell itself can also see X!

create_isolation_strategy ISO_CPU2TOP \
    -domain             PD_CPU \
    -applies_to         outputs \
    -isolation_signal   ghost_top/u_dut/iso_en \
    -isolation_sense    high \
    -clamp_value        0

set_isolation ISO_CPU2TOP \
    -elements {ghost_top/u_dut/u_cpu_logic/*}

# Isolation cell in 4-state: when iso_en is X (power corruption),
# the cell itself can become X, which then propagates downstream.

# ============================================================================
# 5) Retention Strategy: Keep state during VDD_HV removal
# ============================================================================
# Retention latches must be explicitly modeled so that in 4-state:
#   - If retention is properly enabled (pg_ret_en=1), state survives.
#   - If retention is corrupted (pg_ret_en=X), state becomes X.

create_retention_strategy RET_CPU_FF \
    -domain             PD_CPU \
    -retention_power_net VDD_LV \
    -retention_ground_net VSS_CORE \
    -save_signal   ghost_top/u_dut/ret_save \
    -restore_signal ghost_top/u_dut/ret_restore

set_retention RET_CPU_FF \
    -elements {ghost_top/u_dut/u_cpu_logic/*}

# ============================================================================
# 6) Port Attributes: Declare which ports belong to which domain
# ============================================================================
# This is crucial: UPF needs to know if a port is driven by PD_CPU or PD_TOP.
# In 4-state, if the driver is in a powered-off domain, the port becomes X.

set_port_attributes -port ghost_top/u_dut/pad \
    -domain         PD_CPU \
    -driver_supply  VDD_HV \
    -receiver_supply VDD_LV

set_port_attributes -port ghost_top/u_dut/out_power_x \
    -domain         PD_CPU \
    -driver_supply  VDD_HV \
    -receiver_supply VDD_LV

set_port_attributes -port ghost_top/u_dut/out_prop_x \
    -domain         PD_CPU \
    -driver_supply  VDD_HV \
    -receiver_supply VDD_LV

# ============================================================================
# 7) Level Shifter (optional, for cross-domain safety)
# ============================================================================
# If you pass signals between VDD_LV and VDD_HV domains, you might need
# level shifters. In this ghost design, we keep things simple and use
# isolation + port attributes.

# ============================================================================
# 8) Power Intent Checks (for emulation verification)
# ============================================================================
# Check that isolation is properly used and retention is defined.
check_power_integrity -output_dir ./power_checks

# ============================================================================
# Summary: How UPF + 4-State Emulation Handles X/Z
# ============================================================================
#
# SCENARIO 1: Power-Down Event (X → X)
# ───────────────────────────────────
#   1. cpu_pwr_sw goes 0 (emulation testbench forces this)
#   2. UPF power model marks PD_CPU as OFF
#   3. All registers in PD_CPU become X (4-state logic rule)
#   4. Isolation cell is activated (iso_en = 1)
#   5. Isolation cell output is driven to clamp_value=0 (clamped, known)
#   6. BUT if iso_en itself becomes X (corruption), clamped output also X
#   7. Retention latches hold state IF pg_ret_en=1; else state X
#
# SCENARIO 2: X Propagation (X propagates via CAT)
# ──────────────────────────────────────────────
#   1. An uninitialized signal or power-corrupted signal has X
#   2. Used in combinational logic (e.g., arithmetic, mux)
#   3. CAT model (localized to emulator mapping): X spreads to all bits
#   4. Downstream logic also becomes X-infected
#   5. Monitors detect and latch "seen_xz" flags
#
# SCENARIO 3: PAD with Multi-Domain Drivers (Z → X)
# ─────────────────────────────────────────────────
#   1. PAD is in boundary between PD_CPU and PD_TOP
#   2. PD_CPU driver (pad_drv): when powered off, becomes X
#   3. PAD_OE from PD_CPU: when powered off, also becomes X
#   4. PAD resolve rule: (pad_oe=X) ? 1'bx : (pad_oe ? pad_drv : 1'bz)
#   5. Result: PAD may be Z (weak) or X (corrupted)
#   6. Downstream logic sees PAD as X (Z→X conversion in 4-state)
#
# SCENARIO 4: Uninitialized Memory with UPF
# ───────────────────────────────────────────
#   1. Memory in PD_MEM is not preloaded (intentional test)
#   2. When PD_MEM is powered off, memory contents become X
#   3. After power-up, memory is not re-initialized
#   4. Reads return X (uninitialized state still X after power restore!)
#   5. UPF retention without proper ROM retention causes this bug
#
