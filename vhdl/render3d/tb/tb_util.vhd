library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;

--------------------------------------------------------------------------
-- tb_util -- helpers for reading the C model's dumps (software/hw_model/
-- dump.h describes every file). Regenerate them with `make dump` in
-- software/hw_model/. VHDL-2008 (hread skips leading spaces).
--------------------------------------------------------------------------
package tb_util is
    -- Next hex token on the line into v (v'length = 4 x digits).
    procedure hex(variable l : inout line; variable v : out std_logic_vector);
    -- Next line of the file (fails the test at end of file).
    procedure next_line(file f : text; variable l : inout line);
    -- Report a mismatch and count it.
    procedure check(cond : boolean; msg : string; variable errors : inout natural);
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

    procedure check(cond : boolean; msg : string; variable errors : inout natural) is
    begin
        if not cond then
            errors := errors + 1;
            if errors <= 20 then
                report "MISMATCH: " & msg severity error;
            end if;
        end if;
    end procedure;
end package body tb_util;
