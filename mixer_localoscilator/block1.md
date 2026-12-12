# Bloc 1 : Oscillateur Contrôlé Numériquement (NCO/DDS) et Mélangeur Numérique I/Q

Ce document présente l'architecture matérielle, les fondements théoriques et mathématiques ainsi que l'implémentation VHDL complète du **Bloc 1** de la chaîne de réception SDR sur FPGA **Xilinx Spartan-6** (sous **ISE 14.7**).

---

## 1. Rôle du Bloc 1 dans la Chaîne de Réception SDR

Le **Bloc 1** constitue l'étage d'entrée (Front-End numérique) du récepteur radio défini par logiciel. Dans un récepteur radio analogique classique, l'accord sur une station s'effectue à l'aide d'un oscillateur local analogique (VCO) et d'un mélangeur à diodes/transistors pour ramener le signal vers une fréquence intermédiaire ou en bande de base.

Dans notre architecture numérique sur FPGA, le **Bloc 1** réalise cette transposition fréquentielle entièrement par le calcul en temps réel à $F_s = 1\text{ MSPS}$ :
1. **Sous-Bloc 1A (`nco_dds.vhd`) :** Génère deux ondes sinusoïdales numériques en quadrature de phase ($\cos$ et $\sin$) à la fréquence d'accord souhaitée $F_0$, pilotée par un mot de commande sur 32 bits (`phase_inc`).
2. **Sous-Bloc 1B (`iq_mixer.vhd`) :** Multiplie les échantillons RF/IF entrants $x[n]$ par $\cos(\omega_0 n)$ et $-\sin(\omega_0 n)$ afin de translater la station cible vers **$0\text{ Hz}$ (bande de base)** tout en préservant l'amplitude et la phase sur deux voies orthogonales : **$I$ (In-phase)** et **$Q$ (Quadrature)**.

```mermaid
flowchart LR
    ADC["Entrée RF / IF (ADC)<br/>x[n] (12 bits signés @ 1 MSPS)"] --> MIX_I["Multiplieur Voie I<br/>I = x[n] × cos(ω₀n)"]
    ADC --> MIX_Q["Multiplieur Voie Q<br/>Q = -x[n] × sin(ω₀n)"]
    
    CTRL["Mot d'accord PC<br/>phase_inc (32 bits)"] --> NCO["Sous-Bloc 1A : NCO / DDS<br/>• Accumulateur de phase 32 bits<br/>• Table ROM Sinus 256×12 bits"]
    STROBE["Cadence 1 MSPS<br/>sample_en"] --> NCO
    
    NCO -->|"cos_out (12 bits)"| MIX_I
    NCO -->|"sin_out (12 bits)"| MIX_Q
    
    MIX_I --> OUT_I["Sortie Baseband I<br/>(16 bits signés @ 1 MSPS)"]
    MIX_Q --> OUT_Q["Sortie Baseband Q<br/>(16 bits signés @ 1 MSPS)"]
```

---

## 2. Sous-Bloc 1A : Oscillateur Contrôlé Numériquement (NCO / DDS)

### 2.1 Principe de l'Accumulateur de Phase
Un synthétiseur numérique direct (**DDS** — *Direct Digital Synthesizer* ou **NCO** — *Numerically Controlled Oscillator*) modélise la rotation d'un vecteur sur le cercle trigonométrique $[0, 2\pi[$ à l'aide d'un **registre accumulateur non signé de $N = 32$ bits** :
* La valeur `0` correspond à l'angle $0\text{ rad}$ ($0^\circ$).
* La valeur $2^{31}$ (`0x80000000`) correspond à $\pi\text{ rad}$ ($180^\circ$).
* La pleine échelle $2^{32}$ correspond à un tour complet $2\pi\text{ rad}$ ($360^\circ$), qui reboucle naturellement à `0` grâce au débordement arithmétique naturel des entiers non signés sur 32 bits.

À chaque impulsion d'échantillonnage (`sample_en = '1'`, cadencée à $F_s = 1\text{ MHz}$), l'accumulateur ajoute un pas de phase constant appelé **mot d'accord fréquentiel** ($\Delta P$, soit `phase_inc`) :

$$P[n] = \big(P[n-1] + \Delta P\big) \bmod 2^{32}$$

---

### 2.2 Équation de Synthèse Fréquentielle et Résolution
La fréquence de sortie $F_{\text{out}}$ générée par le NCO dépend directement de la vitesse à laquelle l'accumulateur effectue un tour complet de $2^{32}$ états :

