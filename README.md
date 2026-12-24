# Simulation Processing Unit (SPU) — VHDL-2008

A modular VHDL-2008 RTL design for a Simulation Processing Unit (SPU):

- **Unified Single-Level Cache (`src/unified_cache.vhd`)**: Flat SRAM array shared by instruction fetches and data reads/writes (no L1/L2/L3 hierarchy).
- **Instruction Packager (`src/instruction_packager.vhd`)**: Fuses pairs of 32-bit macro instructions into a `super_inst_t` record.
- **SPU Core (`src/spu_core.vhd`)**: Per-core architectural register file, condition-until-met execution loop, and shadow registers to preserve the main super-instruction and return PC across branches.
- **Top Level (`src/spu_top.vhd`)**: Connects the unified cache, packager, and core with an external cache-load port.
- **Package (`src/spu_pkg.vhd`)**: Opcodes, loop conditions, widths, and record types.

## Layout

```text
src/
├── spu_pkg.vhd
├── unified_cache.vhd
├── instruction_packager.vhd
├── spu_core.vhd
└── spu_top.vhd
```

## Notes

- Single-port unified cache does not yet insert a stall cycle for `OP_LOAD` read latency.
- Shadow storage is single-level (non-nested branches).
