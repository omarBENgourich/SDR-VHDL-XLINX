# Bloc 3 : Démodulateurs Multi-Modes (AM, FM, Numérique), Suppresseur DC et Contrôle de Gain

## 1. Rôle du Bloc 3 dans la Chaîne de Réception SDR

Le **Bloc 3** intervient immédiatement après le décimateur du **Bloc 2**. À ce stade du traitement, le signal radio a déjà été :
1. Transposé autour de $0\text{ Hz}$ (bande de base) et décomposé en composantes en phase ($I$) et en quadrature ($Q$) par le **Bloc 1**.
2. Filtré des canaux adjacents et sous-échantillonné ($31,25\text{ kSPS}$ en mode AM ou $62,5\text{ kSPS}$ en mode FM) par le **Bloc 2**.

L'objectif du Bloc 3 est d'**extraire l'information utile** (parole, musique ou données binaires) portée par l'enveloppe complexe $z[m] = I[m] + jQ[m] = A[m]e^{j\phi[m]}$, puis de conditionner le signal audio de sortie :

1. **Étage 1 — Démodulation parallèle et Multiplexage (`mod_mode`) :**
   * **Voie AM (`"00"`) :** Extraction de l'amplitude instantanée $A[m]$.
   * **Voie FM (`"01"`) :** Extraction de la dérivée temporelle de la phase $\frac{d\phi}{dt}$ (fréquence instantanée).
   * **Voie Numérique FSK (`"10"`) :** Décision binaire sur le signe de la déviation de fréquence.
   * **Voie Brute (`"11"`) :** Contournement direct de la composante $I[m]$ (utile pour le BPSK ou l'observation sur PC).
2. **Étage 2 — Post-traitement audio :**
   * **Filtre bloqueur de composante continue (DC Blocker) :** Élimine l'offset continu dû à la porteuse AM ou à un léger écart d'accord du NCO en FM.
   * **Contrôle de gain programmable avec saturation :** Ajuste le volume numérique par décalage binaire (`gain_shift`) tout en empêchant tout débordement arithmétique (*overflow*).

```text
Depuis Décimateur (I, Q @ 31,25 kSPS ou 62,5 kSPS, 16 bits)
       │
       ├─────────────────────────┬─────────────────────────┐
       ▼                         ▼                         ▼
┌─────────────────┐       ┌─────────────────┐       ┌─────────────────┐
│ Démodulateur AM │       │ Démodulateur FM │       │ Démod. Numérique│
│ max(|I|,|Q|)    │       │ I[m-1]·Q[m]     │       │ Slicer FSK /    │
│ + 0.5·min(...)  │       │ - Q[m-1]·I[m]   │       │ Voie Brute I    │
└────────┬────────┘       └────────┬────────┘       └────────┬────────┘
         │                         │                         │
         └─────────────────────────┼─────────────────────────┘
                                   ▼
                        ┌─────────────────────┐
                        │ Multiplexeur (MUX)  │◄── mod_mode ("00".."11")
                        └──────────┬──────────┘
                                   ▼
                        ┌─────────────────────┐
                        │ Filtre Bloqueur DC  │ (Passe-haut IIR 1er ordre)
                        └──────────┬──────────┘
                                   ▼
                        ┌─────────────────────┐
                        │ Gain Programmable + │◄── gain_shift (0 à 7)
                        │ Saturation 16 bits  │
                        └──────────┬──────────┘
                                   ▼
                   Sortie Audio / Données (16 bits signés)
```

---

## 2. Fondements Mathématiques des Démodulateurs

En bande de base complexe, chaque échantillon décimé s'écrit sous forme cartésienne et polaire :
$$z[m] = I[m] + jQ[m] = A[m]\cos\big(\phi[m]\big) + jA[m]\sin\big(\phi[m]\big)$$

Où :
* $A[m] = \sqrt{I[m]^2 + Q[m]^2}$ est l'**enveloppe instantanée** (amplitude).
* $\phi[m] = \arctan2\big(Q[m], I[m]\big)$ est la **phase instantanée**.

---

### 2.1 Démodulation AM (Détection d'Enveloppe sans Multiplieur)

#### Principe Théorique
En modulation d'amplitude (AM), le signal modulant $s(t)$ fait varier uniquement l'amplitude de la porteuse :
$$A[m] = A_0 \big(1 + k_a s[m]\big) = \sqrt{I[m]^2 + Q[m]^2}$$

#### Approximation Matérielle (*Alpha-Max Plus Beta-Min*)
Calculer une racine carrée exacte sur un FPGA Spartan-6 consomme beaucoup de logique ou nécessite un algorithme itératif CORDIC sur plusieurs cycles. Nous utilisons l'approximation linéaire rapide **Alpha-Max Plus Beta-Min** ($\alpha = 1$, $\beta = \frac{1}{2}$) :

$$A[m] \approx \max\big(|I[m]|, |Q[m]|\big) + \frac{1}{2}\min\big(|I[m]|, |Q[m]|\big)$$

* **Coût matériel :** **0 multiplieur `DSP48A1`** (uniquement deux valeurs absolues, un comparateur, un décalage à droite d'un bit `>> 1` et un additionneur).
* **Précision :** L'erreur maximale par rapport à la racine carrée exacte est inférieure à $11,8\%$ (et l'erreur moyenne est d'environ $4\%$), ce qui est totalement imperceptible à l'écoute audio.
* **Précaution en virgule fixe :** En complément à deux sur 16 bits, `abs(-32768)` provoque un débordement car le maximum positif est `+32767`. Les valeurs $I$ et $Q$ sont donc étendues à **17 bits signés** avant le calcul de `abs()`.

---

### 2.2 Démodulation FM (Discriminateur Quadrature en Produit Vectoriel)

#### Principe Théorique
En modulation de fréquence (FM), l'information audio $s(t)$ est proportionnelle à la **fréquence instantanée** en bande de base, c'est-à-dire la dérivée temporelle de la phase :

$$f_{\text{inst}}[m] = \frac{1}{2\pi}\frac{d\phi}{dt} \approx \frac{F_{s,\text{déc}}}{2\pi} \Delta\phi[m], \qquad \text{avec } \Delta\phi[m] = \phi[m] - \phi[m-1]$$

Calculer $\phi[m] = \arctan2(Q[m], I[m])$ puis différencier exige une division complexe et une gestion des sauts de phase de $-\pi$ à $+\pi$ (*phase wrapping*).

#### Démonstration du Discriminateur Polaire (Produit Conjugué)
Pour éviter toute fonction trigonométrique inverse, considérons le produit complexe entre l'échantillon courant $z[m]$ et le conjugué de l'échantillon précédent $z^*[m-1]$ :

$$z[m] \cdot z^*[m-1] = \big(I[m] + jQ[m]\big)\big(I[m-1] - jQ[m-1]\big)$$

En développant la partie réelle et la partie imaginaire :
$$z[m] \cdot z^*[m-1] = \underbrace{\big(I[m]I[m-1] + Q[m]Q[m-1]\big)}_{\text{Partie Réelle}} + j\underbrace{\big(I[m-1]Q[m] - Q[m-1]I[m]\big)}_{\text{Partie Imaginaire}}$$

En notation polaire ($z[m] = A e^{j\phi[m]}$ et $z^*[m-1] = A e^{-j\phi[m-1]}$) :
$$z[m] \cdot z^*[m-1] = A^2 e^{j(\phi[m] - \phi[m-1])} = A^2 \cos(\Delta\phi[m]) + j A^2 \sin(\Delta\phi[m])$$

Par identification des parties imaginaires :
$$I[m-1]\cdot Q[m] - Q[m-1]\cdot I[m] = A^2 \sin(\Delta\phi[m])$$

Lorsque la fréquence d'échantillonnage après décimation ($62,5\text{ kSPS}$) est nettement supérieure à l'excursion de fréquence ($\Delta f \le 15\text{ kHz}$), l'angle $\Delta\phi[m]$ est faible, ce qui autorise l'approximation linéaire $\sin(\Delta\phi[m]) \approx \Delta\phi[m]$ :

$$y_{\text{FM}}[m] = I[m-1]\cdot Q[m] - Q[m-1]\cdot I[m] \approx A^2 \cdot \Delta\phi[m] \propto s[m]$$

* **Avantage matériel :** Cette équation s'implémente avec **seulement 2 multiplieurs `DSP48A1`** et **1 soustracteur**, sans aucune division ni gestion de discontinuité de phase $\pm\pi$.
* **Mise à l'échelle :** Les deux produits $16\text{ bits} \times 16\text{ bits}$ produisent une différence signée sur $33\text{ bits}$. L'extraction de la tranche `(28 downto 13)` normalise l'amplitude audio sur $16\text{ bits}$.

---

### 2.3 Démodulation Numérique (FSK et BPSK)

1. **FSK (*Frequency-Shift Keying* — Mode `"10"`) :**
   Un signal FSK binaire bascule entre deux fréquences : $+f_{\text{dev}}$ (symbole `1` / *Mark*) et $-f_{\text{dev}}$ (symbole `0` / *Space*). Le signe de $y_{\text{FM}}[m]$ indique directement si la fréquence instantanée est supérieure ou inférieure à la porteuse centrale :
   $$y_{\text{FSK}}[m] = \begin{cases} +16384 & \text{si } y_{\text{FM}}[m] \ge 0 \quad (\text{bit } 1) \\ -16384 & \text{si } y_{\text{FM}}[m] < 0 \quad (\text{bit } 0) \end{cases}$$

2. **Voie Brute / BPSK (Mode `"11"`) :**
   En modulation de phase binaire (BPSK), l'information réside dans le signe de la composante en phase $I[m]$ ($0^\circ \rightarrow +A$, $180^\circ \rightarrow -A$). Le mode `"11"` transmet directement $I[m]$ en sortie.

---

## 3. Post-Traitement Audio : Bloqueur DC et Contrôle de Gain

### 3.1 Filtre Bloqueur de Composante Continue (Passe-Haut IIR du 1er Ordre)
* **Problème :** En AM, la porteuse non modulée génère une valeur moyenne positive constante ($A_0$) qui décale le signal audio. En FM, un léger décalage de fréquence entre l'émetteur et le NCO produit également une tension continue parasite.
* **Équation aux différences :** Nous appliquons un filtre passe-haut récursif (IIR) du premier ordre doté d'un zéro en $z = 1$ ($0\text{ Hz}$) et d'un pôle très proche du cercle unité en $z = \alpha = 1 - 2^{-6} = \frac{63}{64} = 0,984375$ :

$$y[m] = x[m] - x[m-1] + \left(1 - \frac{1}{64}\right) y[m-1]$$

* **Implémentation sans multiplieur :** La multiplication par $\frac{63}{64}$ s'écrit simplement `y_prev - (y_prev >> 6)`. Pour éviter toute erreur d'arrondi cumulée dans la boucle de rétroaction, l'état interne `dc_y_prev` est conservé sur **24 bits au format virgule fixe $Q16.8$** ($8$ bits fractionnaires supplémentaires).

### 3.2 Gain Programmable avec Saturation (*Clipping*)
Pour ajuster le volume sonore depuis le PC sans risque de repliement numérique (qui transformerait un pic sonore positif en un claquement négatif violent), le signal est décalé à gauche de `gain_shift` bits ($0$ à $7$, soit un gain de $\times 1$ à $\times 128$) sur $24\text{ bits}$, puis **écrêté** dans l'intervalle signé $[-32768, +32767]$ :

$$y_{\text{final}}[m] = \text{clamp}_{16}\Big(y_{\text{DC}}[m] \cdot 2^{\text{gain\_shift}}\Big)$$

---

## 4. Code VHDL Complet et Commenté du Bloc 3

### 4.1 `multimode_demodulator.vhd` — Démodulateur Multi-Modes + Bloqueur DC + Gain

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity multimode_demodulator is
    Port (
        clk        : in  STD_LOGIC;                      -- Horloge système 50 MHz
        rst        : in  STD_LOGIC;                      -- Reset synchrone actif à '1'
        mod_mode   : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00"=AM, "01"=FM, "10"=FSK Numérique, "11"=I Brut
        gain_shift : in  UNSIGNED(2 downto 0);           -- Gain numérique / volume (0 à 7 décalages à gauche)
        i_in       : in  SIGNED(15 downto 0);            -- Entrée I décimée depuis le Bloc 2
        q_in       : in  SIGNED(15 downto 0);            -- Entrée Q décimée depuis le Bloc 2
        valid_in   : in  STD_LOGIC;                      -- Piloté par valid_out du Décimateur
        audio_out  : out SIGNED(15 downto 0);            -- Sortie audio / données finale 16 bits signée
        valid_out  : out STD_LOGIC                       -- Impulsion '1' quand audio_out est prêt
    );
end multimode_demodulator;

architecture Behavioral of multimode_demodulator is

    -- Mémorisation de l'échantillon précédent (I[m-1], Q[m-1]) pour la dérivation de phase FM
    signal i_prev : SIGNED(15 downto 0) := (others => '0');
    signal q_prev : SIGNED(15 downto 0) := (others => '0');

    -- Registres de pipeline de l'étage 1 (sortie brute démodulée avant suppression DC)
    signal demod_raw  : SIGNED(15 downto 0) := (others => '0');
    signal stage1_vld : STD_LOGIC := '0';

    -- Registres d'état du filtre bloqueur DC (IIR 1er ordre) :
    -- y[m] = x[m] - x[m-1] + (63/64)*y[m-1]
    signal dc_x_prev  : SIGNED(15 downto 0) := (others => '0');
    signal dc_y_prev  : SIGNED(23 downto 0) := (others => '0'); -- Format Q16.8 (8 bits fractionnaires)

begin

    -- =========================================================================
    -- ÉTAGE 1 : Démodulation parallèle AM, FM, Numérique + Multiplexeur de mode
    -- =========================================================================
    demod_proc : process(clk)
        -- Variables pour l'approximation d'enveloppe AM : max(|I|,|Q|) + 0,5 * min(|I|,|Q|)
        variable abs_i, abs_q     : SIGNED(16 downto 0);
        variable max_iq, min_iq   : SIGNED(16 downto 0);
        variable am_mag           : SIGNED(16 downto 0);

        -- Variables pour le discriminateur FM en produit vectoriel : I[m-1]*Q[m] - Q[m-1]*I[m]
        variable prod_iq, prod_qi : SIGNED(31 downto 0);
        variable fm_diff          : SIGNED(32 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                i_prev     <= (others => '0');
                q_prev     <= (others => '0');
                demod_raw  <= (others => '0');
                stage1_vld <= '0';
            else
                stage1_vld <= '0'; -- Impulsion par défaut à '0'

                if valid_in = '1' then
                    -- ---------------------------------------------------------
                    -- 1) DÉTECTEUR D'ENVELOPPE AM (Zéro multiplieur)
                    -- ---------------------------------------------------------
                    -- Extension à 17 bits signés pour éviter tout débordement sur abs(-32768)
                    abs_i := abs(resize(i_in, 17));
                    abs_q := abs(resize(q_in, 17));

                    if abs_i >= abs_q then
                        max_iq := abs_i;
                        min_iq := abs_q;
                    else
                        max_iq := abs_q;
                        min_iq := abs_i;
                    end if;

                    -- Approximation : sqrt(I^2 + Q^2) ~= max + min / 2
                    am_mag := max_iq + shift_right(min_iq, 1);

                    -- ---------------------------------------------------------
                    -- 2) DISCRIMINATEUR FM EN QUADRATURE (2 multiplieurs DSP48A1)
                    -- ---------------------------------------------------------
                    -- Mesure la variation instantanée de phase : d(phi)/dt
                    prod_iq := i_prev * q_in;
                    prod_qi := q_prev * i_in;
                    fm_diff := resize(prod_iq, 33) - resize(prod_qi, 33);

                    -- ---------------------------------------------------------
                    -- 3) MULTIPLEXEUR DE SÉLECTION DE MODULATION (MUX)
                    -- ---------------------------------------------------------
                    case mod_mode is
                        when "00" =>
                            -- Mode AM : Saturation de l'enveloppe dans la plage positive (0..32767)
                            if am_mag > 32767 then
                                demod_raw <= to_signed(32767, 16);
                            else
                                demod_raw <= am_mag(15 downto 0);
                            end if;

                        when "01" =>
                            -- Mode FM : Mise à l'échelle de la différence 33 bits vers 16 bits audio
                            -- L'extraction des bits (28 downto 13) fournit un niveau audio optimal
                            demod_raw <= fm_diff(28 downto 13);

                        when "10" =>
                            -- Mode Numérique FSK : Décision binaire +16384 (Mark >= 0) ou -16384 (Space < 0)
                            if fm_diff >= 0 then
                                demod_raw <= to_signed(16384, 16);
                            else
                                demod_raw <= to_signed(-16384, 16);
                            end if;

                        when others =>
                            -- Mode "11" : Voie directe I en bande de base (BPSK ou observation PC)
                            demod_raw <= i_in;
                    end case;

                    -- Mémorisation des échantillons courants comme I[m-1], Q[m-1] pour le cycle suivant
                    i_prev     <= i_in;
                    q_prev     <= q_in;
                    stage1_vld <= '1';
                end if;
            end if;
        end if;
    end process;

    -- =========================================================================
    -- ÉTAGE 2 : Filtre Bloqueur DC (Passe-haut) + Gain Programmable & Saturation
    -- =========================================================================
    post_proc : process(clk)
        variable diff_x     : SIGNED(23 downto 0);
        variable y_new      : SIGNED(23 downto 0);
        variable y_int      : SIGNED(15 downto 0);
        variable gained_val : SIGNED(23 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dc_x_prev <= (others => '0');
                dc_y_prev <= (others => '0');
                audio_out <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Impulsion par défaut à '0'

                if stage1_vld = '1' then
                    -- Le bloqueur DC est actif uniquement pour les modes analogiques AM ("00") et FM ("01")
                    if mod_mode = "00" or mod_mode = "01" then
                        -- Filtre passe-haut IIR : y[m] = (x[m] - x[m-1]) + y[m-1] - (y[m-1] / 64)
                        -- Décalage à gauche de 8 bits pour aligner x sur le format interne Q16.8
                        diff_x := shift_left(resize(demod_raw, 24) - resize(dc_x_prev, 24), 8);
                        y_new  := diff_x + dc_y_prev - shift_right(dc_y_prev, 6);

                        dc_x_prev <= demod_raw;
                        dc_y_prev <= y_new;
                        y_int     := y_new(23 downto 8); -- Extraction de la partie entière 16 bits
                    else
                        -- Contournement en modes numériques ("10" et "11")
                        y_int := demod_raw;
                    end if;

                    -- Application du gain numérique programmable (décalage de 0 à 7 bits à gauche)
                    gained_val := shift_left(resize(y_int, 24), to_integer(gain_shift));

                    -- Saturation matérielle sur 16 bits signés [-32768, +32767]
                    if gained_val > 32767 then
                        audio_out <= to_signed(32767, 16);  -- Écrêtage positif
                    elsif gained_val < -32768 then
                        audio_out <= to_signed(-32768, 16); -- Écrêtage négatif
                    else
                        audio_out <= gained_val(15 downto 0);
                    end if;

                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 4.2 `tb_full_sdr_chain.vhd` — Banc de Test Complet de la Chaîne SDR (Blocs 1 + 2 + 3)

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_full_sdr_chain is
end tb_full_sdr_chain;

architecture Behavioral of tb_full_sdr_chain is

    -- Composants du Bloc 1 : NCO + Mélangeur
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

    -- Composants du Bloc 2 : Filtre FIR Bi-Mode + Décimateur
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

    -- Composant du Bloc 3 : Démodulateur Multi-Modes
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

    -- Signaux d'horloge et de contrôle
    signal clk        : STD_LOGIC := '0';
    signal rst        : STD_LOGIC := '1';
    signal sample_en  : STD_LOGIC := '0';
    signal phase_inc  : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- Accordé sur 200 kHz à 1 MSPS
    signal mod_mode   : STD_LOGIC_VECTOR(1 downto 0) := "00";        -- Démarrage en mode AM
    signal gain_shift : UNSIGNED(2 downto 0) := to_unsigned(2, 3);     -- Gain numérique x4

    -- Bus de liaison entre les étages DSP
    signal rf_data_in            : SIGNED(11 downto 0) := (others => '0');
    signal cos_nco, sin_nco      : SIGNED(11 downto 0);
    signal nco_valid             : STD_LOGIC;
    signal i_mix, q_mix          : SIGNED(15 downto 0);
    signal mix_valid             : STD_LOGIC;
    signal i_fir, q_fir          : SIGNED(15 downto 0);
    signal fir_valid             : STD_LOGIC;
    signal i_decim, q_decim      : SIGNED(15 downto 0);
    signal decim_valid           : STD_LOGIC;
    signal audio_out             : SIGNED(15 downto 0);
    signal audio_valid           : STD_LOGIC;

    constant CLK_PERIOD : time := 20 ns; -- Horloge 50 MHz

begin

    -- Instanciation de la chaîne SDR complète
    U1_NCO: nco_dds
        port map (clk, rst, sample_en, phase_inc, cos_nco, sin_nco, nco_valid);

    U2_MIX: iq_mixer
        port map (clk, rst, rf_data_in, cos_nco, sin_nco, nco_valid, i_mix, q_mix, mix_valid);

    U3_FIR: fir_channel_filter
        port map (clk, rst, mod_mode, i_mix, q_mix, mix_valid, i_fir, q_fir, fir_valid);

    U4_DEC: decimator
        port map (clk, rst, mod_mode, i_fir, q_fir, fir_valid, i_decim, q_decim, decim_valid);

    U5_DEMOD: multimode_demodulator
        port map (clk, rst, mod_mode, gain_shift, i_decim, q_decim, decim_valid, audio_out, audio_valid);

    -- Génération de l'horloge 50 MHz
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Stimulus de test : 1,5 ms d'émission AM suivie de 1,5 ms d'émission FM
    stim_proc : process
        variable n          : integer := 0;
        variable envelope   : real;
        variable fm_phase   : real := 0.0;
        variable inst_freq  : real;
        variable rf_val     : real;
    begin
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- =====================================================================
        -- PHASE 1 : Émission AM (1500 échantillons = 1,5 ms)
        -- Porteuse à 200 kHz modulée en amplitude par un signal audio de 2 kHz
        -- =====================================================================
        mod_mode   <= "00"; -- Sélection manuelle du mode AM
        gain_shift <= to_unsigned(2, 3);

        for s in 0 to 1499 loop
            envelope := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            rf_val   := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;
            n := n + 1;
        end loop;

        -- =====================================================================
        -- PHASE 2 : Émission FM (1500 échantillons = 1,5 ms)
        -- Porteuse à 200 kHz avec excursion de +/- 15 kHz à un rythme audio de 3 kHz
        -- =====================================================================
        mod_mode   <= "01"; -- Sélection manuelle du mode FM (filtre large + décimation R=16)
        gain_shift <= to_unsigned(1, 3);

        for s in 0 to 1499 loop
            -- Fréquence normalisée instantanée = 0,2 (200 kHz) + 0,015 (15 kHz) * cos(3 kHz)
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
```