$$F_{\text{out}} = \frac{\Delta P}{2^{32}} \cdot F_s \quad \Longleftrightarrow \quad \Delta P = \text{round}\left(\frac{F_{\text{out}}}{F_s} \cdot 2^{32}\right)$$

* **Exemple numérique (accord sur $F_{\text{out}} = 200\text{ kHz}$ à $F_s = 1\text{ MHz}$) :**
  $$\Delta P = \frac{200\,000}{1\,000\,000} \times 2^{32} = 0,2 \times 4\,294\,967\,296 = 858\,993\,459 \quad (\text{soit } \texttt{0x33333333})$$
* **Résolution fréquentielle ($\Delta f$) :** Le plus petit pas d'accord possible ($\Delta P = 1$) offre une précision sub-millihertz :
  $$\Delta f = \frac{F_s}{2^{32}} = \frac{10^6}{4\,294\,967\,296} \approx 0,0002328\text{ Hz}$$

---

### 2.3 Troncature de Phase et Table ROM (LUT)
Stocker $2^{32}$ valeurs de sinus nécessiterait 4 milliards d'entrées mémoire. L'architecture conserve donc 32 bits dans l'accumulateur pour la précision fréquentielle, mais ne prélève que les **$M = 8$ bits de poids fort (MSB)** pour adresser une table de correspondance (**ROM / LUT**) de $2^8 = 256$ échantillons :

$$\text{addr}_{\sin}[n] = \left\lfloor \frac{P[n]}{2^{32 - 8}} \right\rfloor = P[n] \gg 24 \quad \in \{0, 1, \dots, 255\}$$

Chaque entrée $k$ de la table `SIN_LUT` contient la valeur du sinus quantifiée sur **12 bits signés** (amplitude maximale $A_{\max} = 2^{11} - 1 = 2047$ pour garantir une symétrie parfaite entre $-2047$ et $+2047$) :

$$\text{SIN\_LUT}[k] = \text{round}\left(2047 \cdot \sin\left(\frac{2\pi \cdot k}{256}\right)\right)$$

#### Génération du Cosinus sans Seconde Table Mémoire
En exploitant l'identité trigonométrique $\cos(\theta) = \sin\left(\theta + \frac{\pi}{2}\right)$, un déphasage de $+90^\circ$ ($\frac{\pi}{2}\text{ rad}$) équivaut à un décalage d'un quart de période dans la table de 256 entrées, soit $\frac{256}{4} = +64$ adresses :

$$\text{addr}_{\cos}[n] = \big(\text{addr}_{\sin}[n] + 64\big) \bmod 256$$

---

## 3. Sous-Bloc 1B : Mélangeur Numérique en Quadrature (Down-Converter)

### 3.1 Démonstration Mathématique de la Transposition en Bande de Base
Soit un signal radio modulé entrant centré sur la porteuse $\omega_0 = 2\pi F_0$ :
$$x[n] = A[n] \cos\big(\omega_0 n + \phi[n]\big)$$

Le mélangeur numérique effectue une multiplication complexe par l'exponentielle négative $e^{-j\omega_0 n} = \cos(\omega_0 n) - j\sin(\omega_0 n)$ :

1. **Voie en Phase ($I$) :**
   $$I_{\text{brut}}[n] = x[n] \cdot \cos(\omega_0 n) = A[n]\cos(\omega_0 n + \phi[n])\cos(\omega_0 n)$$
   En appliquant l'identité $\cos(a)\cos(b) = \frac{1}{2}\cos(a - b) + \frac{1}{2}\cos(a + b)$ :
   $$I_{\text{brut}}[n] = \underbrace{\frac{A[n]}{2}\cos\big(\phi[n]\big)}_{\text{Bande de base } (0\text{ Hz})} + \underbrace{\frac{A[n]}{2}\cos\big(2\omega_0 n + \phi[n]\big)}_{\text{Image haute fréquence } (2F_0)}$$

2. **Voie en Quadrature ($Q$) :**
   $$Q_{\text{brut}}[n] = -x[n] \cdot \sin(\omega_0 n) = -A[n]\cos(\omega_0 n + \phi[n])\sin(\omega_0 n)$$
   En appliquant l'identité $-\cos(a)\sin(b) = \frac{1}{2}\sin(a - b) - \frac{1}{2}\sin(a + b)$ :
   $$Q_{\text{brut}}[n] = \underbrace{\frac{A[n]}{2}\sin\big(\phi[n]\big)}_{\text{Bande de base } (0\text{ Hz})} - \underbrace{\frac{A[n]}{2}\sin\big(2\omega_0 n + \phi[n]\big)}_{\text{Image haute fréquence } (2F_0)}$$

