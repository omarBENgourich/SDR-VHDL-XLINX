library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- Test signal for the board: replaces the antenna and the ADC.
-- AM : 200 kHz carrier, 2 kHz message, envelope = 1000 + 600*cos
-- FM : 200 kHz carrier, 3 kHz message, deviation +/- 15 kHz
-- Same signals as in tb_sdr_receiver_top. It reuses the NCO of the receiver.
entity signal_generator is
    Port (
        clk       : in  STD_LOGIC;                     -- 50 MHz
        rst       : in  STD_LOGIC;                     -- active high, synchronous
        fm_select : in  STD_LOGIC;                     -- '0' = AM, '1' = FM
        rf_out    : out SIGNED(11 downto 0);           -- simulated radio signal
        rf_valid  : out STD_LOGIC                      -- one pulse per sample (1 MSPS)
    );
end signal_generator;

architecture Behavioral of signal_generator is

    component nco_dds
        Port (
            clk       : in  STD_LOGIC;
            rst       : in  STD_LOGIC;
            sample_en : in  STD_LOGIC;
            phase_inc : in  STD_LOGIC_VECTOR(31 downto 0);
            cos_out   : out SIGNED(11 downto 0);
            sin_out   : out SIGNED(11 downto 0);
            valid_out : out STD_LOGIC
        );
    end component;

    -- phase increment = frequency / 1 MHz * 2^32
    constant INC_CARRIER : SIGNED(31 downto 0) := to_signed(858993459, 32);  -- 200 kHz
    constant INC_2KHZ    : STD_LOGIC_VECTOR(31 downto 0) := std_logic_vector(to_unsigned(8589935, 32));
    constant INC_3KHZ    : STD_LOGIC_VECTOR(31 downto 0) := std_logic_vector(to_unsigned(12884902, 32));
    -- 15 kHz / 1 MHz * 2^32 / 2047 = 31473 (largest change of the carrier per message unit)
    constant DEV_GAIN    : SIGNED(16 downto 0) := to_signed(31473, 17);

    signal cnt         : integer range 0 to 49 := 0;
    signal strobe      : STD_LOGIC := '0';
    signal msg_inc     : STD_LOGIC_VECTOR(31 downto 0);
    signal carrier_inc : STD_LOGIC_VECTOR(31 downto 0) := std_logic_vector(INC_CARRIER);
    signal msg         : SIGNED(11 downto 0);
    signal carrier     : SIGNED(11 downto 0);
    signal msg_valid   : STD_LOGIC;
    signal car_valid   : STD_LOGIC;
    signal amplitude   : SIGNED(11 downto 0) := to_signed(1000, 12);
    signal unused_sin1 : SIGNED(11 downto 0);
    signal unused_sin2 : SIGNED(11 downto 0);

begin

    -- 50 MHz / 50 = 1 million samples per second
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                cnt    <= 0;
                strobe <= '0';
            elsif cnt = 49 then
                cnt    <= 0;
                strobe <= '1';
            else
                cnt    <= cnt + 1;
                strobe <= '0';
            end if;
        end if;
    end process;

    msg_inc <= INC_3KHZ when fm_select = '1' else INC_2KHZ;

    U_MESSAGE : nco_dds
        port map (clk => clk, rst => rst, sample_en => strobe, phase_inc => msg_inc,
                  cos_out => msg, sin_out => unused_sin1, valid_out => msg_valid);

    -- The message moves the amplitude (AM) or the frequency (FM)
    process(clk)
        variable am_product : SIGNED(22 downto 0);
        variable fm_product : SIGNED(28 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                amplitude   <= to_signed(1000, 12);
                carrier_inc <= std_logic_vector(INC_CARRIER);
            elsif msg_valid = '1' then
                if fm_select = '1' then
                    fm_product  := msg * DEV_GAIN;
                    amplitude   <= to_signed(1500, 12);
                    carrier_inc <= std_logic_vector(INC_CARRIER + resize(fm_product, 32));
                else
                    am_product  := msg * to_signed(600, 11);
                    amplitude   <= to_signed(1000, 12) + resize(shift_right(am_product, 11), 12);
                    carrier_inc <= std_logic_vector(INC_CARRIER);
                end if;
            end if;
        end if;
    end process;

    U_CARRIER : nco_dds
        port map (clk => clk, rst => rst, sample_en => strobe, phase_inc => carrier_inc,
                  cos_out => carrier, sin_out => unused_sin2, valid_out => car_valid);

    process(clk)
        variable rf_product : SIGNED(23 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                rf_out   <= (others => '0');
                rf_valid <= '0';
            else
                rf_valid <= car_valid;
                if car_valid = '1' then
                    rf_product := carrier * amplitude;
                    rf_out     <= resize(shift_right(rf_product, 11), 12);
                end if;
            end if;
        end if;
    end process;

end Behavioral;
