library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- sqrt_pipe (SIMULATION MODEL) -- stands in for ../sqrt_pipe.vhd, which
-- wraps Quartus altsqrt and needs Intel's altera_mf library. Same entity
-- and ports, same result (floor of the square root), same SQRT_LATENCY,
-- plain VHDL. NOT for synthesis -- Quartus uses ../sqrt_pipe.vhd.
--
-- isqrt below is the same bit-by-bit method as the C model's isqrt64.
--------------------------------------------------------------------------
entity sqrt_pipe is
    port (
        clock     : in  std_logic;
        reset     : in  std_logic;
        in_valid  : in  std_logic;
        radicand  : in  unsigned(SQRT_IN_W - 1 downto 0);
        out_valid : out std_logic;
        root      : out unsigned(SQRT_OUT_W - 1 downto 0)
    );
end entity sqrt_pipe;

architecture sim of sqrt_pipe is
    type r_pipe_t is array (0 to SQRT_LATENCY - 1) of unsigned(SQRT_OUT_W - 1 downto 0);
    signal r_pipe     : r_pipe_t;
    signal valid_pipe : std_logic_vector(SQRT_LATENCY - 1 downto 0);

    -- floor(sqrt(x)): try each root bit from the top, keep it if r*r <= x
    function isqrt(x : unsigned(SQRT_IN_W - 1 downto 0)) return unsigned is
        variable r : unsigned(SQRT_OUT_W - 1 downto 0) := (others => '0');
        variable t : unsigned(SQRT_OUT_W - 1 downto 0);
    begin
        for b in SQRT_OUT_W - 1 downto 0 loop
            t    := r;
            t(b) := '1';
            if resize(t * t, 2 * SQRT_OUT_W) <= resize(x, 2 * SQRT_OUT_W) then
                r := t;
            end if;
        end loop;
        return r;
    end function;
begin

    process (clock)
    begin
        if rising_edge(clock) then
            if is_x(std_logic_vector(radicand)) then
                r_pipe(0) <= (others => 'X');
            else
                r_pipe(0) <= isqrt(radicand);
            end if;
            for k in 1 to SQRT_LATENCY - 1 loop
                r_pipe(k) <= r_pipe(k - 1);
            end loop;
            if reset = '1' then
                valid_pipe <= (others => '0');
            else
                valid_pipe <= valid_pipe(SQRT_LATENCY - 2 downto 0) & in_valid;
            end if;
        end if;
    end process;

    out_valid <= valid_pipe(SQRT_LATENCY - 1);
    root      <= r_pipe(SQRT_LATENCY - 1);

end architecture sim;
