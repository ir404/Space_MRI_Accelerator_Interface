# Accelerator Test Vectors

Five GHDL-verified non-trivial `(X, Y, Z)` test coordinates for hardware-in-the-loop (HIL) testing via [`source_files/scripts/host_test.py`](source_files/scripts/host_test.py).

All coordinates are exact multiples of `0.0625` (zero `sfixed(3 downto -4)` quantisation error). Total accelerator compute latency is fixed at **4,096 clock cycles** (~409.6 µs at 10 MHz) for every coordinate because `lfsr.vhd` always exhausts all $2^{12} - 1$ iterations.

---

## 1. Current 3-Bit Debug Datatype

Active in [`SornGlobal.vhd`](source_files/hdl/sorn_accelerator/SornVHDL/src/SornGlobal.vhd) (`[-inf,0.0)[0.0,0.0](0.0,inf]`). Because every coordinate collapses to `<0`, `=0`, or `>0`, only two joint-angle vectors are possible across the entire workspace. Tests **#2–#4** exercise the longest active update path in this build (LFSR + `sorn_core` + `sincos_to_angle` at cycle 16).

| # | Input (`x y z`) | Expected Payload (Hex) | Expected Joint Angles `J0 .. J5` (rad) | Notes |
| :-: | :--- | :--- | :--- | :--- |
| **1** | `0.3125 0.25 0.375` | `0x000000000000` | `+0.0000, +0.0000, +0.0000, +0.0000, +0.0000, +0.0000` | Predefined zero-angle match (`top_tb.vhd` ref) |
| **2** | `0.1875 -0.8125 -1.5` | `0x26260032DA32` | `+2.3750, +2.3750, +0.0000, +3.1250, -2.3750, +3.1250` | Longest 3-bit update path (cycle 16) |
| **3** | `-1.25 -0.8125 -1.5` | `0x26260032DA32` | `+2.3750, +2.3750, +0.0000, +3.1250, -2.3750, +3.1250` | Longest 3-bit update path (all-negative coords) |
| **4** | `-0.6875 -1.25 1.25` | `0x26260032DA32` | `+2.3750, +2.3750, +0.0000, +3.1250, -2.3750, +3.1250` | Longest 3-bit update path (mixed-sign coords) |
| **5** | `-1.5 0.875 1.25` | `0x000000000000` | `+0.0000, +0.0000, +0.0000, +0.0000, +0.0000, +0.0000` | Predefined zero-angle match in 3-bit *(longest path in 23-bit)* |

---

## 2. Full 23-Bit `"Best"` Datatype

Production SORN datatype from `git HEAD` in `SornGlobal.vhd`. All 5 coordinates produce distinct, all-non-zero 6-DOF joint vectors. **Test #5 (`-1.5 0.875 1.25`)** exercises the longest winning data path across the entire 23-bit workspace (resolving at cycle **29** through the 9-term `fk_z_r` → `squared_norm` → `sincos_to_angle` chain).

| # | Input (`x y z`) | Expected Payload (Hex) | Expected Joint Angles `J0 .. J5` (rad) | Winning Cycle (of 4096) |
| :-: | :--- | :--- | :--- | :-: |
| **1** | `0.3125 0.25 0.375` | `0x06D9DDDDF0E2` | `+0.3750, -2.4375, -2.1875, -2.1875, -1.0000, -1.8750` | Cycle 16 |
| **2** | `0.1875 -0.8125 -1.5` | `0xDD04DDDDFEE6` | `-2.1875, +0.2500, -2.1875, -2.1875, -0.1250, -1.6250` | Cycle 17 |
| **3** | `-1.25 -0.8125 -1.5` | `0xDD27DDDDDDE7` | `-2.1875, +2.4375, -2.1875, -2.1875, -2.1875, -1.5625` | Cycle 19 |
| **4** | `-0.6875 -1.25 1.25` | `0xDDDDCEF8DDD3` | `-2.1875, -2.1875, -3.1250, -0.5000, -2.1875, -2.8125` | Cycle 20 |
| **5** | `-1.5 0.875 1.25` | `0x24EFEC24F8FE` | `+2.2500, -1.0625, -1.2500, +2.2500, -0.5000, -0.1250` | **Cycle 29 (longest path)** |

---

## Implementation Note (`accelerator.vhd`)

In [`accelerator.vhd`](source_files/hdl/sorn_accelerator/accelerator.vhd), `target_buffer` is declared as `SornArr_t(2 downto 0)` while `global_pkg.vhd` defines `X = 0, Y = 1, Z = 2`. The positional assignment `(to_sorn(target_x), to_sorn(target_y), to_sorn(target_z))` currently maps `target_x → Z (2)` and `target_z → X (0)`. The tables above match the RTL as-is; if that line is later updated to named association `(X => ..., Y => ..., Z => ...)`, swap the `x` and `z` values in each input above to reproduce the same outputs.
