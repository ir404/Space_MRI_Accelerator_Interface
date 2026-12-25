----------------------------------------------------------------------------------
-- Module Name:     uart_tx
-- Author:          Imran
-- Last Modified:   25 December 2026
--
-- Description: Fixed-baud UART transmitter (8N2 default). Serialises parallel
--              bytes with rounded integer baud division and zero extra state
--              overhead per bit (exact BAUD_CLKS clock cycles per bit).
--
-- Generics:
--   CLK_FREQ   : System clock frequency in Hz.
--   BAUD_RATE  : Target transmission baud rate in bps.
--   DATA_WIDTH : Width of the data payload in bits (usually 8).
--   STOP_BITS  : Number of stop bits (usually 1 or 2).
--
-- Ports:
--   clk        : System clock input.
--   rst_n      : Asynchronous active-low reset.
--   data       : Parallel data payload to transmit.
--   tx_en      : Transmission enable; drive HIGH to start sending.
--   tx_rdy     : Ready flag; HIGH when the module is idle and ready for new data.
--   tx_bit     : Serial data output line.
----------------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE IEEE.NUMERIC_STD.ALL;
USE work.space_mri_pkg.ALL;

ENTITY uart_tx IS
    GENERIC (
        CLK_FREQ   : POSITIVE := SYS_CLK_FREQ;
        BAUD_RATE  : POSITIVE := work.space_mri_pkg.BAUD_RATE;
        DATA_WIDTH : POSITIVE := UART_DATA_BITS;
        STOP_BITS  : POSITIVE := UART_STOP_BITS
    );
    PORT (
        clk    : IN  STD_LOGIC;
        rst_n  : IN  STD_LOGIC;
        data   : IN  STD_LOGIC_VECTOR(DATA_WIDTH - 1 DOWNTO 0);
        tx_en  : IN  STD_LOGIC;         -- HIGH to start serial transmission
        tx_rdy : OUT STD_LOGIC;         -- HIGH when ready for new data (IDLE state)
        tx_bit : OUT STD_LOGIC          -- Serial output data line
    );
END uart_tx;

ARCHITECTURE behavioural OF uart_tx IS

    -- Nearest-integer clock divider for minimal baud error at high speeds
    CONSTANT BAUD_CLKS    : POSITIVE  := (CLK_FREQ + (BAUD_RATE / 2)) / BAUD_RATE;
    CONSTANT PACKET_WIDTH : POSITIVE  := 1 + DATA_WIDTH + STOP_BITS; -- Start(1) + Data + Stop(N)
    CONSTANT START_BIT    : STD_LOGIC := '0';
    CONSTANT STOP_BIT     : STD_LOGIC := '1';

    TYPE state_type IS (IDLE, SEND_BIT);

    SIGNAL state_s  : state_type := IDLE;
    SIGNAL timer_s  : NATURAL RANGE 0 TO BAUD_CLKS - 1 := 0;
    SIGNAL packet_s : STD_LOGIC_VECTOR(PACKET_WIDTH - 1 DOWNTO 0) := (OTHERS => STOP_BIT);
    SIGNAL bit_ix_s : NATURAL RANGE 0 TO PACKET_WIDTH - 1 := 0;
    SIGNAL tx_reg_s : STD_LOGIC := STOP_BIT;

BEGIN

    ASSERT BAUD_CLKS >= 4
        REPORT "uart_tx: CLK_FREQ / BAUD_RATE must be at least 4 clocks per bit."
        SEVERITY FAILURE;

    PROCESS (clk, rst_n)
    BEGIN
        IF rst_n = '0' THEN
            state_s  <= IDLE;
            timer_s  <= 0;
            packet_s <= (OTHERS => STOP_BIT);
            bit_ix_s <= 0;
            tx_reg_s <= STOP_BIT;

        ELSIF rising_edge(clk) THEN
            CASE state_s IS
                WHEN IDLE =>
                    tx_reg_s <= STOP_BIT;
                    timer_s  <= 0;
                    bit_ix_s <= 0;

                    IF tx_en = '1' THEN
                        -- Latch complete frame and drive start bit immediately on this edge
                        packet_s(0) <= START_BIT;
                        packet_s(DATA_WIDTH DOWNTO 1) <= data;
                        packet_s(PACKET_WIDTH - 1 DOWNTO DATA_WIDTH + 1) <= (OTHERS => STOP_BIT);

                        tx_reg_s <= START_BIT;
                        state_s  <= SEND_BIT;
                    END IF;

                WHEN SEND_BIT =>
                    -- Hold each bit for exactly BAUD_CLKS clock cycles (0 .. BAUD_CLKS - 1)
                    IF timer_s = BAUD_CLKS - 1 THEN
                        timer_s <= 0;

                        IF bit_ix_s = PACKET_WIDTH - 1 THEN
                            tx_reg_s <= STOP_BIT;
                            bit_ix_s <= 0;
                            state_s  <= IDLE;
                        ELSE
                            tx_reg_s <= packet_s(bit_ix_s + 1);
                            bit_ix_s <= bit_ix_s + 1;
                        END IF;
                    ELSE
                        timer_s <= timer_s + 1;
                    END IF;
            END CASE;
        END IF;
    END PROCESS;

    tx_rdy <= '1' WHEN (state_s = IDLE) ELSE '0';
    tx_bit <= tx_reg_s;

END behavioural;
