# Xilinx version

This folder holds everything Xilinx needs. Copy the whole folder to the school PC,
into a path without spaces or accents, for example `C:\sdr`.

The receiver files are copies of the ones in `rtl/`. Three files are new:

| File | Role |
|---|---|
| `sdr_board_top.vhd` | Top module for the board: clock, reset, switches, LEDs, audio pin |
| `signal_generator.vhd` | Makes the AM or FM test signal inside the chip, so no antenna is needed |
| `nexys3.ucf` | Connects each signal to a pin of the Nexys 3 |

## A. Simulate (ISim)

1. ISE: **File > New Project**. Family Spartan6, device XC6SLX16, package CSG324, speed -3, simulator ISim, language VHDL.
2. **Project > Add Source**: select every `.vhd` file and `nexys3.ucf`.
3. Choose the **Simulation** view, select `tb_sdr_receiver_top`, run **Simulate Behavioral Model**.
4. In the ISim console, type `restart`, then `run 12 ms`. All four stages must say PASS and no line may say FAIL.
5. For the board version, do the same with `tb_sdr_board_top` and `run 20 ms`. The last line must be `BOARD TEST PASSED`.

## B. Put it on the board

1. Choose the **Implementation** view. Right-click `sdr_board_top` > **Set as Top Module**.
2. Run **Generate Programming File**.
3. In the Design Summary, check that all timing constraints are met.
4. Load `sdr_board_top.bit` with iMPACT or Digilent Adept.

| Switches SW5 to SW0 | Signal and mode | LD2 LD1 LD0 |
|---|---|---|
| `100000` | AM signal, manual AM | `000` |
| `010101` | FM signal, manual FM | LD1 LD0 = `01` |
| `100010` | AM signal, automatic | `000` |
| `010011` | FM signal, automatic | `101` |

The centre button is the reset. LD3 blinks while audio is produced and LD7 to LD4 show the level.

The sound (2 kHz in AM, 3 kHz in FM) leaves on connector JA, pin 1. To see it on an
oscilloscope, put a 1 kOhm resistor in series and a 10 nF capacitor to ground. Do not connect
a speaker directly to the pin.

## C. Another board

Change the pins in the `.ucf` file and the device in the project. If the board clock is
50 MHz, set `CLOCK_IS_100MHZ` to `false` in `sdr_board_top.vhd` and the first period to 20 ns.

## What has been tested

Both test benches pass with GHDL 6.0 in VHDL-93 mode, and Yosys can map the design to Spartan-6.
ISE, ISim and a real board have not been tried yet.
