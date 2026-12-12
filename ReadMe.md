That is a very disciplined engineering approach—building and verifying the manual architecture first, understanding how each block behaves across different modulations, and only adding automation once the core DSP chain is rock-solid.

Here is the complete breakdown of the manual SDR receiver pipeline, showing what stays the same and what changes inside every single block when you switch between AM, FM, and Digital (FSK/BPSK) modulations.

1. The Complete Manual SDR Block Diagram
```
[ADC / Test Gen] (12-bit, 1 MSPS)
       │
       ▼
┌──────────────────────┐      ┌────────────────────────┐
│  Digital Mixer       │◄─────┤  NCO / DDS (32-bit)    │◄── freq_word (from PC)
│  (I = x·cos, Q=-x·sin│      │  (Sine & Cosine LUT)   │
└──────┬───────┬───────┘      └────────────────────────┘
       │ I     │ Q  (16-bit, 1 MSPS)
       ▼       ▼
┌──────────────────────┐
│  Channel FIR Filter  │◄── coeff_sel (Narrow for AM, Wide for FM)
│  (32-tap Low-Pass)   │
└──────┬───────┬───────┘
       │ I     │ Q  (16-bit, 1 MSPS)
       ▼       ▼
┌──────────────────────┐
│  Programmable        │◄── decim_rate (R=32 for AM, R=16 for FM)
│  Decimator           │
└──────┬───────┬───────┘
       │ I     │ Q  (16-bit, 31.25 kSPS or 62.5 kSPS)
       ├───────┴───────────────┬───────────────────────┐
       ▼                       ▼                       ▼
┌──────────────┐       ┌──────────────┐       ┌──────────────┐
│  AM Demod    │       │  FM Demod    │       │ Digital/Raw  │
│ √(I² + Q²)   │       │ I·Q' - Q·I'  │       │ Sign / I&Q   │
└──────┬───────┘       └──────┬───────┘       └──────┬───────┘
       │                      │                      │
       └──────────────────────┼──────────────────────┘
                              ▼
                     ┌─────────────────┐
                     │ Modulation MUX  │◄── mod_mode (Manual PC switch)
                     └────────┬────────┘
                              ▼
                     ┌─────────────────┐
                     │ DC Blocker &    │◄── gain_shift (from PC)
                     │ Gain / Audio Out│
                     └─────────────────┘

```

2. Block-by-Block Breakdown Across Modulations

Let’s look at each block separately and examine what it does mathematically and how it behaves for each modulation type.

Block 1: NCO / DDS + Digital Mixer (Frequency Translation)

⚬ What it does: Generates a complex local oscillator (\cos(\omega_0 n) and -\sin(\omega_0 n)) and multiplies it with the incoming real RF/IF signal x[n]. This shifts your chosen radio station from its carrier frequency down to 0\text{ Hz} (DC / baseband) and splits it into I and Q.
⚬ How it changes between modulations:
  ⚬ AM: Tunes directly to the carrier frequency. Because AM has a strong carrier spike right at the center, I and Q rotate slowly if there is a tiny frequency offset, but the amplitude stays intact.
  ⚬ FM: Tunes directly to the center rest frequency of the FM channel. The instantaneous frequency swings above and below 0\text{ Hz} (positive and negative baseband frequencies), which is why both I and Q are mandatory—without Q, positive and negative frequency deviations would fold on top of each other and destroy the FM audio.
  ⚬ Digital (FSK / BPSK): Tunes to the center frequency between the two FSK tones (Mark/Space) or to the BPSK carrier.

Block 2: Channel FIR Filter (Bandwidth & Anti-Aliasing)

