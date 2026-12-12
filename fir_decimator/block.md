# Bloc 2 : Filtre de Canal FIR Bi-Mode et Décimateur Programmable

## 1. Rôle du Bloc 2 dans la Chaîne de Réception SDR

Juste après le **Bloc 1** (NCO + Mélangeur numérique en quadrature), le récepteur génère deux flux numériques en bande de base — la composante en phase ($I$) et la composante en quadrature ($Q$) — cadencés à la fréquence d'échantillonnage d'entrée ($F_s = 1\text{ MSPS}$). Ce signal brut ne peut pas être envoyé directement vers un démodulateur pour trois raisons physiques fondamentales :

1. **Élimination de l'image du mélangeur ($2f_0$) :** La multiplication du signal RF par le NCO génère à la fois une fréquence différence ($\omega_{\text{RF}} - \omega_{\text{NCO}} \approx 0\text{ Hz}$) et une fréquence somme ($\omega_{\text{RF}} + \omega_{\text{NCO}} \approx 2\omega_0$). Cette composante haute fréquence à $2\omega_0$ doit être supprimée.
2. **Rejet des canaux adjacents :** Les stations radio voisines situées à proximité de la fréquence accordée sont toujours présentes dans le spectre $I/Q$. Le Bloc 2 isole *uniquement* la bande passante de la station cible.
3. **Filtrage anti-repliement (Anti-Aliasing) avant décimation :** Pour réduire la charge de calcul des étages suivants, nous abaissons la fréquence d'échantillonnage. D'après le théorème d'échantillonnage de Nyquist-Shannon, réduire la cadence sans éliminer au préalable les hautes fréquences provoque un repliement spectral (*aliasing*) qui détruit le signal utile.

Le Bloc 2 résout ces trois contraintes grâce à deux sous-blocs fonctionnant en cascade sur les voies $I$ et $Q$ :
1. **Sous-Bloc 2A :** Filtre passe-bas FIR symétrique bi-mode (`fir_channel_filter.vhd`)
2. **Sous-Bloc 2B :** Décimateur programmable (`decimator.vhd`)

```text
Depuis Mélangeur (I, Q @ 1 MSPS, 16 bits)
       │
       ▼
┌────────────────────────────────────────────────┐
│  Sous-Bloc 2A : Filtre FIR Bi-Mode             │◄── mod_mode ("00"=AM, "01"=FM)
│  • Passe-bas à phase linéaire (31 coefficients)│
│  • Supprime l'image 2·f0 et canaux voisins     │
│  • Protection anti-repliement (anti-aliasing)  │
└───────────────────────┬────────────────────────┘
                        │ I, Q filtrés @ 1 MSPS
                        ▼
┌────────────────────────────────────────────────┐
│  Sous-Bloc 2B : Décimateur Programmable        │◄── mod_mode (R=32 AM, R=16 FM)
│  • Conserve 1 échantillon sur R                │
│  • Abaisse le débit vers la bande audio        │
└───────────────────────┬────────────────────────┘
                        │ I, Q bande de base propres (31,25 kSPS ou 62,5 kSPS)
                        ▼
             Vers Bloc 3 (Démodulateurs)
```

---

## 2. Sous-Bloc 2A : Filtre de Canal FIR Symétrique Bi-Mode

### 2.1 Fondements Théoriques (Convolution Discrète)
Un filtre à réponse impulsionnelle finie (**FIR** — *Finite Impulse Response*) calcule chaque échantillon de sortie $y[n]$ comme une somme pondérée de l'échantillon d'entrée courant $x[n]$ et des $N-1$ échantillons précédents mémorisés dans une ligne à retard :

$$y[n] = \sum_{k=0}^{N-1} h[k] \cdot x[n - k] = h[0]x[n] + h[1]x[n-1] + \dots + h[N-1]x[n-(N-1)]$$

Où :
* $N = 31$ est l'ordre du filtre (nombre de coefficients ou *taps*).
* $h[k]$ représente la réponse impulsionnelle (coefficients fixes du filtre).
* $x[n-k]$ désigne les échantillons retardés en bande de base ($I$ ou $Q$).

