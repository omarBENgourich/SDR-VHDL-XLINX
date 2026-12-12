# Bloc 4 : Classificateur Automatique de Modulation (AMC) et Contrôleur de Mode

Ce document présente l'architecture matérielle, les fondements théoriques et mathématiques ainsi que l'implémentation VHDL complète du **Bloc 4** de la chaîne de réception SDR sur FPGA **Xilinx Spartan-6** (sous **ISE 14.7**).

---

## 1. Rôle du Bloc 4 dans la Chaîne SDR

Dans un récepteur radio défini par logiciel (SDR) intelligent, le système doit pouvoir basculer automatiquement entre les différents modes de démodulation (**AM** et **FM**) en analysant directement les caractéristiques physiques du signal reçu, tout en conservant une option de forçage manuel depuis l'interface PC (`auto_en = '0'`).

Le **Bloc 4** (`auto_mod_classifier.vhd`) se place juste en sortie du **Filtre de Canal FIR (Bloc 2)**, où il observe les composantes en bande de base propres $I[n]$ et $Q[n]$ à la fréquence d'échantillonnage constante de **$1\text{ MSPS}$**, et pilote dynamiquement les trois étages suivants :

```mermaid
flowchart TD
    FIR["Filtre de Canal FIR (Bloc 2)<br/>I[n], Q[n] @ 1 MSPS"] --> AMC["Bloc 4 : Classificateur Automatique (AMC)<br/>• Calcul d'enveloppe A[n] (0 bloc DSP)<br/>• Moyenne & Pic sur N = 512 échantillons<br/>• Hystérésis + Anti-rebond (4 fenêtres)"]
    MAN["Interface PC / Registres<br/>manual_mod_mode & auto_en"] --> AMC
    AMC -->|"active_mod_mode<br/>('00'=AM, '01'=FM)"| FIR_CTRL["Filtre FIR<br/>(Sélection bande étroite / large)"]
    AMC -->|"active_mod_mode<br/>('00'=AM, '01'=FM)"| DEC_CTRL["Décimateur<br/>(Facteur R = 32 ou R = 16)"]
    AMC -->|"active_mod_mode<br/>('00'=AM, '01'=FM)"| DEM_CTRL["Démodulateurs (Bloc 3)<br/>(Sélection voie AM / FM / FSK)"]
    AMC -->|"detected_is_fm"| LED["Télémesure PC / LED d'état"]
```

---

## 2. Fondements Théoriques et Mathématiques

### 2.1 Signature Physique : AM vs FM en Bande de Base $(I, Q)$

Une fois le canal centré à $0\text{ Hz}$ par le NCO et le mélangeur, l'enveloppe instantanée $A[n] = \sqrt{I[n]^2 + Q[n]^2}$ révèle immédiatement la nature de la modulation :

* **Modulation d'Amplitude (AM) :** L'information audio fait varier l'amplitude de la porteuse. L'enveloppe $A[n]$ fluctue fortement au rythme du signal modulant, ce qui produit un **rapport pic-à-moyenne élevé** ($A_{\max} \gg A_{\text{avg}}$).
* **Modulation de Fréquence (FM) :** L'information audio est portée uniquement par les variations de fréquence instantanée $\Delta\phi[n]$, tandis que l'amplitude reste théoriquement constante. L'enveloppe $A[n]$ est donc plate, ce qui donne un **rapport pic-à-moyenne proche de 1** ($A_{\max} \approx A_{\text{avg}}$).

---

### 2.2 Extraction des Caractéristiques sans Multiplicateur (Zéro Bloc DSP)

Afin de préserver les précieux blocs **DSP48A1** du Spartan-6 pour le filtrage FIR et la démodulation FM, le classificateur fonctionne uniquement avec des additions, des comparaisons et des décalages binaires (`shift_right`).

1. **Enveloppe Instantanée Rapide ($A[n]$) :**
   $$A[n] \approx \max(|I[n]|, |Q[n]|) + \frac{1}{2}\min(|I[n]|, |Q[n]|)$$
   *(Erreur maximale inférieure à $4\%$ par rapport à $\sqrt{I^2 + Q^2}$, sans aucune multiplication).*

