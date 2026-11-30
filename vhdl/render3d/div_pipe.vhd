library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library lpm;
use lpm.lpm_components.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- div_pipe -- shared pipelined signed divider (decisions Q8, Q10, Q11).
--
-- Quartus lpm_divide, 40-bit numerator / 32-bit denominator. Accepts one
-- division per clock; the result comes out DIV_LATENCY clocks later.
-- LPM_REMAINDERPOSITIVE=FALSE makes it truncate toward zero, like C's "/".
--
-- lpm_divide has no valid or tag of its own, so this wrapper carries
-- in_valid and an arbitrary tag alongside it. Users put whatever they need
-- to finish the job in the tag (e.g. which vertex the quotient belongs
-- to), so they can keep issuing new divisions without waiting.
--------------------------------------------------------------------------
entity div_pipe is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        in_valid  : in  std_logic;
        numer     : in  signed(DIV_NUMER_W - 1 downto 0);
        denom     : in  signed(DIV_DENOM_W - 1 downto 0);
        tag_in    : in  std_logic_vector(DIV_TAG_W - 1 downto 0);
        out_valid : out std_logic;
        quotient  : out signed(DIV_NUMER_W - 1 downto 0);
        tag_out   : out std_logic_vector(DIV_TAG_W - 1 downto 0)
    );
end entity div_pipe;

architecture rtl of div_pipe is
    type tag_pipe_t is array (0 to DIV_LATENCY - 1) of std_logic_vector(DIV_TAG_W - 1 downto 0);
    signal tag_pipe   : tag_pipe_t;
    signal valid_pipe : std_logic_vector(DIV_LATENCY - 1 downto 0);
    signal q_slv      : std_logic_vector(DIV_NUMER_W - 1 downto 0);
    signal r_slv      : std_logic_vector(DIV_DENOM_W - 1 downto 0);   -- unused
begin

    u_div : lpm_divide
        generic map (
            LPM_WIDTHN          => DIV_NUMER_W,
            LPM_WIDTHD          => DIV_DENOM_W,
            LPM_NREPRESENTATION => "SIGNED",
            LPM_DREPRESENTATION => "SIGNED",
            LPM_PIPELINE        => DIV_LATENCY,
            LPM_HINT            => "LPM_REMAINDERPOSITIVE=FALSE"
        )
        port map (
            clock    => clock,
            numer    => std_logic_vector(numer),
            denom    => std_logic_vector(denom),
            quotient => q_slv,
            remain   => r_slv
        );

    -- Valid and tag ride alongside the divider, one register per stage
    process (clock)
    begin
        if rising_edge(clock) then
            if reset = '1' then
                valid_pipe <= (others => '0');
            else
                valid_pipe <= valid_pipe(DIV_LATENCY - 2 downto 0) & in_valid;
            end if;
            tag_pipe(0) <= tag_in;
            for k in 1 to DIV_LATENCY - 1 loop
                tag_pipe(k) <= tag_pipe(k - 1);
            end loop;
        end if;
    end process;

    out_valid <= valid_pipe(DIV_LATENCY - 1);
    tag_out   <= tag_pipe(DIV_LATENCY - 1);
    quotient  <= signed(q_slv);

end architecture rtl;
