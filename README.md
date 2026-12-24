# Simulation Processing Unit (SPU) — VHDL-2008

A modular VHDL-2008 RTL design for a Simulation Processing Unit (SPU) with a unified single-level cache, instruction packager, condition-until-met execution, nested shadow stack, **Q16.16 saturated fixed-point math**, and **4-lane SIMD vector ops**.

## Instruction Set Architecture (ISA)

Macro instructions are **32 bits** wide: `[31:28] op`, `[27:26] cond`, `[25:23] rd`, `[22:20] rs1`, `[19:17] rs2`, `[15:0] imm`.

| Mnemonic | Code | Operation |
|---|---|---|
| `NOP` | `0000` | No operation |
| `ADD` | `0001` | Saturated `R[rd] <= R[rs1] + R[rs2]` |
| `SUB` | `0010` | Saturated `R[rd] <= R[rs1] - sext(imm16)` |
| `LOAD` | `0011` | `R[rd] <= unified_cache[imm[9:0]]` |
| `STORE` | `0100` | `unified_cache[imm[9:0]] <= R[rd]` |
| `BRANCH` | `0101` | Push super-instruction & return PC to shadow stack; jump to `imm[9:0]` |
| `LOADI` | `0110` | `R[rd] <= sext(imm16)` |
| `RET` | `0111` | Pop shadow stack and resume shadowed super-instruction |
| `MUL_Q` | `1000` | Q16.16 saturated multiply `R[rd] <= (R[rs1] * R[rs2]) >> 16` |
| `MAC_Q` | `1001` | Q16.16 saturated multiply-accumulate |
| `CLAMP_Q` | `1010` | Clamp `R[rs1]` to `[-1.0, +1.0]` in Q16.16 with saturation tracking |
| `VLOAD` | `1011` | Load 4 SIMD lanes (`V0`) from unified cache |
| `VMUL_Q` | `1100` | 4-lane Q16.16 multiply `V0` by scalar `R[rs1]` |
| `VFMAC_Q` | `1101` | 4-lane Q16.16 fused MAC on `V0` |
| `HALT` | `1111` | Halt core execution |

## Simulating with GHDL

```sh
ghdl -a --std=08 src/spu_pkg.vhd src/unified_cache.vhd src/instruction_packager.vhd src/spu_core.vhd src/spu_top.vhd sim/tb_spu.vhd
ghdl -e --std=08 tb_spu
ghdl -r --std=08 tb_spu --stop-time=2us --wave=spu.ghw
```
