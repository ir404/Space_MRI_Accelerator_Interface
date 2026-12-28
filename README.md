# SpaceMRI - Hardware Accelerator Interface

## 1. System Description
This repository contains the VHDL hardware design files, GateMate/Vivado build configurations, and Python simulation software for a high-reliability hardware-in-the-loop (HIL) acceleration interface. Designed for the [SpaceMRI](https://www.haw-hamburg.de/forschung/forschungsprojekte-detail/project/project/show/spacemri/) project — a hands-free robotic teleoperation system for future lunar and Martian In-Situ Resource Utilization (ISRU) — the interface bridges a Linux/ROS **Data Processing Unit (DPU)** (or host PC simulator) and the FPGA-based **Acceleration Unit (ACU)**. Within the SpaceMRI demonstrator, this 1,000,000 bps (8N2) fixed-baud UART link serves as the backup serial interface alongside SpaceWire and as the laboratory HIL test interface. Featuring 2-of-3 centre-bit majority voting, a strict 8-byte Big-Endian packet protocol with hardware-accelerated CRC-8-ATM validation, a structured telemetry header with diagnostic error flags, an automatic Power-On Reset (POR), and an RX Watchdog, it ensures deterministic, deadlock-free routing of fixed-point spatial coordinates (`sfixed(3 downto -4)`) to the SORN hardware accelerator and returns the six computed joint angles (`J0`–`J5`).

Initial prototyping and early bring-up were conducted on the **Digilent Basys 3** (`xc7a35tcpg236-1`), after which development switched fully to the **Olimex GateMateA1-EVB** (`CCGM1A1`), where the entire interface module (including the 1 Mbps UART, CRC-8-ATM pipeline, RX Watchdog, dummy and full SORN accelerators, and Python HIL client) was integrated and hardware-verified end-to-end. Parameterised generics (`CLK_FREQ`, `LED_ACTIVE_LOW`) and XDC constraints retain compatibility with the Basys 3.

## 2. Component Overview

### 2.1 Hardware (VHDL)
-   **space_mri_pkg.vhd**  
    Centralises global system constants including system clock frequency (10 MHz GateMate default / 100 MHz legacy Basys 3), shared fixed baud rate (1,000,000 bps default), frame sizing, watchdog timeouts, CRC polynomials, and structured command/error codes to ensure dynamic, single-source-of-truth instantiation across all modules.
-   **uart_rx.vhd**  
    Fixed-baud UART receiver (8N1/8N2 compatible). Uses nearest-integer baud division, dead-centre start-bit alignment, and a 2-of-3 majority voting filter across the three centre samples of every bit for noise immunity at 1 Mbps and above on a 10 MHz system clock.
-   **crc8_atm_core.vhd**  
    A standalone, reusable Galois LFSR IP core for CRC-8-ATM ($x^8 + x^2 + x + 1$). Computes remainder checksums on-the-fly without zero-padding, decoupling mathematical evaluation from the control path.
-   **host_interface.vhd**  
    The main packet parser and controller (see the [ASM Diagram](diagrams/Host%20Interface%20-%20ASM%20Diagram.drawio.png) for its control path). Enforces a strict 8-byte Big-Endian frame and decodes the structured header (5-bit opcode, 3-bit error flag). Integrates an RX Watchdog (50 ms at 10 MHz / 5 ms at 100 MHz) to prevent FSM deadlocks during mid-packet link failures. Instantiates `crc8_atm_core` to verify incoming packet integrity, triggers the hardware accelerator, monitors accelerator fault flags, and calculates and appends a new 1-byte FCS to the outgoing payload.
-   **sorn_accelerator/ (`accelerator.vhd`, `dummy_accelerator.vhd`, `ik_core/`, `lfsr/`, `SornVHDL/`)**  
    Hardware SORN inverse kinematics accelerator IP operating on 8-bit `sfixed(3 downto -4)` fixed-point types (requires VHDL-2008 compilation). Uses LFSR-driven sampling (`LFSR_SIZE = 12`, 4,096 compute cycles) and SORN interval arithmetic (`SornGlobal.vhd`) to evaluate forward kinematics and return six joint angles in radians. Also includes `dummy_accelerator.vhd`, a lightweight drop-in Caesar-shift stub (16 compute cycles) with an identical port interface for rapid UART and `host_interface` verification.
-   **uart_tx.vhd**  
    Fixed-baud 8N2 transmitter module. Uses nearest-integer baud division and zero extra state overhead per bit (`BAUD_CLKS` exact clock cycles per bit) to transmit 1 start bit, 8 data bits, and 2 stop bits cleanly at high speeds.
-   **space_mri_top.vhd**  
    The top-level structural wrapper (compiled with VHDL-2008; see the [Structural Diagram](diagrams/Host%20Interface%20-%20Structural%20Diagram.drawio.png)) integrating the fixed-baud transceiver pipeline, host controller, and hardware accelerator. Includes an 8-cycle shift-register Power-On Reset (POR) combined with the external active-low reset button (`rst_n`), dynamically slices incoming payload bytes into `sfixed(3 downto -4)` target coordinates, packs the six computed joint angles into the response frame, selects between the SORN accelerator and `dummy_accelerator` via the `USE_DUMMY_ACC` generic, and exposes the system-ready status indicator (`baud_locked_out`) via a board-configurable `LED_ACTIVE_LOW` generic.

### 2.2 Software & Verification
-   **space_mri_client.py & host_test.py**  
    A reusable `pyserial`-based Python client library (`SpaceMRIClient`) for integrating the FPGA into external simulators — supporting both float coordinates (`send_coords`) and raw 6-byte payloads (`send_payload`) — together with an interactive terminal CLI (`host_test.py`) for manual testing and fault injection. See [`HOST_CLIENT.md`](HOST_CLIENT.md) for the full API reference and usage examples.
-   **TEST_VECTORS.md**  
    Provides GHDL-verified non-trivial $(X, Y, Z)$ test coordinates, expected 6-byte hex payloads, and expected joint angles for both the 3-bit debug datatype and the full 23-bit production SORN datatype, including a vector exercising the longest winning accelerator data path.

### 2.3 Build System & Board Constraints
-   **Makefile & Makefile.win**  
    Automated open-source GateMate synthesis, place-and-route, bitstream packing, and programming flows (`GHDL` → `Yosys synth_gatemate` → `nextpnr-himbaechel` → `gmpack` → `openFPGALoader`) for Linux and Windows. Automatically passes `-gLED_ACTIVE_LOW=true` during GHDL synthesis so status LED behaviour remains consistent across boards without manual RTL edits, and supports switching between the real SORN accelerator (`USE_DUMMY_ACC=false`, default) and the lightweight dummy stub (`olimex-dummy` or `USE_DUMMY_ACC=true`).
-   **Board Constraint Files (`olimex_space_mri_top.ccf`, `evb.ccf`, `risa.ccf`, `source_files/xdc/`)**  
    Pin and I/O attribute mappings for the primary **Olimex GateMateA1-EVB** (RP2040 UART bridge on `IO_SA_A6`/`IO_SA_B6`, active-low `FPGA_BUT1` on `IO_SB_B7`, active-low `FPGA_LED1` on `IO_SB_B6`), Cologne Chip GateMate EVB, RISA, and legacy **Digilent Basys 3** constraints from initial prototyping.

### 2.4 Architecture & Control-Path Diagrams
-   **Top-Level Structural Diagram** ([PNG](diagrams/Host%20Interface%20-%20Structural%20Diagram.drawio.png) | [SVG](diagrams/Host%20Interface%20-%20Structural%20Diagram.drawio.svg) | [draw.io](diagrams/Host%20Interface%20-%20Structural%20Diagram.drawio))  
    Illustrates the complete `space_mri_top` signal hierarchy connecting the Host PC, `uart_rx`, `uart_tx`, `host_interface` (including the internal `crc8_atm_core` instance), fixed-point coordinate bit-slicing/packing, and the SORN / dummy accelerator ports.

    ![Host Interface Structural Diagram](diagrams/Host%20Interface%20-%20Structural%20Diagram.drawio.png)

-   **Host Interface ASM Diagram** ([PNG](diagrams/Host%20Interface%20-%20ASM%20Diagram.drawio.png) | [SVG](diagrams/Host%20Interface%20-%20ASM%20Diagram.drawio.svg) | [draw.io](diagrams/Host%20Interface%20-%20ASM%20Diagram.drawio))  
    Algorithmic State Machine (ASM) chart detailing the **control path** of `host_interface.vhd` — state transitions, decision conditions, control-path register updates, and handshake/diagnostic outputs (data-path operations are omitted for clarity).

    ![Host Interface ASM Diagram](diagrams/Host%20Interface%20-%20ASM%20Diagram.drawio.png)

## 3. Technical Specifications

| Parameter | Specification |
| :--- | :--- |
| **Target Hardware** | Olimex GateMateA1-EVB (`CCGM1A1`) — primary, fully verified *(initial prototyping on Digilent Basys 3 `xc7a35tcpg236-1`)* |
| **System Clock** | 10 MHz (Olimex GateMate `IO_SB_A8`, default) / 100 MHz (legacy Basys 3) |
| **Build Toolchain** | GHDL + Yosys + `nextpnr-himbaechel` + `gmpack` + `openFPGALoader` (GateMate) / Vivado (initial Basys 3 prototyping) |
| **HDL Standard** | VHDL-2008 |
| **Data Protocol** | 1,000,000 Baud (1 Mbps default), 8N2 (8 Data, No Parity, 2 Stop) |
| **Packet Format** | 8-Byte Fixed (Byte 0: Header, Bytes 1–6: Payload, Byte 7: CRC) |
| **Byte Order** | Big-Endian (MSB First) |
| **Fixed-Point Format** | 8-bit Signed `sfixed(3 downto -4)` (1 Sign, 3 Integer, 4 Fractional) |
| **Supported Range & Step** | `[-8.0, +7.9375]` (Step size / 1 LSB = `0.0625` / $2^{-4}$) |
| **TX Payload Mapping** | Payload Bytes 0–2: Target $X, Y, Z$ (m) \| Payload Bytes 3–5: `0x00` Padding |
| **RX Payload Mapping** | Payload Bytes 0–5: Computed Joint Angles $J_0 \dots J_5$ (rad) |
| **CRC Algorithm** | CRC-8-ATM (Polynomial: `0x07` / $x^8 + x^2 + x + 1$) |
| **UART Bit Sampling** | Fixed-baud rounded divider + 2-of-3 centre-bit majority voting |
| **RX Watchdog Timeout** | 50 ms (`500,000` clock cycles at 10 MHz; 5 ms at 100 MHz) |
| **System Reset** | Active-low `rst_n` (`FPGA_BUT1` on `IO_SB_B7` / `SW0` on Basys 3) + 8-cycle automatic POR |
| **Status LED Polarity** | Configurable via `LED_ACTIVE_LOW` generic (`TRUE` via GateMate Makefile, `FALSE` default for Basys 3) |
| **Accelerator Selection** | Configurable via `USE_DUMMY_ACC` generic (`FALSE` default for SORN accelerator, `TRUE` for `dummy_accelerator`) |

## 4. Command Protocol & Error Handling

Communications utilise a strict 8-byte Big-Endian frame. The 1-byte header is structured into two fields: a 5-bit Command Opcode (Bits 7:3) and a 3-bit Error Flag mask (Bits 2:0).

![8-Byte Big-Endian Frame Protocol](diagrams/Host%20Interface%20-%20Packet%20Protocol.png)

### 4.1 Command Opcodes (Host to FPGA)
The lower 3 bits must be `0` when sending a valid command from the host.
-   **`0x08` (Accelerator Command):** Routes the quantised $(X, Y, Z)$ target coordinates in the upper 3 payload bytes to the SORN accelerator and returns the 6 computed joint angles.
-   **`0x10` (Housekeeping Command):** Triggers internal system status routines.

### 4.2 Hardware Diagnostic Flags (FPGA to Host)
If a packet fails integrity checks, contains an unrecognised header, or triggers an accelerator fault, the FPGA aborts the operation, zeroes out the payload, injects a diagnostic error flag into the lower 3 bits of the echoed header, recalculates the CRC, and bounces the 8-byte error frame back to the host.
-   **Bit 2 (`0x04`):** Invalid Command Opcode Received
-   **Bit 1 (`0x02`):** CRC Integrity Check Failed
-   **Bit 0 (`0x01`):** Hardware Accelerator Fault

## 5. Architectural Considerations

### 5.1 FSM Byte Misalignment & RX Watchdog
In asynchronous master-slave telemetry architectures, loss of framing (byte misalignment) can occur if a cable is hot-plugged mid-transmission or an EMI transient corrupts a start/stop bit, causing `uart_rx` to drop a byte.

Without protection, the `host_interface` FSM would capture the remaining bytes and hang indefinitely in the `GET_PACKET` state waiting for the rest of the 8-byte frame, cannibalising subsequent retry packets and causing a total link deadlock. To prevent this, a hardware **RX Watchdog** enforces an inter-byte timeout (50 ms at 10 MHz / 5 ms at 100 MHz). If the host line goes silent mid-packet (e.g., during a host read timeout or `SpaceMRIClient.flush()` idle window), the Watchdog trips, flushes the FSM registers, and resets the interface to `IDLE`, guaranteeing a clean slate for the host's automated retry sequence.

### 5.2 Host-Side Quantisation Contract
To minimise UART bandwidth overhead and eliminate floating-point conversion logic on the FPGA, the Data Processing Unit (DPU) or host simulator performs fixed-point quantisation prior to transmission. Continuous floating-point coordinates (in metres) are scaled by $2^4 = 16$, rounded to the nearest integer, and saturated to the signed 8-bit bounds (`-128` to `+127`, corresponding to `-8.0 m` to `+7.9375 m`) before packing into the Big-Endian payload.

### 5.3 GateMate Synthesis, Power-On Reset & Cross-Board LED Polarity
After migrating from Vivado on the initial Basys 3 prototype to the open-source GateMate flow (`ghdl --synth` → `yosys synth_gatemate`), one key toolchain difference had to be addressed: unlike Vivado on Xilinx FPGAs, GateMate synthesis strips power-up `.INIT` values from asynchronous-reset flip-flops and re-encodes FSMs into one-hot registers that power up to all zeros (`000...0`) unless reset is asserted. To guarantee reliable startup immediately after bitstream loading without pressing `FPGA_BUT1`, `space_mri_top.vhd` implements an 8-cycle synchronous Power-On Reset shift register (`por_sr`, with no async reset so GateMate preserves `FF_INIT = 0`) combined with the external active-low button (`rst_n`).

Similarly, user LEDs are active-high on the Basys 3 and active-low on the Olimex/Cologne Chip GateMate boards. The `LED_ACTIVE_LOW` generic on `space_mri_top` defaults to `FALSE` for Vivado (Basys 3) and is automatically overridden via `-gLED_ACTIVE_LOW=true` in `Makefile` and `Makefile.win`, ensuring the system-ready status LED consistently turns **ON** once out of reset across all boards.

### 5.4 Lightweight Dummy Accelerator for Interface Testing
Because the full 23-bit SORN inverse kinematics accelerator is logic-intensive and takes longer to synthesise and place-and-route, the repository includes `dummy_accelerator.vhd` as a lightweight, drop-in alternative with an identical port interface. Rather than running SORN arithmetic, it simply latches the incoming `(X, Y, Z)` bytes, simulates a 16-cycle compute latency, and returns six deterministic bytes produced by applying modulo-256 Caesar shifts (distinct multiples of `CAESAR_SHIFT_VAL` from `space_mri_pkg.vhd`) to combinations of the input coordinates. This makes it fast to build and verify end-to-end 1 Mbps UART communication, CRC validation, and `host_interface` packet routing via `USE_DUMMY_ACC=true` (or `make -f Makefile.win olimex-dummy`) before moving on to full SORN accelerator testing.

## 6. Build & Testing (Olimex GateMateA1-EVB)

On Windows (using `Makefile.win` and `olimex_space_mri_top.ccf`):
```powershell
make -f Makefile.win olimex        # Synthesise full SORN accelerator, place & route, and pack bitstream
make -f Makefile.win olimex-dummy  # Fast build using dummy_accelerator for quick UART/host_interface tests
make -f Makefile.win load-olimex   # Load bitstream into volatile SRAM
make -f Makefile.win burn-olimex   # Flash bitstream to SPI flash
```

On Linux (using `Makefile`):
```bash
make olimex        # Full SORN accelerator
make olimex-dummy  # Fast build with dummy_accelerator
make load-olimex   # or: make burn-olimex
```

You can also pass `USE_DUMMY_ACC=true` to any board target (e.g., `make -f Makefile.win evb USE_DUMMY_ACC=true`) or set `USE_DUMMY_ACC => TRUE` on `space_mri_top` in Vivado.

Once programmed, run the interactive host CLI (passing the RP2040 USB-UART COM port):
```powershell
python source_files/scripts/host_test.py --port COM9 --baud 1000000
```

Refer to [`HOST_CLIENT.md`](HOST_CLIENT.md) for the Python simulator client API (`SpaceMRIClient`) and CLI options, and [`TEST_VECTORS.md`](TEST_VECTORS.md) for verified `(X, Y, Z)` test coordinates and expected outputs.

## 7. Directory Structure

The repository is organised to separate synthesizable logic, external accelerator IP, board constraints, build scripts, verification vectors, and host software.

```text
Space_MRI_Accelerator_Interface/
├── Makefile                        # Linux GateMate synthesis & programming flow
├── Makefile.win                    # Windows GateMate synthesis & programming flow
├── olimex_space_mri_top.ccf        # Pin constraints for Olimex GateMateA1-EVB
├── evb.ccf                         # Pin constraints for Cologne Chip GateMate EVB
├── risa.ccf                        # Pin constraints for RISA GateMate board
├── HOST_CLIENT.md                  # Python client API & host CLI documentation
├── TEST_VECTORS.md                 # Verified test coordinates & expected joint angles
├── diagrams/
│   ├── Host Interface - Structural Diagram.drawio (.png / .svg)
│   ├── Host Interface - ASM Diagram.drawio (.png / .svg)
│   ├── Host Interface - Packet Protocol.png
│   └── Host Interface - Fixed-Point Format.png
└── source_files/
    ├── hdl/                  
    │   ├── sorn_accelerator/
    │   │   ├── accelerator.vhd
    │   │   ├── dummy_accelerator.vhd
    │   │   ├── accelerator_pkg.vhd
    │   │   ├── global_pkg.vhd
    │   │   ├── top_tb.vhd
    │   │   ├── ik_core/
    │   │   ├── lfsr/
    │   │   └── SornVHDL/
    │   ├── space_mri_pkg.vhd
    │   ├── space_mri_top.vhd
    │   ├── host_interface.vhd
    │   ├── crc8_atm_core.vhd
    │   ├── uart_rx.vhd
    │   ├── uart_tx.vhd
    │   └── uart_loopback_top.vhd
    ├── scripts/
    │   ├── space_mri_client.py
    │   └── host_test.py                  
    ├── sim/                  
    │   ├── tb_space_mri_top.vhd
    │   └── tb_uart_rx_top.vhd
    └── xdc/                  
        ├── basys3_space_mri_top.xdc
        └── basys3_loopback.xdc
```

## 8. Acknowledgements & Attributions

Developed with assistance from **Google Gemini** within **Google Antigravity** for VHDL implementation, debugging, Python HIL scripting, diagrams, and documentation. All AI-assisted outputs were reviewed, simulated, and verified on physical FPGA hardware by the author.
