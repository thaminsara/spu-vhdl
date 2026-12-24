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
    signal sat_count    : unsigned(DATA_W - 1 downto 0);
    signal halted_out   : std_logic;
    signal reg0_out     : signed(DATA_W - 1 downto 0);
    signal reg1_out     : signed(DATA_W - 1 downto 0);
    signal reg2_out     : signed(DATA_W - 1 downto 0);
    signal reg3_out     : signed(DATA_W - 1 downto 0);
    signal v0_lane0_out : signed(DATA_W - 1 downto 0);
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
            sat_count    => sat_count,
            halted_out   => halted_out,
            reg0_out     => reg0_out,
            reg1_out     => reg1_out,
            reg2_out     => reg2_out,
            reg3_out     => reg3_out,
            v0_lane0_out => v0_lane0_out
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
        -- Q16.16 simulation test:
        -- R0 = 1.5 (98304), R1 = 0.5 (32768), R2 = MUL_Q(R0, R1) = 0.75 (49152)
        write_word(0, encode_macro(OP_LOADI, COND_NONE, 0, 0, 0, 0));
        write_word(1, encode_macro(OP_LOADI, COND_NONE, 1, 0, 0, 0));
        write_word(2, encode_macro(OP_MUL_Q, COND_NONE, 2, 0, 1, 0));
        write_word(3, encode_macro(OP_HALT,  COND_NONE, 0, 0, 0, 0));

        -- Seed Q16.16 values into unified cache data words 10 & 11
        write_word(10, std_logic_vector(to_signed(98304, DATA_W))); -- 1.5
        write_word(11, std_logic_vector(to_signed(32768, DATA_W))); -- 0.5

        -- Patch macro 0/1 to load from unified cache addresses 10 and 11
        write_word(0, encode_macro(OP_LOAD, COND_NONE, 0, 0, 0, 10));
        write_word(1, encode_macro(OP_LOAD, COND_NONE, 1, 0, 0, 11));

        -- Seed 4-lane SIMD vector data at unified cache words 20..23
        write_word(20, std_logic_vector(to_signed(65536, DATA_W))); -- 1.0
        write_word(21, std_logic_vector(to_signed(32768, DATA_W))); -- 0.5
        write_word(22, std_logic_vector(to_signed(16384, DATA_W))); -- 0.25
        write_word(23, std_logic_vector(to_signed(0,     DATA_W))); -- 0.0

        rst_n <= '0';
        wait for 3 * CLK_PERIOD;
        @(negedge clk);
        rst_n <= '1';

        for i in 1 to 120 loop
            wait until rising_edge(clk);
            exit when halted_out = '1';
        end loop;

        assert halted_out = '1'
            report "Expected SPU core to halt after Q16.16 test"
            severity error;

        assert to_integer(reg2_out) = 49152
            report "Expected R2 = 49152 (0.75 in Q16.16), got " & integer'image(to_integer(reg2_out))
            severity error;

        sim_done <= true;
        report "SPU v2 VHDL testbench passed. R2=" & integer'image(to_integer(reg2_out)) &
               " sat_count=" & integer'image(to_integer(sat_count)) severity note;
        wait;
    end process;
end architecture sim;
