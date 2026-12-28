----------------------------------------------------------------------------------
-- Module Name:     uart_rx
-- Author:          Imran
-- Last Modified:   25 December 2026
--
-- Description: Fixed-baud UART receiver (8N1 / 8N2 compatible). Uses rounded
--              integer baud division, dead-centre bit alignment, and a 2-of-3
--              majority voting filter around the bit centre for noise immunity
--              at high baud rates (>= 1 Mbps at 10 MHz).
--
-- Generics:
--   CLK_FREQ   : System clock frequency in Hz.
--   BAUD_RATE  : Target reception baud rate in bps.
--   DATA_WIDTH : Width of the received data payload in bits (usually 8).
--
-- Ports:
--   clk         : System clock input.
--   rst_n       : Asynchronous active-low reset.
--   uart_rx_bit : Serial data input line.
--   data        : Parallel data payload received.
--   data_valid  : Valid flag; pulses HIGH for 1 cycle when a valid frame arrives.
--   frame_err   : Error flag; pulses HIGH for 1 cycle if the stop bit is missing.
----------------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE IEEE.NUMERIC_STD.ALL;
USE work.space_mri_pkg.ALL;

ENTITY uart_rx IS
    GENERIC (
        CLK_FREQ   : POSITIVE := SYS_CLK_FREQ;
        BAUD_RATE  : POSITIVE := work.space_mri_pkg.BAUD_RATE;
        DATA_WIDTH : POSITIVE := UART_DATA_BITS
    );
    PORT (
        clk         : IN  STD_LOGIC;
        rst_n       : IN  STD_LOGIC;
        uart_rx_bit : IN  STD_LOGIC;
        data        : OUT STD_LOGIC_VECTOR(DATA_WIDTH - 1 DOWNTO 0);
        data_valid  : OUT STD_LOGIC;
        frame_err   : OUT STD_LOGIC
    );
END uart_rx;

ARCHITECTURE behavioural OF uart_rx IS

    -- Nearest-integer clock divider and dead-centre start-bit alignment count.
    -- Because falling-edge detection in IDLE consumes 1 cycle after rx_sync2_s
    -- goes LOW, counting 0 .. START_MID_CNT places the 3-sample majority window
    -- {rx_d2_s, rx_d1_s, rx_sync2_s} squarely across the centre of the start bit.
    CONSTANT BAUD_CLKS     : POSITIVE  := (CLK_FREQ + (BAUD_RATE / 2)) / BAUD_RATE;
    CONSTANT START_MID_CNT : NATURAL   := ((BAUD_CLKS + 1) / 2) - 1;
    CONSTANT START_BIT     : STD_LOGIC := '0';
    CONSTANT STOP_BIT      : STD_LOGIC := '1';

    TYPE state_type IS (IDLE, START_SYNC, READ_DATA, CHECK_STOP);

    SIGNAL state_s      : state_type := IDLE;
    SIGNAL timer_s      : NATURAL RANGE 0 TO BAUD_CLKS - 1 := 0;
    SIGNAL bit_ix_s     : NATURAL RANGE 0 TO DATA_WIDTH - 1 := 0;
    SIGNAL data_reg_s   : STD_LOGIC_VECTOR(DATA_WIDTH - 1 DOWNTO 0) := (OTHERS => '0');
    SIGNAL frame_err_s  : STD_LOGIC := '0';
    SIGNAL data_valid_s : STD_LOGIC := '0';

    -- 2-FF CDC synchroniser + 2-stage history for edge detection and 2-of-3 voting
    SIGNAL rx_sync1_s   : STD_LOGIC := STOP_BIT;
    SIGNAL rx_sync2_s   : STD_LOGIC := STOP_BIT;
    SIGNAL rx_d1_s      : STD_LOGIC := STOP_BIT;
    SIGNAL rx_d2_s      : STD_LOGIC := STOP_BIT;

BEGIN

    ASSERT BAUD_CLKS >= 4
        REPORT "uart_rx: CLK_FREQ / BAUD_RATE must be at least 4 clocks per bit."
        SEVERITY FAILURE;

    PROCESS (clk, rst_n)
        VARIABLE maj_bit_v : STD_LOGIC;
    BEGIN
        IF rst_n = '0' THEN
            state_s      <= IDLE;
            timer_s      <= 0;
            bit_ix_s     <= 0;
            data_reg_s   <= (OTHERS => '0');
            frame_err_s  <= '0';
            data_valid_s <= '0';
            rx_sync1_s   <= STOP_BIT;
            rx_sync2_s   <= STOP_BIT;
            rx_d1_s      <= STOP_BIT;
            rx_d2_s      <= STOP_BIT;

        ELSIF rising_edge(clk) THEN
            -- Shift incoming serial bit through 2-FF synchroniser and history window
            rx_sync1_s <= uart_rx_bit;
            rx_sync2_s <= rx_sync1_s;
            rx_d1_s    <= rx_sync2_s;
            rx_d2_s    <= rx_d1_s;

            -- 2-of-3 majority vote across the three most recent synchronised samples
            maj_bit_v := (rx_sync2_s AND rx_d1_s) OR
                         (rx_d1_s    AND rx_d2_s) OR
                         (rx_sync2_s AND rx_d2_s);

            frame_err_s  <= '0';
            data_valid_s <= '0';

            CASE state_s IS
                WHEN IDLE =>
                    timer_s  <= 0;
                    bit_ix_s <= 0;

                    -- Trigger on falling edge of start bit
                    IF rx_d1_s = STOP_BIT AND rx_sync2_s = START_BIT THEN
                        state_s <= START_SYNC;
                    END IF;

                WHEN START_SYNC =>
                    -- Advance to the centre of the start bit
                    IF timer_s = START_MID_CNT THEN
                        timer_s <= 0;

                        -- Confirm start bit via majority vote (reject narrow glitches)
                        IF maj_bit_v = START_BIT THEN
                            bit_ix_s <= 0;
                            state_s  <= READ_DATA;
                        ELSE
                            state_s  <= IDLE;
                        END IF;
                    ELSE
                        timer_s <= timer_s + 1;
                    END IF;

                WHEN READ_DATA =>
                    -- Step full BAUD_CLKS cycles (0 .. BAUD_CLKS - 1) between bit centres
                    IF timer_s = BAUD_CLKS - 1 THEN
                        timer_s <= 0;
                        data_reg_s(bit_ix_s) <= maj_bit_v;

                        IF bit_ix_s = DATA_WIDTH - 1 THEN
                            state_s <= CHECK_STOP;
                        ELSE
                            bit_ix_s <= bit_ix_s + 1;
                        END IF;
                    ELSE
                        timer_s <= timer_s + 1;
                    END IF;

                WHEN CHECK_STOP =>
                    -- Sample centre of first stop bit and return immediately to IDLE
                    IF timer_s = BAUD_CLKS - 1 THEN
                        timer_s <= 0;

                        IF maj_bit_v = STOP_BIT THEN
                            data_valid_s <= '1';
                        ELSE
                            frame_err_s  <= '1';
                        END IF;
                        state_s <= IDLE;
                    ELSE
                        timer_s <= timer_s + 1;
                    END IF;
            END CASE;
        END IF;
    END PROCESS;

    data       <= data_reg_s;
    data_valid <= data_valid_s;
    frame_err  <= frame_err_s;

END behavioural;
