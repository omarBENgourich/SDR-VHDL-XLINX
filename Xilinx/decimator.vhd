library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity decimator is
    Port (
        clk       : in  STD_LOGIC;                      -- 50 MHz system clock
        rst       : in  STD_LOGIC;                      -- Synchronous active-high reset
        mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00" = R=32 (AM), "01" = R=16 (FM)
        i_in      : in  SIGNED(15 downto 0);            -- Filtered I at 1 MSPS
        q_in      : in  SIGNED(15 downto 0);            -- Filtered Q at 1 MSPS
        valid_in  : in  STD_LOGIC;                      -- Driven by FIR valid_out
        i_out     : out SIGNED(15 downto 0);            -- Decimated I (31.25 kSPS or 62.5 kSPS)
        q_out     : out SIGNED(15 downto 0);            -- Decimated Q (31.25 kSPS or 62.5 kSPS)
        valid_out : out STD_LOGIC                       -- Pulses '1' once every R input samples
    );
end decimator;

architecture Behavioral of decimator is

    signal sample_cnt : integer range 0 to 31 := 0;

begin

    process(clk)
        variable decimation_factor : integer range 1 to 32;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                sample_cnt <= 0;
                i_out      <= (others => '0');
                q_out      <= (others => '0');
                valid_out  <= '0';
            else
                valid_out <= '0'; -- Default pulse low

                -- Choose decimation factor R based on active modulation mode
                if mod_mode = "00" then
                    decimation_factor := 32; -- AM: 1 MSPS / 32 = 31.25 kSPS
                else
                    decimation_factor := 16; -- FM: 1 MSPS / 16 = 62.5 kSPS
                end if;

                if valid_in = '1' then
                    if sample_cnt = 0 then
                        -- Keep this sample and pass it downstream to the demodulators
                        i_out     <= i_in;
                        q_out     <= q_in;
                        valid_out <= '1';
                    end if;

                    -- Increment or wrap counter at (R - 1)
                    if sample_cnt >= (decimation_factor - 1) then
                        sample_cnt <= 0;
                    else
                        sample_cnt <= sample_cnt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
