-------------------------------------------------------------------------------
-- Self-checking test of the per-channel window history in mdct_control.
--
-- The four transform engines are replaced by one-cycle responders, so only the
-- control sequence is tested, not the arithmetic.  L and R are run alternately
-- on one controller; for every sub-transform the test compares the left slope
-- length and left window shape with the values listed at each run_block call.
--
-- Expected end of log: "PASS: tb_mdct_control".
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.mdct_pkg.all;

entity tb_mdct_control is
end entity tb_mdct_control;

architecture sim of tb_mdct_control is
  constant CLK_PER : time := 10 ns;
  constant CH_L : std_logic := '0';
  constant CH_R : std_logic := '1';

  signal clk   : std_logic := '0';
  signal rst_n : std_logic := '0';

  signal sample_valid  : std_logic := '0';
  signal sample_index  : mdct_pcm_addr_t := (others => '0');
  signal sample_ready  : std_logic;
  signal start         : std_logic := '0';
  signal block_type    : mdct_block_t := MDCT_LONG;
  signal right_shape   : mdct_shape_t := MDCT_KBD;
  signal clear_history : std_logic := '0';
  signal channel       : std_logic := CH_L;
  signal done          : std_logic;

  signal fold_start, pre_start, fft_start, post_start : std_logic;
  signal post_load_enable : std_logic;
  signal fold_done, pre_done, fft_done : std_logic := '0';
  signal post_load_done, post_done : std_logic := '0';

  signal left_slope_len : unsigned(10 downto 0);
  signal left_shape     : mdct_shape_t;
begin
  clk <= not clk after CLK_PER / 2;

  dut : entity work.mdct_control
    port map (
      clk => clk,
      rst_n => rst_n,
      sample_valid => sample_valid,
      sample_index => sample_index,
      sample_ready => sample_ready,
      load_accept => open,
      start => start,
      block_type => block_type,
      right_shape => right_shape,
      clear_history => clear_history,
      channel => channel,
      busy => open,
      done => done,
      fold_done => fold_done,
      pre_done => pre_done,
      fft_done => fft_done,
      post_load_done => post_load_done,
      post_done => post_done,
      fold_start => fold_start,
      pre_start => pre_start,
      fft_start => fft_start,
      post_start => post_start,
      post_load_enable => post_load_enable,
      active_size_mode => open,
      active_input_base => open,
      active_output_base => open,
      active_left_slope_len => left_slope_len,
      active_right_slope_len => open,
      active_left_shape => left_shape,
      active_right_shape => open,
      active_sub_index => open,
      output_exp => open
    );

  -- Each engine answers one clock after it is started.
  engines : process(clk)
  begin
    if rising_edge(clk) then
      fold_done      <= fold_start;
      pre_done       <= pre_start;
      fft_done       <= fft_start;
      post_load_done <= post_load_enable;
      post_done      <= post_start;
    end if;
  end process engines;

  stimulus : process
    variable errors : natural := 0;

    procedure run_block(
      name      : in string;
      ch        : in std_logic;
      blk       : in mdct_block_t;
      shape     : in mdct_shape_t;
      clear     : in std_logic;
      exp_len   : in natural;
      exp_shape : in mdct_shape_t) is
      variable sub_count  : natural := 0;
      variable want_len   : natural;
      variable want_shape : mdct_shape_t;
    begin
      for i in 0 to MDCT_SNAPSHOT_N - 1 loop
        sample_valid <= '1';
        sample_index <= to_unsigned(i, sample_index'length);
        wait until rising_edge(clk);
        assert sample_ready = '1'
          report name & ": PCM sample was not accepted"
          severity failure;
      end loop;
      sample_valid <= '0';

      channel <= ch;
      block_type <= blk;
      right_shape <= shape;
      clear_history <= clear;
      start <= '1';
      wait until rising_edge(clk);
      start <= '0';
      clear_history <= '0';

      loop
        wait until rising_edge(clk);
        if fold_start = '1' then
          -- After the first short block, the left slope is the previous short
          -- block's right slope.
          want_len := exp_len;
          want_shape := exp_shape;
          if sub_count > 0 then
            want_len := MDCT_SHORT_LEN;
            want_shape := shape;
          end if;
          if to_integer(left_slope_len) /= want_len or
             left_shape /= want_shape then
            errors := errors + 1;
            report name & ": sub " & integer'image(sub_count) &
                   " left slope " & integer'image(to_integer(left_slope_len)) &
                   ", expected " & integer'image(want_len) &
                   "; left shape " & std_logic'image(left_shape) &
                   ", expected " & std_logic'image(want_shape)
              severity error;
          end if;
          sub_count := sub_count + 1;
        end if;
        exit when done = '1';
      end loop;

      if sub_count /= mdct_num_subtransforms(blk) then
        errors := errors + 1;
        report name & ": wrong number of sub-transforms"
          severity error;
      end if;
      report name & ": finished" severity note;
    end procedure run_block;
  begin
    wait for 5 * CLK_PER;
    wait until rising_edge(clk);
    rst_n <= '1';
    wait until rising_edge(clk);

    -- Block switching, L and R interleaved.
    --        name         ch    block       shape     clear len   left shape
    run_block("F0 L LONG",  CH_L, MDCT_LONG,  MDCT_KBD, '1', 1024, MDCT_KBD);
    run_block("F0 R LONG",  CH_R, MDCT_LONG,  MDCT_KBD, '1', 1024, MDCT_KBD);
    run_block("F1 L START", CH_L, MDCT_START, MDCT_KBD, '0', 1024, MDCT_KBD);
    run_block("F1 R START", CH_R, MDCT_START, MDCT_KBD, '0', 1024, MDCT_KBD);
    run_block("F2 L SHORT", CH_L, MDCT_SHORT, MDCT_KBD, '0',  128, MDCT_KBD);
    run_block("F2 R SHORT", CH_R, MDCT_SHORT, MDCT_KBD, '0',  128, MDCT_KBD);
    run_block("F3 L STOP",  CH_L, MDCT_STOP,  MDCT_KBD, '0',  128, MDCT_KBD);
    run_block("F3 R STOP",  CH_R, MDCT_STOP,  MDCT_KBD, '0',  128, MDCT_KBD);

    -- Different window shapes in the two channels.
    run_block("F4 L LONG",  CH_L, MDCT_LONG, MDCT_SINE, '0', 1024, MDCT_KBD);
    run_block("F4 R LONG",  CH_R, MDCT_LONG, MDCT_KBD,  '0', 1024, MDCT_KBD);
    run_block("F5 L LONG",  CH_L, MDCT_LONG, MDCT_KBD,  '0', 1024, MDCT_SINE);
    run_block("F5 R LONG",  CH_R, MDCT_LONG, MDCT_KBD,  '0', 1024, MDCT_KBD);

    -- Clearing R must not clear L.  L runs STOP right after START because a
    -- lost history would then show up as 1024 instead of 128.
    run_block("F6 L START", CH_L, MDCT_START, MDCT_KBD,  '0', 1024, MDCT_KBD);
    run_block("F6 R LONG",  CH_R, MDCT_LONG,  MDCT_SINE, '1', 1024, MDCT_SINE);
    run_block("F7 L STOP",  CH_L, MDCT_STOP,  MDCT_KBD,  '0',  128, MDCT_KBD);

    if errors = 0 then
      report "PASS: tb_mdct_control" severity note;
    else
      report "FAIL: tb_mdct_control errors=" & integer'image(errors)
        severity failure;
    end if;
    std.env.stop;
    wait;
  end process stimulus;
end architecture sim;
