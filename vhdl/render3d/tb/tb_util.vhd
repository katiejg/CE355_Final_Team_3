library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

--------------------------------------------------------------------------
-- tb_util -- helpers for the testbenches' text files. VHDL-2008.
--
-- Inputs come from the C model (software/hw_model/dump.h describes every
-- file). Outputs are written in the SAME format as the C model's files,
-- so they can be compared after the run with sim/compare.py.
--------------------------------------------------------------------------
package tb_util is
    -- Next hex token on the line into v (v'length = 4 x digits).
    procedure hex(variable l : inout line; variable v : out std_logic_vector);
    -- Next line of the file (fails the test at end of file).
    procedure next_line(file f : text; variable l : inout line);
    -- v as `digits` uppercase hex digits, like C's "%0<digits>X".
    -- sgn = true sign-extends (two's complement), else zero-extends.
    -- Undefined bits show up as X in the text.
    function hx(v : std_logic_vector; digits : positive; sgn : boolean := false) return string;
    -- Write s as one line of the file.
    procedure put_line(file f : text; s : string);
end package tb_util;

package body tb_util is
    procedure hex(variable l : inout line; variable v : out std_logic_vector) is
        variable good : boolean;
    begin
        hread(l, v, good);
        assert good report "tb_util.hex: bad or missing hex token" severity failure;
    end procedure;

    procedure next_line(file f : text; variable l : inout line) is
    begin
        assert not endfile(f) report "tb_util.next_line: unexpected end of file" severity failure;
        readline(f, l);
    end procedure;

    function hx(v : std_logic_vector; digits : positive; sgn : boolean := false) return string is
        variable x : std_logic_vector(v'length - 1 downto 0) := v;
        variable w : std_logic_vector(4 * digits - 1 downto 0);
    begin
        if sgn then
            w := std_logic_vector(resize(signed(x), 4 * digits));
        else
            w := std_logic_vector(resize(unsigned(x), 4 * digits));
        end if;
        return to_hstring(w);
    end function;

    procedure put_line(file f : text; s : string) is
        variable l : line;
    begin
        write(l, s);
        writeline(f, l);
    end procedure;
end package body tb_util;
