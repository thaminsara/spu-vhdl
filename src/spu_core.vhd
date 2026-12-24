library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity spu_core is
    port (
        clk          : in  std_logic;
        rst_n        : in  std_logic;
        super_in     : in  super_inst_t;
        super_ready  : in  std_logic;
        cache_rdata  : in  std_logic_vector(DATA_W - 1 downto 0);
        -- Fetch / memory interface to unified cache
        fetch_req    : out std_logic;
        cache_we     : out std_logic;
        cache_addr   : out std_logic_vector(ADDR_W - 1 downto 0);
        cache_wdata  : out std_logic_vector(DATA_W - 1 downto 0);
        -- Status outputs
        pc_out       : out std_logic_vector(ADDR_W - 1 downto 0);
        shadow_busy  : out std_logic;
        cond_met_out : out std_logic
    );
end entity spu_core;

architecture rtl of spu_core is
    type state_t is (S_FETCH_A, S_FETCH_B, S_WAIT_PACK, S_EXEC);
    signal state : state_t := S_FETCH_A;

    -- Per-core architectural registers
    signal regs : reg_array_t := (others => (others => '0'));

    -- Active super-instruction & PC
    signal active_inst : super_inst_t;
    signal pc          : unsigned(ADDR_W - 1 downto 0) := (others => '0');

    -- Shadow registers: preserve main super-instruction across a branch
    signal shadow_inst   : super_inst_t;
    signal shadow_pc     : unsigned(ADDR_W - 1 downto 0) := (others => '0');
    signal shadow_active : std_logic := '0';

    function cond_is_met(
        mode : std_logic_vector(1 downto 0);
        val  : signed(DATA_W - 1 downto 0);
        imm  : signed(DATA_W - 1 downto 0)
    ) return boolean is
    begin
        case mode is
            when COND_NONE    => return true;
            when COND_EQ_ZERO => return (val = 0);
            when COND_GE_IMM  => return (val >= imm);
            when COND_NE_ZERO => return (val /= 0);
            when others       => return true;
        end case;
    end function;

    procedure exec_macro(
        constant m       : in    std_logic_vector(DATA_W - 1 downto 0);
        signal   r       : inout reg_array_t;
        signal   c_we    : out   std_logic;
        signal   c_addr  : out   std_logic_vector(ADDR_W - 1 downto 0);
        signal   c_wdata : out   std_logic_vector(DATA_W - 1 downto 0);
        variable branch_taken  : out boolean;
        variable branch_target : out unsigned(ADDR_W - 1 downto 0)
    ) is
        variable op  : std_logic_vector(3 downto 0);
        variable rd  : integer;
        variable rs1 : integer;
        variable rs2 : integer;
        variable imm : signed(DATA_W - 1 downto 0);
    begin
        op  := m(31 downto 28);
        rd  := to_integer(unsigned(m(25 downto 23)));
        rs1 := to_integer(unsigned(m(22 downto 20)));
        rs2 := to_integer(unsigned(m(19 downto 17)));
        imm := resize(signed(m(15 downto 0)), DATA_W);

        c_we          <= '0';
        branch_taken  := false;
        branch_target := (others => '0');

        case op is
            when OP_ADD =>
                r(rd) <= r(rs1) + r(rs2);
            when OP_SUB =>
                r(rd) <= r(rs1) - imm;
            when OP_LOAD =>
                c_addr <= std_logic_vector(resize(unsigned(m(ADDR_W - 1 downto 0)), ADDR_W));
                r(rd)  <= signed(cache_rdata);
            when OP_STORE =>
                c_we    <= '1';
                c_addr  <= std_logic_vector(resize(unsigned(m(ADDR_W - 1 downto 0)), ADDR_W));
                c_wdata <= std_logic_vector(r(rd));
            when OP_BRANCH =>
                branch_taken  := true;
                branch_target := resize(unsigned(m(ADDR_W - 1 downto 0)), ADDR_W);
            when others =>
                null;
        end case;
    end procedure;
begin
    pc_out      <= std_logic_vector(pc);
    shadow_busy <= shadow_active;

    process (clk, rst_n)
        variable br_a_taken, br_b_taken : boolean;
        variable br_a_target, br_b_target : unsigned(ADDR_W - 1 downto 0);
        variable check_reg : integer;
        variable met : boolean;
    begin
        if rst_n = '0' then
            state         <= S_FETCH_A;
            pc            <= (others => '0');
            regs          <= (others => (others => '0'));
            shadow_active <= '0';
            fetch_req     <= '0';
            cache_we      <= '0';
            cond_met_out  <= '0';
        elsif rising_edge(clk) then
            fetch_req    <= '0';
            cache_we     <= '0';
            cond_met_out <= '0';

            case state is
                when S_FETCH_A =>
                    cache_addr <= std_logic_vector(pc);
                    fetch_req  <= '1';
                    state      <= S_FETCH_B;

                when S_FETCH_B =>
                    cache_addr <= std_logic_vector(pc + 1);
                    fetch_req  <= '1';
                    state      <= S_WAIT_PACK;

                when S_WAIT_PACK =>
                    if super_ready = '1' and super_in.valid = '1' then
                        active_inst <= super_in;
                        state       <= S_EXEC;
                    end if;

                when S_EXEC =>
                    exec_macro(active_inst.macro_a, regs, cache_we, cache_addr, cache_wdata, br_a_taken, br_a_target);
                    exec_macro(active_inst.macro_b, regs, cache_we, cache_addr, cache_wdata, br_b_taken, br_b_target);

                    check_reg := to_integer(unsigned(active_inst.macro_a(25 downto 23)));
                    met := cond_is_met(active_inst.cond_mode, regs(check_reg), active_inst.imm);

                    if br_a_taken or br_b_taken then
                        if shadow_active = '0' then
                            shadow_inst   <= active_inst;
                            shadow_pc     <= pc + 2;
                            shadow_active <= '1';
                        end if;
                        if br_a_taken then
                            pc <= br_a_target;
                        else
                            pc <= br_b_target;
                        end if;
                        state <= S_FETCH_A;
                    elsif not met then
                        state <= S_EXEC;
                    else
                        cond_met_out <= '1';
                        if shadow_active = '1' then
                            active_inst   <= shadow_inst;
                            pc            <= shadow_pc;
                            shadow_active <= '0';
                            state         <= S_EXEC;
                        else
                            pc    <= pc + 2;
                            state <= S_FETCH_A;
                        end if;
                    end if;
            end case;
        end if;
    end process;
end architecture rtl;
