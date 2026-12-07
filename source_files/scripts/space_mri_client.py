"""
----------------------------------------------------------------------------------
-- Script Name:     space_mri_client.py
-- Author:          Imran
-- Last Modified:   07 December 2026
--
-- Description:     Reusable Python UART client for the Space MRI Hardware
--                  Accelerator (115200 8N2). Provides both high-level float
--                  coordinate calls (send_coords) and low-level raw payload
--                  calls (send_payload) with configurable COM port, baud rate,
--                  sync byte, CRC-8-ATM validation, and automatic timeout retry.
----------------------------------------------------------------------------------
"""

from __future__ import annotations

from dataclasses import dataclass
import time
import serial

# Protocol & Serial Defaults
DEFAULT_BAUD_RATE = 115200
DEFAULT_TIMEOUT   = 2.0         # Serial read timeout in seconds
DEFAULT_SYNC_BYTE = 0x55        # Autobaud calibration byte (0b01010101 / 'U')
CRC8_POLY         = 0x07        # CRC-8-ATM polynomial (x^8 + x^2 + x + 1)

# Fixed-Point Format: sfixed(3 downto -4) -> 4 fractional bits, range [-8.0, 7.9375]
FRAC_BITS    = 4
SCALE_FACTOR = 1 << FRAC_BITS

# Shifted Command Opcodes (Upper 5 Bits)
CMD_ACC = 0x08
CMD_HK  = 0x10
CMD_UNK = 0xF8                  # Unknown header for diagnostic testing

# Error Flag Masks (Lower 3 Bits)
FLAG_ERR_CMD = 0x04
FLAG_ERR_CRC = 0x02
FLAG_ERR_ACC = 0x01


class SpaceMRIError(Exception):
    """Base exception for Space MRI client errors."""


class SpaceMRITimeoutError(SpaceMRIError, TimeoutError):
    """Raised when the FPGA does not respond within the configured read timeout."""


class SpaceMRIPartialFrameError(SpaceMRIError):
    """Raised when the FPGA returns fewer than the expected 8 bytes."""

    def __init__(self, received: bytes) -> None:
        self.received = received
        super().__init__(f"Expected 8 bytes from FPGA, received {len(received)}: 0x{received.hex().upper()}")


def float_to_sfixed8(val: float) -> int:
    """Converts a float to an 8-bit two's complement sfixed(3 downto -4) byte."""
    scaled = round(val * SCALE_FACTOR)
    clamped = max(-128, min(127, scaled))
    return clamped & 0xFF


def sfixed8_to_float(byte_val: int) -> float:
    """Converts an 8-bit two's complement sfixed(3 downto -4) byte to a float."""
    signed_val = byte_val - 256 if byte_val >= 128 else byte_val
    return signed_val / float(SCALE_FACTOR)


def calculate_crc8(data: bytes) -> int:
    """Calculates the CRC-8-ATM checksum over the given byte sequence."""
    crc = 0x00
    for byte in data:
        crc ^= byte
        for _ in range(8):
            if crc & 0x80:
                crc = ((crc << 1) ^ CRC8_POLY) & 0xFF
            else:
                crc = (crc << 1) & 0xFF
    return crc


def pack_coords(x: float, y: float, z: float) -> bytes:
    """Encodes (x, y, z) floats into the 6-byte Big-Endian accelerator payload."""
    return bytes([
        float_to_sfixed8(x),
        float_to_sfixed8(y),
        float_to_sfixed8(z),
        0x00,
        0x00,
        0x00,
    ])


def build_frame(header: int, payload: bytes | bytearray, force_bad_crc: bool = False) -> bytes:
    """Builds an 8-byte frame (1 Header + 6 Payload + 1 CRC-8-ATM)."""
    payload_bytes = bytes(payload)
    if len(payload_bytes) != 6:
        raise ValueError(f"Payload must be exactly 6 bytes, got {len(payload_bytes)}.")
    if not (0 <= header <= 0xFF):
        raise ValueError(f"Header must be a single byte (0x00..0xFF), got {header!r}.")

    frame_no_crc = bytes([header]) + payload_bytes
    crc_byte = calculate_crc8(frame_no_crc)
    if force_bad_crc:
        crc_byte ^= 0xFF

    return frame_no_crc + bytes([crc_byte])


@dataclass(frozen=True)
class FrameResponse:
    """Structured representation of a completed 8-byte FPGA transaction."""

    tx_frame: bytes
    rx_frame: bytes
    header: int
    payload: bytes
    rx_crc: int
    expected_crc: int
    crc_valid: bool
    error_flags: int
    joints: tuple[float, float, float, float, float, float] | None

    @property
    def ok(self) -> bool:
        """True if CRC is valid and the FPGA reported no hardware error flags."""
        return self.crc_valid and self.error_flags == 0

    @property
    def has_cmd_error(self) -> bool:
        return bool(self.error_flags & FLAG_ERR_CMD)

    @property
    def has_crc_error(self) -> bool:
        return bool(self.error_flags & FLAG_ERR_CRC)

    @property
    def has_acc_error(self) -> bool:
        return bool(self.error_flags & FLAG_ERR_ACC)


