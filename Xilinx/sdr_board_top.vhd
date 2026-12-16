library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- Top module for the FPGA board. Only the signals that exist on the board
-- leave the chip; everything else is connected here.
--
--   sw(0)          test signal : 0 = AM, 1 = FM
--   sw(1)          mode choice : 0 = manual, 1 = automatic
--   sw(3 downto 2) manual mode : 00 = AM, 01 = FM, 10 = FSK, 11 = raw I
--   sw(5 downto 4) output gain : x1, x2, x4, x8
--
--   led(1 downto 0) active mode, same code as sw(3 downto 2)
--   led(2)          1 = the classifier has recognised FM
--   led(3)          blinks while audio samples are produced
--   led(7 downto 4) output level
entity sdr_board_top is
    Generic (
        -- true  : 100 MHz board clock (Nexys 3), divided by 2
        -- false : 50 MHz board clock, used directly
        CLOCK_IS_100MHZ : boolean := true
    );
    Port (
        clk_board : in  STD_LOGIC;
        btn_reset : in  STD_LOGIC;                     -- active high
        sw        : in  STD_LOGIC_VECTOR(5 downto 0);
        led       : out STD_LOGIC_VECTOR(7 downto 0);
        audio_pin : out STD_LOGIC                      -- 1-bit audio, needs an RC filter
    );
end sdr_board_top;

architecture Behavioral of sdr_board_top is

    component signal_generator
        Port (
            clk       : in  STD_LOGIC;
            rst       : in  STD_LOGIC;
            fm_select : in  STD_LOGIC;
            rf_out    : out SIGNED(11 downto 0);
            rf_valid  : out STD_LOGIC
        );
    end component;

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

    constant TUNE_200KHZ : STD_LOGIC_VECTOR(31 downto 0) := std_logic_vector(to_unsigned(858993459, 32));

    signal clk_div     : STD_LOGIC := '0';
    signal clk_50      : STD_LOGIC;
    -- Ask Xilinx to use a global clock buffer for the divided clock
    attribute buffer_type : string;
    attribute buffer_type of clk_50 : signal is "bufg";
    -- Keep this name so that nexys3.ucf can find the clock
    attribute keep : string;
    attribute keep of clk_50 : signal is "true";

    signal rst_meta    : STD_LOGIC := '1';
    signal rst_sync    : STD_LOGIC := '1';
    signal rst_cnt     : UNSIGNED(3 downto 0) := (others => '0');
    signal rst         : STD_LOGIC := '1';
    signal sw_meta     : STD_LOGIC_VECTOR(5 downto 0) := (others => '0');
    signal sw_sync     : STD_LOGIC_VECTOR(5 downto 0) := (others => '0');
    signal gain        : UNSIGNED(2 downto 0);

    signal rf          : SIGNED(11 downto 0);
    signal rf_valid    : STD_LOGIC;
    signal audio       : SIGNED(15 downto 0);
    signal audio_valid : STD_LOGIC;
    signal mode        : STD_LOGIC_VECTOR(1 downto 0);
    signal is_fm       : STD_LOGIC;

    signal dac_acc     : UNSIGNED(16 downto 0) := (others => '0');
    signal dac_level   : UNSIGNED(15 downto 0) := x"8000";
    signal blink_cnt   : UNSIGNED(14 downto 0) := (others => '0');
    signal peak        : UNSIGNED(15 downto 0) := (others => '0');
    signal window_cnt  : UNSIGNED(9 downto 0)  := (others => '0');
    signal level       : STD_LOGIC_VECTOR(3 downto 0) := (others => '0');

begin

    -- 1. Clock: the receiver runs at 50 MHz
    GEN_DIV : if CLOCK_IS_100MHZ generate
        process(clk_board)
        begin
            if rising_edge(clk_board) then
                clk_div <= not clk_div;
            end if;
        end process;
        clk_50 <= clk_div;
    end generate;

    GEN_DIRECT : if not CLOCK_IS_100MHZ generate
        clk_50 <= clk_board;
    end generate;

    -- 2. Reset and switches, synchronised to the 50 MHz clock
    process(clk_50)
    begin
        if rising_edge(clk_50) then
            rst_meta <= btn_reset;
            rst_sync <= rst_meta;
            sw_meta  <= sw;
            sw_sync  <= sw_meta;
            if rst_sync = '1' then
                rst_cnt <= (others => '0');
                rst     <= '1';
            elsif rst_cnt /= 15 then
                rst_cnt <= rst_cnt + 1;
                rst     <= '1';
            else
                rst     <= '0';
            end if;
        end if;
    end process;

    -- 3. Test signal, then the receiver
    U_SIGNAL : signal_generator
        port map (clk => clk_50, rst => rst, fm_select => sw_sync(0),
                  rf_out => rf, rf_valid => rf_valid);

    gain <= '0' & unsigned(sw_sync(5 downto 4));

    U_RECEIVER : sdr_receiver_top
        port map (
            clk             => clk_50,
            rst             => rst,
            rf_data_in      => rf,
            ext_sample_en   => rf_valid,
            use_ext_strobe  => '1',
            phase_inc       => TUNE_200KHZ,
            auto_en         => sw_sync(1),
            manual_mod_mode => sw_sync(3 downto 2),
            gain_shift      => gain,
            audio_out       => audio,
            audio_valid     => audio_valid,
            active_mod_mode => mode,
            detected_is_fm  => is_fm
        );

    -- 4. Audio on one pin: the density of '1' follows the audio value
    process(clk_50)
        variable magnitude : UNSIGNED(15 downto 0);
    begin
        if rising_edge(clk_50) then
            if rst = '1' then
                dac_acc    <= (others => '0');
                dac_level  <= x"8000";
                blink_cnt  <= (others => '0');
                peak       <= (others => '0');
                window_cnt <= (others => '0');
                level      <= (others => '0');
            else
                dac_acc <= ('0' & dac_acc(15 downto 0)) + ('0' & dac_level);

                if audio_valid = '1' then
                    -- signed audio -> positive number centred on 32768
                    dac_level <= unsigned(not audio(15) & std_logic_vector(audio(14 downto 0)));
                    blink_cnt <= blink_cnt + 1;

                    -- 5. Level: highest value over 1024 audio samples
                    if audio(15) = '1' then
                        magnitude := unsigned(not std_logic_vector(audio));
                    else
                        magnitude := unsigned(std_logic_vector(audio));
                    end if;
                    window_cnt <= window_cnt + 1;
                    if window_cnt = 1023 then
                        level <= (others => '0');
                        if peak >= 2000  then level(0) <= '1'; end if;
                        if peak >= 8000  then level(1) <= '1'; end if;
                        if peak >= 16000 then level(2) <= '1'; end if;
                        if peak >= 28000 then level(3) <= '1'; end if;
                        peak <= magnitude;
                    elsif magnitude > peak then
                        peak <= magnitude;
                    end if;
                end if;
            end if;
        end if;
    end process;

    audio_pin        <= dac_acc(16);
    led(1 downto 0)  <= mode;
    led(2)           <= is_fm;
    led(3)           <= blink_cnt(13);
    led(7 downto 4)  <= level;

end Behavioral;
