library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_auto_sdr_chain is
end tb_auto_sdr_chain;

architecture Behavioral of tb_auto_sdr_chain is

    -- Component Declarations (Blocks 1, 2, 3, and 4)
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

    component multimode_demodulator
        Port (
            clk        : in  STD_LOGIC;
            rst        : in  STD_LOGIC;
            mod_mode   : in  STD_LOGIC_VECTOR(1 downto 0);
            gain_shift : in  UNSIGNED(2 downto 0);
            i_in       : in  SIGNED(15 downto 0);
            q_in       : in  SIGNED(15 downto 0);
            valid_in   : in  STD_LOGIC;
            audio_out  : out SIGNED(15 downto 0);
            valid_out  : out STD_LOGIC
        );
    end component;

    component auto_mod_classifier
        Port (
            clk             : in  STD_LOGIC;
            rst             : in  STD_LOGIC;
            auto_en         : in  STD_LOGIC;
            manual_mod_mode : in  STD_LOGIC_VECTOR(1 downto 0);
            i_in            : in  SIGNED(15 downto 0);
            q_in            : in  SIGNED(15 downto 0);
            valid_in        : in  STD_LOGIC;
            active_mod_mode : out STD_LOGIC_VECTOR(1 downto 0);
            detected_is_fm  : out STD_LOGIC
        );
    end component;

    -- Control & Status Signals
    signal clk             : STD_LOGIC := '0';
    signal rst             : STD_LOGIC := '1';
    signal sample_en       : STD_LOGIC := '0';
    signal phase_inc       : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- 200 kHz
    signal auto_en         : STD_LOGIC := '1';                            -- AUTOMATIC MODE ENABLED!
    signal manual_mod_mode : STD_LOGIC_VECTOR(1 downto 0) := "00";
    signal active_mod_mode : STD_LOGIC_VECTOR(1 downto 0);
    signal detected_is_fm  : STD_LOGIC;
    signal gain_shift      : UNSIGNED(2 downto 0) := to_unsigned(2, 3);

    -- Data Path Signals
    signal rf_data_in       : SIGNED(11 downto 0) := (others => '0');
    signal cos_nco, sin_nco : SIGNED(11 downto 0);
    signal nco_valid        : STD_LOGIC;
    signal i_mix, q_mix     : SIGNED(15 downto 0);
    signal mix_valid        : STD_LOGIC;
    signal i_fir, q_fir     : SIGNED(15 downto 0);
    signal fir_valid        : STD_LOGIC;
    signal i_decim, q_decim : SIGNED(15 downto 0);
    signal decim_valid      : STD_LOGIC;
    signal audio_out        : SIGNED(15 downto 0);
    signal audio_valid      : STD_LOGIC;

    constant CLK_PERIOD : time := 20 ns; -- 50 MHz

begin

    -- Instantiate DSP Pipeline + Automatic Classifier
    U1_NCO: nco_dds
        port map (clk, rst, sample_en, phase_inc, cos_nco, sin_nco, nco_valid);

    U2_MIX: iq_mixer
        port map (clk, rst, rf_data_in, cos_nco, sin_nco, nco_valid, i_mix, q_mix, mix_valid);

    U3_FIR: fir_channel_filter
        port map (clk, rst, active_mod_mode, i_mix, q_mix, mix_valid, i_fir, q_fir, fir_valid);

    U4_AMC: auto_mod_classifier
        port map (clk, rst, auto_en, manual_mod_mode, i_fir, q_fir, fir_valid, active_mod_mode, detected_is_fm);

    U5_DEC: decimator
        port map (clk, rst, active_mod_mode, i_fir, q_fir, fir_valid, i_decim, q_decim, decim_valid);

    U6_DEMOD: multimode_demodulator
        port map (clk, rst, active_mod_mode, gain_shift, i_decim, q_decim, decim_valid, audio_out, audio_valid);

    -- 50 MHz Clock
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Stimulus: 4.0 ms AM followed by 4.0 ms FM (with zero manual intervention!)
    stim_proc : process
        variable n         : integer := 0;
        variable envelope  : real;
        variable fm_phase  : real := 0.0;
        variable inst_freq : real;
        variable rf_val    : real;
    begin
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- PHASE 1: 4000 samples (4.0 ms) of AM signal (2 kHz modulation)
        for s in 0 to 3999 loop
            envelope := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            rf_val   := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;
            n := n + 1;
        end loop;

        -- PHASE 2: 4000 samples (4.0 ms) of FM signal (+/- 15 kHz deviation at 3 kHz)
        for s in 0 to 3999 loop
            inst_freq := 0.2 + 0.015 * cos(2.0 * MATH_PI * 0.003 * real(n));
            fm_phase  := fm_phase + (2.0 * MATH_PI * inst_freq);
            rf_val    := 1500.0 * cos(fm_phase);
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
