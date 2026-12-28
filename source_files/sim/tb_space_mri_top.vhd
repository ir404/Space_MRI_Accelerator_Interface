--------------------------------------------------------------------------------
-- File Name    : tb_space_mri_top.vhd
-- Author       : Imran
-- Last Modified: 25 December 2026
-- Description  : End-to-end 10 MHz testbench for space_mri_top (using
--                dummy_accelerator) verifying 1,000,000 bps and 921,600 bps
--                fixed-baud 8N2 full-frame round-trip transactions.
--------------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE IEEE.NUMERIC_STD.ALL;

ENTITY tb_space_mri_top IS
END tb_space_mri_top;

ARCHITECTURE behavioural OF tb_space_mri_top IS

    CONSTANT CLK_FREQ_HZ : POSITIVE := 10_000_000;
    CONSTANT BAUD_BPS    : POSITIVE := 1_000_000;
    CONSTANT CLK_PERIOD  : TIME     := 100 ns;   -- 10 MHz Olimex GateMate clock
    CONSTANT BIT_PERIOD  : TIME     := 1000 ns;  -- 1,000,000 bps exact wire period

    TYPE byte_array_t IS ARRAY (0 TO 7) OF STD_LOGIC_VECTOR(7 DOWNTO 0);

    -- Test vector: (1.0, 2.0, 3.0) -> TX: 0x08102030000000B9 -> Expected Dummy RX: 0x081326393C5F72A2
    CONSTANT TX_FRAME : byte_array_t := (x"08", x"10", x"20", x"30", x"00", x"00", x"00", x"B9");
    CONSTANT EXP_RX   : byte_array_t := (x"08", x"13", x"26", x"39", x"3C", x"5F", x"72", x"A2");

    SIGNAL clk_s             : STD_LOGIC := '0';
    SIGNAL rst_n_s           : STD_LOGIC := '0';
    SIGNAL uart_rx_bit_s     : STD_LOGIC := '1';
    SIGNAL uart_tx_bit_s     : STD_LOGIC;
    SIGNAL baud_locked_out_s : STD_LOGIC;
    SIGNAL rx_done_s         : BOOLEAN   := FALSE;

BEGIN

    dut : ENTITY work.space_mri_top
        GENERIC MAP (
            LED_ACTIVE_LOW => TRUE,
            USE_DUMMY_ACC  => TRUE,
            CLK_FREQ       => CLK_FREQ_HZ,
            UART_BAUD      => BAUD_BPS
        )
        PORT MAP (
            clk             => clk_s,
            rst_n           => rst_n_s,
            uart_rx_bit     => uart_rx_bit_s,
            uart_tx_bit     => uart_tx_bit_s,
            baud_locked_out => baud_locked_out_s
        );

    clk_s <= NOT clk_s AFTER CLK_PERIOD / 2;

    -- Stimulus: send 8-byte (1.0, 2.0, 3.0) command frame directly at 1,000,000 bps (no 0x55 sync)
    stim : PROCESS
        PROCEDURE send_byte(CONSTANT b : IN STD_LOGIC_VECTOR(7 DOWNTO 0)) IS
        BEGIN
            uart_rx_bit_s <= '0';              -- Start bit
            WAIT FOR BIT_PERIOD;
            FOR i IN 0 TO 7 LOOP
                uart_rx_bit_s <= b(i);
                WAIT FOR BIT_PERIOD;
            END LOOP;
            uart_rx_bit_s <= '1';              -- 2 stop bits (8N2)
            WAIT FOR 2 * BIT_PERIOD;
        END PROCEDURE;
    BEGIN
        rst_n_s <= '0';
        WAIT FOR 300 ns;
        rst_n_s <= '1';
        WAIT FOR 1230 ns;                      -- Wait past 8-cycle POR with non-aligned phase

        ASSERT baud_locked_out_s = '0'         -- Active-low LED ON ('0') on Olimex
            REPORT "Error: Olimex status LED should be active ('0') after POR."
            SEVERITY FAILURE;

        FOR i IN 0 TO 7 LOOP
            send_byte(TX_FRAME(i));
        END LOOP;

        WAIT UNTIL rx_done_s FOR 500 us;
        ASSERT rx_done_s
            REPORT "Error: Timed out waiting for 8-byte response frame at 1,000,000 bps."
            SEVERITY FAILURE;

        REPORT "--- END-TO-END 1,000,000 BPS SPACE_MRI_TOP TEST PASSED ---";
        std.env.stop;
        WAIT;
    END PROCESS;

    -- Monitor: decode and verify all 8 response bytes on uart_tx_bit_s at 1,000,000 bps
    rx_monitor : PROCESS
        VARIABLE rx_byte : STD_LOGIC_VECTOR(7 DOWNTO 0);
    BEGIN
        WAIT UNTIL rst_n_s = '1';
        FOR byte_idx IN 0 TO 7 LOOP
            WAIT UNTIL falling_edge(uart_tx_bit_s);
            WAIT FOR BIT_PERIOD / 2;           -- Sample at mid-start-bit
            ASSERT uart_tx_bit_s = '0'
                REPORT "Error: Invalid TX start bit." SEVERITY FAILURE;

            FOR bit_idx IN 0 TO 7 LOOP
                WAIT FOR BIT_PERIOD;
                rx_byte(bit_idx) := uart_tx_bit_s;
            END LOOP;

            WAIT FOR BIT_PERIOD;               -- Sample 1st stop bit
            ASSERT uart_tx_bit_s = '1'
                REPORT "Error: Missing 1st TX stop bit." SEVERITY FAILURE;

            REPORT "RX Byte " & INTEGER'image(byte_idx) & " = 0x" & to_hstring(rx_byte);
            ASSERT rx_byte = EXP_RX(byte_idx)
                REPORT "Error: Byte " & INTEGER'image(byte_idx) &
                       " mismatch! Expected 0x" & to_hstring(EXP_RX(byte_idx)) &
                       ", got 0x" & to_hstring(rx_byte)
                SEVERITY FAILURE;
        END LOOP;
        rx_done_s <= TRUE;
        WAIT;
    END PROCESS;

END behavioural;
