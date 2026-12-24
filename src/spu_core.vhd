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
        pack_flush   : out std_logic;
        cache_we     : out std_logic;
        cache_addr   : out std_logic_vector(ADDR_W - 1 downto 0);
        cache_wdata  : out std_logic_vector(DATA_W - 1 downto 0);
        -- Status & debug outputs
        pc_out       : out std_logic_vector(ADDR_W - 1 downto 0);
        shadow_busy  : out std_logic;
        shadow_depth : out integer range 0 to SHADOW_DEPTH;
        cond_met_out : out std_logic;
        reg0_out     : out signed(DATA_W - 1 downto 0);
        reg1_out     : out signed(DATA_W - 1 downto 0);
        reg2_out     : out signed(DATA_W - 1 downto 0);
        reg3_out     : out signed(DATA_W - 1 downto 0)
    );
end entity spu_core;

architecture rtl of spu_core is
    type state_t is (
        S_FETCH_A_REQ,
        S_FETCH_A_WAIT,
        S_FETCH_B_REQ,
        S_FETCH_B_WAIT,
        S_WAIT_PACK,
        S_EXEC,
        S_LOAD_REQ,
        S_LOAD_WAIT,
        S_STORE_REQ
    );
    signal state : state_t := S_FETCH_A_REQ;

    -- Per-core architectural registers
    signal regs : reg_array_t := (others => (others => '0'));

    -- Active super-instruction & PC
    signal active_inst : super_inst_t;
    signal pc          : unsigned(ADDR_W - 1 downto 0) := (others => '0');

    -- Nested shadow stack: preserves main super-instructions across branches
    signal shadow_stack : shadow_stack_t;
    signal shadow_sp    : integer range 0 to SHADOW_DEPTH := 0;

    -- Deferred memory operation state for single-port unified cache
    signal load_rd      : integer range 0 to REG_COUNT - 1 := 0;
    signal load_addr    : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
    signal store_addr   : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
    signal store_data   : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal pending_load : std_logic := '0';
    signal pending_store: std_logic := '0';
    signal br_taken_lat : std_logic := '0';
    signal br_tgt_lat   : unsigned(ADDR_W - 1 downto 0) := (others => '0');
    signal ret_lat      : std_logic := '0';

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
begin
    pc_out       <= std_logic_vector(pc);
    shadow_busy  <= '1' when shadow_sp > 0 else '0';
    shadow_depth <= shadow_sp;
    reg0_out     <= regs(0);
    reg1_out     <= regs(1);
    reg2_out     <= regs(2);
    reg3_out     <= regs(3);

    process (clk, rst_n)
        variable op_a, op_b       : std_logic_vector(3 downto 0);
        variable rd_a, rs1_a, rs2_a : integer;
        variable rd_b, rs1_b, rs2_b : integer;
        variable imm_a, imm_b     : signed(DATA_W - 1 downto 0);
        variable regs_next        : reg_array_t;
        variable br_taken         : boolean;
        variable br_target        : unsigned(ADDR_W - 1 downto 0);
        variable ret_req          : boolean;
        variable has_load         : boolean;
        variable has_store        : boolean;
        variable met              : boolean;
    begin
        if rst_n = '0' then
            state         <= S_FETCH_A_REQ;
            pc            <= (others => '0');
            regs          <= (others => (others => '0'));
            shadow_sp     <= 0;
            fetch_req     <= '0';
            pack_flush    <= '0';
            cache_we      <= '0';
            cond_met_out  <= '0';
            pending_load  <= '0';
            pending_store <= '0';
            br_taken_lat  <= '0';
            ret_lat       <= '0';
        elsif rising_edge(clk) then
            fetch_req    <= '0';
            pack_flush   <= '0';
            cache_we     <= '0';
            cond_met_out <= '0';

            case state is
                when S_FETCH_A_REQ =>
                    cache_addr <= std_logic_vector(pc);
                    state      <= S_FETCH_A_WAIT;

                when S_FETCH_A_WAIT =>
                    fetch_req <= '1'; -- cache_rdata now holds mem[pc]
                    state     <= S_FETCH_B_REQ;

                when S_FETCH_B_REQ =>
                    cache_addr <= std_logic_vector(pc + 1);
                    state      <= S_FETCH_B_WAIT;

                when S_FETCH_B_WAIT =>
                    fetch_req <= '1'; -- cache_rdata now holds mem[pc+1]
                    state     <= S_WAIT_PACK;

                when S_WAIT_PACK =>
                    if super_ready = '1' and super_in.valid = '1' then
                        active_inst <= super_in;
                        state       <= S_EXEC;
                    end if;

                when S_EXEC =>
                    regs_next := regs;
                    br_taken  := false;
                    br_target := (others => '0');
                    ret_req   := false;
                    has_load  := false;
                    has_store := false;

                    op_a  := active_inst.macro_a(31 downto 28);
                    rd_a  := to_integer(unsigned(active_inst.macro_a(25 downto 23)));
                    rs1_a := to_integer(unsigned(active_inst.macro_a(22 downto 20)));
                    rs2_a := to_integer(unsigned(active_inst.macro_a(19 downto 17)));
                    imm_a := resize(signed(active_inst.macro_a(15 downto 0)), DATA_W);

                    op_b  := active_inst.macro_b(31 downto 28);
                    rd_b  := to_integer(unsigned(active_inst.macro_b(25 downto 23)));
                    rs1_b := to_integer(unsigned(active_inst.macro_b(22 downto 20)));
                    rs2_b := to_integer(unsigned(active_inst.macro_b(19 downto 17)));
                    imm_b := resize(signed(active_inst.macro_b(15 downto 0)), DATA_W);

                    -- Execute macro A
                    case op_a is
                        when OP_ADD    => regs_next(rd_a) := regs_next(rs1_a) + regs_next(rs2_a);
                        when OP_SUB    => regs_next(rd_a) := regs_next(rs1_a) - imm_a;
                        when OP_LOADI  => regs_next(rd_a) := imm_a;
                        when OP_LOAD   =>
                            has_load  := true;
                            load_rd   := rd_a;
                            load_addr <= std_logic_vector(resize(unsigned(active_inst.macro_a(ADDR_W - 1 downto 0)), ADDR_W));
                        when OP_STORE  =>
                            has_store  := true;
                            store_addr <= std_logic_vector(resize(unsigned(active_inst.macro_a(ADDR_W - 1 downto 0)), ADDR_W));
                            store_data <= std_logic_vector(regs_next(rd_a));
                        when OP_BRANCH =>
                            br_taken  := true;
                            br_target := resize(unsigned(active_inst.macro_a(ADDR_W - 1 downto 0)), ADDR_W);
                        when OP_RET    =>
                            ret_req := true;
                        when others    => null;
                    end case;

                    -- Execute macro B
                    case op_b is
                        when OP_ADD    => regs_next(rd_b) := regs_next(rs1_b) + regs_next(rs2_b);
                        when OP_SUB    => regs_next(rd_b) := regs_next(rs1_b) - imm_b;
                        when OP_LOADI  => regs_next(rd_b) := imm_b;
                        when OP_LOAD   =>
                            has_load  := true;
                            load_rd   := rd_b;
                            load_addr <= std_logic_vector(resize(unsigned(active_inst.macro_b(ADDR_W - 1 downto 0)), ADDR_W));
                        when OP_STORE  =>
                            has_store  := true;
                            store_addr <= std_logic_vector(resize(unsigned(active_inst.macro_b(ADDR_W - 1 downto 0)), ADDR_W));
                            store_data <= std_logic_vector(regs_next(rd_b));
                        when OP_BRANCH =>
                            br_taken  := true;
                            br_target := resize(unsigned(active_inst.macro_b(ADDR_W - 1 downto 0)), ADDR_W);
                        when OP_RET    =>
                            ret_req := true;
                        when others    => null;
                    end case;

                    regs         <= regs_next;
                    pending_load <= '1' when has_load else '0';
                    pending_store<= '1' when has_store else '0';
                    br_taken_lat <= '1' when br_taken else '0';
                    br_tgt_lat   <= br_target;
                    ret_lat      <= '1' when ret_req else '0';

                    if has_load then
                        cache_addr <= load_addr;
                        state      <= S_LOAD_REQ;
                    elsif has_store then
                        cache_addr  <= store_addr;
                        cache_wdata <= store_data;
                        cache_we    <= '1';
                        state       <= S_STORE_REQ;
                    else
                        met := cond_is_met(active_inst.cond_mode, regs_next(rd_a), active_inst.imm);

                        if br_taken then
                            if shadow_sp < SHADOW_DEPTH then
                                shadow_stack(shadow_sp).inst <= active_inst;
                                shadow_stack(shadow_sp).pc   <= pc + 2;
                                shadow_sp                    <= shadow_sp + 1;
                            end if;
                            pc         <= br_target;
                            pack_flush <= '1';
                            state      <= S_FETCH_A_REQ;
                        elsif ret_req and shadow_sp > 0 then
                            active_inst <= shadow_stack(shadow_sp - 1).inst;
                            pc          <= shadow_stack(shadow_sp - 1).pc;
                            shadow_sp   <= shadow_sp - 1;
                            pack_flush  <= '1';
                            state       <= S_EXEC;
                        elsif not met then
                            state <= S_EXEC;
                        else
                            cond_met_out <= '1';
                            if shadow_sp > 0 then
                                active_inst <= shadow_stack(shadow_sp - 1).inst;
                                pc          <= shadow_stack(shadow_sp - 1).pc;
                                shadow_sp   <= shadow_sp - 1;
                                pack_flush  <= '1';
                                state       <= S_EXEC;
                            else
                                pc    <= pc + 2;
                                state <= S_FETCH_A_REQ;
                            end if;
                        end if;
                    end if;

                when S_LOAD_REQ =>
                    state <= S_LOAD_WAIT;

                when S_LOAD_WAIT =>
                    regs(load_rd) <= signed(cache_rdata);
                    if pending_store = '1' then
                        cache_addr  <= store_addr;
                        cache_wdata <= store_data;
                        cache_we    <= '1';
                        state       <= S_STORE_REQ;
                    else
                        met := cond_is_met(active_inst.cond_mode, signed(cache_rdata), active_inst.imm);
                        if br_taken_lat = '1' then
                            if shadow_sp < SHADOW_DEPTH then
                                shadow_stack(shadow_sp).inst <= active_inst;
                                shadow_stack(shadow_sp).pc   <= pc + 2;
                                shadow_sp                    <= shadow_sp + 1;
                            end if;
                            pc         <= br_tgt_lat;
                            pack_flush <= '1';
                            state      <= S_FETCH_A_REQ;
                        elsif not met then
                            state <= S_EXEC;
                        else
                            cond_met_out <= '1';
                            pc           <= pc + 2;
                            state        <= S_FETCH_A_REQ;
                        end if;
                    end if;

                when S_STORE_REQ =>
                    met := cond_is_met(active_inst.cond_mode, regs(to_integer(unsigned(active_inst.macro_a(25 downto 23)))), active_inst.imm);
                    if br_taken_lat = '1' then
                        if shadow_sp < SHADOW_DEPTH then
                            shadow_stack(shadow_sp).inst <= active_inst;
                            shadow_stack(shadow_sp).pc   <= pc + 2;
                            shadow_sp                    <= shadow_sp + 1;
                        end if;
                        pc         <= br_tgt_lat;
                        pack_flush <= '1';
                        state      <= S_FETCH_A_REQ;
                    elsif not met then
                        state <= S_EXEC;
                    else
                        cond_met_out <= '1';
                        pc           <= pc + 2;
                        state        <= S_FETCH_A_REQ;
                    end if;
            end case;
        end if;
    end process;
end architecture rtl;
