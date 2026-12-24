library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity unified_cache is
    port (
        clk        : in  std_logic;
        we         : in  std_logic;
        addr       : in  std_logic_vector(ADDR_W - 1 downto 0);
        wdata      : in  std_logic_vector(DATA_W - 1 downto 0);
        rdata      : out std_logic_vector(DATA_W - 1 downto 0)
    );
end entity unified_cache;

architecture rtl of unified_cache is
    type mem_t is array (0 to (2 ** ADDR_W) - 1) of std_logic_vector(DATA_W - 1 downto 0);
    signal mem : mem_t := (others => (others => '0'));
begin
    process (clk)
    begin
        if rising_edge(clk) then
            if we = '1' then
                mem(to_integer(unsigned(addr))) <= wdata;
            end if;
            rdata <= mem(to_integer(unsigned(addr)));
        end if;
    end process;
end architecture rtl;
