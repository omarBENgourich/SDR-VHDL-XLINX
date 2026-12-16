library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity sdr_receiver_top is
    Port (
        -- System Clock & Reset
        clk             : in  STD_LOGIC;                      -- 50 MHz FPGA clock
        rst             : in  STD_LOGIC;                      -- Synchronous active-high reset

        -- RF / IF Sample Input (12-bit signed from ADC or testbench)
        rf_data_in      : in  SIGNED(11 downto 0);
        ext_sample_en   : in  STD_LOGIC;                      -- Optional external ADC strobe
        use_ext_strobe  : in  STD_LOGIC;                      -- '0' = internal 1 MSPS generator, '1' = external strobe

        -- Control Inputs (Manual or PC UART Registers)
        phase_inc       : in  STD_LOGIC_VECTOR(31 downto 0);  -- 32-bit NCO tuning word
        auto_en         : in  STD_LOGIC;                      -- '1' = Automatic AMC mode, '0' = Manual override
        manual_mod_mode : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00"=AM, "01"=FM, "10"=FSK, "11"=Raw I
        gain_shift      : in  UNSIGNED(2 downto 0);           -- Output digital gain (0..7 left-shifts)

        -- Outputs & Status Flags
        audio_out       : out SIGNED(15 downto 0);            -- Final 16-bit demodulated output
        audio_valid     : out STD_LOGIC;                      -- Pulses '1' when audio_out updates
        active_mod_mode : out STD_LOGIC_VECTOR(1 downto 0);   -- Current active mode ("00", "01", "10", "11")
        detected_is_fm  : out STD_LOGIC                       -- AMC status indicator ('0'=AM, '1'=FM)
    );
end sdr_receiver_top;

architecture Structural of sdr_receiver_top is

    -- =========================================================================
    -- 1. Component Declarations (from your 4 RTL subfolders)
    -- =========================================================================

    -- rtl/mixer_localoscilator/nco_dds.vhd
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

    -- rtl/mixer_localoscilator/iq_mixer.vhd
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

    -- rtl/fir_decimator/fir_channel_filter.vhd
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

    -- rtl/fir_decimator/decimator.vhd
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

    -- rtl/demodulator/multimode_demodulator.vhd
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

    -- rtl/Amc/auto_mod_classifier.vhd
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

    -- =========================================================================
    -- 2. Internal Interconnect Wires
    -- =========================================================================
    signal clk_div_cnt      : integer range 0 to 49 := 0;
    signal int_sample_en    : STD_LOGIC := '0';
    signal sample_strobe    : STD_LOGIC;

    -- NCO -> Mixer
    signal cos_nco, sin_nco : SIGNED(11 downto 0);
    signal rf_hold : signed(11 downto 0);
    signal nco_valid        : STD_LOGIC;

    -- Mixer -> FIR Filter
    signal i_mix, q_mix     : SIGNED(15 downto 0);
    signal mix_valid        : STD_LOGIC;

    -- FIR Filter -> AMC & Decimator
    signal i_fir, q_fir     : SIGNED(15 downto 0);
    signal fir_valid        : STD_LOGIC;

    -- Decimator -> Multi-Mode Demodulator
    signal i_decim, q_decim : SIGNED(15 downto 0);
    signal decim_valid      : STD_LOGIC;

    -- AMC Mode Controller -> FIR, Decimator, Demodulator
    signal mode_ctrl        : STD_LOGIC_VECTOR(1 downto 0);

begin

    -- =========================================================================
    -- 3. Sample Rate Strobe Generator (50 MHz / 50 = 1 MSPS)
    -- =========================================================================
    sample_rate_gen : process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                clk_div_cnt   <= 0;
                int_sample_en <= '0';
            else
                if clk_div_cnt = 49 then
                    clk_div_cnt   <= 0;
                    int_sample_en <= '1';
                else
                    clk_div_cnt   <= clk_div_cnt + 1;
                    int_sample_en <= '0';
                end if;
            end if;
        end if;
    end process;

    sample_strobe   <= ext_sample_en when use_ext_strobe = '1' else int_sample_en;
    active_mod_mode <= mode_ctrl;

    -- =========================================================================
    -- 4. Full DSP & Control Chain Wiring
    -- =========================================================================

    -- Stage 1A: Local Oscillator (NCO / DDS)
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rf_hold <= (others => '0');
            elsif sample_strobe = '1' then
                rf_hold <= rf_data_in;
            end if;
        end if;
    end process;

    U1_NCO : nco_dds
        port map (
            clk       => clk,
            rst       => rst,
            sample_en => sample_strobe,
            phase_inc => phase_inc,
            cos_out   => cos_nco,
            sin_out   => sin_nco,
            valid_out => nco_valid
        );

    -- Stage 1B: Quadrature I/Q Mixer
    U2_MIXER : iq_mixer
        port map (
            clk       => clk,
            rst       => rst,
            data_in   => rf_hold,
            cos_in    => cos_nco,
            sin_in    => sin_nco,
            valid_in  => nco_valid,
            i_out     => i_mix,
            q_out     => q_mix,
            valid_out => mix_valid
        );

    -- Stage 2A: Dual-Mode 31-Tap Symmetric Channel FIR Filter
    U3_FIR : fir_channel_filter
        port map (
            clk       => clk,
            rst       => rst,
            mod_mode  => mode_ctrl,
            i_in      => i_mix,
            q_in      => q_mix,
            valid_in  => mix_valid,
            i_out     => i_fir,
            q_out     => q_fir,
            valid_out => fir_valid
        );

    -- Stage 4: Automatic Modulation Classifier (AMC) & Mode Selector
    U4_AMC : auto_mod_classifier
        port map (
            clk             => clk,
            rst             => rst,
            auto_en         => auto_en,
            manual_mod_mode => manual_mod_mode,
            i_in            => i_fir,
            q_in            => q_fir,
            valid_in        => fir_valid,
            active_mod_mode => mode_ctrl,
            detected_is_fm  => detected_is_fm
        );

    -- Stage 2B: Programmable Decimator (R=32 for AM, R=16 for FM)
    U5_DECIMATOR : decimator
        port map (
            clk       => clk,
            rst       => rst,
            mod_mode  => mode_ctrl,
            i_in      => i_fir,
            q_in      => q_fir,
            valid_in  => fir_valid,
            i_out     => i_decim,
            q_out     => q_decim,
            valid_out => decim_valid
        );

    -- Stage 3: Multi-Mode Demodulator + DC Blocker + Gain Control
    U6_DEMODULATOR : multimode_demodulator
        port map (
            clk        => clk,
            rst        => rst,
            mod_mode   => mode_ctrl,
            gain_shift => gain_shift,
            i_in       => i_decim,
            q_in       => q_decim,
            valid_in   => decim_valid,
            audio_out  => audio_out,
            valid_out  => audio_valid
        );

end Structural;
