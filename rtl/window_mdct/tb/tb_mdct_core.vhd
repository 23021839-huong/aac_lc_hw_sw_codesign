-------------------------------------------------------------------------------
-- File-driven test of the complete mdct_core.
--
-- Reads stim.txt (written by "mdct_vec.py gen"), runs every frame through one
-- mdct_core and writes the coefficients to rtl_out.txt.  This testbench does
-- not judge the numbers: "mdct_vec.py check" compares them with the reference.
--
-- stim.txt    per frame: "channel block shape clear label", then 2048 PCM lines
-- rtl_out.txt per frame: "exp cycles", then 1024 lines of 8 hex digits
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.textio.all;
use work.mdct_pkg.all;

entity tb_mdct_core is
  generic (
    STIM_FILE : string := "stim.txt";
    OUT_FILE  : string := "rtl_out.txt"
  );
end entity tb_mdct_core;

architecture sim of tb_mdct_core is
  constant CLK_PER    : time := 10 ns;
  constant MAX_CYCLES : natural := 20000; -- a frame needs about 8500

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  signal pcm_valid : std_logic := '0';
  signal pcm_ready : std_logic;
  signal pcm_index : mdct_pcm_addr_t := (others => '0');
  signal pcm_data  : mdct_pcm_t := (others => '0');

  signal start         : std_logic := '0';
  signal block_type    : mdct_block_t := MDCT_LONG;
  signal right_shape   : mdct_shape_t := MDCT_KBD;
  signal clear_history : std_logic := '0';
  signal channel       : std_logic := '0';
  signal done          : std_logic;
  signal mdct_exp      : unsigned(4 downto 0);

  signal spec_rd_en    : std_logic := '0';
  signal spec_rd_index : mdct_data_addr_t := (others => '0');
  signal spec_rd_valid : std_logic;
  signal spec_rd_data  : mdct_data_t;
begin
  clk <= not clk after CLK_PER / 2;

  dut : entity work.mdct_core
    port map (
      clk => clk,
      rst_n => rst_n,
      pcm_valid => pcm_valid,
      pcm_ready => pcm_ready,
      pcm_index => pcm_index,
      pcm_data => pcm_data,
      start => start,
      block_type => block_type,
      right_shape => right_shape,
      clear_history => clear_history,
      channel => channel,
      busy => open,
      done => done,
      mdct_exp => mdct_exp,
      spec_rd_en => spec_rd_en,
      spec_rd_index => spec_rd_index,
      spec_rd_valid => spec_rd_valid,
      spec_rd_data => spec_rd_data
    );

  stimulus : process
    file stim_f : text open read_mode is STIM_FILE;
    file out_f  : text open write_mode is OUT_FILE;
    variable l      : line;
    variable value  : integer;
    variable clear  : std_logic;
    variable cycles : natural;
    variable frames : natural := 0;

    function to_sl(v : integer) return std_logic is
    begin
      if v /= 0 then return '1'; end if;
      return '0';
    end function;
  begin
    wait for 5 * CLK_PER;
    wait until rising_edge(clk);
    rst_n <= '1';
    wait until rising_edge(clk);

    while not endfile(stim_f) loop
      -- Frame command.  The label at the end of the line is not needed here.
      readline(stim_f, l);
      read(l, value); channel <= to_sl(value);
      read(l, value); block_type <= to_unsigned(value, block_type'length);
      read(l, value); right_shape <= to_sl(value);
      read(l, value); clear := to_sl(value); -- applied together with start

      for i in 0 to MDCT_SNAPSHOT_N - 1 loop
        readline(stim_f, l);
        read(l, value);
        pcm_valid <= '1';
        pcm_index <= to_unsigned(i, pcm_index'length);
        pcm_data <= to_signed(value, pcm_data'length);
        wait until rising_edge(clk) and pcm_ready = '1';
      end loop;
      pcm_valid <= '0';

      clear_history <= clear;
      start <= '1';
      wait until rising_edge(clk);
      start <= '0';
      clear_history <= '0';

      cycles := 0;
      loop
        wait until rising_edge(clk);
        cycles := cycles + 1;
        exit when done = '1';
        assert cycles < MAX_CYCLES
          report "tb_mdct_core: no done in frame " & integer'image(frames)
          severity failure;
      end loop;

      write(l, to_integer(mdct_exp));
      write(l, ' ');
      write(l, cycles);
      writeline(out_f, l);

      spec_rd_en <= '1';
      for i in 0 to MDCT_FRAME_LEN - 1 loop
        spec_rd_index <= to_unsigned(i, spec_rd_index'length);
        wait until rising_edge(clk); -- address accepted
        wait until rising_edge(clk); -- data returned
        assert spec_rd_valid = '1'
          report "tb_mdct_core: spec_rd_valid is low"
          severity failure;
        hwrite(l, std_logic_vector(spec_rd_data));
        writeline(out_f, l);
      end loop;
      spec_rd_en <= '0';

      frames := frames + 1;
      report "tb_mdct_core: frame " & integer'image(frames) & " written"
        severity note;
    end loop;

    file_close(out_f);
    report "DONE: tb_mdct_core, " & integer'image(frames) & " frames"
      severity note;
    std.env.stop;
    wait;
  end process stimulus;
end architecture sim;
