library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity auto_mod_classifier is
    Port (
        clk             : in  STD_LOGIC;                      -- 50 MHz system clock
        rst             : in  STD_LOGIC;                      -- Synchronous active-high reset
        auto_en         : in  STD_LOGIC;                      -- '1' = Automatic AMC mode, '0' = Manual override
        manual_mod_mode : in  STD_LOGIC_VECTOR(1 downto 0);   -- Manual mode input ("00"=AM, "01"=FM, "10"=FSK, "11"=Raw)
        i_in            : in  SIGNED(15 downto 0);            -- Filtered Baseband I (from FIR output, 1 MSPS)
        q_in            : in  SIGNED(15 downto 0);            -- Filtered Baseband Q (from FIR output, 1 MSPS)
        valid_in        : in  STD_LOGIC;                      -- Driven by FIR valid_out
        active_mod_mode : out STD_LOGIC_VECTOR(1 downto 0);   -- Drives FIR, Decimator, and Demodulator
        detected_is_fm  : out STD_LOGIC                       -- Status LED / telemetry flag ('0'=AM, '1'=FM)
    );
end auto_mod_classifier;

architecture Behavioral of auto_mod_classifier is

    -- Observation window = 512 samples (at 1 MSPS = 0.512 ms per window)
    constant WINDOW_SIZE : integer := 512;
    constant NOISE_FLOOR : UNSIGNED(16 downto 0) := to_unsigned(64, 17);

    -- Sample counter & envelope accumulators
    signal sample_cnt    : integer range 0 to WINDOW_SIZE := 0;
    signal env_sum       : UNSIGNED(25 downto 0) := (others => '0'); -- 17-bit max * 512 fits in 26 bits
    signal env_max       : UNSIGNED(16 downto 0) := (others => '0');

    -- Hysteresis stability counter (requires 4 consecutive matching windows before switching)
    signal confirm_cnt   : integer range 0 to 4 := 0;
    signal candidate_fm  : STD_LOGIC := '0';
    signal auto_mod_reg  : STD_LOGIC_VECTOR(1 downto 0) := "00"; -- Defaults to AM ("00")

begin

    -- Output Multiplexer: Select between Automatic Classifier and Manual Control
    active_mod_mode <= auto_mod_reg when auto_en = '1' else manual_mod_mode;
    detected_is_fm  <= '1' when auto_mod_reg = "01" else '0';

    process(clk)
        variable abs_i, abs_q   : UNSIGNED(16 downto 0);
        variable max_iq, min_iq : UNSIGNED(16 downto 0);
        variable inst_env       : UNSIGNED(16 downto 0);
        variable peak : unsigned(16 downto 0);
        variable env_avg        : UNSIGNED(16 downto 0);
        variable thresh_am      : UNSIGNED(17 downto 0);
        variable thresh_fm      : UNSIGNED(17 downto 0);
        variable window_is_fm   : STD_LOGIC;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                sample_cnt   <= 0;
                env_sum      <= (others => '0');
                env_max      <= (others => '0');
                confirm_cnt  <= 0;
                candidate_fm <= '0';
                auto_mod_reg <= "00";
            else
                if valid_in = '1' then
                    -- 1. Compute Instantaneous Amplitude Envelope: max(|I|,|Q|) + 0.5*min(|I|,|Q|)
                    abs_i := unsigned(abs(resize(i_in, 17)));
                    abs_q := unsigned(abs(resize(q_in, 17)));

                    if abs_i >= abs_q then
                        max_iq := abs_i;
                        min_iq := abs_q;
                    else
                        max_iq := abs_q;
                        min_iq := abs_i;
                    end if;

                    inst_env := max_iq + shift_right(min_iq, 1);

                    -- 2. Accumulate Sum and Track Peak across the 512-sample window
                    if sample_cnt < (WINDOW_SIZE - 1) then
                        env_sum <= env_sum + resize(inst_env, 26);
                        if inst_env > env_max then
                            env_max <= inst_env;
                        end if;
                        sample_cnt <= sample_cnt + 1;

                    else
                        -- 3. End of 512-sample window: Include final sample and classify!
                        env_avg := resize(shift_right(env_sum + resize(inst_env, 26), 9), 17); -- Divide by 512 (>> 9)

                        -- Ensure final sample is included in peak check
                        peak := env_max;
                        if inst_env > peak then
                            peak := inst_env;
                        end if;

                        -- Only classify if signal power is above the noise floor (squelch)
                        if env_avg > NOISE_FLOOR then
                            -- Hysteresis thresholds:
                            -- AM threshold = 1.25 * env_avg = env_avg + (env_avg >> 2)
                            -- FM threshold = 1.1875 * env_avg (experimental)
                            thresh_am := resize(env_avg, 18) + resize(shift_right(env_avg, 2), 18);
                            thresh_fm := resize(env_avg, 18) + resize(shift_right(env_avg, 3), 18)
                                         + resize(shift_right(env_avg, 4), 18);

                            if resize(peak, 18) > thresh_am then
                                window_is_fm := '0'; -- High envelope variation -> AM
                            elsif resize(peak, 18) < thresh_fm then
                                window_is_fm := '1'; -- Constant envelope -> FM
                            else
                                window_is_fm := candidate_fm; -- Inside deadband -> keep previous state
                            end if;

                            -- Require 4 consecutive consistent windows (~2 ms) to switch mode
                            if window_is_fm = candidate_fm then
                                if confirm_cnt < 3 then
                                    confirm_cnt <= confirm_cnt + 1;
                                else
                                    if candidate_fm = '1' then
                                        auto_mod_reg <= "01"; -- Lock onto FM
                                    else
                                        auto_mod_reg <= "00"; -- Lock onto AM
                                    end if;
                                end if;
                            else
                                candidate_fm <= window_is_fm;
                                confirm_cnt  <= 1;
                            end if;
                        else
                            confirm_cnt <= 0;
                        end if;

                        -- Reset accumulators for next 512-sample window
                        sample_cnt <= 0;
                        env_sum    <= (others => '0');
                        env_max    <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
