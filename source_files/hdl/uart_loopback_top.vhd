--------------------------------------------------------------------------------
-- File Name    : uart_loopback_top.vhd
-- Author       : Imran
-- Last Modified: 25 December 2026
-- Description  : Top-level structural module for fixed-baud UART loopback testing.
--                Echoes bytes received from the PC directly back to the PC.
--------------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE work.space_mri_pkg.ALL;

ENTITY uart_loopback_top IS
    GENERIC (
        CLK_FREQ   : POSITIVE := SYS_CLK_FREQ;
        BAUD_RATE  : POSITIVE := work.space_mri_pkg.BAUD_RATE
    );
    PORT (
        clk        : IN  STD_LOGIC;
        rst_n      : IN  STD_LOGIC;          -- Map to a physical button (SW-0 / FPGA_BUT1)
        RsRx       : IN  STD_LOGIC;          -- USB-UART Rx pin (from PC)
        RsTx       : OUT STD_LOGIC;          -- USB-UART Tx pin (to PC)
        locked_led : OUT STD_LOGIC           -- Status LED (HIGH when out of reset)
    );
END uart_loopback_top;

ARCHITECTURE structural OF uart_loopback_top IS

    SIGNAL data_bus_s   : STD_LOGIC_VECTOR(7 DOWNTO 0);
    SIGNAL data_valid_s : STD_LOGIC;

BEGIN

    locked_led <= rst_n;

    -- 1. Instantiate the Fixed-Baud Receiver
    rx_inst : ENTITY work.uart_rx
        GENERIC MAP (
            CLK_FREQ    => CLK_FREQ,
            BAUD_RATE   => BAUD_RATE,
            DATA_WIDTH  => 8
        )
        PORT MAP (
            clk         => clk,
            rst_n       => rst_n,
            uart_rx_bit => RsRx,
            data        => data_bus_s,
            data_valid  => data_valid_s,
            frame_err   => OPEN
        );

    -- 2. Instantiate the Fixed-Baud Transmitter
    tx_inst : ENTITY work.uart_tx
        GENERIC MAP (
            CLK_FREQ   => CLK_FREQ,
            BAUD_RATE  => BAUD_RATE,
            DATA_WIDTH => 8
        )
        PORT MAP (
            clk    => clk,
            rst_n  => rst_n,
            data   => data_bus_s,
            tx_en  => data_valid_s,
            tx_rdy => OPEN,
            tx_bit => RsTx
        );

END structural;
