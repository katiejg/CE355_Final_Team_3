library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- div_pipe -- shared pipelined signed divider (decisions Q8, Q10, Q11, Q23).
--
-- Plain VHDL (no vendor IP), so the same code is simulated and
-- synthesized. 40-bit numerator / 32-bit denominator, quotient truncated
-- toward zero like C's "/". Accepts one division per clock; the result
-- comes out DIV_LATENCY (= 42) clocks later.
--
-- How it works (restoring long division, one quotient bit per stage):
--   stage 0      take |numer|, |denom| and remember the result's sign
--   stages 1-40  shift the next numerator bit into the remainder; if the
--                remainder >= |denom|, subtract it and the quotient bit is 1
--   output       negate the quotient if the signs differed
-- Each stage is one 33-bit compare/subtract, so it is short enough for
-- 100 MHz. The numerator bits and the quotient bits share one shift
-- register (`nq`): numerator bits leave at the top as quotient bits enter
-- at the bottom.
--
-- in_valid and an arbitrary tag travel alongside, so users can keep
-- issuing divisions and match results as they come back. Divide by zero
-- gives all-ones garbage (callers never do it; the C model doesn't).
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
    constant NW : natural := DIV_NUMER_W;                -- 40 quotient bits
    constant DW : natural := DIV_DENOM_W;                -- 32

    type stage_t is record
        valid : std_logic;
        neg   : std_logic;                               -- negate the quotient
        r     : unsigned(DW downto 0);                   -- remainder (< |denom|)
        nq    : unsigned(NW - 1 downto 0);               -- numerator bits out, quotient bits in
        d     : unsigned(DW - 1 downto 0);               -- |denom|
        tag   : std_logic_vector(DIV_TAG_W - 1 downto 0);
    end record;
    type stages_t is array (0 to NW) of stage_t;
    signal st : stages_t;

    signal q_r     : signed(NW - 1 downto 0);
    signal valid_r : std_logic;
    signal tag_r   : std_logic_vector(DIV_TAG_W - 1 downto 0);
begin

    process (clock, reset)
        variable r2  : unsigned(DW downto 0);
        variable nq2 : unsigned(NW - 1 downto 0);
        variable an  : signed(NW downto 0);              -- |numer|, one bit wider
        variable ad  : signed(DW downto 0);              -- |denom|
    begin
        if (reset = '1') then
            for i in 0 to NW loop
                st(i).valid <= '0';
            end loop;
            valid_r <= '0';
        elsif (rising_edge(clock)) then
            -- stage 0: magnitudes and the sign of the result
            st(0).valid <= in_valid;
            st(0).neg   <= numer(NW - 1) xor denom(DW - 1);
            st(0).r     <= (others => '0');
            an := abs(resize(numer, NW + 1));
            ad := abs(resize(denom, DW + 1));
            st(0).nq    <= unsigned(an(NW - 1 downto 0));
            st(0).d     <= unsigned(ad(DW - 1 downto 0));
            st(0).tag   <= tag_in;

            -- stages 1..40: one quotient bit each
            for i in 1 to NW loop
                r2  := st(i - 1).r(DW - 1 downto 0) & st(i - 1).nq(NW - 1);
                nq2 := st(i - 1).nq(NW - 2 downto 0) & '0';
                if (r2 >= ('0' & st(i - 1).d)) then
                    r2     := r2 - ('0' & st(i - 1).d);
                    nq2(0) := '1';
                end if;
                st(i).valid <= st(i - 1).valid;
                st(i).neg   <= st(i - 1).neg;
                st(i).r     <= r2;
                st(i).nq    <= nq2;
                st(i).d     <= st(i - 1).d;
                st(i).tag   <= st(i - 1).tag;
            end loop;

            -- output: apply the sign
            valid_r <= st(NW).valid;
            tag_r   <= st(NW).tag;
            if (st(NW).neg = '1') then
                q_r <= -signed(st(NW).nq);
            else
                q_r <= signed(st(NW).nq);
            end if;
        end if;
    end process;

    out_valid <= valid_r;
    quotient  <= q_r;
    tag_out   <= tag_r;

end architecture rtl;
