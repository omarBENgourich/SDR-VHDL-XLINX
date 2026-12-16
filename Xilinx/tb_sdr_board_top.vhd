library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

-- Tests the board version: only the clock, the button and the switches are driven.
-- Run it for 20 ms. The last line says PASSED or FAILED.
entity tb_sdr_board_top is
end tb_sdr_board_top;

architecture sim of tb_sdr_board_top is

    component sdr_board_top
        Port (
            clk_board : in  STD_LOGIC;
            btn_reset : in  STD_LOGIC;
            sw        : in  STD_LOGIC_VECTOR(5 downto 0);
            led       : out STD_LOGIC_VECTOR(7 downto 0);
            audio_pin : out STD_LOGIC
        );
    end component;

    signal clk_board : STD_LOGIC := '0';
    signal btn_reset : STD_LOGIC := '1';
    signal sw        : STD_LOGIC_VECTOR(5 downto 0) := (others => '0');
    signal led       : STD_LOGIC_VECTOR(7 downto 0);
    signal audio_pin : STD_LOGIC;
    signal finished  : boolean := false;

    -- audio_pin averaged over 1280 clocks (12.8 us): what an RC filter would give
    signal filtered  : integer := 640;
    signal crossings : integer := 0;
    signal measuring : boolean := false;

begin

    UUT : sdr_board_top
        port map (clk_board => clk_board, btn_reset => btn_reset, sw => sw,
                  led => led, audio_pin => audio_pin);

    process
    begin
        while not finished loop
            clk_board <= '0'; wait for 5 ns;   -- 100 MHz
            clk_board <= '1'; wait for 5 ns;
        end loop;
        wait;
    end process;

    -- Counts the rising passages of the sound through its middle value
    process(clk_board)
        variable n, ones : integer := 0;
        variable low     : boolean := true;
    begin
        if rising_edge(clk_board) then
            if audio_pin = '1' then ones := ones + 1; end if;
            n := n + 1;
            if n = 1280 then
                filtered <= ones;
                if not measuring then
                    crossings <= 0;
                elsif low and ones > 660 then
                    crossings <= crossings + 1;
                end if;
                if ones > 660 then low := false; elsif ones < 620 then low := true; end if;
                n := 0; ones := 0;
            end if;
        end if;
    end process;

    process
        variable errors : integer := 0;

        procedure check(ok : boolean; name : string) is
        begin
            if ok then
                report "PASS  " & name severity note;
            else
                errors := errors + 1;
                report "FAIL  " & name severity warning;
            end if;
        end procedure;

        procedure measure_tone(expected : integer; name : string) is
        begin
            measuring <= true;
            wait for 2 ms;
            report name & ": " & integer'image(crossings) & " periods in 2 ms" severity note;
            check(crossings >= expected - 1 and crossings <= expected + 1, name & " tone");
            measuring <= false;
            wait for 50 us;
        end procedure;
    begin
        wait for 200 ns;
        btn_reset <= '0';

        sw <= "100000";                      -- AM signal, manual AM, gain x4
        wait for 4 ms;
        check(led(1 downto 0) = "00", "manual AM: mode 00");
        measure_tone(4, "manual AM, 2 kHz");

        sw <= "010101";                      -- FM signal, manual FM, gain x2
        wait for 2 ms;
        check(led(1 downto 0) = "01", "manual FM: mode 01");
        measure_tone(6, "manual FM, 3 kHz");

        sw <= "100010";                      -- AM signal, automatic
        wait for 4 ms;
        check(led(2 downto 0) = "000", "automatic: AM recognised");

        sw <= "010011";                      -- FM signal, automatic
        wait for 4 ms;
        check(led(2 downto 0) = "101", "automatic: FM recognised");

        if errors = 0 then
            report "BOARD TEST PASSED" severity note;
        else
            report "BOARD TEST FAILED, errors: " & integer'image(errors) severity error;
        end if;
        finished <= true;
        wait;
    end process;

end sim;
