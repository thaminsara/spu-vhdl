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
        shadow_depth : out std_logic_vector(3 downto 0);
        cond_met_out : out std_logic;
        sat_count    : out unsigned(DATA_W - 1 downto 0);
        halted_out   : out std_logic;
        reg0_out     : out signed(DATA_W - 1 downto 0);
        reg1_out     : out signed(DATA_W - 1 downto 0);
        reg2_out     : out signed(DATA_W - 1 downto 0);
        reg3_out     : out signed(DATA_W - 1 downto 0);
        v0_lane0_out : out signed(DATA_W - 1 downto 0)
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
        S_VLOAD_REQ,
        S_VLOAD_WAIT,
        S_STORE_REQ,
        S_HALTED
    );
    signal state : state_t := S_FETCH_A_REQ;

    -- Per-core architectural scalar & 4-lane SIMD registers
    signal regs : reg_array_t := (others => (others => '0'));
    signal v0   : simd_vec_t  := (others => (others => '0'));

    -- Active super-instruction & PC (initialized to avoid metavalues before first pack)
    signal active_inst : super_inst_t := SUPER_INST_ZERO;
    signal pc          : unsigned(ADDR_W - 1 downto 0) := (others => '0');

    -- Nested shadow stack: preserves main super-instructions across branches
    signal shadow_stack : shadow_stack_t := (others => (inst => SUPER_INST_ZERO, pc => (others => '0')));
    signal shadow_sp    : integer range 0 to work.spu_pkg.SHADOW_DEPTH := 0;

    -- Saturation counter for fixed-point simulation telemetry
    signal sat_cnt : unsigned(DATA_W - 1 downto 0) := (others => '0');

    -- Deferred memory operation state for single-port unified cache
    signal load_rd       : integer range 0 to REG_COUNT - 1 := 0;
    signal vload_base    : unsigned(ADDR_W - 1 downto 0) := (others => '0');
    signal vload_idx     : integer range 0 to SIMD_LANES - 1 := 0;
    signal store_addr    : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
    signal store_data    : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal pending_store : std_logic := '0';
    signal br_taken_lat  : std_logic := '0';
    signal br_tgt_lat    : unsigned(ADDR_W - 1 downto 0) := (others => '0');
    signal ret_lat       : std_logic := '0';
    signal cond_rd_lat   : integer range 0 to REG_COUNT - 1 := 0;
    signal cond_is_load  : std_logic := '0';

    function safe_slv_to_int(slv : std_logic_vector) return integer is
    begin
        for i in slv'range loop
            if slv(i) /= '0' and slv(i) /= '1' then
                return 0;
            end if;
        end loop;
        return to_integer(unsigned(slv));
    end function;

    function safe_slv_to_signed(slv : std_logic_vector) return signed is
        variable res : signed(slv'range) := (others => '0');
    begin
        for i in slv'range loop
            if slv(i) /= '0' and slv(i) /= '1' then
                return res;
            end if;
        end loop;
        return signed(slv);
    end function;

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
    shadow_depth <= std_logic_vector(to_unsigned(shadow_sp, 4));
    sat_count    <= sat_cnt;
    halted_out   <= '1' when state = S_HALTED else '0';
    reg0_out     <= regs(0);
    reg1_out     <= regs(1);
    reg2_out     <= regs(2);
    reg3_out     <= regs(3);
    v0_lane0_out <= v0(0);

    process (clk, rst_n)
        variable op_a, op_b       : std_logic_vector(3 downto 0);
        variable rd_a, rs1_a, rs2_a : integer;
        variable rd_b, rs1_b, rs2_b : integer;
        variable imm_a, imm_b     : signed(DATA_W - 1 downto 0);
        variable regs_next        : reg_array_t;
        variable v0_next          : simd_vec_t;
        variable sat_res, mac_res : sat_result_t;
        variable sat_hits         : natural;
        variable br_taken         : boolean;
        variable br_target        : unsigned(ADDR_W - 1 downto 0);
        variable ret_req          : boolean;
        variable halt_req         : boolean;
        variable has_load         : boolean;
        variable has_vload        : boolean;
        variable has_store        : boolean;
        variable check_reg        : integer;
        variable check_val        : signed(DATA_W - 1 downto 0);
        variable met              : boolean;
    begin
        if rst_n = '0' then
            state         <= S_FETCH_A_REQ;
            pc            <= (others => '0');
            regs          <= (others => (others => '0'));
            v0            <= (others => (others => '0'));
            active_inst   <= SUPER_INST_ZERO;
            shadow_stack  <= (others => (inst => SUPER_INST_ZERO, pc => (others => '0')));
            shadow_sp     <= 0;
            sat_cnt       <= (others => '0');
            fetch_req     <= '0';
            pack_flush    <= '0';
            cache_we      <= '0';
            cond_met_out  <= '0';
            pending_store <= '0';
            br_taken_lat  <= '0';
            ret_lat       <= '0';
            cond_is_load  <= '0';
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
                    fetch_req <= '1';
                    state     <= S_FETCH_B_REQ;

                when S_FETCH_B_REQ =>
                    cache_addr <= std_logic_vector(pc + 1);
                    state      <= S_FETCH_B_WAIT;

                when S_FETCH_B_WAIT =>
                    fetch_req <= '1';
                    state     <= S_WAIT_PACK;

                when S_WAIT_PACK =>
                    if super_ready = '1' and super_in.valid = '1' then
                        active_inst <= super_in;
                        state       <= S_EXEC;
                    end if;

                when S_EXEC =>
                    regs_next := regs;
                    v0_next   := v0;
                    sat_hits  := 0;
                    br_taken  := false;
                    br_target := (others => '0');
                    ret_req   := false;
                    halt_req  := false;
                    has_load  := false;
                    has_vload := false;
                    has_store := false;

                    op_a  := active_inst.macro_a(31 downto 28);
                    rd_a  := safe_slv_to_int(active_inst.macro_a(25 downto 23)) mod REG_COUNT;
                    rs1_a := safe_slv_to_int(active_inst.macro_a(22 downto 20)) mod REG_COUNT;
                    rs2_a := safe_slv_to_int(active_inst.macro_a(19 downto 17)) mod REG_COUNT;
                    imm_a := resize(signed(active_inst.macro_a(15 downto 0)), DATA_W);

                    op_b  := active_inst.macro_b(31 downto 28);
                    rd_b  := safe_slv_to_int(active_inst.macro_b(25 downto 23)) mod REG_COUNT;
                    rs1_b := safe_slv_to_int(active_inst.macro_b(22 downto 20)) mod REG_COUNT;
                    rs2_b := safe_slv_to_int(active_inst.macro_b(19 downto 17)) mod REG_COUNT;
                    imm_b := resize(signed(active_inst.macro_b(15 downto 0)), DATA_W);

                    -- Execute macro A
                    case op_a is
                        when OP_ADD =>
                            sat_res := sat_add_q(regs_next(rs1_a), regs_next(rs2_a));
                            regs_next(rd_a) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_SUB =>
                            sat_res := sat_add_q(regs_next(rs1_a), -imm_a);
                            regs_next(rd_a) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_LOADI =>
                            regs_next(rd_a) := imm_a;
                        when OP_MUL_Q =>
                            sat_res := mul_q16(regs_next(rs1_a), regs_next(rs2_a));
                            regs_next(rd_a) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_MAC_Q =>
                            sat_res := mul_q16(regs_next(rs1_a), regs_next(rs2_a));
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                            mac_res := sat_add_q(regs_next(rd_a), sat_res.val);
                            if mac_res.sat then sat_hits := sat_hits + 1; end if;
                            regs_next(rd_a) := mac_res.val;
                        when OP_CLAMP_Q =>
                            sat_res := clamp_q16_unit(regs_next(rs1_a));
                            regs_next(rd_a) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_LOAD =>
                            has_load   := true;
                            load_rd    <= rd_a;
                            cache_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_a(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                        when OP_VLOAD =>
                            has_vload  := true;
                            vload_base <= to_unsigned(safe_slv_to_int(active_inst.macro_a(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W);
                            vload_idx  <= 0;
                            cache_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_a(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                        when OP_STORE =>
                            has_store  := true;
                            store_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_a(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                            store_data <= std_logic_vector(regs_next(rd_a));
                        when OP_VMUL_Q =>
                            for i in 0 to SIMD_LANES - 1 loop
                                sat_res := mul_q16(v0_next(i), regs_next(rs1_a));
                                v0_next(i) := sat_res.val;
                                if sat_res.sat then sat_hits := sat_hits + 1; end if;
                            end loop;
                        when OP_VFMAC_Q =>
                            for i in 0 to SIMD_LANES - 1 loop
                                sat_res := mul_q16(regs_next(rs1_a), regs_next(rs2_a));
                                if sat_res.sat then sat_hits := sat_hits + 1; end if;
                                mac_res := sat_add_q(v0_next(i), sat_res.val);
                                v0_next(i) := mac_res.val;
                                if mac_res.sat then sat_hits := sat_hits + 1; end if;
                            end loop;
                        when OP_BRANCH =>
                            br_taken  := true;
                            br_target := to_unsigned(safe_slv_to_int(active_inst.macro_a(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W);
                        when OP_RET =>
                            ret_req := true;
                        when OP_HALT =>
                            halt_req := true;
                        when others => null;
                    end case;

                    -- Execute macro B
                    case op_b is
                        when OP_ADD =>
                            sat_res := sat_add_q(regs_next(rs1_b), regs_next(rs2_b));
                            regs_next(rd_b) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_SUB =>
                            sat_res := sat_add_q(regs_next(rs1_b), -imm_b);
                            regs_next(rd_b) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_LOADI =>
                            regs_next(rd_b) := imm_b;
                        when OP_MUL_Q =>
                            sat_res := mul_q16(regs_next(rs1_b), regs_next(rs2_b));
                            regs_next(rd_b) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_MAC_Q =>
                            sat_res := mul_q16(regs_next(rs1_b), regs_next(rs2_b));
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                            mac_res := sat_add_q(regs_next(rd_b), sat_res.val);
                            if mac_res.sat then sat_hits := sat_hits + 1; end if;
                            regs_next(rd_b) := mac_res.val;
                        when OP_CLAMP_Q =>
                            sat_res := clamp_q16_unit(regs_next(rs1_b));
                            regs_next(rd_b) := sat_res.val;
                            if sat_res.sat then sat_hits := sat_hits + 1; end if;
                        when OP_LOAD =>
                            has_load   := true;
                            load_rd    <= rd_b;
                            cache_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_b(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                        when OP_VLOAD =>
                            has_vload  := true;
                            vload_base <= to_unsigned(safe_slv_to_int(active_inst.macro_b(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W);
                            vload_idx  <= 0;
                            cache_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_b(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                        when OP_STORE =>
                            has_store  := true;
                            store_addr <= std_logic_vector(to_unsigned(safe_slv_to_int(active_inst.macro_b(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W));
                            store_data <= std_logic_vector(regs_next(rd_b));
                        when OP_VMUL_Q =>
                            for i in 0 to SIMD_LANES - 1 loop
                                sat_res := mul_q16(v0_next(i), regs_next(rs1_b));
                                v0_next(i) := sat_res.val;
                                if sat_res.sat then sat_hits := sat_hits + 1; end if;
                            end loop;
                        when OP_VFMAC_Q =>
                            for i in 0 to SIMD_LANES - 1 loop
                                sat_res := mul_q16(regs_next(rs1_b), regs_next(rs2_b));
                                if sat_res.sat then sat_hits := sat_hits + 1; end if;
                                mac_res := sat_add_q(v0_next(i), sat_res.val);
                                v0_next(i) := mac_res.val;
                                if mac_res.sat then sat_hits := sat_hits + 1; end if;
                            end loop;
                        when OP_BRANCH =>
                            br_taken  := true;
                            br_target := to_unsigned(safe_slv_to_int(active_inst.macro_b(ADDR_W - 1 downto 0)) mod CACHE_WORDS, ADDR_W);
                        when OP_RET =>
                            ret_req := true;
                        when OP_HALT =>
                            halt_req := true;
                        when others => null;
                    end case;

                    if active_inst.cond_src = '1' then
                        check_reg := rd_b;
                    else
                        check_reg := rd_a;
                    end if;
                    check_val := regs_next(check_reg);

                    regs          <= regs_next;
                    v0            <= v0_next;
                    sat_cnt       <= sat_cnt + to_unsigned(sat_hits, DATA_W);
                    pending_store <= '1' when has_store else '0';
                    br_taken_lat  <= '1' when br_taken else '0';
                    br_tgt_lat    <= br_target;
                    ret_lat       <= '1' when ret_req else '0';
                    cond_rd_lat   <= check_reg;
                    cond_is_load  <= '1' when has_load else '0';

                    if halt_req then
                        state <= S_HALTED;
                    elsif has_vload then
                        state <= S_VLOAD_REQ;
                    elsif has_load then
                        state <= S_LOAD_REQ;
                    elsif has_store then
                        cache_addr  <= store_addr;
                        cache_wdata <= store_data;
                        cache_we    <= '1';
                        state       <= S_STORE_REQ;
                    else
                        met := cond_is_met(active_inst.cond_mode, check_val, active_inst.imm);

                        if br_taken then
                            if shadow_sp < work.spu_pkg.SHADOW_DEPTH then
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
                    regs(load_rd) <= safe_slv_to_signed(cache_rdata);
                    if pending_store = '1' then
                        cache_addr  <= store_addr;
                        cache_wdata <= store_data;
                        cache_we    <= '1';
                        state       <= S_STORE_REQ;
                    else
                        if cond_is_load = '1' and cond_rd_lat = load_rd then
                            check_val := safe_slv_to_signed(cache_rdata);
                        else
                            check_val := regs(cond_rd_lat);
                        end if;
                        met := cond_is_met(active_inst.cond_mode, check_val, active_inst.imm);

                        if br_taken_lat = '1' then
                            if shadow_sp < work.spu_pkg.SHADOW_DEPTH then
                                shadow_stack(shadow_sp).inst <= active_inst;
                                shadow_stack(shadow_sp).pc   <= pc + 2;
                                shadow_sp                    <= shadow_sp + 1;
                            end if;
                            pc         <= br_tgt_lat;
                            pack_flush <= '1';
                            state      <= S_FETCH_A_REQ;
                        elsif ret_lat = '1' and shadow_sp > 0 then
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

                when S_VLOAD_REQ =>
                    state <= S_VLOAD_WAIT;

                when S_VLOAD_WAIT =>
                    v0(vload_idx) <= safe_slv_to_signed(cache_rdata);
                    if vload_idx < SIMD_LANES - 1 then
                        vload_idx  <= vload_idx + 1;
                        cache_addr <= std_logic_vector(vload_base + to_unsigned(vload_idx + 1, ADDR_W));
                        state      <= S_VLOAD_REQ;
                    else
                        met := cond_is_met(active_inst.cond_mode, regs(cond_rd_lat), active_inst.imm);
                        if br_taken_lat = '1' then
                            if shadow_sp < work.spu_pkg.SHADOW_DEPTH then
                                shadow_stack(shadow_sp).inst <= active_inst;
                                shadow_stack(shadow_sp).pc   <= pc + 2;
                                shadow_sp                    <= shadow_sp + 1;
                            end if;
                            pc         <= br_tgt_lat;
                            pack_flush <= '1';
                            state      <= S_FETCH_A_REQ;
                        elsif ret_lat = '1' and shadow_sp > 0 then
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

                when S_STORE_REQ =>
                    met := cond_is_met(active_inst.cond_mode, regs(cond_rd_lat), active_inst.imm);
                    if br_taken_lat = '1' then
                        if shadow_sp < work.spu_pkg.SHADOW_DEPTH then
                            shadow_stack(shadow_sp).inst <= active_inst;
                            shadow_stack(shadow_sp).pc   <= pc + 2;
                            shadow_sp                    <= shadow_sp + 1;
                        end if;
                        pc         <= br_tgt_lat;
                        pack_flush <= '1';
                        state      <= S_FETCH_A_REQ;
                    elsif ret_lat = '1' and shadow_sp > 0 then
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

                when S_HALTED =>
                    null;
            end case;
        end if;
    end process;
end architecture rtl;
