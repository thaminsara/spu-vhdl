library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity spu_top is
    port (
        clk          : in  std_logic;
        rst_n        : in  std_logic;
        ext_we       : in  std_logic;
        ext_addr     : in  std_logic_vector(ADDR_W - 1 downto 0);
        ext_wdata    : in  std_logic_vector(DATA_W - 1 downto 0);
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
end entity spu_top;

architecture rtl of spu_top is
    signal core_fetch_req   : std_logic;
    signal core_pack_flush  : std_logic;
    signal core_cache_we    : std_logic;
    signal core_cache_addr  : std_logic_vector(ADDR_W - 1 downto 0);
    signal core_cache_wdata : std_logic_vector(DATA_W - 1 downto 0);
    signal cache_rdata      : std_logic_vector(DATA_W - 1 downto 0);

    signal pack_macro_in    : std_logic_vector(DATA_W - 1 downto 0);
    signal pack_macro_val   : std_logic;
    signal super_bus        : super_inst_t;
    signal super_ready      : std_logic;
    signal pack_busy        : std_logic;

    signal cache_we_mux     : std_logic;
    signal cache_addr_mux   : std_logic_vector(ADDR_W - 1 downto 0);
    signal cache_wdata_mux  : std_logic_vector(DATA_W - 1 downto 0);
begin
    cache_we_mux    <= ext_we when rst_n = '0' else core_cache_we;
    cache_addr_mux  <= ext_addr when rst_n = '0' else core_cache_addr;
    cache_wdata_mux <= ext_wdata when rst_n = '0' else core_cache_wdata;

    u_cache : entity work.unified_cache
        port map (
            clk   => clk,
            we    => cache_we_mux,
            addr  => cache_addr_mux,
            wdata => cache_wdata_mux,
            rdata => cache_rdata
        );

    -- unified_cache registers rdata on rising_edge(clk) from addr.
    -- In spu_core:
    --   Cycle T:   S_FETCH_*_REQ  sets cache_addr <= addr, moves to S_FETCH_*_WAIT
    --   Cycle T+1: S_FETCH_*_WAIT asserts fetch_req <= '1', moves to S_FETCH_B_REQ / S_WAIT_PACK
    --   At rising_edge(clk) of T+1: unified_cache captures addr and drives rdata(addr) for T+2.
    -- So sampling cache_rdata directly on core_fetch_req = '1' (at rising_edge(clk) of T+1)
    -- reads the word that was already registered from Cycle T's addr.
    process (clk, rst_n)
    begin
        if rst_n = '0' then
            pack_macro_in  <= (others => '0');
            pack_macro_val <= '0';
        elsif rising_edge(clk) then
            pack_macro_val <= core_fetch_req;
            if core_fetch_req = '1' then
                pack_macro_in <= cache_rdata;
            end if;
        end if;
    end process;

    u_packager : entity work.instruction_packager
        port map (
            clk         => clk,
            rst_n       => rst_n,
            flush       => core_pack_flush,
            macro_in    => pack_macro_in,
            macro_valid => pack_macro_val,
            super_out   => super_bus,
            super_ready => super_ready,
            pack_busy   => pack_busy
        );

    u_core : entity work.spu_core
        port map (
            clk          => clk,
            rst_n        => rst_n,
            super_in     => super_bus,
            super_ready  => super_ready,
            cache_rdata  => cache_rdata,
            fetch_req    => core_fetch_req,
            pack_flush   => core_pack_flush,
            cache_we     => core_cache_we,
            cache_addr   => core_cache_addr,
            cache_wdata  => core_cache_wdata,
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
end architecture rtl;
