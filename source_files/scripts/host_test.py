"""
----------------------------------------------------------------------------------
-- Script Name:     host_test.py
-- Author:          Imran
-- Last Modified:   07 December 2026
--
-- Description:     Interactive Host PC CLI for the Space MRI Hardware Accelerator.
--                  Built on top of SpaceMRIClient (space_mri_client.py). Sends
--                  8-byte command frames over UART (115200 8N2), displays TX/RX
--                  frame details and decoded joint angles, and supports manual
--                  sync and diagnostic fault-injection commands.
----------------------------------------------------------------------------------
"""

import argparse
import sys
import serial

from space_mri_client import (
    CMD_ACC,
    CMD_UNK,
    DEFAULT_BAUD_RATE,
    DEFAULT_SYNC_BYTE,
    DEFAULT_TIMEOUT,
    FLAG_ERR_ACC,
    FLAG_ERR_CMD,
    FLAG_ERR_CRC,
    FrameResponse,
    SpaceMRIClient,
    SpaceMRIPartialFrameError,
    SpaceMRITimeoutError,
    build_frame,
    float_to_sfixed8,
    pack_coords,
    sfixed8_to_float,
)

# Default Serial Configuration
COM_PORT  = "COM9"
BAUD_RATE = DEFAULT_BAUD_RATE


def parse_header_flags(header_byte: int) -> None:
    """Decodes and prints any active error flags injected by the FPGA."""
    if (header_byte & 0x07) == 0:
        print("Header Status  : OK (No Flags)")
    else:
        print("Header Status  : HARDWARE ERROR DETECTED")
        if header_byte & FLAG_ERR_CMD:
            print("  -> [FLAG] Invalid Command Opcode Received")
        if header_byte & FLAG_ERR_CRC:
            print("  -> [FLAG] CRC Integrity Check Failed")
        if header_byte & FLAG_ERR_ACC:
            print("  -> [FLAG] Hardware Accelerator Fault")


def print_tx_summary(tx_frame: bytes, coords: tuple[float, float, float] | None = None) -> None:
    """Prints a structured breakdown of the outgoing frame prior to transmission."""
    print("\n--- [ TX FRAME ] ---")
    if coords is not None:
        quantised = tuple(sfixed8_to_float(float_to_sfixed8(c)) for c in coords)
        print(f"Quantised TX   : X={quantised[0]:+.4f} m, Y={quantised[1]:+.4f} m, Z={quantised[2]:+.4f} m")
        print(f"Coordinates    : X=0x{tx_frame[1]:02X}, Y=0x{tx_frame[2]:02X}, Z=0x{tx_frame[3]:02X}")
    print(f"Header         : 0x{tx_frame[0]:02X}")
    print(f"Payload        : 0x{tx_frame[1:7].hex().upper()}")
    print(f"TX CRC         : 0x{tx_frame[7]:02X}")
    print(f"Full TX Frame  : 0x{tx_frame.hex().upper()}")


def print_rx_summary(resp: FrameResponse) -> None:
    """Prints a structured breakdown of the received 8-byte FPGA response."""
    print("\n--- [ RX FRAME ] ---")
    print(f"Full RX Frame  : 0x{resp.rx_frame.hex().upper()}")
    print(f"Header         : 0x{resp.header:02X}")
    print(f"Payload        : 0x{resp.payload.hex().upper()}")
    print(f"RX CRC         : 0x{resp.rx_crc:02X}")

    if resp.crc_valid:
        print(f"CRC Check      : VALID (0x{resp.rx_crc:02X})")
        parse_header_flags(resp.header)

        if resp.joints is not None:
            j = resp.joints
            print(f"Joint Angles   : J0: {j[0]:+7.4f} rad    J1: {j[1]:+7.4f} rad")
            print(f"                 J2: {j[2]:+7.4f} rad    J3: {j[3]:+7.4f} rad")
            print(f"                 J4: {j[4]:+7.4f} rad    J5: {j[5]:+7.4f} rad\n")
        else:
            print("Joint Angles   : [ABORTED DUE TO HARDWARE ERROR]\n")
    else:
        print(f"CRC Check      : FAILED (Expected 0x{resp.expected_crc:02X}, got 0x{resp.rx_crc:02X})\n")