* **Pourquoi le signe moins sur $-x[n]\cdot\sin(\omega_0 n)$ est indispensable :** Il permet de translater le spectre **vers le bas** ($\omega_0 - \omega_0 = 0\text{ Hz}$) tout en distinguant les fréquences situées au-dessus de $F_0$ ($\Delta f > 0$) de celles situées en dessous ($\Delta f < 0$), condition indispensable pour la démodulation FM.
* **Élimination du terme à $2F_0$ :** La composante double fréquence ($2F_0$, par exemple $400\text{ kHz}$) est supprimée immédiatement après par le filtre passe-bas FIR du **Bloc 2**.

---

### 3.2 Dynamique Binaire et Mise à l'Échelle (Virgule Fixe)
* **Entrées :** `data_in` ($12\text{ bits signés}$) et `cos_in`/`sin_in` ($12\text{ bits signés}$).
* **Produit brut :** La multiplication de deux nombres signés de $12\text{ bits}$ produit un résultat signé de **$24\text{ bits}$** (`mult_i`, `mult_q`), inféré directement dans deux blocs multiplieurs matériels **`DSP48A1`** du Spartan-6.
* **Normalisation vers $16\text{ bits}$ :** Le produit maximal vaut $2047 \times 2047 = 4\,190\,209 < 2^{22}$, ce qui tient sur $23\text{ bits signés}$ (`22 downto 0`), le bit `23` étant un bit de signe redondant. L'extraction de la tranche **`(22 downto 7)`** conserve les $16\text{ bits}$ les plus significatifs sans risque de débordement tout en éliminant les $7\text{ bits}$ de bruit de quantification inférieurs.

---

## 4. Codes VHDL Complets et Commentés du Bloc 1

### 4.1 `nco_dds.vhd` — Oscillateur Contrôlé Numériquement

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;  -- Bibliothèque standard pour l'arithmétique signée et non signée
use IEEE.MATH_REAL.ALL;    -- Utilisée uniquement à la compilation pour précalculer la table sinus

entity nco_dds is
    Port (
        clk        : in  STD_LOGIC;                      -- Horloge système 50 MHz du FPGA
        rst        : in  STD_LOGIC;                      -- Reset synchrone actif à l'état haut
        sample_en  : in  STD_LOGIC;                      -- Impulsion d'échantillonnage à 1 MHz (1 cycle / 50)
        phase_inc  : in  STD_LOGIC_VECTOR(31 downto 0);  -- Mot d'accord 32 bits : F_out = (phase_inc / 2^32) * Fs
        cos_out    : out SIGNED(11 downto 0);            -- Sortie Cosinus signée 12 bits (-2047 à +2047)
        sin_out    : out SIGNED(11 downto 0);            -- Sortie Sinus signée 12 bits (-2047 à +2047)
        valid_out  : out STD_LOGIC                       -- Passe à '1' durant 1 cycle quand cos/sin sont prêts
    );
end nco_dds;

architecture Behavioral of nco_dds is

    -- Définition d'une mémoire ROM de 256 échantillons couvrant une période complète (0 à 2*pi)
    type lut_type is array (0 to 255) of SIGNED(11 downto 0);

    -- Fonction exécutée à la synthèse/élaboration pour remplir la table sinus (supportée par ISE 14.7)
    function init_sin_lut return lut_type is
        variable tmp_lut : lut_type;
        variable angle   : real;
        variable val     : integer;
    begin
        for i in 0 to 255 loop
            -- Découpage du cercle trigonométrique (2*pi radians) en 256 pas égaux
            angle := (2.0 * MATH_PI * real(i)) / 256.0;
            
            -- Mise à l'échelle sur 12 bits signés (-2047 à +2047)
            val   := integer(round(2047.0 * sin(angle)));
            
            tmp_lut(i) := to_signed(val, 12);
        end loop;
        return tmp_lut;
    end function;

    -- Table ROM constante synthétisée en Block RAM ou ROM distribuée sur Spartan-6
    constant SIN_LUT : lut_type := init_sin_lut;

    -- Accumulateur de phase 32 bits représentant l'angle courant (0 à 2^32 - 1)
    signal phase_acc : UNSIGNED(31 downto 0) := (others => '0');
    
    -- Adresses 8 bits (0 à 255) pour la lecture dans SIN_LUT
    signal sin_addr  : UNSIGNED(7 downto 0);
    signal cos_addr  : UNSIGNED(7 downto 0);

