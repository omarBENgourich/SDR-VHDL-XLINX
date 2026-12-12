library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL; -- Used in testbench to generate math.cos() simulated RF wave

-- Testbenches have empty entities (no external pins)
entity tb_block1_nco_mixer is
end tb_block1_nco_mixer;

architecture Behavioral of tb_block1_nco_mixer is

    -- Declare the NCO component we want to test
    component nco_dds
        Port (
            clk        : in  STD_LOGIC;
            rst        : in  STD_LOGIC;
            sample_en  : in  STD_LOGIC;
            phase_inc  : in  STD_LOGIC_VECTOR(31 downto 0);
            cos_out    : out SIGNED(11 downto 0);
            sin_out    : out SIGNED(11 downto 0);
            valid_out  : out STD_LOGIC
        );
    end component;

    -- Declare the Mixer component we want to test
    component iq_mixer
        Port (
            clk       : in  STD_LOGIC;
            rst       : in  STD_LOGIC;
            data_in   : in  SIGNED(11 downto 0);
            cos_in    : in  SIGNED(11 downto 0);
            sin_in    : in  SIGNED(11 downto 0);
            valid_in  : in  STD_LOGIC;
            i_out     : out SIGNED(15 downto 0);
            q_out     : out SIGNED(15 downto 0);
            valid_out : out STD_LOGIC
        );
    end component;

    -- Internal wires connecting the testbench, NCO, and Mixer together
    signal clk        : STD_LOGIC := '0';
    signal rst        : STD_LOGIC := '1';
    signal sample_en  : STD_LOGIC := '0';
    
    -- Initial tuning word = 200 kHz at 1 MSPS: (200,000 / 1,000,000) * 2^32 = 0x33333333
    signal phase_inc  : STD_LOGIC_VECTOR(31 downto 0) := x"33333333";

    -- Wires between NCO outputs and Mixer inputs
    signal cos_nco    : SIGNED(11 downto 0);
    signal sin_nco    : SIGNED(11 downto 0);
    signal nco_valid  : STD_LOGIC;

    -- Simulated RF input and Mixer baseband outputs
    signal rf_data_in : SIGNED(11 downto 0) := (others => '0');
    signal i_baseband : SIGNED(15 downto 0);
    signal q_baseband : SIGNED(15 downto 0);
    signal mix_valid  : STD_LOGIC;

    -- 50 MHz clock period = 1 / 50,000,000 = 20 nanoseconds
    constant CLK_PERIOD : time := 20 ns;

begin

    -- Connect NCO Unit Under Test (UUT)
    UUT_NCO: nco_dds
        port map (
            clk       => clk,
            rst       => rst,
            sample_en => sample_en,
            phase_inc => phase_inc,
            cos_out   => cos_nco,
            sin_out   => sin_nco,
            valid_out => nco_valid
        );

    -- Connect Mixer Unit Under Test (UUT)
    UUT_MIXER: iq_mixer
        port map (
            clk       => clk,
            rst       => rst,
            data_in   => rf_data_in,
            cos_in    => cos_nco,
            sin_in    => sin_nco,
            valid_in  => nco_valid,  -- NCO's valid pulse triggers the Mixer
            i_out     => i_baseband,
            q_out     => q_baseband,
            valid_out => mix_valid
        );

    -- Continuous 50 MHz square-wave clock generator
    clk_process : process
    begin
        clk <= '0';
        wait for CLK_PERIOD / 2;
        clk <= '1';
        wait for CLK_PERIOD / 2;
    end process;

    -- Main Test Stimulus Process
    stim_proc : process
        variable sample_idx : integer := 0; -- Counts 1 MSPS samples (n = 0, 1, 2, ...)
        variable rf_val     : real;         -- Floating-point carrier calculation
    begin
        -- Step 1: Hold reset high for 100 ns to initialize all flip-flops cleanly
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- Step 2: TEST 1 (Tuned directly to the 200 kHz station)
        -- Run for 100 samples (100 microseconds)
        for s in 0 to 99 loop
            -- Generate a simulated 200 kHz carrier wave (200 kHz / 1 MHz = 0.2 cycles per sample)
            rf_val := 1500.0 * cos(2.0 * MATH_PI * 0.2 * real(sample_idx));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            -- Pulse sample_en HIGH for exactly 1 clock cycle (20 ns)
            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';

            -- Wait 49 more clock cycles (49 * 20 ns = 980 ns) so total period = 1000 ns (1 MSPS)
            wait for CLK_PERIOD * 49;
            sample_idx := sample_idx + 1;
        end loop;

        -- Step 3: TEST 2 (Detune NCO to 150 kHz while RF signal stays at 200 kHz)
        -- (150,000 / 1,000,000) * 2^32 = 0x26666666
        -- Expected result: 200 kHz - 150 kHz = 50 kHz beat wave on I and Q!
        phase_inc <= x"26666666";
        
        for s in 0 to 99 loop
            rf_val := 1500.0 * cos(2.0 * MATH_PI * 0.2 * real(sample_idx));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;
            sample_idx := sample_idx + 1;
        end loop;

        -- End of test: freeze simulation
        wait;
    end process;

end Behavioral;
