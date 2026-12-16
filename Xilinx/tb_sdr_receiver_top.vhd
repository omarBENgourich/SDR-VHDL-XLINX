library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_sdr_receiver_top is
end tb_sdr_receiver_top;

architecture Behavioral of tb_sdr_receiver_top is

    -- Top-Level Unit Under Test
    component sdr_receiver_top
        Port (
            clk             : in  STD_LOGIC;
            rst             : in  STD_LOGIC;
            rf_data_in      : in  SIGNED(11 downto 0);
            ext_sample_en   : in  STD_LOGIC;
            use_ext_strobe  : in  STD_LOGIC;
            phase_inc       : in  STD_LOGIC_VECTOR(31 downto 0);
            auto_en         : in  STD_LOGIC;
            manual_mod_mode : in  STD_LOGIC_VECTOR(1 downto 0);
            gain_shift      : in  UNSIGNED(2 downto 0);
            audio_out       : out SIGNED(15 downto 0);
            audio_valid     : out STD_LOGIC;
            active_mod_mode : out STD_LOGIC_VECTOR(1 downto 0);
            detected_is_fm  : out STD_LOGIC
        );
    end component;

    -- Signals
    signal clk             : STD_LOGIC := '0';
    signal rst             : STD_LOGIC := '1';
    signal rf_data_in      : SIGNED(11 downto 0) := (others => '0');
    signal ext_sample_en   : STD_LOGIC := '0';
    signal use_ext_strobe  : STD_LOGIC := '0'; -- Internal 1 MSPS strobe
    signal phase_inc       : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- 200 kHz at 1 MSPS
    signal auto_en         : STD_LOGIC := '0';
    signal manual_mod_mode : STD_LOGIC_VECTOR(1 downto 0) := "00";
    signal gain_shift      : UNSIGNED(2 downto 0) := to_unsigned(2, 3);

    signal audio_out       : SIGNED(15 downto 0);
    signal audio_valid     : STD_LOGIC;
    signal active_mod_mode : STD_LOGIC_VECTOR(1 downto 0);
    signal detected_is_fm  : STD_LOGIC;

    -- Self-checking monitor signals
    signal valid_pulse_cnt : integer := 0;
    signal max_audio_seen  : integer := 0;
    signal reset_monitor   : STD_LOGIC := '0';

    constant CLK_PERIOD : time := 20 ns; -- 50 MHz

