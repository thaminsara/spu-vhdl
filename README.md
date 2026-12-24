# Simulation Processing Unit (SPU) — VHDL-2008

A modular VHDL-2008 RTL design for a Simulation Processing Unit (SPU) with a unified single-level cache, instruction packager, condition-until-met execution, and a nested shadow stack for branches.

## Instruction Set Architecture (ISA)

Macro instructions are **32 bits** wide:

| Bits | Field | Description |
|---|---|---|
| `31:28` | `op` | Macro opcode |
| `27:26` | `cond` | Loop-until condition code (read from `macro_a` on pack) |
| `25:23` | `rd` | Destination / condition-check register (`R0`–`R7`) |
| `22:20` | `rs1` | Source operand 1 |
| `19:17` | `rs2` | Source operand 2 |
| `15:0` | `imm` | Signed 16-bit immediate / unified cache address |

### Opcodes

| Mnemonic | Code | Operation |
|---|---|---|
| `NOP` | `0000` | No operation |
| `ADD` | `0001` | `R[rd] <= R[rs1] + R[rs2]` |
| `SUB` | `0010` | `R[rd] <= R[rs1] - sext(imm16)` |
| `LOAD` | `0011` | `R[rd] <= unified_cache[imm[9:0]]` (with wait states) |
| `STORE` | `0100` | `unified_cache[imm[9:0]] <= R[rd]` |
| `BRANCH` | `0101` | Push main super-instruction & return PC to shadow stack; jump to `imm[9:0]` |
| `LOADI` | `0110` | `R[rd] <= sext(imm16)` |
| `RET` | `0111` | Pop shadow stack and resume shadowed super-instruction |

### Loop-Until Conditions (`cond`)

| Code | Meaning |
|---|---|
| `00` | `COND_NONE` — execute once |
| `01` | `COND_EQ_ZERO` — replay super-instruction until `R[rd] == 0` |
| `10` | `COND_GE_IMM` — replay super-instruction until `R[rd] >= imm` |
| `11` | `COND_NE_ZERO` — replay super-instruction until `R[rd] /= 0` |

## Improvements Over v1

- **Single-port unified cache hazard fixed:** Added `S_FETCH_A_REQ/WAIT`, `S_FETCH_B_REQ/WAIT`, `S_LOAD_REQ/WAIT`, and `S_STORE_REQ` so `OP_LOAD` and `OP_STORE` wait for synchronous SRAM latency.
- **Packager flush on control flow:** Added `flush` to `instruction_packager` so stale half-fused pairs are cleared on branches/returns.
- **Nested shadow stack:** Replaced the single-slot shadow register with a 4-entry `shadow_stack_t` plus explicit `OP_RET`.
- **Added `OP_LOADI` and `encode_macro()` helper** in `spu_pkg.vhd`, plus a VHDL testbench in `sim/tb_spu.vhd`.

## Simulating with GHDL

```sh
ghdl -a --std=08 src/spu_pkg.vhd src/unified_cache.vhd src/instruction_packager.vhd src/spu_core.vhd src/spu_top.vhd sim/tb_spu.vhd
ghdl -e --std=08 tb_spu
ghdl -r --std=08 tb_spu --stop-time=2us --wave=spu.ghw
```
