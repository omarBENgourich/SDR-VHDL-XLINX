library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity multimode_demodulator is
    Port (
        clk        : in  STD_LOGIC;                      -- 50 MHz system clock
        rst        : in  STD_LOGIC;                      -- Synchronous active-high reset
        mod_mode   : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00"=AM, "01"=FM, "10"=FSK Digital, "11"=Raw I
        gain_shift : in  UNSIGNED(2 downto 0);           -- Volume / digital gain (0 to 7 left shifts)
        i_in       : in  SIGNED(15 downto 0);            -- Decimated Baseband I from Block 2
        q_in       : in  SIGNED(15 downto 0);            -- Decimated Baseband Q from Block 2
        valid_in   : in  STD_LOGIC;                      -- Driven by Decimator valid_out
        audio_out  : out SIGNED(15 downto 0);            -- Final 16-bit signed audio / data output
        valid_out  : out STD_LOGIC                       -- Pulses '1' when audio_out is ready
    );
end multimode_demodulator;

architecture Behavioral of multimode_demodulator is

    -- Delayed I/Q samples (I[n-1], Q[n-1]) needed for FM phase differentiation
    signal i_prev : SIGNED(15 downto 0) := (others => '0');
    signal q_prev : SIGNED(15 downto 0) := (others => '0');

    -- Pipeline stage 1 registers (raw demodulated output before DC blocker)
    signal demod_raw   : SIGNED(15 downto 0) := (others => '0');
    signal stage1_vld  : STD_LOGIC := '0';

    -- DC Blocker IIR state registers: y[n] = x[n] - x[n-1] + (63/64)*y[n-1]
    signal dc_x_prev   : SIGNED(15 downto 0) := (others => '0');
    signal dc_y_prev   : SIGNED(23 downto 0) := (others => '0'); -- Extra 8 fractional bits for precision
    signal stage2_vld  : STD_LOGIC := '0';

begin

    -- =========================================================================
    -- STAGE 1: Parallel AM, FM, and Digital Demodulation + Mode Multiplexer
    -- =========================================================================
    demod_proc : process(clk)
        -- Variables for AM Envelope approximation: max(|I|,|Q|) + 0.5*min(|I|,|Q|)
        variable abs_i, abs_q     : SIGNED(16 downto 0);
        variable max_iq, min_iq   : SIGNED(16 downto 0);
        variable am_mag           : SIGNED(16 downto 0);

        -- Variables for FM Cross-Product Discriminator: I[n-1]*Q[n] - Q[n-1]*I[n]
        variable prod_iq, prod_qi : SIGNED(31 downto 0);
        variable fm_diff          : SIGNED(32 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                i_prev     <= (others => '0');
                q_prev     <= (others => '0');
                demod_raw  <= (others => '0');
                stage1_vld <= '0';
            else
                stage1_vld <= '0';

                if valid_in = '1' then
                    -- ---------------------------------------------------------
                    -- 1) AM ENVELOPE DETECTOR (Zero Multipliers)
                    -- ---------------------------------------------------------
                    -- Use 17-bit signed math so abs(-32768) does not overflow
                    abs_i := abs(resize(i_in, 17));
                    abs_q := abs(resize(q_in, 17));

                    if abs_i >= abs_q then
                        max_iq := abs_i;
                        min_iq := abs_q;
                    else
                        max_iq := abs_q;
                        min_iq := abs_i;
                    end if;

                    -- Approximation: sqrt(I^2 + Q^2) ~= max + min/2
                    am_mag := max_iq + shift_right(min_iq, 1);

                    -- ---------------------------------------------------------
                    -- 2) FM QUADRATURE DISCRIMINATOR (2 DSP48A1 Multipliers)
                    -- ---------------------------------------------------------
                    -- Measures instantaneous phase change: d(phi)/dt
                    prod_iq := i_prev * q_in;
                    prod_qi := q_prev * i_in;
                    fm_diff := resize(prod_iq, 33) - resize(prod_qi, 33);

                    -- ---------------------------------------------------------
                    -- 3) MODULATION SELECTOR MULTIPLEXER (MUX)
                    -- ---------------------------------------------------------
                    case mod_mode is
                        when "00" =>
                            -- AM Mode: Clamp envelope to 16-bit positive range (0..32767)
                            if am_mag > 32767 then
                                demod_raw <= to_signed(32767, 16);
                            else
                                demod_raw <= am_mag(15 downto 0);
                            end if;

                        when "01" =>
                            -- FM Mode: Scale 33-bit cross product down to 16-bit audio
                            -- Slicing (28 downto 13) gives clean audio amplitude for typical FM deviation
                            demod_raw <= fm_diff(28 downto 13);

                        when "10" =>
                            -- Digital FSK Slicer: Output +16384 for Mark (>0) or -16384 for Space (<0)
                            if fm_diff >= 0 then
                                demod_raw <= to_signed(16384, 16);
                            else
                                demod_raw <= to_signed(-16384, 16);
                            end if;

                        when others =>
                            -- "11": Raw Baseband I bypass (useful for BPSK or PC constellation plot)
                            demod_raw <= i_in;
                    end case;

                    -- Save current I/Q samples as I[n-1], Q[n-1] for the next sample's FM calculation
                    i_prev     <= i_in;
                    q_prev     <= q_in;
                    stage1_vld <= '1';
                end if;
            end if;
        end if;
    end process;

    -- =========================================================================
    -- STAGE 2: DC Blocker (High-Pass Filter) + Programmable Gain & Saturation
    -- =========================================================================
    post_proc : process(clk)
        variable diff_x      : SIGNED(23 downto 0);
        variable y_new       : SIGNED(23 downto 0);
        variable y_int       : SIGNED(15 downto 0);
        variable gained_val  : SIGNED(23 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dc_x_prev <= (others => '0');
                dc_y_prev <= (others => '0');
                audio_out <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0';

                if stage1_vld = '1' then
                    -- Bypass DC blocker in Digital FSK ("10") or Raw ("11") modes
                    if mod_mode = "00" or mod_mode = "01" then
                        -- 1st-order DC Blocker: y[n] = (x[n] - x[n-1]) + y[n-1] - (y[n-1] / 64)
                        -- Shift x difference left by 8 bits to match dc_y_prev Q16.8 fixed-point format
                        diff_x := shift_left(resize(demod_raw, 24) - resize(dc_x_prev, 24), 8);
                        y_new  := diff_x + dc_y_prev - shift_right(dc_y_prev, 6);

                        dc_x_prev <= demod_raw;
                        dc_y_prev <= y_new;
                        y_int     := y_new(23 downto 8); -- Extract integer 16-bit part
                    else
                        y_int := demod_raw;
                    end if;

                    -- Apply Programmable Digital Gain (left-shift by 0..7) with Saturation
                    gained_val := shift_left(resize(y_int, 24), to_integer(gain_shift));

                    if gained_val > 32767 then
                        audio_out <= to_signed(32767, 16);  -- Positive clamp
                    elsif gained_val < -32768 then
                        audio_out <= to_signed(-32768, 16); -- Negative clamp
                    else
                        audio_out <= gained_val(15 downto 0);
                    end if;

                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