2. **Observation sur une Fenêtre de $N = 512$ Échantillons :**
   À $F_s = 1\text{ MSPS}$, une fenêtre de $512$ échantillons correspond à une durée d'analyse de :
   $$T_{\text{fenêtre}} = \frac{512}{1\text{ MHz}} = 0,512\text{ ms}$$
   Sur chaque fenêtre, le circuit calcule :
   * **La valeur crête (Pic) :**
     $$A_{\max} = \max_{n=0\dots 511} A[n]$$
   * **La valeur moyenne :**
     $$A_{\text{avg}} = \frac{1}{512}\sum_{n=0}^{511} A[n] = \left(\sum_{n=0}^{511} A[n]\right) \gg 9$$
     Le choix d'une puissance de deux ($512 = 2^9$) permet de remplacer la division par un simple **décalage à droite de 9 bits**, gratuit en matériel.

---

### 2.3 Règle de Décision avec Hystérésis et Seuil de Bruit (Squelch)

Pour éviter que le récepteur ne bascule de manière erratique en présence de bruit ou sur un signal limite, la machine à états applique un **Squelch**, un **double seuil d'hystérésis** et une **confirmation sur 4 fenêtres** ($\approx 2,05\text{ ms}$) :

```mermaid
flowchart TD
    START["Fin de fenêtre (512 échantillons)<br/>Calcul de A_avg et A_max"] --> SQUELCH{"A_avg > NOISE_FLOOR (64) ?"}
    SQUELCH -- "Non (Bruit / Canal vide)" --> HOLD_MODE["Maintenir le mode actuel"]
    SQUELCH -- "Oui (Signal valide)" --> HYST{"Comparaison Hystérésis"}
    HYST -- "A_max > 1.25 × A_avg" --> CAND_AM["Candidat = AM ('0')"]
    HYST -- "A_max < 1.125 × A_avg" --> CAND_FM["Candidat = FM ('1')"]
    HYST -- "Zone morte<br/>(1.125 ≤ A_max/A_avg ≤ 1.25)" --> KEEP_CAND["Conserver candidat précédent"]
    CAND_AM --> CONFIRM{"4 fenêtres consécutives<br/>identiques ?"}
    CAND_FM --> CONFIRM
    KEEP_CAND --> CONFIRM
    CONFIRM -- "Non (confirm_cnt < 4)" --> INC_CNT["Incrémenter compteur<br/>Attendre fenêtre suivante"]
    CONFIRM -- "Oui (confirm_cnt == 4)" --> LOCK["Verrouiller active_mod_mode<br/>('00' pour AM / '01' pour FM)"]
```

1. **Détection de Présence de Signal (Squelch) :**
   Si $A_{\text{avg}} \le \text{NOISE\_FLOOR}$ (fixé à `64`), le canal est considéré comme vide et le classificateur conserve son dernier mode valide.

2. **Double Seuil d'Hystérésis :**
   * **Seuil AM ($\text{Thresh}_{\text{AM}} = 1,25 \times A_{\text{avg}}$) :**
     $$\text{Thresh}_{\text{AM}} = A_{\text{avg}} + (A_{\text{avg}} \gg 2)$$
     Si $A_{\max} > \text{Thresh}_{\text{AM}}$, la fenêtre est classée comme **AM (`'0'`)**.
   * **Seuil FM ($\text{Thresh}_{\text{FM}} = 1,125 \times A_{\text{avg}}$) :**
     $$\text{Thresh}_{\text{FM}} = A_{\text{avg}} + (A_{\text{avg}} \gg 3)$$
     Si $A_{\max} < \text{Thresh}_{\text{FM}}$, la fenêtre est classée comme **FM (`'1'`)**.
   * **Zone morte ($1,125 \cdot A_{\text{avg}} \le A_{\max} \le 1,25 \cdot A_{\text{avg}}$) :** Le classificateur maintient l'état candidat précédent pour éliminer tout effet de rebond (*chattering*).

3. **Confirmation Temporelle (Anti-rebond) :**
   Le changement effectif de `active_mod_mode` n'est validé qu'après **$4$ fenêtres consécutives identiques** ($4 \times 0,512\text{ ms} \approx 2,05\text{ ms}$).

