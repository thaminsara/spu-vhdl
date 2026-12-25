library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package spu_pkg is
    constant DATA_W       : integer := 32;
    constant ADDR_W       : integer := 10;  -- 1024 unified words
    constant REG_COUNT    : integer := 8;
    constant REG_IDX_W    : integer := 3;
    constant SIMD_LANES   : integer := 4;
    constant Q_FRAC       : integer := 16;  -- Q16.16 fixed-point
    constant SHADOW_DEPTH : integer := 4;   -- Nested branch shadow stack depth

    -- Macro opcodes (bits 31 downto 28)
    constant OP_NOP       : std_logic_vector(3 downto 0) := "0000";
    constant OP_ADD       : std_logic_vector(3 downto 0) := "0001";
    constant OP_SUB       : std_logic_vector(3 downto 0) := "0010";
    constant OP_LOAD      : std_logic_vector(3 downto 0) := "0011";
    constant OP_STORE     : std_logic_vector(3 downto 0) := "0100";
    constant OP_BRANCH    : std_logic_vector(3 downto 0) := "0101";
    constant OP_LOADI     : std_logic_vector(3 downto 0) := "0110"; -- Load signed 16-bit immediate into rd
    constant OP_RET       : std_logic_vector(3 downto 0) := "0111"; -- Explicit return from shadow stack
    constant OP_MUL_Q     : std_logic_vector(3 downto 0) := "1000"; -- Q16.16 saturated rounded multiply
    constant OP_MAC_Q     : std_logic_vector(3 downto 0) := "1001"; -- Q16.16 multiply-accumulate
    constant OP_CLAMP_Q   : std_logic_vector(3 downto 0) := "1010"; -- Clamp rd to [imm_min, imm_max] or unit
    constant OP_VLOAD     : std_logic_vector(3 downto 0) := "1011"; -- Load 4 SIMD lanes from unified cache
    constant OP_VMUL_Q    : std_logic_vector(3 downto 0) := "1100"; -- 4-lane Q16.16 multiply with scalar rs1
    constant OP_VFMAC_Q   : std_logic_vector(3 downto 0) := "1101"; -- 4-lane Q16.16 fused MAC
    constant OP_HALT      : std_logic_vector(3 downto 0) := "1111"; -- Halt core execution

    -- Loop-until conditions (bits 27 downto 26)
    constant COND_NONE    : std_logic_vector(1 downto 0) := "00"; -- Run once
    constant COND_EQ_ZERO : std_logic_vector(1 downto 0) := "01"; -- Repeat until rd == 0
    constant COND_GE_IMM  : std_logic_vector(1 downto 0) := "10"; -- Repeat until rd >= imm
    constant COND_NE_ZERO : std_logic_vector(1 downto 0) := "11"; -- Repeat until rd /= 0

    type reg_array_t  is array (0 to REG_COUNT - 1)  of signed(DATA_W - 1 downto 0);
    type simd_vec_t   is array (0 to SIMD_LANES - 1) of signed(DATA_W - 1 downto 0);

    type sat_result_t is record
        val : signed(DATA_W - 1 downto 0);
        sat : boolean;
    end record;

    type super_inst_t is record
        macro_a   : std_logic_vector(DATA_W - 1 downto 0);
        macro_b   : std_logic_vector(DATA_W - 1 downto 0);
        cond_mode : std_logic_vector(1 downto 0);
        cond_src  : std_logic; -- '0' = macro_a.rd, '1' = macro_b.rd
        imm       : signed(DATA_W - 1 downto 0);
        valid     : std_logic;
    end record;

    type shadow_entry_t is record
        inst : super_inst_t;
        pc   : unsigned(ADDR_W - 1 downto 0);
    end record;

    type shadow_stack_t is array (0 to SHADOW_DEPTH - 1) of shadow_entry_t;

    -- Assembler helper for 32-bit macro words
    function encode_macro(
        op   : std_logic_vector(3 downto 0);
        cond : std_logic_vector(1 downto 0);
        rd   : natural;
        rs1  : natural;
        rs2  : natural;
        imm  : integer
    ) return std_logic_vector;

    -- Q16.16 saturated & rounded arithmetic helpers
    function sat_add_q(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t;
    function mul_q16(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t;
    function clamp_q16_unit(x : signed(DATA_W - 1 downto 0)) return sat_result_t;
end package spu_pkg;

package body spu_pkg is
    constant MAX_S32    : signed(63 downto 0) := to_signed(2147483647, 64);
    constant MIN_S32    : signed(63 downto 0) := to_signed(-2147483647 - 1, 64);
    constant ONE_Q16    : signed(DATA_W - 1 downto 0) := to_signed(65536, DATA_W);
    constant HALF_Q16_P : signed(63 downto 0) := to_signed(32768, 64);

    function encode_macro(
        op   : std_logic_vector(3 downto 0);
        cond : std_logic_vector(1 downto 0);
        rd   : natural;
        rs1  : natural;
        rs2  : natural;
        imm  : integer
    ) return std_logic_vector is
        variable word : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    begin
        word(31 downto 28) := op;
        word(27 downto 26) := cond;
        word(25 downto 23) := std_logic_vector(to_unsigned(rd mod REG_COUNT, REG_IDX_W));
        word(22 downto 20) := std_logic_vector(to_unsigned(rs1 mod REG_COUNT, REG_IDX_W));
        word(19 downto 17) := std_logic_vector(to_unsigned(rs2 mod REG_COUNT, REG_IDX_W));
        word(15 downto 0)  := std_logic_vector(to_signed(imm, 16));
        return word;
    end function;

    function sat_add_q(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable sum64 : signed(63 downto 0);
        variable res   : sat_result_t;
    begin
        res.sat := false;
        sum64 := resize(a, 64) + resize(b, 64);
        if sum64 > MAX_S32 then
            res.sat := true;
            res.val := signed(MAX_S32(DATA_W - 1 downto 0));
            return res;
        elsif sum64 < MIN_S32 then
            res.sat := true;
            res.val := signed(MIN_S32(DATA_W - 1 downto 0));
            return res;
        end if;
        res.val := resize(sum64, DATA_W);
        return res;
    end function;

    function mul_q16(a, b : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable prod64  : signed(63 downto 0);
        variable rounded : signed(63 downto 0);
        variable scaled  : signed(63 downto 0);
        variable res     : sat_result_t;
    begin
        res.sat := false;
        prod64  := resize(a, 64) * resize(b, 64);
        if prod64 >= 0 then
            rounded := prod64 + HALF_Q16_P;
        else
            rounded := prod64 - HALF_Q16_P;
        end if;
        scaled := shift_right(rounded, Q_FRAC);
        if scaled > MAX_S32 then
            res.sat := true;
            res.val := signed(MAX_S32(DATA_W - 1 downto 0));
            return res;
        elsif scaled < MIN_S32 then
            res.sat := true;
            res.val := signed(MIN_S32(DATA_W - 1 downto 0));
            return res;
        end if;
        res.val := resize(scaled, DATA_W);
        return res;
    end function;

    function clamp_q16_unit(x : signed(DATA_W - 1 downto 0)) return sat_result_t is
        variable res : sat_result_t;
    begin
        res.sat := false;
        if x > ONE_Q16 then
            res.sat := true;
            res.val := ONE_Q16;
            return res;
        elsif x < (-ONE_Q16) then
            res.sat := true;
            res.val := -ONE_Q16;
            return res;
        end if;
        res.val := x;
        return res;
    end function;
end package body spu_pkg;
