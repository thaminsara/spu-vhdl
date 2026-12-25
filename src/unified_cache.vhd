library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity unified_cache is
    port (
        clk   : in  std_logic;
        we    : in  std_logic;
        addr  : in  std_logic_vector(ADDR_W - 1 downto 0);
        wdata : in  std_logic_vector(DATA_W - 1 downto 0);
        rdata : out std_logic_vector(DATA_W - 1 downto 0)
    );
end entity unified_cache;

architecture rtl of unified_cache is
    type mem_t is array (0 to CACHE_WORDS - 1) of std_logic_vector(DATA_W - 1 downto 0);
    signal mem : mem_t := (others => (others => '0'));

    function safe_addr_idx(a : std_logic_vector) return natural is
    begin
        for i in a'range loop
            if a(i) /= '0' and a(i) /= '1' then
                return 0;
            end if;
        end loop;
        return to_integer(unsigned(a)) mod CACHE_WORDS;
    end function;
begin
    process (clk)
        variable idx : natural;
    begin
        if rising_edge(clk) then
            idx := safe_addr_idx(addr);
            if we = '1' then
                mem(idx) <= wdata;
            end if;
            rdata <= mem(idx);
        end if;
    end process;
end architecture rtl;
