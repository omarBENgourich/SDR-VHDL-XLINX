library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity fir_channel_filter is
    Port (
        clk       : in  STD_LOGIC;                      -- 50 MHz system clock
        rst       : in  STD_LOGIC;                      -- Synchronous active-high reset
        mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00" = Narrow AM (~5 kHz), "01" = Wide FM (~25 kHz)
        i_in      : in  SIGNED(15 downto 0);            -- 16-bit I input from Mixer (1 MSPS)
        q_in      : in  SIGNED(15 downto 0);            -- 16-bit Q input from Mixer (1 MSPS)
        valid_in  : in  STD_LOGIC;                      -- Driven by Mixer valid_out (pulses every 50 clocks)
        i_out     : out SIGNED(15 downto 0);            -- 16-bit Filtered I output
        q_out     : out SIGNED(15 downto 0);            -- 16-bit Filtered Q output
        valid_out : out STD_LOGIC                       -- Pulses '1' when filtered I/Q are ready
    );
end fir_channel_filter;

architecture Behavioral of fir_channel_filter is

    -- 31-tap shift register (delay line) holding the last 31 samples of I and Q
    type delay_line_type is array (0 to 30) of SIGNED(15 downto 0);
    signal shift_i : delay_line_type := (others => (others => '0'));
    signal shift_q : delay_line_type := (others => (others => '0'));

    -- Symmetric 31-tap filter has 16 unique coefficients: h[0]..h[14] are mirrored with h[30]..h[16],
    -- and h[15] is the single center tap. Coefficients are scaled by 2^15 (Q1.15 fixed-point).
    type coeff_array_type is array (0 to 15) of SIGNED(15 downto 0);

    -- BANK 0: Narrow Low-Pass (~5 kHz cutoff at 1 MSPS, Hamming-windowed sinc, sum of all 31 taps = 32768)
    constant COEFF_AM : coeff_array_type := (
        to_signed( 310, 16), to_signed( 352, 16), to_signed( 425, 16), to_signed( 528, 16),
        to_signed( 658, 16), to_signed( 809, 16), to_signed( 975, 16), to_signed(1148, 16),
        to_signed(1319, 16), to_signed(1479, 16), to_signed(1620, 16), to_signed(1734, 16),
        to_signed(1814, 16), to_signed(1856, 16), to_signed(1858, 16), to_signed(1830, 16)
    );

    -- BANK 1: Wider Low-Pass (~25 kHz cutoff at 1 MSPS, Hamming-windowed sinc, sum of all 31 taps = 32768)
    constant COEFF_FM : coeff_array_type := (
        to_signed(  85, 16), to_signed( 128, 16), to_signed( 210, 16), to_signed( 340, 16),
        to_signed( 522, 16), to_signed( 756, 16), to_signed(1035, 16), to_signed(1348, 16),
        to_signed(1678, 16), to_signed(2005, 16), to_signed(2308, 16), to_signed(2565, 16),
        to_signed(2758, 16), to_signed(2872, 16), to_signed(2902, 16), to_signed(2850, 16)
    );

    -- State machine & tap counter for time-shared Multiply-Accumulate (MAC)
    signal running : STD_LOGIC := '0';
    signal tap_idx : integer range 0 to 16 := 0;

    -- 36-bit accumulators prevent overflow when summing 31 products of (17-bit * 16-bit)
    signal acc_i : SIGNED(35 downto 0) := (others => '0');
    signal acc_q : SIGNED(35 downto 0) := (others => '0');

begin

    process(clk)
        variable sym_sum_i : SIGNED(16 downto 0); -- 17-bit pre-adder result for symmetric tap pair
        variable sym_sum_q : SIGNED(16 downto 0);
        variable coeff     : SIGNED(15 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                shift_i   <= (others => (others => '0'));
                shift_q   <= (others => (others => '0'));
                running   <= '0';
                tap_idx   <= 0;
                acc_i     <= (others => '0');
                acc_q     <= (others => '0');
                i_out     <= (others => '0');
                q_out     <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Default single-cycle strobe

                -- STEP 1: New sample arrives from Mixer (every 50 clocks at 1 MSPS)
                if valid_in = '1' then
                    -- Shift new sample into index 0, pushing older samples down the delay line
                    shift_i(0) <= i_in;
                    shift_q(0) <= q_in;
                    for k in 1 to 30 loop
                        shift_i(k) <= shift_i(k - 1);
                        shift_q(k) <= shift_q(k - 1);
                    end loop;

                    -- Reset accumulators and start the 16-step MAC loop
                    acc_i   <= (others => '0');
                    acc_q   <= (others => '0');
                    tap_idx <= 0;
                    running <= '1';

                -- STEP 2: Compute 1 symmetric tap pair per 50 MHz clock cycle (takes 16 clocks total)
                elsif running = '1' then
                    if tap_idx < 16 then
                        -- Pick coefficient from AM bank ("00") or FM bank ("01"/others)
                        if mod_mode = "00" then
                            coeff := COEFF_AM(tap_idx);
                        else
                            coeff := COEFF_FM(tap_idx);
                        end if;

                        -- Exploit linear-phase symmetry: h[k]*(x[k] + x[30-k])
                        if tap_idx < 15 then
                            sym_sum_i := resize(shift_i(tap_idx), 17) + resize(shift_i(30 - tap_idx), 17);
                            sym_sum_q := resize(shift_q(tap_idx), 17) + resize(shift_q(30 - tap_idx), 17);
                        else
                            -- Center tap (index 15) has no twin
                            sym_sum_i := resize(shift_i(15), 17);
                            sym_sum_q := resize(shift_q(15), 17);
                        end if;

                        -- Multiply-Accumulate (infers 1 DSP48A1 for I and 1 DSP48A1 for Q)
                        acc_i <= acc_i + (sym_sum_i * coeff);
                        acc_q <= acc_q + (sym_sum_q * coeff);

                        tap_idx <= tap_idx + 1;
                    else
                        -- STEP 3: All 31 taps summed! Scale back down by 2^15 (slice bits 30 downto 15)
                        -- because coefficients were scaled by 32768 (2^15).
                        i_out     <= acc_i(30 downto 15);
                        q_out     <= acc_q(30 downto 15);
                        valid_out <= '1';
                        running   <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
