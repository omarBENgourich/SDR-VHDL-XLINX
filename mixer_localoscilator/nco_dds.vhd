library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;  -- Standard library for signed/unsigned math in VHDL
use IEEE.MATH_REAL.ALL;    -- Used ONLY at compile/synthesis time to calculate sine values

entity nco_dds is
    Port (
        clk        : in  STD_LOGIC;                      -- 50 MHz main FPGA clock
        rst        : in  STD_LOGIC;                      -- Synchronous reset (clears accumulator)
        sample_en  : in  STD_LOGIC;                      -- 1-clock pulse at 1 MHz (tells NCO to compute next sample)
        phase_inc  : in  STD_LOGIC_VECTOR(31 downto 0);  -- Tuning word: controls output frequency
        cos_out    : out SIGNED(11 downto 0);            -- 12-bit signed Cosine wave (-2047 to +2047)
        sin_out    : out SIGNED(11 downto 0);            -- 12-bit signed Sine wave (-2047 to +2047)
        valid_out  : out STD_LOGIC                       -- Pulses '1' for 1 clock when cos_out/sin_out are ready
    );
end nco_dds;

architecture Behavioral of nco_dds is

    -- Define a memory array (ROM) holding 256 samples of a single sine wave cycle.
    -- Each sample is 12 bits wide (signed).
    type lut_type is array (0 to 255) of SIGNED(11 downto 0);

    -- This function runs once during synthesis/simulation startup to fill the ROM table.
    -- Xilinx ISE 14.7 synthesizes this constant array directly into Spartan-6 ROM/Block RAM.
    function init_sin_lut return lut_type is
        variable tmp_lut : lut_type;
        variable angle   : real;
        variable val     : integer;
    begin
        for i in 0 to 255 loop
            -- Divide a full circle (2*pi radians) into 256 equal angle steps
            angle := (2.0 * MATH_PI * real(i)) / 256.0;
            
            -- Scale sine (-1.0 to +1.0) to 12-bit signed integer (-2047 to +2047)
            val   := integer(round(2047.0 * sin(angle)));
            
            -- Store into the table
            tmp_lut(i) := to_signed(val, 12);
        end loop;
        return tmp_lut;
    end function;

    -- Constant ROM table holding our pre-calculated sine values
    constant SIN_LUT : lut_type := init_sin_lut;

    -- 32-bit Phase Accumulator: represents current angle around the circle (0 to 2^32 - 1)
    signal phase_acc : UNSIGNED(31 downto 0) := (others => '0');
    
    -- 8-bit addresses (0 to 255) used to look up values inside SIN_LUT
    signal sin_addr  : UNSIGNED(7 downto 0);
    signal cos_addr  : UNSIGNED(7 downto 0);

begin

    -- PHASE TRUNCATION:
    -- Take the top 8 Most Significant Bits (bits 31 down to 24) of the 32-bit phase
    -- to pick which of the 256 table entries corresponds to our current angle.
    sin_addr <= phase_acc(31 downto 24);

    -- 90-DEGREE SHIFT FOR COSINE:
    -- Since cos(theta) = sin(theta + 90 degrees), and 90 degrees is 1/4 of 256 entries,
    -- we simply add 64 to the sine address! Unsigned 8-bit math wraps around automatically.
    cos_addr <= phase_acc(31 downto 24) + to_unsigned(64, 8);

    -- Main synchronous process clocked at 50 MHz
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                -- Reset all registers to zero
                phase_acc <= (others => '0');
                cos_out   <= (others => '0');
                sin_out   <= (others => '0');
                valid_out <= '0';
            else
                -- Default valid_out to '0' so it only stays high for 1 clock cycle per sample
                valid_out <= '0';

                -- Only advance the NCO when a new 1 MSPS sample strobe arrives
                if sample_en = '1' then
                    -- 1. Look up the Cosine and Sine values for the current phase angle
                    cos_out <= SIN_LUT(to_integer(cos_addr));
                    sin_out <= SIN_LUT(to_integer(sin_addr));

                    -- 2. Add the tuning step (phase_inc) to advance the angle for the next sample.
                    -- Formula: F_out = (phase_inc / 2^32) * F_sample
                    phase_acc <= phase_acc + unsigned(phase_inc);

                    -- 3. Tell the next block (the Mixer) that fresh cos/sin data is ready
                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
