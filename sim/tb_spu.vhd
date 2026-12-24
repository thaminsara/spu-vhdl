library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity tb_spu is
end entity tb_spu;

architecture sim of tb_spu is
    signal clk          : std_logic := '0';
    signal rst_n        : std_logic := '0';
    signal ext_we       : std_logic := '0';
    signal ext_addr     : std_logic_vector(ADDR_W - 1 downto 0) := (others => '0');
    signal ext_wdata    : std_logic_vector(DATA_W - 1 downto 0) := (others => '0');
    signal pc_out       : std_logic_vector(ADDR_W - 1 downto 0);
    signal shadow_busy  : std_logic;
    signal shadow_depth : integer range 0 to SHADOW_DEPTH;
    signal cond_met_out : std_logic;
    signal reg0_out     : signed(DATA_W - 1 downto 0);
    signal reg1_out     : signed(DATA_W - 1 downto 0);
    signal reg2_out     : signed(DATA_W - 1 downto 0);
    signal reg3_out     : signed(DATA_W - 1 downto 0);
    signal sim_done     : boolean := false;

    constant CLK_PERIOD : time := 10 ns;
begin
    clk <= not clk after CLK_PERIOD / 2 when not sim_done else '0';

    dut : entity work.spu_top
        port map (
            clk          => clk,
            rst_n        => rst_n,
            ext_we       => ext_we,
            ext_addr     => ext_addr,
            ext_wdata    => ext_wdata,
            pc_out       => pc_out,
            shadow_busy  => shadow_busy,
            shadow_depth => shadow_depth,
            cond_met_out => cond_met_out,
            reg0_out     => reg0_out,
            reg1_out     => reg1_out,
            reg2_out     => reg2_out,
            reg3_out     => reg3_out
        );

    stim : process
        procedure write_word(addr_i : natural; word_i : std_logic_vector(DATA_W - 1 downto 0)) is
        begin
            @(negedge clk);
            ext_we    <= '1';
            ext_addr  <= std_logic_vector(to_unsigned(addr_i, ADDR_W));
            ext_wdata <= word_i;
            @(posedge clk);
            @(negedge clk);
            ext_we <= '0';
        end procedure;
    begin
        -- Program 1 (addrs 0..3): LOADI R0=0, LOADI R1=1, then ADD R0=R0+R1 until R0 >= 5
        write_word(0, encode_macro(OP_LOADI, COND_NONE, 0, 0, 0, 0));
        write_word(1, encode_macro(OP_LOADI, COND_NONE, 1, 0, 0, 1));
        write_word(2, encode_macro(OP_ADD, COND_GE_IMM, 0, 0, 1, 5));
        write_word(3, encode_macro(OP_NOP, COND_NONE, 0, 0, 0, 0));

        -- Program 2 (addrs 4..7): BRANCH to 8 (saves main inst on shadow stack), then NOP
        write_word(4, encode_macro(OP_BRANCH, COND_NONE, 0, 0, 0, 8));
        write_word(5, encode_macro(OP_NOP, COND_NONE, 0, 0, 0, 0));

        -- Branch target (addrs 8..9): LOADI R2=42, RET back to shadowed main inst
        write_word(8, encode_macro(OP_LOADI, COND_NONE, 2, 0, 0, 42));
        write_word(9, encode_macro(OP_RET, COND_NONE, 0, 0, 0, 0));

        -- Data word at addr 20 for LOAD test
        write_word(20, std_logic_vector(to_signed(99, DATA_W)));

        -- Reset release
        rst_n <= '0';
        wait for 3 * CLK_PERIOD;
        @(negedge clk);
        rst_n <= '1';

        -- Run simulation for enough cycles to execute init, condition loop, and branch/return
        for i in 1 to 140 loop
            wait until rising_edge(clk);
            if cond_met_out = '1' then
                report "COND_MET at cycle " & integer'image(i) &
                       " R0=" & integer'image(to_integer(reg0_out)) &
                       " R2=" & integer'image(to_integer(reg2_out)) &
                       " shadow_depth=" & integer'image(shadow_depth);
            end if;
        end loop;

        assert to_integer(reg0_out) >= 5
            report "Expected R0 >= 5 after condition-until-met loop"
            severity error;

        sim_done <= true;
        report "SPU testbench completed." severity note;
        wait;
    end process;
end architecture sim;