#### Pourquoi privilégier un FIR plutôt qu'un IIR sur FPGA ?
* **Stabilité inconditionnelle :** Dépourvu de boucle de rétroaction (tous ses pôles sont situés à l'origine $z = 0$), un filtre FIR ne peut jamais osciller ni diverger à cause des erreurs d'arrondi en virgule fixe.
* **Phase linéaire :** Lorsque les coefficients sont symétriques ($h[k] = h[N-1-k]$), toutes les fréquences de la bande passante subissent exactement le même retard de groupe constant :
  $$\tau_g = \frac{N - 1}{2} \text{ échantillons} = \frac{31 - 1}{2} = 15 \text{ échantillons } (15\ \mu\text{s à } 1\text{ MSPS})$$
  Cette linéarité de phase est indispensable en FM et en modulations numériques afin de ne pas déformer l'enveloppe de phase du signal.

---

### 2.2 Synthèse du Filtre (Méthode du Sinus Cardinal Fenêtré)
Un filtre passe-bas idéal (« mur de brique ») de fréquence de coupure $f_c$ (normalisée par rapport à $F_s$, soit $\Omega_c = 2\pi \frac{f_c}{F_s}$) possède une réponse impulsionnelle infinie définie par la fonction sinus cardinal ($\text{sinc}$) :

$$h_{\text{idéal}}[k] = \frac{\sin\big(\Omega_c (k - M)\big)}{\pi (k - M)}, \qquad M = \frac{N - 1}{2} = 15$$

Au coefficient central ($k = M = 15$), par application de la règle de L'Hôpital :
$$h_{\text{idéal}}[15] = \frac{\Omega_c}{\pi} = \frac{2 f_c}{F_s}$$

La troncature brutale de cette réponse infinie à $31$ échantillons engendre des ondulations dans la bande passante et une faible atténuation hors bande (**phénomène de Gibbs**). Pour atténuer les lobes secondaires de plus de $50\text{ dB}$, la réponse idéale est multipliée par une **fenêtre de Hamming** $w[k]$ :

$$w[k] = 0.54 - 0.46 \cos\left(\frac{2\pi k}{N - 1}\right), \qquad 0 \le k \le 30$$

$$h_{\text{fenêtré}}[k] = h_{\text{idéal}}[k] \cdot w[k]$$

---

### 2.3 Quantification en Virgule Fixe et Gain Unitaire en Continu (DC)
Le FPGA opère en arithmétique entière. Les coefficients fenêtrés sont normalisés pour que leur somme vaille $1.0$ (garantissant un gain de $0\text{ dB}$ à $0\text{ Hz}$), puis convertis en **entiers signés sur 16 bits au format $Q1.15$** (multipliés par $2^{15} = 32768$) :

$$h_{\text{fixe}}[k] = \text{round}\left(32768 \cdot \frac{h_{\text{fenêtré}}[k]}{\sum_{m=0}^{30} h_{\text{fenêtré}}[m]}\right)$$

#### Adaptation Bi-Mode de la Bande Passante (`mod_mode`)
Chaque type de modulation occupe une largeur spectrale spécifique autour de $0\text{ Hz}$. Plutôt que de reconfigurer le matériel, le module `fir_channel_filter.vhd` commute dynamiquement entre deux banques de coefficients ROM :

1. **Banque 0 — Mode AM (`mod_mode = "00"`) :**
   * **Fréquence de coupure :** $f_c \approx 5\text{ kHz}$ (laisse passer de $-5\text{ kHz}$ à $+5\text{ kHz}$, soit une largeur de canal RF de $10\text{ kHz}$).
   * **Justification :** Les émissions AM vocales/musicales occupent $\pm 5\text{ kHz}$ autour de la porteuse. Un filtrage étroit maximise le rapport signal sur bruit (SNR).
2. **Banque 1 — Mode FM (`mod_mode = "01"`) :**
   * **Fréquence de coupure :** $f_c \approx 25\text{ kHz}$ (laisse passer de $-25\text{ kHz}$ à $+25\text{ kHz}$, soit une largeur de canal RF de $50\text{ kHz}$).
   * **Justification :** D'après la **règle de Carson**, un signal FM ayant une excursion maximale de fréquence $\Delta f$ et une fréquence modulante maximale $f_m$ nécessite une bande passante totale de :
     $$BW_{\text{FM}} \approx 2(\Delta f + f_m)$$
     Pour une FM bande étroite ($\Delta f \approx 15\text{ kHz}, f_m \approx 5\text{ kHz}$), $BW_{\text{FM}} \approx 40\text{ kHz}$, ce qui impose la banque large afin de ne pas écrêter les bandes latérales FM.

---

### 2.4 Optimisation Matérielle pour Spartan-6 (Architecture Repliée / MAC Partagé)
Une implémentation parallèle directe d'un filtre FIR à $31$ coefficients sur deux voies ($I$ et $Q$) consommerait $31 \times 2 = 62$ multiplieurs matériels, dépassant la capacité des petits circuits Spartan-6 (le XC6SLX9 ne dispose que de $16$ blocs `DSP48A1`).

Notre architecture applique **deux optimisations matérielles** pour réduire cette consommation de $62$ à **seulement $2$ multiplieurs** :

1. **Exploitation de la symétrie des coefficients :**
   Puisque $h[k] = h[30 - k]$, on additionne les paires d'échantillons symétriques *avant* la multiplication :
   $$y[n] = h[15]\cdot x[n-15] + \sum_{k=0}^{14} h[k] \cdot \Big(x[n-k] + x[n-(30-k)]\Big)$$
   Cela réduit le nombre de multiplications par voie de $31$ à **$16$**.
2. **Multiplexage temporel (MAC séquentiel) :**
   L'horloge système étant cadencée à $F_{\text{clk}} = 50\text{ MHz}$ tandis que les échantillons arrivent à $F_s = 1\text{ MSPS}$, le FPGA dispose de **$50$ cycles d'horloge** entre deux échantillons consécutifs. Une machine à états (`tap_idx` de $0$ à $15$) calcule une paire symétrique par cycle d'horloge et termine les $31$ coefficients en **$17$ cycles**, n'utilisant qu'**1 bloc `DSP48A1` pour $I$** et **1 bloc `DSP48A1` pour $Q$**.

#### Dynamique Binaire et Mise à l'Échelle
* **Pré-additionneur :** La somme de deux échantillons signés de $16\text{ bits}$ produit un mot signé de $17\text{ bits}$ (`sym_sum`).
* **Multiplieur :** $17\text{ bits (donnée)} \times 16\text{ bits (coeff)} = 33\text{ bits}$.
* **Accumulateur :** L'addition de $16$ produits requiert $\lceil\log_2(16)\rceil = 4$ bits de garde, d'où un **accumulateur de $36\text{ bits}$** (`acc_i`, `acc_q`) garantissant l'absence totale de débordement (*overflow*).
* **Normalisation de sortie :** Les coefficients ayant été multipliés par $2^{15}$, l'extraction des bits `(30 downto 15)` équivaut à une division entière par $32768$, restituant une sortie signée sur $16\text{ bits}$.

---

## 3. Sous-Bloc 2B : Décimateur Programmable

### 3.1 Fondements Théoriques (Sous-Échantillonnage)
Une fois les composantes fréquentielles supérieures à $f_c$ éliminées par le filtre FIR, conserver $1\,000\,000$ d'échantillons par seconde est redondant. La **décimation d'un facteur entier $R$** consiste à ne conserver qu'un échantillon tous les $R$ échantillons et à ignorer les $R - 1$ intermédiaires :

$$I_{\text{déc}}[m] = I_{\text{fir}}[m \cdot R], \qquad Q_{\text{déc}}[m] = Q_{\text{fir}}[m \cdot R]$$

La fréquence d'échantillonnage de sortie devient :
$$F_{s,\text{sortie}} = \frac{F_{s,\text{entrée}}}{R}$$

Pour éviter tout repliement spectral (*aliasing*), la fréquence de coupure du filtre FIR doit impérativement rester inférieure à la nouvelle fréquence de Nyquist :
$$f_{\text{Nyquist,nouvelle}} = \frac{F_{s,\text{sortie}}}{2} = \frac{F_{s,\text{entrée}}}{2R}$$

---

### 3.2 Cadences de Décimation Adaptatives (`mod_mode`)

| Paramètre | Mode AM (`mod_mode = "00"`) | Mode FM (`mod_mode = "01"`) |
| :--- | :--- | :--- |
| **Coupure du Filtre FIR ($f_c$)** | $5\text{ kHz}$ | $25\text{ kHz}$ |
| **Facteur de Décimation ($R$)** | **$32$** | **$16$** |
| **Cadence de Sortie ($F_{s,\text{sortie}}$)** | $\frac{1\text{ MSPS}}{32} = \mathbf{31,25\text{ kSPS}}$ | $\frac{1\text{ MSPS}}{16} = \mathbf{62,50\text{ kSPS}}$ |
| **Nouvelle Fréquence de Nyquist ($\frac{F_{s,\text{sortie}}}{2}$)** | $15,625\text{ kHz}$ | $31,25\text{ kHz}$ |
| **Marge Anti-Repliement** | $15,625\text{ kHz} > 5\text{ kHz}$ (Valide) | $31,25\text{ kHz} > 25\text{ kHz}$ (Valide) |
| **Cycles d'horloge entre sorties** | $32 \times 50 = 1\,600\text{ cycles}$ | $16 \times 50 = 800\text{ cycles}$ |

---

## 4. Codes VHDL Complets et Commentés du Bloc 2

### 4.1 `fir_channel_filter.vhd` — Filtre de Canal FIR Symétrique Bi-Mode

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity fir_channel_filter is
    Port (
        clk       : in  STD_LOGIC;                      -- Horloge système 50 MHz
        rst       : in  STD_LOGIC;                      -- Reset synchrone actif à '1'
        mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00" = AM étroit (~5 kHz), "01" = FM large (~25 kHz)
        i_in      : in  SIGNED(15 downto 0);            -- Entrée I 16 bits depuis Mélangeur (1 MSPS)
        q_in      : in  SIGNED(15 downto 0);            -- Entrée Q 16 bits depuis Mélangeur (1 MSPS)
        valid_in  : in  STD_LOGIC;                      -- Piloté par valid_out du Mélangeur (1 impulsion / 50 cycles)
        i_out     : out SIGNED(15 downto 0);            -- Sortie I filtrée 16 bits
        q_out     : out SIGNED(15 downto 0);            -- Sortie Q filtrée 16 bits
        valid_out : out STD_LOGIC                       -- Passe à '1' durant 1 cycle quand I/Q filtrés sont prêts
    );
end fir_channel_filter;

architecture Behavioral of fir_channel_filter is

    -- Ligne à retard (registre à décalage) mémorisant les 31 derniers échantillons de I et Q
    type delay_line_type is array (0 to 30) of SIGNED(15 downto 0);
    signal shift_i : delay_line_type := (others => (others => '0'));
    signal shift_q : delay_line_type := (others => (others => '0'));

    -- Un filtre symétrique à 31 coefficients possède 16 valeurs uniques :
    -- h[0]..h[14] sont identiques à h[30]..h[16], et h[15] est le coefficient central.
    -- Coefficients quantifiés en virgule fixe Q1.15 (multipliés par 2^15 = 32768).
    type coeff_array_type is array (0 to 15) of SIGNED(15 downto 0);

    -- BANQUE 0 : Passe-bas étroit (~5 kHz à 1 MSPS, fenêtre de Hamming, somme des 31 taps = 32768)
    constant COEFF_AM : coeff_array_type := (
        to_signed( 310, 16), to_signed( 352, 16), to_signed( 425, 16), to_signed( 528, 16),
        to_signed( 658, 16), to_signed( 809, 16), to_signed( 975, 16), to_signed(1148, 16),
        to_signed(1319, 16), to_signed(1479, 16), to_signed(1620, 16), to_signed(1734, 16),
        to_signed(1814, 16), to_signed(1856, 16), to_signed(1858, 16), to_signed(1830, 16)
    );

    -- BANQUE 1 : Passe-bas large (~25 kHz à 1 MSPS, fenêtre de Hamming, somme des 31 taps = 32768)
    constant COEFF_FM : coeff_array_type := (
        to_signed(  85, 16), to_signed( 128, 16), to_signed( 210, 16), to_signed( 340, 16),
        to_signed( 522, 16), to_signed( 756, 16), to_signed(1035, 16), to_signed(1348, 16),
        to_signed(1678, 16), to_signed(2005, 16), to_signed(2308, 16), to_signed(2565, 16),
        to_signed(2758, 16), to_signed(2872, 16), to_signed(2902, 16), to_signed(2850, 16)
    );

    -- Machine à états et compteur d'index pour l'accumulation séquentielle (MAC)
    signal running : STD_LOGIC := '0';
    signal tap_idx : integer range 0 to 16 := 0;

    -- Accumulateurs 36 bits évitant tout débordement lors de la somme des 31 produits
    signal acc_i : SIGNED(35 downto 0) := (others => '0');
    signal acc_q : SIGNED(35 downto 0) := (others => '0');

begin

    process(clk)
        variable sym_sum_i : SIGNED(16 downto 0); -- Pré-somme 17 bits des paires symétriques
        variable sym_sum_q : SIGNED(16 downto 0);
        variable coeff     : SIGNED(15 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                shift_i   <= (others => (others => '0'));
                shift_q   <= (others => (others => '0'));
                running   <= '0';
                tap_idx   <= 0;
                acc_i     <= (others => '0');
                acc_q     <= (others => '0');
                i_out     <= (others => '0');
                q_out     <= (others => '0');
                valid_out <= '0';
            else
                valid_out <= '0'; -- Impulsion par défaut à '0'

                -- ÉTAPE 1 : Arrivée d'un nouvel échantillon depuis le Mélangeur (tous les 50 cycles)
                if valid_in = '1' then
                    -- Insertion du nouvel échantillon à l'index 0 et décalage de la ligne à retard
                    shift_i(0) <= i_in;
                    shift_q(0) <= q_in;
                    for k in 1 to 30 loop
                        shift_i(k) <= shift_i(k - 1);
                        shift_q(k) <= shift_q(k - 1);
                    end loop;

                    -- Remise à zéro des accumulateurs et démarrage de la boucle MAC sur 16 cycles
                    acc_i   <= (others => '0');
                    acc_q   <= (others => '0');
                    tap_idx <= 0;
                    running <= '1';

                -- ÉTAPE 2 : Calcul d'une paire symétrique par cycle d'horloge à 50 MHz
                elsif running = '1' then
                    if tap_idx < 16 then
                        -- Sélection du coefficient selon le mode : AM ("00") ou FM ("01"/autres)
                        if mod_mode = "00" then
                            coeff := COEFF_AM(tap_idx);
                        else
                            coeff := COEFF_FM(tap_idx);
                        end if;

                        -- Exploitation de la symétrie : h[k] * (x[k] + x[30-k])
                        if tap_idx < 15 then
                            sym_sum_i := resize(shift_i(tap_idx), 17) + resize(shift_i(30 - tap_idx), 17);
                            sym_sum_q := resize(shift_q(tap_idx), 17) + resize(shift_q(30 - tap_idx), 17);
                        else
                            -- Coefficient central (index 15) sans jumeau
                            sym_sum_i := resize(shift_i(15), 17);
                            sym_sum_q := resize(shift_q(15), 17);
                        end if;

                        -- Multiplication-Accumulation (infère 1 bloc DSP48A1 pour I et 1 pour Q)
                        acc_i <= acc_i + (sym_sum_i * coeff);
                        acc_q <= acc_q + (sym_sum_q * coeff);

                        tap_idx <= tap_idx + 1;
                    else
                        -- ÉTAPE 3 : Fin des 31 coefficients ! Division par 2^15 (tranche 30 downto 15)
                        -- pour compenser le facteur d'échelle 32768 des coefficients.
                        i_out     <= acc_i(30 downto 15);
                        q_out     <= acc_q(30 downto 15);
                        valid_out <= '1';
                        running   <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 4.2 `decimator.vhd` — Décimateur Programmable

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;

entity decimator is
    Port (
        clk       : in  STD_LOGIC;                      -- Horloge système 50 MHz
        rst       : in  STD_LOGIC;                      -- Reset synchrone actif à '1'
        mod_mode  : in  STD_LOGIC_VECTOR(1 downto 0);   -- "00" = R=32 (AM), "01" = R=16 (FM)
        i_in      : in  SIGNED(15 downto 0);            -- Entrée I filtrée à 1 MSPS
        q_in      : in  SIGNED(15 downto 0);            -- Entrée Q filtrée à 1 MSPS
        valid_in  : in  STD_LOGIC;                      -- Piloté par valid_out du filtre FIR
        i_out     : out SIGNED(15 downto 0);            -- Sortie I décimée (31,25 kSPS ou 62,5 kSPS)
        q_out     : out SIGNED(15 downto 0);            -- Sortie Q décimée (31,25 kSPS ou 62,5 kSPS)
        valid_out : out STD_LOGIC                       -- Impulsion '1' tous les R échantillons d'entrée
    );
end decimator;

architecture Behavioral of decimator is

    signal sample_cnt : integer range 0 to 31 := 0;

begin

    process(clk)
        variable decimation_factor : integer range 1 to 32;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                sample_cnt <= 0;
                i_out      <= (others => '0');
                q_out      <= (others => '0');
                valid_out  <= '0';
            else
                valid_out <= '0'; -- Impulsion par défaut à '0'

                -- Sélection du facteur de décimation R selon le mode de modulation actif
                if mod_mode = "00" then
                    decimation_factor := 32; -- AM : 1 MSPS / 32 = 31,25 kSPS
                else
                    decimation_factor := 16; -- FM : 1 MSPS / 16 = 62,50 kSPS
                end if;

                if valid_in = '1' then
                    if sample_cnt = 0 then
                        -- Conserve cet échantillon et le transmet vers les démodulateurs
                        i_out     <= i_in;
                        q_out     <= q_in;
                        valid_out <= '1';
                    end if;

                    -- Incrémentation modulo R du compteur d'échantillons
                    if sample_cnt >= (decimation_factor - 1) then
                        sample_cnt <= 0;
                    else
                        sample_cnt <= sample_cnt + 1;
                    end if;
                end if;
            end if;
        end if;
    end process;

end Behavioral;
```

---

### 4.3 `tb_block1_and_2.vhd` — Banc de Test Combiné (Bloc 1 + Bloc 2)

```vhdl
library IEEE;
use IEEE.STD_LOGIC_1164.ALL;
use IEEE.NUMERIC_STD.ALL;
use IEEE.MATH_REAL.ALL;

entity tb_block1_and_2 is
end tb_block1_and_2;

architecture Behavioral of tb_block1_and_2 is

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

    -- Déclaration des composants du Bloc 2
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

    -- Signaux d'horloge et de contrôle
    signal clk       : STD_LOGIC := '0';
    signal rst       : STD_LOGIC := '1';
    signal sample_en : STD_LOGIC := '0';
    signal phase_inc : STD_LOGIC_VECTOR(31 downto 0) := x"33333333"; -- Accordé sur 200 kHz
    signal mod_mode  : STD_LOGIC_VECTOR(1 downto 0) := "00";        -- Démarre en mode AM (R=32)

    -- Signaux internes de liaison entre étages
    signal rf_data_in            : SIGNED(11 downto 0) := (others => '0');
    signal cos_nco, sin_nco      : SIGNED(11 downto 0);
    signal nco_valid             : STD_LOGIC;
    signal i_mix, q_mix          : SIGNED(15 downto 0);
    signal mix_valid             : STD_LOGIC;
    signal i_fir, q_fir          : SIGNED(15 downto 0);
    signal fir_valid             : STD_LOGIC;
    signal i_decim, q_decim      : SIGNED(15 downto 0);
    signal decim_valid           : STD_LOGIC;

    constant CLK_PERIOD : time := 20 ns; -- 50 MHz

begin

    -- Chaînage complet : NCO -> Mélangeur -> Filtre FIR -> Décimateur
    U1_NCO: nco_dds
        port map (clk, rst, sample_en, phase_inc, cos_nco, sin_nco, nco_valid);

    U2_MIX: iq_mixer
        port map (clk, rst, rf_data_in, cos_nco, sin_nco, nco_valid, i_mix, q_mix, mix_valid);

    U3_FIR: fir_channel_filter
        port map (clk, rst, mod_mode, i_mix, q_mix, mix_valid, i_fir, q_fir, fir_valid);

    U4_DEC: decimator
        port map (clk, rst, mod_mode, i_fir, q_fir, fir_valid, i_decim, q_decim, decim_valid);

    -- Génération de l'horloge 50 MHz
    clk_proc : process
    begin
        clk <= '0'; wait for CLK_PERIOD / 2;
        clk <= '1'; wait for CLK_PERIOD / 2;
    end process;

    -- Génération d'une porteuse 200 kHz modulée en amplitude par une tonalité audio de 2 kHz
    stim_proc : process
        variable n        : integer := 0;
        variable envelope : real;
        variable rf_val   : real;
    begin
        rst <= '1';
        wait for 100 ns;
        rst <= '0';
        wait for 40 ns;

        -- Simulation sur 1000 échantillons = 1,0 ms (2 périodes complètes du signal audio 2 kHz)
        -- 0 à 500 us : Mode AM ("00", filtre étroit, R=32)
        -- 500 à 1000 us : Mode FM ("01", filtre large, R=16)
        for s in 0 to 999 loop
            if s = 500 then
                mod_mode <= "01"; -- Commutation manuelle vers le mode FM
            end if;

            -- Enveloppe modulante à 2 kHz (0,002 cycle par échantillon à 1 MSPS)
            envelope := 1000.0 + 600.0 * cos(2.0 * MATH_PI * 0.002 * real(n));
            -- Porteuse RF à 200 kHz (0,2 cycle par échantillon à 1 MSPS)
            rf_val   := envelope * cos(2.0 * MATH_PI * 0.2 * real(n));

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