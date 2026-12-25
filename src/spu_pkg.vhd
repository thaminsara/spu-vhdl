library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package spu_pkg is
    constant DATA_W       : positive := 32;
    constant ADDR_W       : positive := 10;
    constant CACHE_WORDS  : positive := 1024;
    constant REG_COUNT    : positive := 8;
    constant SIMD_LANES   : positive := 4;
    constant SHADOW_DEPTH : positive := 8;

    -- Macro opcodes (bits 31 downto 28)
    constant OP_NOP      : std_logic_vector(3 downto 0) := "0000";
    constant OP_ADD      : std_logic_vector(3 downto 0) := "0001";
    constant OP_SUB      : std_logic_vector(3 downto 0) := "0010";
    constant OP_LOADI    : std_logic_vector(3 downto 0) := "0011";
    constant OP_MUL_Q    : std_logic_vector(3 downto 0) := "0100";
    constant OP_MAC_Q    : std_logic_vector(3 downto 0) := "0101";
    constant OP_CLAMP_Q  : std_logic_vector(3 downto 0) := "0110";
    constant OP_LOAD     : std_logic_vector(3 downto 0) := "0111";
    constant OP_VLOAD    : std_logic_vector(3 downto 0) := "1000";
    constant OP_STORE    : std_logic_vector(3 downto 0) := "1001";
    constant OP_VMUL_Q   : std_logic_vector(3 downto 0) := "1010";
    constant OP_VFMAC_Q  : std_logic_vector(3 downto 0) := "1011";
    constant OP_BRANCH   : std_logic_vector(3 downto 0) := "1100";
    constant OP_RET      : std_logic_vector(3 downto 0) := "1101";
    constant OP_HALT     : std_logic_vector(3 downto 0) := "1111";

    -- Condition modes (bits 27 downto 26)
    constant COND_NONE    : std_logic_vector(1 downto 0) := "00";
    constant COND_EQ_ZERO : std_logic_vector(1 downto 0) := "01";
    constant COND_GE_IMM  : std_logic_vector(1 downto 0) := "10";
    constant COND_NE_ZERO : std_logic_vector(1 downto 0) := "11";

    type reg_array_t is array (0 to REG_COUNT - 1) of signed(DATA_W - 1 downto 0);
    type simd_vec_t  is array (0 to SIMD_LANES - 1) of signed(DATA_W - 1 downto 0);

    type super_inst_t is record
        macro_a   : std_logic_vector(DATA_W - 1 downto 0);
        macro_b   : std_logic_vector(DATA_W - 1 downto 0);
        cond_mode : std_logic_vector(1 downto 0);
        cond_src  : std_logic;
        imm       : signed(DATA_W - 1 downto 0);
        valid     : std_logic;
    end record;

    type shadow_entry_t is record
        inst : super_inst_t;
        pc   : unsigned(ADDR_W - 1 downto 0);
    end record;

    type shadow_stack_t is array (0 to SHADOW_DEPTH - 1) of shadow_entry_t;

    type sat_result_t is record
        val : signed(DATA_W - 1 downto 0);
        sat : boolean;
    end record;

    constant SUPER_INST_ZERO : super_inst_t := (
        macro_a   => (others => '0'),
        macro_b   => (others => '0'),
        cond_mode => COND_NONE,
        cond_src  => '0',
        imm       => (others => '0'),
        valid     => '0'
    );

    function encode_macro(
        op    : std_logic_vector(3 downto 0);
        cond  : std_logic_vector(1 downto 0);
        rd    : natural;
        rs1   : natural;
        rs2   : natural;
        imm16 : integer
    ) return std_logic_vector;

    function sat_add_q(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t;
    function mul_q16(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t;
    function clamp_q16_unit(x : signed(DATA_W - 1 downto 0)) return sat_result_t;
end package spu_pkg;

package body spu_pkg is
    function encode_macro(
        op    : std_logic_vector(3 downto 0);
        cond  : std_logic_vector(1 downto 0);
        rd    : natural;
        rs1   : natural;
        rs2   : natural;
        imm16 : integer
    ) return std_logic_vector is
        variable w : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    begin
        w(31 downto 28) := op;
        w(27 downto 26) := cond;
        w(25 downto 23) := std_logic_vector(to_unsigned(rd mod REG_COUNT, 3));
        w(22 downto 20) := std_logic_vector(to_unsigned(rs1 mod REG_COUNT, 3));
        w(19 downto 17) := std_logic_vector(to_unsigned(rs2 mod REG_COUNT, 3));
        w(16)           := '0';
        w(15 downto 0)  := std_logic_vector(to_signed(imm16, 16));
        return w;
    end function;

    function has_meta(s : signed) return boolean is
    begin
        for i in s'range loop
            if s(i) /= '0' and s(i) /= '1' then
                return true;
            end if;
        end loop;
        return false;
    end function;

    function sat_add_q(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable res : sat_result_t;
        variable sum : signed(DATA_W downto 0);
        constant MAX_S : signed(DATA_W - 1 downto 0) := to_signed(2147483647, DATA_W);
        constant MIN_S : signed(DATA_W - 1 downto 0) := to_signed(-2147483647, DATA_W) - 1;
    begin
        res.sat := false;
        if has_meta(a) or has_meta(b) then
            res.val := (others => '0');
            return res;
        end if;
        sum := resize(a, DATA_W + 1) + resize(b, DATA_W + 1);
        if sum(DATA_W) /= sum(DATA_W - 1) then
            res.sat := true;
            if sum(DATA_W) = '0' then
                res.val := MAX_S;
            else
                res.val := MIN_S;
            end if;
        else
            res.val := sum(DATA_W - 1 downto 0);
        end if;
        return res;
    end function;

    function mul_q16(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable res    : sat_result_t;
        variable prod   : signed(2 * DATA_W - 1 downto 0);
        variable scaled : signed(2 * DATA_W - 1 downto 0);
        constant MAX_S  : signed(DATA_W - 1 downto 0) := to_signed(2147483647, DATA_W);
        constant MIN_S  : signed(DATA_W - 1 downto 0) := to_signed(-2147483647, DATA_W) - 1;
    begin
        res.sat := false;
        if has_meta(a) or has_meta(b) then
            res.val := (others => '0');
            return res;
        end if;
        prod   := a * b;
        scaled := shift_right(prod, 16);
        if scaled > resize(MAX_S, 2 * DATA_W) then
            res.val := MAX_S;
            res.sat := true;
        elsif scaled < resize(MIN_S, 2 * DATA_W) then
            res.val := MIN_S;
            res.sat := true;
        else
            res.val := resize(scaled, DATA_W);
        end if;
        return res;
    end function;

    function clamp_q16_unit(x : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable res   : sat_result_t;
        constant ONE_Q : signed(DATA_W - 1 downto 0) := to_signed(65536, DATA_W);
        constant NEG_Q : signed(DATA_W - 1 downto 0) := to_signed(-65536, DATA_W);
    begin
        res.sat := false;
        if has_meta(x) then
            res.val := (others => '0');
            return res;
        end if;
        if x > ONE_Q then
            res.val := ONE_Q;
            res.sat := true;
        elsif x < NEG_Q then
            res.val := NEG_Q;
            res.sat := true;
        else
            res.val := x;
        end if;
        return res;
    end function;
end package body spu_pkg;
