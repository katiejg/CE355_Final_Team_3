library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

-- CREDIT: From Lab 5 (Image Processor) of COMP_ENG 355.
-- Changed for Draw in 3D: the read is now done inside the clocked process
-- (Intel's recommended single-clock simple dual-port RAM template), so
-- Quartus always builds it from M20K blocks.

--------------------------------------------------------------------------
-- Simple dual-port block RAM: one write port, one read port, one clock.
--
-- Read latency: ONE clock.  dout is the word at rd_addr as it was on the
-- previous rising edge.  Everything downstream depends on that number.
--
-- Why the read is registered here: the Lab 5 version registered only the
-- read ADDRESS and looked the memory up combinationally.  For RAMs whose
-- address or write-enable comes through selection logic, Quartus could
-- not prove how a read and a write of the same address on the same edge
-- behave, and built those RAMs out of registers instead (in the first
-- full compile that was ~206,000 registers, over 2x the device).  With the
-- read inside the process the behaviour is fixed ("old data": a read and
-- a write of the same address on the same edge returns the old word), so
-- it maps to M20K every time.  Nothing in this design reads and writes
-- the same address on the same edge, so the results are unchanged.
--
-- The array is sized from BRAM_BUFFER_SIZE, not 2**BRAM_ADDR_WIDTH.  At
-- 20 bits wide that is the difference between a 640x480 frame costing
-- 6.14 Mbit and a full 2**19 addresses costing 10.5 Mbit -- and the
-- device only has 7.33 Mbit, so sizing it the lazy way does not fit.
--------------------------------------------------------------------------
entity bram is
generic
(
	constant BRAM_BUFFER_SIZE : integer := 1024;
	constant BRAM_ADDR_WIDTH : integer := 10;
	constant BRAM_DATA_WIDTH : integer := 32
);
port
(
	signal clock : in std_logic;
	signal rd_addr : in std_logic_vector ((BRAM_ADDR_WIDTH - 1) downto 0);
	signal wr_addr : in std_logic_vector ((BRAM_ADDR_WIDTH - 1) downto 0);
	signal wr_en : in std_logic;
	signal dout : out std_logic_vector ((BRAM_DATA_WIDTH - 1) downto 0); -- q
	signal din : in std_logic_vector ((BRAM_DATA_WIDTH - 1) downto 0) -- d
);
end entity bram;


architecture behavior of bram is
    ------------------------------------------------------------------------
    -- Type and signal declarations
    ------------------------------------------------------------------------
    type mem_type is array (0 to (BRAM_BUFFER_SIZE - 1)) of std_logic_vector ((BRAM_DATA_WIDTH - 1) downto 0);
    signal mem : mem_type;

    -- Tell Quartus: build this from block RAM, and a same-address read and
    -- write on one edge may return the old word (no extra bypass logic).
    attribute ramstyle : string;
    attribute ramstyle of mem : signal is "M20K, no_rw_check";

begin
    ------------------------------------------------------------------------
    -- Clocked write and read (both on the same edge)
    -- Reference: Lecture 12 Slide 13; Intel "Simple Dual-Port, Single-Clock
    -- Synchronous RAM" template
    ------------------------------------------------------------------------
    process (clock)
    begin
	if rising_edge(clock) then
		if (wr_en = '1') then
			mem(to_integer(unsigned(wr_addr))) <= din;
		end if;
		dout <= mem(to_integer(unsigned(rd_addr)));
	end if;
    end process;
end architecture behavior;
