library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity instruction_packager is
    port (
        clk         : in  std_logic;
        rst_n       : in  std_logic;
        flush       : in  std_logic;
        macro_in    : in  std_logic_vector(DATA_W - 1 downto 0);
        macro_valid : in  std_logic;
        super_out   : out super_inst_t;
        super_ready : out std_logic
    );
end entity instruction_packager;

architecture rtl of instruction_packager is
    signal hold_macro : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal has_first  : std_logic := '0';
begin
    process (clk, rst_n)
        variable fused : super_inst_t;
    begin
        if rst_n = '0' then
            has_first       <= '0';
            hold_macro      <= (others => '0');
            super_ready     <= '0';
            super_out.valid <= '0';
        elsif rising_edge(clk) then
            super_ready     <= '0';
            super_out.valid <= '0';

            if flush = '1' then
                has_first  <= '0';
                hold_macro <= (others => '0');
            elsif macro_valid = '1' then
                if has_first = '0' then
                    hold_macro <= macro_in;
                    has_first  <= '1';
                else
                    fused.macro_a   := hold_macro;
                    fused.macro_b   := macro_in;
                    fused.cond_mode := hold_macro(27 downto 26);
                    fused.imm       := resize(signed(hold_macro(15 downto 0)), DATA_W);
                    fused.valid     := '1';

                    super_out   <= fused;
                    super_ready <= '1';
                    has_first   <= '0';
                end if;
            end if;
        end if;
    end process;
end architecture rtl;