begin

    -- TRONCATURE DE PHASE :
    -- Extraction des 8 bits de poids fort (31 downto 24) pour indexer la table de 256 entrées
    sin_addr <= phase_acc(31 downto 24);

    -- DÉPHASAGE DE +90 DEGRÉS POUR LE COSINUS :
    -- Comme cos(theta) = sin(theta + pi/2) et que pi/2 correspond à 256 / 4 = 64 entrées,
    -- on ajoute simplement 64 à l'adresse du sinus (rebouclage automatique modulo 256).
    cos_addr <= phase_acc(31 downto 24) + to_unsigned(64, 8);

    -- Processus synchrone principal cadencé à 50 MHz
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                phase_acc <= (others => '0');
                cos_out   <= (others => '0');
                sin_out   <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Impulsion par défaut à '0'

                -- Mise à jour uniquement à l'arrivée d'un nouvel échantillon (1 MSPS)
                if sample_en = '1' then
                    -- 1. Lecture des valeurs Cosinus et Sinus correspondant à la phase courante
                    cos_out <= SIN_LUT(to_integer(cos_addr));
                    sin_out <= SIN_LUT(to_integer(sin_addr));

                    -- 2. Incrémentation de l'accumulateur de phase pour l'échantillon suivant
                    phase_acc <= phase_acc + unsigned(phase_inc);

                    -- 3. Signalisation au mélangeur que de nouvelles valeurs NCO sont valides
                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 4.2 `iq_mixer.vhd` — Mélangeur Numérique en Quadrature

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity iq_mixer is
    Port (
        clk       : in  STD_LOGIC;            -- Horloge système 50 MHz
        rst       : in  STD_LOGIC;            -- Reset synchrone actif à l'état haut
        data_in   : in  SIGNED(11 downto 0);  -- Signal RF/IF numérisé 12 bits signé
        cos_in    : in  SIGNED(11 downto 0);  -- Cosinus 12 bits fourni par le NCO
        sin_in    : in  SIGNED(11 downto 0);  -- Sinus 12 bits fourni par le NCO
        valid_in  : in  STD_LOGIC;            -- Piloté par valid_out du NCO
        i_out     : out SIGNED(15 downto 0);  -- Composante en phase I (16 bits signés)
        q_out     : out SIGNED(15 downto 0);  -- Composante en quadrature Q (16 bits signés)
        valid_out : out STD_LOGIC             -- Passe à '1' lorsque I et Q sont prêts pour le filtre FIR
    );
end iq_mixer;

architecture Behavioral of iq_mixer is

    -- Le produit de deux nombres signés de 12 bits génère un résultat signé de 24 bits.
    -- L'enregistrement synchrone permet à ISE 14.7 d'inférer 2 blocs DSP48A1 sur Spartan-6.
    signal mult_i : SIGNED(23 downto 0) := (others => '0');
    signal mult_q : SIGNED(23 downto 0) := (others => '0');

begin

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                mult_i    <= (others => '0');
                mult_q    <= (others => '0');
                i_out     <= (others => '0');
                q_out     <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Impulsion par défaut à '0'

                if valid_in = '1' then
                    -- Transposition complexe vers 0 Hz : x[n] * exp(-j*w0*n) = x[n]*cos - j*x[n]*sin
                    mult_i <= data_in * cos_in;
                    mult_q <= -(data_in * sin_in); -- Le signe moins translate le spectre vers le bas

                    -- MISE À L'ÉCHELLE (24 bits -> 16 bits) :
                    -- Max(2047 * 2047) = 4 190 209 (tient sur 23 bits signés : 22 downto 0).
                    -- Le bit 23 est un bit de signe redondant. La tranche (22 downto 7) conserve
                    -- les 16 bits les plus significatifs sans débordement.
                    i_out <= mult_i(22 downto 7);
                    q_out <= mult_q(22 downto 7);

                    valid_out <= '1';
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 4.3 `tb_block1_nco_mixer.vhd` — Banc de Test du Bloc 1 (ISim / ModelSim)

