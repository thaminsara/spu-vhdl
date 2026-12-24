library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.spu_pkg.all;

entity spu_top is
    port (
        clk          : in  std_logic;
        rst_n        : in  std_logic;
        -- External load port for unified cache
        ext_we       : in  std_logic;
        ext_addr     : in  std_logic_vector(ADDR_W - 1 downto 0);
        ext_wdata    : in  std_logic_vector(DATA_W - 1 downto 0);
        -- Observability
        pc_out       : out std_logic_vector(ADDR_W - 1 downto 0);
        shadow_busy  : out std_logic;
        shadow_depth : out integer range 0 to SHADOW_DEPTH;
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
    signal core_fetch_req : std_logic;
    signal core_flush     : std_logic;
    signal core_we        : std_logic;
    signal core_addr      : std_logic_vector(ADDR_W - 1 downto 0);
    signal core_wdata     : std_logic_vector(DATA_W - 1 downto 0);
    signal cache_rdata    : std_logic_vector(DATA_W - 1 downto 0);

    signal mux_we         : std_logic;
    signal mux_addr       : std_logic_vector(ADDR_W - 1 downto 0);
    signal mux_wdata      : std_logic_vector(DATA_W - 1 downto 0);

    signal super_bus      : super_inst_t;
    signal super_ready    : std_logic;
    signal macro_valid    : std_logic;
begin
    mux_we    <= ext_we    when ext_we = '1' else core_we;
    mux_addr  <= ext_addr  when ext_we = '1' else core_addr;
    mux_wdata <= ext_wdata when ext_we = '1' else core_wdata;

    u_cache : entity work.unified_cache
        port map (
            clk   => clk,
            we    => mux_we,
            addr  => mux_addr,
            wdata => mux_wdata,
            rdata => cache_rdata
        );

    macro_valid <= core_fetch_req and (not ext_we);

    u_packager : entity work.instruction_packager
        port map (
            clk         => clk,
            rst_n       => rst_n,
            flush       => core_flush,
            macro_in    => cache_rdata,
            macro_valid => macro_valid,
            super_out   => super_bus,
            super_ready => super_ready
        );

    u_core : entity work.spu_core
        port map (
            clk          => clk,
            rst_n        => rst_n,
            super_in     => super_bus,
            super_ready  => super_ready,
            cache_rdata  => cache_rdata,
            fetch_req    => core_fetch_req,
            pack_flush   => core_flush,
            cache_we     => core_we,
            cache_addr   => core_addr,
            cache_wdata  => core_wdata,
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
