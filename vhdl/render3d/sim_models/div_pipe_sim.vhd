library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- div_pipe (SIMULATION MODEL) -- stands in for ../div_pipe.vhd, which wraps
-- Quartus lpm_divide and needs Intel's lpm library. Same entity and ports,
-- same results, same DIV_LATENCY, but plain VHDL so any simulator (plain
-- ModelSim, no Quartus) can run it. NOT for synthesis -- Quartus uses
-- ../div_pipe.vhd.
--
-- numeric_std "/" on signed truncates toward zero, matching lpm_divide
-- with LPM_REMAINDERPOSITIVE=FALSE and C's "/". Divide by zero is a bug
-- upstream (the C model never does it); it gives 0 and a warning.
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

architecture sim of div_pipe is
    type q_pipe_t   is array (0 to DIV_LATENCY - 1) of signed(DIV_NUMER_W - 1 downto 0);
    type tag_pipe_t is array (0 to DIV_LATENCY - 1) of std_logic_vector(DIV_TAG_W - 1 downto 0);
    signal q_pipe     : q_pipe_t;
    signal tag_pipe   : tag_pipe_t;
    signal valid_pipe : std_logic_vector(DIV_LATENCY - 1 downto 0);
begin

    process (clock)
        variable q : signed(DIV_NUMER_W - 1 downto 0);
    begin
        if rising_edge(clock) then
            -- like the IP, divide every clock, whether in_valid or not
            if is_x(std_logic_vector(numer)) or is_x(std_logic_vector(denom)) then
                q := (others => 'X');
            elsif denom = 0 then
                q := (others => '0');
                assert in_valid = '0'
                    report "div_pipe: divide by zero (tag " & to_hstring(tag_in) & ")"
                    severity warning;
            else
                q := numer / denom;
            end if;

            if reset = '1' then
                valid_pipe <= (others => '0');
            else
                valid_pipe <= valid_pipe(DIV_LATENCY - 2 downto 0) & in_valid;
            end if;
            q_pipe(0)   <= q;
            tag_pipe(0) <= tag_in;
            for k in 1 to DIV_LATENCY - 1 loop
                q_pipe(k)   <= q_pipe(k - 1);
                tag_pipe(k) <= tag_pipe(k - 1);
            end loop;
        end if;
    end process;

    out_valid <= valid_pipe(DIV_LATENCY - 1);
    quotient  <= q_pipe(DIV_LATENCY - 1);
    tag_out   <= tag_pipe(DIV_LATENCY - 1);

end architecture sim;
