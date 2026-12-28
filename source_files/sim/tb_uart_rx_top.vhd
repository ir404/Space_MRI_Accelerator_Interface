--------------------------------------------------------------------------------
-- File Name    : tb_uart_rx_top.vhd
-- Author       : Imran
-- Last Modified: 25 December 2026
-- Description  : Testbench for the fixed-baud UART receiver (uart_rx) at
--                10 MHz system clock and 1,000,000 bps (10 clocks/bit),
--                verifying 8N2 reception, noise glitch rejection, and
--                framing-error recovery.
--------------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE IEEE.NUMERIC_STD.ALL;

ENTITY tb_uart_rx_top IS
END tb_uart_rx_top;

ARCHITECTURE behavioural OF tb_uart_rx_top IS

    CONSTANT CLK_FREQ_HZ : POSITIVE := 10_000_000;
    CONSTANT BAUD_BPS    : POSITIVE := 1_000_000;
    CONSTANT CLK_PERIOD  : TIME     := 100 ns;   -- 10 MHz GateMate clock
    CONSTANT BIT_PERIOD  : TIME     := 1000 ns;  -- 1,000,000 bps (10 clk cycles/bit)
    CONSTANT DATA_WIDTH  : POSITIVE := 8;

    SIGNAL clk_s         : STD_LOGIC := '0';
    SIGNAL rst_n_s       : STD_LOGIC := '0';
    SIGNAL uart_rx_bit_s : STD_LOGIC := '1';
    SIGNAL rx_data_s     : STD_LOGIC_VECTOR(DATA_WIDTH - 1 DOWNTO 0);
    SIGNAL data_valid_s  : STD_LOGIC;
    SIGNAL frame_err_s   : STD_LOGIC;

    SIGNAL valid_cnt_s   : NATURAL := 0;
    SIGNAL err_cnt_s     : NATURAL := 0;

BEGIN

    dut : ENTITY work.uart_rx
        GENERIC MAP (
            CLK_FREQ   => CLK_FREQ_HZ,
            BAUD_RATE  => BAUD_BPS,
            DATA_WIDTH => DATA_WIDTH
        )
        PORT MAP (
            clk         => clk_s,
            rst_n       => rst_n_s,
            uart_rx_bit => uart_rx_bit_s,
            data        => rx_data_s,
            data_valid  => data_valid_s,
            frame_err   => frame_err_s
        );

    clk_s <= NOT clk_s AFTER CLK_PERIOD / 2;

    -- Count 1-cycle data_valid and frame_err pulses
    cnt_proc : PROCESS (clk_s)
    BEGIN
        IF rising_edge(clk_s) THEN
            IF data_valid_s = '1' THEN
                valid_cnt_s <= valid_cnt_s + 1;
            END IF;
            IF frame_err_s = '1' THEN
                err_cnt_s <= err_cnt_s + 1;
            END IF;
        END IF;
    END PROCESS;

    stim_process : PROCESS
        PROCEDURE send_uart_byte (
            CONSTANT byte_to_send : IN STD_LOGIC_VECTOR(7 DOWNTO 0);
            CONSTANT force_err    : IN BOOLEAN := FALSE
        ) IS
        BEGIN
            uart_rx_bit_s <= '0';
            WAIT FOR BIT_PERIOD;

            FOR i IN 0 TO 7 LOOP
                uart_rx_bit_s <= byte_to_send(i);
                WAIT FOR BIT_PERIOD;
            END LOOP;

            IF force_err THEN
                uart_rx_bit_s <= '0';  -- Deliberate framing error on 1st stop bit
                WAIT FOR BIT_PERIOD;
            ELSE
                uart_rx_bit_s <= '1';  -- Stop bit 1
                WAIT FOR BIT_PERIOD;
                uart_rx_bit_s <= '1';  -- Stop bit 2
                WAIT FOR BIT_PERIOD;
            END IF;
        END PROCEDURE;
    BEGIN
        rst_n_s <= '0';
        WAIT FOR 250 ns;
        rst_n_s <= '1';
        WAIT FOR 230 ns; -- Asynchronous phase offset relative to 10 MHz clock

        REPORT "--- TEST PHASE 1: Immediate 1 Mbps Reception (No 0x55 Sync Needed) ---";
        send_uart_byte(x"3C", FALSE);
        ASSERT valid_cnt_s = 1 AND rx_data_s = x"3C"
            REPORT "Error: Expected 0x3C on first byte." SEVERITY FAILURE;

        send_uart_byte(x"00", FALSE);
        ASSERT valid_cnt_s = 2 AND rx_data_s = x"00"
            REPORT "Error: Expected 0x00 (all-zero byte)." SEVERITY FAILURE;

        send_uart_byte(x"A5", FALSE);
        ASSERT valid_cnt_s = 3 AND rx_data_s = x"A5"
            REPORT "Error: Expected 0xA5." SEVERITY FAILURE;

        REPORT "--- TEST PHASE 2: Narrow Start-Bit Glitch Rejection ---";
        uart_rx_bit_s <= '0';
        WAIT FOR 100 ns; -- 1-clock glitch
        uart_rx_bit_s <= '1';
        WAIT FOR 2000 ns;
        ASSERT valid_cnt_s = 3 AND err_cnt_s = 0
            REPORT "Error: Narrow glitch was not rejected." SEVERITY FAILURE;

        REPORT "--- TEST PHASE 3: Framing Error & Immediate Next-Byte Recovery ---";
        send_uart_byte(x"FF", TRUE);
        uart_rx_bit_s <= '1';
        WAIT FOR 2 * BIT_PERIOD;
        ASSERT err_cnt_s = 1
            REPORT "Error: Expected frame_err pulse on missing stop bit." SEVERITY FAILURE;

        send_uart_byte(x"5A", FALSE);
        ASSERT valid_cnt_s = 4 AND rx_data_s = x"5A"
            REPORT "Error: Failed to receive next byte cleanly after framing error." SEVERITY FAILURE;

        REPORT "--- ALL UART_RX 1 MBPS TESTS PASSED ---";
        std.env.stop;
        WAIT;
    END PROCESS;

END behavioural;
