library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
library altera_mf;
use altera_mf.altera_mf_components.all;
use work.render_pkg.all;

--------------------------------------------------------------------------
-- sqrt_pipe -- pipelined integer square root (decision Q9).
--
-- Quartus altsqrt: floor(sqrt(radicand)) for a 40-bit unsigned input, same
-- as the C model's isqrt64. One input per clock, result SQRT_LATENCY clocks
-- later. Only used while a shape is being built (inflate heights, normals).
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

architecture rtl of sqrt_pipe is
    signal valid_pipe : std_logic_vector(SQRT_LATENCY - 1 downto 0);
    signal q_slv      : std_logic_vector(SQRT_OUT_W - 1 downto 0);
    signal r_slv      : std_logic_vector(SQRT_OUT_W downto 0);    -- unused
begin

    u_sqrt : altsqrt
        generic map (
            pipeline     => SQRT_LATENCY,
            q_port_width => SQRT_OUT_W,
            r_port_width => SQRT_OUT_W + 1,
            width        => SQRT_IN_W,
            lpm_type     => "ALTSQRT"
        )
        port map (
            clk       => clock,
            radical   => std_logic_vector(radicand),
            q         => q_slv,
            remainder => r_slv
        );

    process (clock)
    begin
        if rising_edge(clock) then
            if reset = '1' then
                valid_pipe <= (others => '0');
            else
                valid_pipe <= valid_pipe(SQRT_LATENCY - 2 downto 0) & in_valid;
            end if;
        end if;
    end process;

    out_valid <= valid_pipe(SQRT_LATENCY - 1);
    root      <= unsigned(q_slv);

end architecture rtl;
