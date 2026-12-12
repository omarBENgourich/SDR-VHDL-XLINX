library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_block1_and_2 is
end tb_block1_and_2;

architecture Behavioral of tb_block1_and_2 is

    -- Block 1 Components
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

    -- Block 2 Components
    component fir_channel_filter
        Port (
            clk       : in  STD_LOGIC;
            rst       : in  STD_LOGIC;
            mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);
            i_in      : in  SIGNED(15 downto 0);
            q_in      : in  SIGNED(15 downto 0);
            valid_in  : in  STD_LOGIC;
            i_out     : out SIGNED(15 downto 0);
            q_out     : out SIGNED(15 downto 0);
            valid_out : out STD_LOGIC
        );
    end component;

    component decimator
        Port (
            clk       : in  STD_LOGIC;
            rst       : in  STD_LOGIC;
            mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);
            i_in      : in  SIGNED(15 downto 0);
            q_in      : in  SIGNED(15 downto 0);
            valid_in  : in  STD_LOGIC;
            i_out     : out SIGNED(15 downto 0);
            q_out     : out SIGNED(15 downto 0);
            valid_out : out STD_LOGIC
        );
    end component;

    -- Control & Clock Signals
    signal clk       : STD_LOGIC := '0';
    signal rst       : STD_LOGIC := '1';
    signal sample_en : STD_LOGIC := '0';
    signal phase_inc : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- Tuned to 200 kHz
    signal mod_mode  : STD_LOGIC_VECTOR(1 downto 0) := "00";        -- Start in AM Mode (R=32)

    -- Inter-stage Data Wires
    signal rf_data_in            : SIGNED(11 downto 0) := (others => '0');
    signal cos_nco, sin_nco      : SIGNED(11 downto 0);
    signal nco_valid             : STD_LOGIC;
    signal i_mix, q_mix          : SIGNED(15 downto 0);
    signal mix_valid             : STD_LOGIC;
    signal i_fir, q_fir          : SIGNED(15 downto 0);
    signal fir_valid             : STD_LOGIC;
    signal i_decim, q_decim      : SIGNED(15 downto 0);
    signal decim_valid           : STD_LOGIC;

    constant CLK_PERIOD : time := 20 ns; -- 50 MHz

begin

    -- Chain: NCO -> Mixer -> FIR Channel Filter -> Decimator
    U1_NCO: nco_dds
        port map (clk, rst, sample_en, phase_inc, cos_nco, sin_nco, nco_valid);

    U2_MIX: iq_mixer
        port map (clk, rst, rf_data_in, cos_nco, sin_nco, nco_valid, i_mix, q_mix, mix_valid);

    U3_FIR: fir_channel_filter
        port map (clk, rst, mod_mode, i_mix, q_mix, mix_valid, i_fir, q_fir, fir_valid);

    U4_DEC: decimator
        port map (clk, rst, mod_mode, i_fir, q_fir, fir_valid, i_decim, q_decim, decim_valid);

    -- 50 MHz Clock
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Generate a 200 kHz AM signal modulated by a 2 kHz audio tone
    stim_proc : process
        variable n        : integer := 0;
        variable envelope : real;
        variable rf_val   : real;
    begin
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- Run for 1000 samples = 1.0 ms (2 full cycles of a 2 kHz audio tone)
        -- First 500 us in AM Mode ("00", R=32), next 500 us in FM Mode ("01", R=16)
        for s in 0 to 999 loop
            if s = 500 then
                mod_mode <= "01"; -- Switch manually to FM wide filter & R=16 decimation
            end if;

            -- 2 kHz modulation envelope (0.002 cycles per 1 MSPS sample)
            envelope := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            -- 200 kHz RF carrier (0.2 cycles per 1 MSPS sample)
            rf_val   := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));

            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;

            n := n + 1;
        end loop;

        wait;
    end process;

end Behavioral;