def send_and_print(
    client: SpaceMRIClient,
    header: int,
    coords: tuple[float, float, float] | None = None,
    force_bad_crc: bool = False,
) -> None:
    """Transmits a command with automatic sync-and-retry, printing TX/RX diagnostics."""
    payload = pack_coords(*coords) if coords is not None else bytes(6)
    tx_frame = build_frame(header, payload, force_bad_crc=force_bad_crc)

    for attempt in range(2):
        print_tx_summary(tx_frame, coords)
        try:
            if coords is not None:
                resp = client.send_coords(
                    *coords,
                    header=header,
                    force_bad_crc=force_bad_crc,
                    retry=False,
                )
            else:
                resp = client.send_payload(
                    payload,
                    header=header,
                    force_bad_crc=force_bad_crc,
                    retry=False,
                )
            print_rx_summary(resp)
            return
        except SpaceMRITimeoutError:
            print("\nError: Read timeout. No response from FPGA.")
            if attempt == 0:
                print("\n[System] Link timeout. FPGA may have lost baud lock or restarted.")
                print(f"[System] Transmitting 0x{client.sync_byte:02X} sync byte...")
                client.sync()
                print("[System] FPGA calibrated and locked. Retrying command transmission...")
            else:
                print("\n[System] FATAL: Board is unresponsive. Check physical connections and power or if disabled via the switch.")
        except SpaceMRIPartialFrameError as e:
            print(f"\nError: FPGA did not return the expected 8 bytes. Actual: {len(e.received)}.")
            print("Check FPGA diagnostic LEDs for fatal link errors.\n")
            return


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Interactive Host PC CLI for the Space MRI FPGA Accelerator.")
    parser.add_argument("-p", "--port", default=COM_PORT, help=f"Serial COM port (default: {COM_PORT})")
    parser.add_argument("-b", "--baud", type=int, default=BAUD_RATE, help=f"UART baud rate (default: {BAUD_RATE})")
    parser.add_argument("-t", "--timeout", type=float, default=DEFAULT_TIMEOUT, help=f"Read timeout in seconds (default: {DEFAULT_TIMEOUT})")
    return parser.parse_args()


def main() -> None:
    args = parse_args()
    print("--- Space MRI Host PC Simulator ---")

    client = SpaceMRIClient(
        port=args.port,
        baud=args.baud,
        timeout=args.timeout,
        sync_byte=DEFAULT_SYNC_BYTE,
        auto_sync=False,
    )

    try:
        client.open()
        print(f"Successfully opened {args.port} at {args.baud} 8N2.")
    except serial.SerialException as e:
        print(f"Error opening {args.port}: {e}")
        sys.exit(1)

    print("[System] Ready. Awaiting user commands.")

    menu_prompt = (
        "\nOptions:\n"
        "  x y z   : Enter 3 target coordinates in metres (e.g. 1.25 -0.5 2.0)\n"
        "  !sync   : Force send sync byte (0x55)\n"
        f"  !err_h  : Send packet with an unknown header (0x{CMD_UNK:02X})\n"
        "  !err_c  : Send valid ACC packet but force a BAD CRC\n"
        "  q       : Quit\n"
        "> "
    )

    try:
        while True:
            user_input = input(menu_prompt).strip()

            if user_input.lower() == "q":
                break
            elif user_input.lower() == "!sync":
                print(f"[System] Transmitting 0x{client.sync_byte:02X} sync byte...")
                client.sync()
                print("[System] FPGA calibrated and locked. Ready for transmission.")
            elif user_input.lower() == "!err_h":
                print("\nSending invalid header to trigger FLAG_ERR_CMD bounceback...")
                send_and_print(client, CMD_UNK)
            elif user_input.lower() == "!err_c":
                print("\nSending valid ACC command with corrupted FCS to trigger FLAG_ERR_CRC bounceback...")
                send_and_print(client, CMD_ACC, (1.25, -0.5, 2.0), force_bad_crc=True)
            elif user_input != "":
                parts = user_input.replace(",", " ").split()
                if len(parts) == 3:
                    try:
                        coords = (float(parts[0]), float(parts[1]), float(parts[2]))
                        send_and_print(client, CMD_ACC, coords)
                    except ValueError:
                        print("Invalid input. Please enter 3 valid floating-point numbers (e.g. 0.5 -1.25 3.0).")
                else:
                    print("Invalid format. Enter exactly 3 coordinates separated by spaces (e.g. 0.5 -1.25 3.0).")
    finally:
        client.close()
        print("Disconnected.")


if __name__ == "__main__":
    main()