⚬ What it does: Acts as a low-pass filter on I and Q separately. It removes adjacent radio stations and stops high-frequency noise from aliasing back into your signal when you decimate.
⚬ How it changes between modulations:
  ⚬ AM (mod_mode = "00"): Needs a narrow cutoff (~5\text{ kHz} low-pass, giving 10\text{ kHz} total RF bandwidth).
  ⚬ FM (mod_mode = "01"): Needs a wider cutoff (~20\text{ kHz} to 75\text{ kHz} low-pass depending on narrowband vs. wideband FM) because frequency modulation spreads energy across sidebands (Carson's Rule).
  ⚬ Digital (mod_mode = "10"): Cutoff is matched to your symbol/baud rate (e.g., ~2\text{ kHz}–10\text{ kHz}).
  ⚬ VHDL Implementation Detail: You store two sets of 16-bit coefficients in your FPGA ROM (Bank 0 = Narrow AM, Bank 1 = Wide FM) and use mod_mode to select which bank the FIR reads from.

Block 3: Programmable Decimator (Sample Rate Reduction)

⚬ What it does: Keeps every R-th sample and discards the rest, lowering the data rate after the FIR filter has removed out-of-band frequencies.
⚬ How it changes between modulations:
  ⚬ AM: Since bandwidth is narrow (\le 5\text{ kHz}), you can decimate heavily (R = 32), dropping 1\text{ MSPS} \rightarrow 31.25\text{ kSPS}.
  ⚬ FM: Because FM bandwidth is wider, decimating too much would cause aliasing. You decimate less (R = 16 or R = 8), dropping 1\text{ MSPS} \rightarrow 62.5\text{ kSPS} or 125\text{ kSPS}.
  ⚬ VHDL Implementation Detail: Simply a counter counting from 0 to R - 1 that pulses decim_valid <= '1' when it hits zero.

Block 4: The Demodulators (Where the Modulations Diverge)

All three demodulators run in parallel on the decimated (I, Q) stream, and a Multiplexer selects the active output:

1. AM Demodulator (Envelope Detector):
  ⚬ Goal: Recover amplitude variations while ignoring phase/frequency.
  ⚬ VHDL Math: Computes magnitude M[n] = \sqrt{I[n]^2 + Q[n]^2} using the fast hardware approximation:
    
    $$M[n] \approx \max(\vert{}I\vert{}, \vert{}Q\vert{}) + \frac{1}{2}\min(\vert{}I\vert{}, \vert{}Q\vert{})$$
  ⚬ Resource Cost: Zero multipliers! Only absolute values, comparators, a bit-shift (>> 1), and an adder.
2. FM Demodulator (Quadrature Differentiator / Polar Discriminator):
  ⚬ Goal: Recover instantaneous frequency changes (\frac{d\phi}{dt}) while ignoring amplitude variations.
  ⚬ VHDL Math: Measures the angle change between sample n and sample n-1 using the cross-product:
    
    $$\Delta\phi[n] \approx I[n-1]\cdot Q[n] - Q[n-1]\cdot I[n]$$
  ⚬ Resource Cost: 2 DSP multipliers and 1 subtractor (plus optional normalization if signal amplitude varies heavily).
3. Digital Demodulator (FSK / BPSK):
  ⚬ Goal: Recover binary 1s and 0s.
  ⚬ VHDL Math:
    ⚬ For FSK (frequency shift): Uses the exact same output as the FM demodulator, followed by a simple sign check (if freq_out > 0 then bit <= '1' else bit <= '0').
    ⚬ For BPSK (phase shift): Checks the sign bit of I (bit <= not I(15)).

Block 5: Post-Processing (DC Blocker + Gain Control)

⚬ What it does:
  ⚬ DC Blocker: In AM, the unmodulated carrier creates a large constant DC offset on top of the audio. A simple 1st-order digital high-pass filter (y[n] = x[n] - x[n-1] + \alpha y[n-1]) removes the DC offset so your audio waveform centers cleanly around 0. (In FM, a tiny NCO frequency tuning error also creates a DC offset, which this same block removes!).
  ⚬ Gain Control: A barrel shifter (shift_left(audio, gain_shift)) with saturation clipping to adjust volume before sending to the PC or audio DAC.

Where Should We Start Working?

Following your plan to build the manual blocks one by one:

1. Step 1 — Input Source + NCO + Mixer: Build the test signal generator (capable of outputting a simulated AM or FM carrier) + the 32-bit NCO + Mixer, and simulate it in ISim/ModelSim to verify that I and Q shift cleanly to 0\text{ Hz}.
2. Step 2 — Dual-Mode FIR Filter + Decimator: Add the low-pass filter with selectable Narrow/Wide coefficients and decimation counter.
3. Step 3 — Manual AM / FM / Digital Demodulators + MUX + DC Blocker: Add the demodulation stage and test switching mod_mode manually in your testbench.
4. Step 4 — UART Control Interface: Connect the PC control registers.

Would you like to start with Step 1 (writing the VHDL for the NCO + Mixer and a Testbench that feeds simulated AM/FM signals into it)?