---

## 3. Code VHDL Complet et Commenté

### 3.1 `auto_mod_classifier.vhd` — Classificateur Automatique AM/FM

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity auto_mod_classifier is
    Port (
        clk             : in  STD_LOGIC;                      -- Horloge système 50 MHz
        rst             : in  STD_LOGIC;                      -- Reset synchrone actif à l'état haut
        auto_en         : in  STD_LOGIC;                      -- '1' = Mode Automatique AMC, '0' = Forçage Manuel
        manual_mod_mode : in  STD_LOGIC_VECTOR(1 downto 0);   -- Mode manuel ("00"=AM, "01"=FM, "10"=FSK, "11"=Brut)
        i_in            : in  SIGNED(15 downto 0);            -- Composante I filtrée (sortie FIR à 1 MSPS)
        q_in            : in  SIGNED(15 downto 0);            -- Composante Q filtrée (sortie FIR à 1 MSPS)
        valid_in        : in  STD_LOGIC;                      -- Impulsion de validation venant du filtre FIR
        active_mod_mode : out STD_LOGIC_VECTOR(1 downto 0);   -- Mode actif envoyé au FIR, Décimateur et Démodulateur
        detected_is_fm  : out STD_LOGIC                       -- Indicateur d'état ('0'=AM détecté, '1'=FM détecté)
    );
end auto_mod_classifier;

architecture Behavioral of auto_mod_classifier is

    -- Fenêtre d'analyse = 512 échantillons (soit 0,512 ms à 1 MSPS)
    constant WINDOW_SIZE : integer := 512;
    constant NOISE_FLOOR : UNSIGNED(16 downto 0) := to_unsigned(64, 17);

    -- Compteur d'échantillons et accumulateurs d'enveloppe
    signal sample_cnt    : integer range 0 to WINDOW_SIZE := 0;
    signal env_sum       : UNSIGNED(25 downto 0) := (others => '0'); -- 17 bits * 512 tient sur 26 bits max
    signal env_max       : UNSIGNED(16 downto 0) := (others => '0');

    -- Compteur de confirmation pour l'hystérésis (exige 4 fenêtres consécutives identiques)
    signal confirm_cnt   : integer range 0 to 4 := 0;
    signal candidate_fm  : STD_LOGIC := '0';
    signal auto_mod_reg  : STD_LOGIC_VECTOR(1 downto 0) := "00"; -- Mode AM ("00") par défaut

