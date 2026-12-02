library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--------------------------------------------------------------------------
-- fixed_pkg -- Q16.16 helpers.  C reference: software/hw_model/fixed.h.
--
-- One trap: numeric_std's resize() on a SIGNED value keeps the sign bit
-- when it shrinks, so it is NOT the same as C's cast to a narrower int.
-- Use slices (or low_bits below) wherever C truncates.
--------------------------------------------------------------------------
package fixed_pkg is

    subtype fix_t is signed(31 downto 0);              -- Q16.16

    -- C: (fix)(((int64_t)a * b) >> 16)
    -- Bits 47..16 of the 64-bit product are exactly the low 32 bits of the
    -- shifted product, which is what the C cast keeps.
    function fmul(a, b : fix_t) return fix_t;

    -- C: I2F(i) = i * 65536
    function to_fix(i : integer) return fix_t;
    function to_fix(i : signed) return fix_t;

    -- Low `n` bits of v, like a C cast to an n-bit integer (wraps).
    function low_bits(v : signed; n : natural) return signed;

end package fixed_pkg;


package body fixed_pkg is

    function fmul(a, b : fix_t) return fix_t is
        variable p : signed(63 downto 0);
    begin
        p := a * b;
        return p(47 downto 16);
    end function;

    function to_fix(i : integer) return fix_t is
    begin
        return shift_left(to_signed(i, 32), 16);
    end function;

    function to_fix(i : signed) return fix_t is
    begin
        return shift_left(resize(i, 32), 16);
    end function;

    function low_bits(v : signed; n : natural) return signed is
        variable t : signed(v'length - 1 downto 0) := v;
    begin
        return t(n - 1 downto 0);
    end function;

end package body fixed_pkg;