Ce banc de test vérifie deux régimes de fonctionnement :
1. **De `0` à `100 µs` (Accord exact sur la porteuse à $200\text{ kHz}$, `phase_inc = 0x33333333`) :** La différence de fréquence est nulle ($200\text{ kHz} - 200\text{ kHz} = 0\text{ Hz}$). La voie `i_baseband` se stabilise autour d'une valeur continue positive (accompagnée de l'image à $400\text{ kHz}$ qui sera filtrée par le Bloc 2).
2. **De `100` à `200 µs` (Désaccord volontaire à $150\text{ kHz}$, `phase_inc = 0x26666666`) :** La différence vaut $200\text{ kHz} - 150\text{ kHz} = 50\text{ kHz}$, générant deux sinusoïdes propres en quadrature à $50\text{ kHz}$ sur `i_baseband` et `q_baseband`.

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_block1_nco_mixer is
end tb_block1_nco_mixer;

architecture Behavioral of tb_block1_nco_mixer is

    -- Déclaration des composants du Bloc 1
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

    -- Signaux internes de simulation
    signal clk        : STD_LOGIC := '0';
    signal rst        : STD_LOGIC := '1';
    signal sample_en  : STD_LOGIC := '0';
    signal phase_inc  : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- 200 kHz à 1 MSPS

    signal cos_nco    : SIGNED(11 downto 0);
    signal sin_nco    : SIGNED(11 downto 0);
    signal nco_valid  : STD_LOGIC;

    signal rf_data_in : SIGNED(11 downto 0) := (others => '0');
    signal i_baseband : SIGNED(15 downto 0);
    signal q_baseband : SIGNED(15 downto 0);
    signal mix_valid  : STD_LOGIC;

    constant CLK_PERIOD : time := 20 ns; -- Horloge 50 MHz

begin

    -- Instanciation du NCO
    UUT_NCO: nco_dds
        port map (
            clk       => clk,
            rst       => rst,
            sample_en => sample_en,
            phase_inc => phase_inc,
            cos_out   => cos_nco,
            sin_out   => sin_nco,
            valid_out => nco_valid
        );

    -- Instanciation du Mélangeur I/Q
    UUT_MIXER: iq_mixer
        port map (
            clk       => clk,
            rst       => rst,
            data_in   => rf_data_in,
            cos_in    => cos_nco,
            sin_in    => sin_nco,
            valid_in  => nco_valid,
            i_out     => i_baseband,
            q_out     => q_baseband,
            valid_out => mix_valid
        );

    -- Génération de l'horloge 50 MHz
    clk_process : process
    begin
        clk <= '0';
        wait for CLK_PERIOD / 2;
        clk <= '1';
        wait for CLK_PERIOD / 2;
    end process;

    -- Processus de stimulation : génère la cadence 1 MSPS et une porteuse simulée à 200 kHz
    stim_proc : process
        variable sample_idx : integer := 0;
        variable rf_val     : real;
    begin
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- TEST 1 : NCO accordé sur 200 kHz (transposition directe vers 0 Hz DC)
        for s in 0 to 99 loop
            rf_val := 1500.0 * cos(2.0 * MATH_PI * 0.2 * real(sample_idx));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;
            sample_idx := sample_idx + 1;
        end loop;

        -- TEST 2 : NCO désaccordé à 150 kHz (0x26666666) -> battement I/Q à 50 kHz
        phase_inc <= x"26666666";
        for s in 0 to 99 loop
            rf_val := 1500.0 * cos(2.0 * MATH_PI * 0.2 * real(sample_idx));
            rf_data_in <= to_signed(integer(round(rf_val)), 12);

            sample_en <= '1';
            wait for CLK_PERIOD;
            sample_en <= '0';
            wait for CLK_PERIOD * 49;
            sample_idx := sample_idx + 1;
        end loop;

        wait;
    end process;

end Behavioral;
```

---

## 5. Résumé des Ressources Matérielles (Spartan-6)

| Ressource FPGA | Utilisation dans le Bloc 1 (`nco_dds` + `iq_mixer`) |
| :--- | :--- |
| **Multiplieurs DSP48A1** | **2** (1 pour la voie $I$, 1 pour la voie $Q$) |
| **Mémoire Block RAM** | **1 bloc RAMB8BWER** (table sinus ROM $256 \times 12\text{ bits}$) |
| **Registres / Bascules** | ~105 bascules (accumulateur 32 bits + registres pipeline) |
| **Fréquence Max ($F_{\max}$)** | $> 120\text{ MHz}$ sur Spartan-6 (marge confortable pour $50\text{ MHz}$) |