begin

    -- Multiplexeur de sortie : sélectionne le mode automatique ou le mode manuel
    active_mod_mode <= auto_mod_reg when auto_en = '1' else manual_mod_mode;
    detected_is_fm  <= '1' when auto_mod_reg = "01" else '0';

    process(clk)
        variable abs_i, abs_q   : UNSIGNED(16 downto 0);
        variable max_iq, min_iq : UNSIGNED(16 downto 0);
        variable inst_env       : UNSIGNED(16 downto 0);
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
                    -- 1. Calcul de l'enveloppe instantanée : max(|I|,|Q|) + 0.5 * min(|I|,|Q|)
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

                    -- 2. Accumulation de la somme et suivi du pic sur 512 échantillons
                    if sample_cnt < (WINDOW_SIZE - 1) then
                        env_sum <= env_sum + resize(inst_env, 26);
                        if inst_env > env_max then
                            env_max <= inst_env;
                        end if;
                        sample_cnt <= sample_cnt + 1;

                    else
                        -- 3. Fin de la fenêtre de 512 échantillons : calcul de la moyenne (division par 512 = >> 9)
                        env_avg := resize(shift_right(env_sum + resize(inst_env, 26), 9), 17);

                        if inst_env > env_max then
                            env_max <= inst_env;
                        end if;

                        -- Classification uniquement si le signal dépasse le seuil de bruit (Squelch)
                        if env_avg > NOISE_FLOOR then
                            -- Calcul des seuils d'hystérésis par décalage binaire :
                            -- Seuil AM = 1.25 * env_avg  = env_avg + (env_avg >> 2)
                            -- Seuil FM = 1.125 * env_avg = env_avg + (env_avg >> 3)
                            thresh_am := resize(env_avg, 18) + resize(shift_right(env_avg, 2), 18);
                            thresh_fm := resize(env_avg, 18) + resize(shift_right(env_avg, 3), 18);

                            if resize(env_max, 18) > thresh_am then
                                window_is_fm := '0'; -- Forte variation d'amplitude -> AM
                            elsif resize(env_max, 18) < thresh_fm then
                                window_is_fm := '1'; -- Enveloppe constante -> FM
                            else
                                window_is_fm := candidate_fm; -- Dans la zone morte -> maintien de l'état
                            end if;

                            -- Validation après 4 fenêtres consécutives cohérentes (~2 ms)
                            if window_is_fm = candidate_fm then
                                if confirm_cnt < 4 then
                                    confirm_cnt <= confirm_cnt + 1;
                                else
                                    if candidate_fm = '1' then
                                        auto_mod_reg <= "01"; -- Verrouillage en mode FM
                                    else
                                        auto_mod_reg <= "00"; -- Verrouillage en mode AM
                                    end if;
                                end if;
                            else
                                candidate_fm <= window_is_fm;
                                confirm_cnt  <= 1;
                            end if;
                        end if;

                        -- Réinitialisation des accumulateurs pour la fenêtre suivante
                        sample_cnt <= 0;
                        env_sum    <= (others => '0');
                        env_max    <= (others => '0');
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 3.2 `tb_auto_sdr_chain.vhd` — Banc de Test Complet Automatique (Blocs 1 + 2 + 3 + 4)

Ce banc de test maintient `auto_en <= '1'` en permanence et vérifie que le récepteur bascule automatiquement de **AM** (`0` à `4,0 ms`) vers **FM** (`4,0 ms` à `8,0 ms`) sans aucune intervention manuelle :

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_auto_sdr_chain is
end tb_auto_sdr_chain;

architecture Behavioral of tb_auto_sdr_chain is

    -- Déclaration des composants des Blocs 1, 2, 3 et 4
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

    -- Signaux de contrôle et d'état
    signal clk             : STD_LOGIC := '0';
    signal rst             : STD_LOGIC := '1';
    signal sample_en       : STD_LOGIC := '0';
    signal phase_inc       : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- 200 kHz à 1 MSPS
    signal auto_en         : STD_LOGIC := '1';                            -- MODE AUTOMATIQUE ACTIVÉ
    signal manual_mod_mode : STD_LOGIC_VECTOR(1 downto 0) := "00";
    signal active_mod_mode : STD_LOGIC_VECTOR(1 downto 0);
    signal detected_is_fm  : STD_LOGIC;
    signal gain_shift      : UNSIGNED(2 downto 0) := to_unsigned(2, 3);

    -- Signaux du chemin de données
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

    constant CLK_PERIOD : time := 20 ns; -- Horloge 50 MHz

begin

    -- Instanciation de la chaîne complète + Classificateur Automatique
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

    -- Génération d'horloge 50 MHz
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Stimulus : 4,0 ms de signal AM suivis de 4,0 ms de signal FM (sans intervention manuelle)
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

        -- PHASE 1 : 4000 échantillons (4,0 ms) de signal AM (modulation audio à 2 kHz)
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

        -- PHASE 2 : 4000 échantillons (4,0 ms) de signal FM (déviation +/- 15 kHz à 3 kHz)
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
```

---

## 4. Résumé des Ressources Matérielles (Spartan-6)

| Ressource FPGA | Utilisation dans le Bloc 4 (`auto_mod_classifier`) |
| :--- | :--- |
| **Multiplieurs DSP48A1** | **0** (entièrement basé sur des additions et décalages binaires) |
| **Mémoire Block RAM** | **0** (accumulation à la volée sur 512 échantillons) |
| **Registres / Bascules** | ~90 bascules (compteurs + accumulateurs 26 bits et 17 bits) |
| **Latence de basculement** | $4 \times 512\text{ échantillons} \approx 2,05\text{ ms}$ à $1\text{ MSPS}$ |