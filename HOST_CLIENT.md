# SpaceMRI Host Client & CLI Guide

This guide documents the Python UART client library (`source_files/scripts/space_mri_client.py`) for integrating the SpaceMRI FPGA accelerator into external simulators, as well as the interactive CLI tool (`source_files/scripts/host_test.py`) for manual testing.

## 1. Requirements

- Python 3.9+
- [`pyserial`](https://pypi.org/project/pyserial/):
  ```powershell
  pip install pyserial
  ```
- Serial link settings (configured automatically by `SpaceMRIClient`): **1,000,000 baud (1 Mbps default), 8N2** (8 data bits, no parity, 2 stop bits) with `DTR` asserted for the Olimex RP2040 TinyUSB CDC bridge.

---

## 2. Using `SpaceMRIClient` in a Simulator

Import `SpaceMRIClient` from `source_files/scripts/space_mri_client.py` (add `source_files/scripts` to `PYTHONPATH` or `sys.path` if calling from another directory).

### 2.1 Quick Start (Floats & Raw Bytes)

```python
from space_mri_client import SpaceMRIClient, CMD_ACC

with SpaceMRIClient(port="COM9", baud=1_000_000) as fpga:
    # 1. High-level: pass (x, y, z) target coordinates in metres
    resp = fpga.send_coords(0.3125, 0.25, 0.375)
    if resp.ok:
        j0, j1, j2, j3, j4, j5 = resp.joints
        print("Joint angles (rad):", resp.joints)

    # 2. Low-level: pass a raw 6-byte payload (and optional header)
    raw_resp = fpga.send_payload(bytes.fromhex("050406000000"), header=CMD_ACC)
    print("RX payload:", raw_resp.payload.hex().upper())
```

### 2.2 Constructor Parameters

```python
SpaceMRIClient(
    port: str,
    baud: int = 1_000_000,
    timeout: float = 2.0,
    retry_on_timeout: bool = True,
)
```

| Parameter | Default | Description |
| :--- | :--- | :--- |
| `port` | *(required)* | Serial port name (e.g., `"COM9"` on Windows, `"/dev/ttyACM0"` on Linux). |
| `baud` | `1_000_000` | Fixed UART baud rate matching `BAUD_RATE` in `space_mri_pkg.vhd` (8N2 framing set automatically). |
| `timeout` | `2.0` | Serial read/write timeout in seconds. |
| `retry_on_timeout` | `True` | If `True`, automatically flushes buffers (allowing >50 ms FPGA RX Watchdog reset) and retries once on timeout. |

### 2.3 Core Methods

- **`open()` / `close()`** (or use `with SpaceMRIClient(...) as fpga:`)  
  Opens and closes the serial connection.
- **`flush(settle_time: float = 0.06)`**  
  Idles for `settle_time` seconds (default `60 ms`, exceeding the `50 ms` FPGA RX Watchdog) and clears stale host TX/RX serial buffers.
- **`send_coords(x: float, y: float, z: float, *, header: int = CMD_ACC, force_bad_crc: bool = False, retry: bool | None = None) -> FrameResponse`**  
  Quantises `(x, y, z)` (in metres) into 8-bit signed fixed-point `sfixed(3 downto -4)` bytes (`[-8.0, +7.9375]`, 1 LSB = `0.0625`), pads the lower 3 payload bytes with `0x00`, appends CRC-8-ATM (`0x07`), transmits the 8-byte frame, and returns a `FrameResponse`.
- **`send_payload(payload: bytes | bytearray, header: int = CMD_ACC, *, force_bad_crc: bool = False, retry: bool | None = None) -> FrameResponse`**  
  Builds an 8-byte frame from an arbitrary 6-byte `payload` and `header`, appends CRC-8-ATM, transmits it, and returns a `FrameResponse`.

### 2.4 `FrameResponse` Fields

Both `send_coords()` and `send_payload()` return an immutable `FrameResponse`:

| Field / Property | Type | Description |
| :--- | :--- | :--- |
| `ok` | `bool` | `True` when `crc_valid` is `True` and `error_flags == 0`. |
| `joints` | `tuple[float, ...] \| None` | Six decoded joint angles `(J0 .. J5)` in radians when `ok` is `True`; otherwise `None`. |
| `payload` | `bytes` | Raw 6-byte response payload from the FPGA. |
| `header` | `int` | Echoed 1-byte response header (bits 7:3 opcode, bits 2:0 error flags). |
| `rx_frame` / `tx_frame` | `bytes` | Complete 8-byte received / transmitted frames. |
| `rx_crc` / `expected_crc` | `int` | Received CRC byte and locally recalculated CRC-8-ATM byte. |
| `crc_valid` | `bool` | `True` if `rx_crc == expected_crc`. |
| `error_flags` | `int` | Lower 3 bits of `header` (`FLAG_ERR_CMD = 0x04`, `FLAG_ERR_CRC = 0x02`, `FLAG_ERR_ACC = 0x01`). |
| `has_cmd_error` / `has_crc_error` / `has_acc_error` | `bool` | Convenience flags for each FPGA diagnostic error bit. |

### 2.5 Exceptions & Helper Functions

- **`SpaceMRITimeoutError`** *(subclass of `TimeoutError`)*: Raised when 0 bytes are received within `timeout` (after the automatic flush-and-retry if enabled).
- **`SpaceMRIPartialFrameError`**: Raised when 1–7 bytes are received instead of 8 (partial bytes available on `err.received`).
- **`serial.SerialException`**: Raised by `pyserial` if the COM port cannot be opened or disconnects.
- **Standalone helpers** also exported from `space_mri_client`: `float_to_sfixed8`, `sfixed8_to_float`, `calculate_crc8`, `pack_coords`, `build_frame`, plus constants `CMD_ACC` (`0x08`), `CMD_HK` (`0x10`), `CMD_UNK` (`0xF8`), `FLAG_ERR_CMD`, `FLAG_ERR_CRC`, `FLAG_ERR_ACC`.

---

## 3. Packet & Fixed-Point Reference

![8-Bit Signed Fixed-Point Format — sfixed(3 downto -4)](diagrams/Host%20Interface%20-%20Fixed-Point%20Format.png)

| Byte(s) | TX (Host → FPGA) | RX (FPGA → Host) |
| :--- | :--- | :--- |
| `0` | Header (`0x08` = ACC, `0x10` = HK) | Echoed header + error flags in bits `2:0` |
| `1..3` | Target $X, Y, Z$ (`sfixed(3 downto -4)`) | Joint angles $J_0, J_1, J_2$ (`sfixed(3 downto -4)`) |
| `4..6` | `0x00, 0x00, 0x00` padding | Joint angles $J_3, J_4, J_5$ (`sfixed(3 downto -4)`) |
| `7` | CRC-8-ATM (poly `0x07`, init `0x00`) | CRC-8-ATM (poly `0x07`, init `0x00`) |

---

## 4. Interactive CLI (`host_test.py`)

`host_test.py` wraps `SpaceMRIClient` in an interactive terminal session for manual hardware verification:

```powershell
python source_files/scripts/host_test.py --port COM9 --baud 1000000
```

Optional CLI flags:
- `-p` / `--port` (default: `COM9`)
- `-b` / `--baud` (default: `1000000`)
- `-t` / `--timeout` (default: `2.0` seconds)

Interactive commands:
- `x y z` — Send three target coordinates in metres (e.g., `0.3125 0.25 0.375`).
- `!err_h` — Send an unknown opcode (`0xF8`) to verify `FLAG_ERR_CMD` bounceback.
- `!err_c` — Send a valid ACC command with an inverted CRC to verify `FLAG_ERR_CRC` bounceback.
- `q` — Disconnect and exit.

See [`TEST_VECTORS.md`](TEST_VECTORS.md) for GHDL-verified `(X, Y, Z)` coordinates and expected outputs.
