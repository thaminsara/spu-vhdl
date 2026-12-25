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
        super_ready : out std_logic;
        pack_busy   : out std_logic
    );
end entity instruction_packager;

architecture rtl of instruction_packager is
    signal slot_a      : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal slot_a_val  : std_logic := '0';
    signal slot_b      : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal slot_b_val  : std_logic := '0';
    signal super_reg   : super_inst_t := SUPER_INST_ZERO;
    signal ready_reg   : std_logic := '0';

    function sanitize_slv(s : std_logic_vector) return std_logic_vector is
        variable r : std_logic_vector(s'range) := (others => '0');
    begin
        for i in s'range loop
            if s(i) = '0' or s(i) = '1' then
                r(i) := s(i);
            else
                r(i) := '0';
            end if;
        end loop;
        return r;
    end function;
begin
    super_out   <= super_reg;
    super_ready <= ready_reg;
    pack_busy   <= slot_a_val or slot_b_val or ready_reg;

    process (clk, rst_n)
        variable op_a      : std_logic_vector(3 downto 0);
        variable op_b      : std_logic_vector(3 downto 0);
        variable clean_a   : std_logic_vector(DATA_W - 1 downto 0);
        variable clean_b   : std_logic_vector(DATA_W - 1 downto 0);
        variable clean_imm : std_logic_vector(15 downto 0);
    begin
        if rst_n = '0' then
            slot_a     <= (others => '0');
            slot_a_val <= '0';
            slot_b     <= (others => '0');
            slot_b_val <= '0';
            super_reg  <= SUPER_INST_ZERO;
            ready_reg  <= '0';
        elsif rising_edge(clk) then
            if flush = '1' then
                slot_a_val      <= '0';
                slot_b_val      <= '0';
                ready_reg       <= '0';
                super_reg.valid <= '0';
            else
                if ready_reg = '1' then
                    ready_reg       <= '0';
                    super_reg.valid <= '0';
                end if;

                if macro_valid = '1' then
                    clean_b := sanitize_slv(macro_in);
                    if slot_a_val = '0' then
                        slot_a     <= clean_b;
                        slot_a_val <= '1';
                    elsif slot_b_val = '0' then
                        clean_a := sanitize_slv(slot_a);
                        op_a    := clean_a(31 downto 28);
                        op_b    := clean_b(31 downto 28);

                        super_reg.macro_a <= clean_a;
                        super_reg.macro_b <= clean_b;
                        super_reg.valid   <= '1';

                        if op_b = OP_HALT or op_b = OP_BRANCH or op_b = OP_RET then
                            super_reg.cond_mode <= sanitize_slv(clean_b(27 downto 26));
                            super_reg.cond_src  <= '1';
                            clean_imm           := sanitize_slv(clean_b(15 downto 0));
                            super_reg.imm       <= resize(signed(clean_imm), DATA_W);
                        else
                            super_reg.cond_mode <= sanitize_slv(clean_a(27 downto 26));
                            super_reg.cond_src  <= '0';
                            clean_imm           := sanitize_slv(clean_a(15 downto 0));
                            super_reg.imm       <= resize(signed(clean_imm), DATA_W);
                        end if;

                        ready_reg  <= '1';
                        slot_a_val <= '0';
                        slot_b_val <= '0';
                    end if;
                end if;
            end if;
        end if;
    end process;
end architecture rtl;
