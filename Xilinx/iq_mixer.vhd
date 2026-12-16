library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity iq_mixer is
    Port (
        clk       : in  STD_LOGIC;            -- 50 MHz system clock
        rst       : in  STD_LOGIC;            -- Synchronous active-high reset
        data_in   : in  SIGNED(11 downto 0);  -- 12-bit incoming digitized RF/IF signal
        cos_in    : in  SIGNED(11 downto 0);  -- 12-bit Cosine from NCO
        sin_in    : in  SIGNED(11 downto 0);  -- 12-bit Sine from NCO
        valid_in  : in  STD_LOGIC;            -- Driven by NCO valid_out ('1' when NCO updates)
        i_out     : out SIGNED(15 downto 0);  -- 16-bit Baseband In-phase (I) output
        q_out     : out SIGNED(15 downto 0);  -- 16-bit Baseband Quadrature (Q) output
        valid_out : out STD_LOGIC             -- Pulses '1' when I and Q are ready for FIR filter
    );
end iq_mixer;

architecture Behavioral of iq_mixer is
begin
    process(clk)
        variable mult_i, mult_q : signed(23 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                i_out     <= (others => '0');
                q_out     <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Default pulse low

                -- Run multiplication only when NCO outputs a valid sample
                if valid_in = '1' then
                    -- Complex down-conversion: x[n] * exp(-j*w*n) = x[n]*cos - j*x[n]*sin
                    mult_i := data_in * cos_in;
                    mult_q := -(data_in * sin_in); -- Negative sign shifts spectrum DOWN to 0 Hz
                    -- Reserve one bit of headroom before the FIR.
                    i_out <= mult_i(23 downto 8);
                    q_out <= mult_q(23 downto 8);

                    -- Signal the next block (FIR channel filter) that new I/Q samples are ready
                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
