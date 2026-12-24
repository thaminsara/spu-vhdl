library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package spu_pkg is
    constant DATA_W       : integer := 32;
    constant ADDR_W       : integer := 10;  -- 1024 unified words
    constant REG_COUNT    : integer := 8;
    constant REG_IDX_W    : integer := 3;

    -- Macro opcodes (bits 31 downto 28)
    constant OP_NOP       : std_logic_vector(3 downto 0) := "0000";
    constant OP_ADD       : std_logic_vector(3 downto 0) := "0001";
    constant OP_SUB       : std_logic_vector(3 downto 0) := "0010";
    constant OP_LOAD      : std_logic_vector(3 downto 0) := "0011";
    constant OP_STORE     : std_logic_vector(3 downto 0) := "0100";
    constant OP_BRANCH    : std_logic_vector(3 downto 0) := "0101";

    -- Loop-until conditions (bits 27 downto 26 in macro A)
    constant COND_NONE    : std_logic_vector(1 downto 0) := "00"; -- Run once
    constant COND_EQ_ZERO : std_logic_vector(1 downto 0) := "01"; -- Repeat until rd == 0
    constant COND_GE_IMM  : std_logic_vector(1 downto 0) := "10"; -- Repeat until rd >= imm
    constant COND_NE_ZERO : std_logic_vector(1 downto 0) := "11"; -- Repeat until rd /= 0

    type reg_array_t is array (0 to REG_COUNT - 1) of signed(DATA_W - 1 downto 0);

    type super_inst_t is record
        macro_a   : std_logic_vector(DATA_W - 1 downto 0);
        macro_b   : std_logic_vector(DATA_W - 1 downto 0);
        cond_mode : std_logic_vector(1 downto 0);
        imm       : signed(DATA_W - 1 downto 0);
        valid     : std_logic;
    end record;
end package spu_pkg;