class SpaceMRIClient:
    """
    UART client for the Space MRI FPGA accelerator interface.

    Example (floats):
        with SpaceMRIClient("COM9", baud=115200, auto_sync=True) as fpga:
            resp = fpga.send_coords(0.3125, 0.25, 0.375)
            print(resp.joints)

    Example (raw bytes):
        with SpaceMRIClient("COM9", baud=115200) as fpga:
            fpga.sync(0x55)
            resp = fpga.send_payload(bytes.fromhex("050406000000"), header=CMD_ACC)
            print(resp.payload.hex())
    """

    def __init__(
        self,
        port: str,
        baud: int = DEFAULT_BAUD_RATE,
        timeout: float = DEFAULT_TIMEOUT,
        sync_byte: int = DEFAULT_SYNC_BYTE,
        auto_sync: bool = False,
        retry_on_timeout: bool = True,
    ) -> None:
        if not (0 <= sync_byte <= 0xFF):
            raise ValueError(f"sync_byte must be in 0x00..0xFF, got {sync_byte!r}.")
        self.port = port
        self.baud = baud
        self.timeout = timeout
        self.sync_byte = sync_byte
        self.auto_sync = auto_sync
        self.retry_on_timeout = retry_on_timeout
        self._ser: serial.Serial | None = None

    @property
    def is_open(self) -> bool:
        return self._ser is not None and self._ser.is_open

    def open(self) -> None:
        """Opens the 8N2 serial port and optionally transmits the sync byte."""
        if self.is_open:
            return
        ser = serial.Serial(
            self.port,
            self.baud,
            stopbits=serial.STOPBITS_TWO,
            timeout=self.timeout,
            write_timeout=self.timeout,
        )
        ser.dtr = True  # Required by RP2040 TinyUSB CDC on Windows
        time.sleep(0.05)
        self._ser = ser

        if self.auto_sync:
            self.sync()

    def close(self) -> None:
        """Closes the serial port if open."""
        if self._ser is not None:
            if self._ser.is_open:
                self._ser.close()
            self._ser = None

    def __enter__(self) -> SpaceMRIClient:
        self.open()
        return self

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        self.close()

    def _require_open(self) -> serial.Serial:
        if not self.is_open or self._ser is None:
            raise SpaceMRIError("Serial port is not open. Call open() or use a 'with' block.")
        return self._ser

    def sync(self, sync_byte: int | None = None, settle_time: float = 0.1) -> None:
        """Transmits the sync byte (default 0x55) to calibrate the FPGA autobaud estimator."""
        ser = self._require_open()
        byte_to_send = self.sync_byte if sync_byte is None else sync_byte
        if not (0 <= byte_to_send <= 0xFF):
            raise ValueError(f"sync_byte must be in 0x00..0xFF, got {byte_to_send!r}.")

        ser.write(bytes([byte_to_send]))
        time.sleep(settle_time)  # Wait for WAIT_BUS_IDLE (1.5 baud periods) phase
        ser.reset_input_buffer()

    def _transact_once(self, tx_frame: bytes) -> FrameResponse:
        ser = self._require_open()
        ser.write(tx_frame)
        rx_frame = ser.read(8)

        if len(rx_frame) == 0:
            raise SpaceMRITimeoutError(f"Read timeout ({self.timeout}s): no response from FPGA.")
        if len(rx_frame) != 8:
            raise SpaceMRIPartialFrameError(rx_frame)

        rx_header = rx_frame[0]
        rx_payload = rx_frame[1:7]
        rx_crc = rx_frame[7]
        expected_crc = calculate_crc8(rx_frame[:7])
        crc_valid = (rx_crc == expected_crc)
        error_flags = rx_header & 0x07

        joints: tuple[float, float, float, float, float, float] | None = None
        if crc_valid and error_flags == 0:
            joints = tuple(sfixed8_to_float(b) for b in rx_payload)  # type: ignore[assignment]

        return FrameResponse(
            tx_frame=tx_frame,
            rx_frame=rx_frame,
            header=rx_header,
            payload=rx_payload,
            rx_crc=rx_crc,
            expected_crc=expected_crc,
            crc_valid=crc_valid,
            error_flags=error_flags,
            joints=joints,
        )

    def send_payload(
        self,
        payload: bytes | bytearray,
        header: int = CMD_ACC,
        *,
        force_bad_crc: bool = False,
        retry: bool | None = None,
    ) -> FrameResponse:
        """
        Sends a raw 6-byte payload with the specified header and returns a FrameResponse.

        If retry is True (default: self.retry_on_timeout) and the FPGA times out,
        automatically transmits a sync byte and retries once.
        """
        tx_frame = build_frame(header, payload, force_bad_crc=force_bad_crc)
        should_retry = self.retry_on_timeout if retry is None else retry

        try:
            return self._transact_once(tx_frame)
        except SpaceMRITimeoutError:
            if not should_retry:
                raise
            self.sync()
            return self._transact_once(tx_frame)

    def send_coords(
        self,
        x: float,
        y: float,
        z: float,
        *,
        header: int = CMD_ACC,
        force_bad_crc: bool = False,
        retry: bool | None = None,
    ) -> FrameResponse:
        """
        Quantises (x, y, z) target coordinates (in metres) to sfixed(3 downto -4),
        transmits the command frame, and returns a FrameResponse (with resp.joints).
        """
        payload = pack_coords(x, y, z)
        return self.send_payload(
            payload,
            header=header,
            force_bad_crc=force_bad_crc,
            retry=retry,
        )