begin

    -- Instantiate Top-Level SDR Receiver
    UUT : sdr_receiver_top
        port map (
            clk             => clk,
            rst             => rst,
            rf_data_in      => rf_data_in,
            ext_sample_en   => ext_sample_en,
            use_ext_strobe  => use_ext_strobe,
            phase_inc       => phase_inc,
            auto_en         => auto_en,
            manual_mod_mode => manual_mod_mode,
            gain_shift      => gain_shift,
            audio_out       => audio_out,
            audio_valid     => audio_valid,
            active_mod_mode => active_mod_mode,
            detected_is_fm  => detected_is_fm
        );

    -- 50 MHz Clock Generator
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Output Monitor Process: counts valid audio samples & tracks peak audio amplitude
    monitor_proc : process(clk)
        variable abs_aud : integer;
    begin
        if rising_edge(clk) then
            if reset_monitor = '1' then
                valid_pulse_cnt <= 0;
                max_audio_seen  <= 0;
            elsif audio_valid = '1' then
                valid_pulse_cnt <= valid_pulse_cnt + 1;
                abs_aud := abs(to_integer(audio_out));
                if abs_aud > max_audio_seen then
                    max_audio_seen <= abs_aud;
                end if;
            end if;
        end if;
    end process;

    -- Full-Chain Stimulus & Self-Checking Verification Process
    stim_proc : process
        variable n         : integer := 0;
        variable envelope  : real;
        variable fm_phase  : real := 0.0;
        variable inst_freq : real;
        variable rf_val    : real;
    begin
        report "=========================================================" severity note;
        report "STARTING FULL SDR RECEIVER CHAIN SIMULATION (ALL BLOCKS)" severity note;
        report "=========================================================" severity note;

        -- Hold reset for 100 ns
        rst <= '1';
        reset_monitor <= '1';
        wait for 100 ns;
        rst <= '0';
        reset_monitor <= '0';

        -- =====================================================================
        -- STAGE 1: MANUAL AM MODE (1.5 ms)
        -- =====================================================================
        auto_en         <= '0';
        manual_mod_mode <= "00";
        gain_shift      <= to_unsigned(2, 3);

        for s in 0 to 1499 loop
            envelope   := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            rf_val     := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);
            wait for CLK_PERIOD * 50;
            n := n + 1;
        end loop;

        assert (active_mod_mode = "00" and valid_pulse_cnt > 40 and max_audio_seen > 500)
            report "FAIL [Stage 1]: Manual AM mode failed to produce valid audio!" severity error;
        report "PASS [Stage 1 - Manual AM]: active_mod_mode=00, valid_samples=" &
               integer'image(valid_pulse_cnt) & ", peak_audio=" & integer'image(max_audio_seen) severity note;

        -- =====================================================================
        -- STAGE 2: MANUAL FM MODE (1.5 ms)
        -- =====================================================================
        reset_monitor <= '1'; wait for CLK_PERIOD; reset_monitor <= '0';
        auto_en         <= '0';
        manual_mod_mode <= "01";
        gain_shift      <= to_unsigned(1, 3);

        for s in 0 to 1499 loop
            inst_freq  := 0.2 + 0.015 * cos(2.0 * MATH_PI * 0.003 * real(n));
            fm_phase   := fm_phase + (2.0 * MATH_PI * inst_freq);
            rf_val     := 1500.0 * cos(fm_phase);
            rf_data_in <= to_signed(integer(round(rf_val)), 12);
            wait for CLK_PERIOD * 50;
            n := n + 1;
        end loop;

        assert (active_mod_mode = "01" and valid_pulse_cnt > 85 and max_audio_seen > 500)
            report "FAIL [Stage 2]: Manual FM mode failed to produce valid audio!" severity error;
        report "PASS [Stage 2 - Manual FM]: active_mod_mode=01, valid_samples=" &
               integer'image(valid_pulse_cnt) & ", peak_audio=" & integer'image(max_audio_seen) severity note;

        -- =====================================================================
        -- STAGE 3: AUTOMATIC AMC MODE ON AM SIGNAL (4.0 ms)
        -- =====================================================================
        reset_monitor <= '1'; wait for CLK_PERIOD; reset_monitor <= '0';
        auto_en         <= '1';
        manual_mod_mode <= "11"; -- Must be ignored when auto_en = '1'
        gain_shift      <= to_unsigned(2, 3);

        for s in 0 to 3999 loop
            envelope   := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            rf_val     := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);
            wait for CLK_PERIOD * 50;
            n := n + 1;
        end loop;

        assert (active_mod_mode = "00" and detected_is_fm = '0' and max_audio_seen > 500)
            report "FAIL [Stage 3]: AMC failed to detect AM automatically!" severity error;
        report "PASS [Stage 3 - Auto AM]: AMC locked to AM (active_mod_mode=00), peak_audio=" &
               integer'image(max_audio_seen) severity note;

        -- =====================================================================
        -- STAGE 4: AUTOMATIC AMC MODE ON FM SIGNAL (4.0 ms)
        -- =====================================================================
        reset_monitor <= '1'; wait for CLK_PERIOD; reset_monitor <= '0';
        auto_en    <= '1';
        gain_shift <= to_unsigned(1, 3);

        for s in 0 to 3999 loop
            inst_freq  := 0.2 + 0.015 * cos(2.0 * MATH_PI * 0.003 * real(n));
            fm_phase   := fm_phase + (2.0 * MATH_PI * inst_freq);
            rf_val     := 1500.0 * cos(fm_phase);
            rf_data_in <= to_signed(integer(round(rf_val)), 12);
            wait for CLK_PERIOD * 50;
            n := n + 1;
        end loop;

        assert (active_mod_mode = "01" and detected_is_fm = '1' and max_audio_seen > 500)
            report "FAIL [Stage 4]: AMC failed to switch to FM automatically!" severity error;
        report "PASS [Stage 4 - Auto FM]: AMC locked to FM (active_mod_mode=01), peak_audio=" &
               integer'image(max_audio_seen) severity note;

        report "=========================================================" severity note;
        report "ALL 4 STAGES PASSED! FULL SDR CHAIN IS RUNNING PROPERLY." severity note;
        report "=========================================================" severity note;

        wait;
    end process;

end Behavioral;
