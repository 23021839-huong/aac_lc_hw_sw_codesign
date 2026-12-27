-------------------------------------------------------------------------------
-- FDK-compatible analysis-window and TDAC-fold engine.
--
-- For each scalar output j this block issues at most two PCM reads and one
-- slope-ROM read.  The address map is the four-loop mdct_block() implementation
-- rewritten in natural output order:
--
--   [0, fr/2)             : -(C*w.re + Dr*w.im), reversed placement
--   [fr/2, L/2)           : -C, reversed placement (right zero slope)
--   [L/2, L/2+nl)         : -Br                    (left zero slope)
--   [L/2+nl, L)           :  A*w.im - Br*w.re
--
-- The output has exponent 2, matching FDK's window/fold boundary.  Arithmetic
-- is PCM Q15 x coefficient Q15 -> Q31, truncation-free at this width, followed
-- by two's-complement wrap for add/sub/negate.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.mdct_pkg.all;

entity mdct_window_fold is
  port (
    clk, rst_n : in std_logic;

    start           : in std_logic;
    size_mode       : in std_logic; -- 0=L128, 1=L1024
    input_base      : in mdct_pcm_addr_t;
    left_slope_len  : in unsigned(10 downto 0);
    right_slope_len : in unsigned(10 downto 0);
    left_shape      : in mdct_shape_t;
    right_shape     : in mdct_shape_t;

    busy : out std_logic;
    done : out std_logic;

    -- Registered two-port PCM memory request/response.
    pcm_rd_en     : out std_logic;
    pcm_rd_addr_a : out mdct_pcm_addr_t;
    pcm_rd_addr_b : out mdct_pcm_addr_t;
    pcm_rd_valid  : in  std_logic;
    pcm_rd_data_a : in  mdct_pcm_t;
    pcm_rd_data_b : in  mdct_pcm_t;

    -- Natural-order folded output, one value per valid cycle.
    out_valid : out std_logic;
    out_last  : out std_logic;
    out_index : out mdct_data_addr_t;
    out_data  : out mdct_data_t;
    out_exp   : out unsigned(3 downto 0)
  );
end entity mdct_window_fold;

architecture rtl of mdct_window_fold is
  type state_t is (S_IDLE, S_RUN);
  type region_t is (R_RIGHT_WINDOW, R_RIGHT_ZERO, R_LEFT_ZERO, R_LEFT_WINDOW);

  signal state_r : state_t := S_IDLE;
  signal size_mode_r : std_logic := MDCT_FFT64;
  signal base_r : natural range 0 to MDCT_SNAPSHOT_N - 1 := 0;
  signal fl_r, fr_r : natural range 0 to MDCT_FRAME_LEN := 0;
  signal left_shape_r, right_shape_r : mdct_shape_t := MDCT_SINE;
  signal transform_len_r : natural range MDCT_SHORT_LEN to MDCT_FRAME_LEN :=
    MDCT_SHORT_LEN;
  signal issue_index_r : natural range 0 to MDCT_FRAME_LEN := 0;

  -- Bộ sinh địa chỉ có hai bước, mỗi bước một chu kỳ clock.
  -- Bước 1: từ chỉ số ra issue_index_r tìm vùng, độ lệch i trong vùng và địa
  -- chỉ gốc của hai lần đọc PCM, rồi chốt vào các thanh ghi request_*_r.
  signal issue_s : std_logic;
  signal request_valid_r, request_last_r : std_logic := '0';
  signal request_region_r : region_t := R_RIGHT_ZERO;
  signal request_index_r : mdct_data_addr_t := (others => '0');
  signal request_i_r : natural range 0 to MDCT_FRAME_LEN / 2 - 1 := 0;
  signal request_origin_a_r, request_origin_b_r :
    natural range 0 to MDCT_SNAPSHOT_N - 1 := 0;
  signal request_rom_size_r : std_logic := MDCT_FFT64;
  signal request_rom_shape_r : mdct_shape_t := MDCT_SINE;

  -- Bước 2: địa chỉ = gốc + i hoặc gốc - i, đưa thẳng vào BRAM và ROM.
  signal request_addr_a_s, request_addr_b_s : mdct_pcm_addr_t;
  signal request_rom_en_s : std_logic;
  signal request_rom_addr_s : unsigned(8 downto 0);

  -- Metadata delayed by the one-cycle PCM/ROM memories.
  signal tag_valid_r, tag_last_r : std_logic := '0';
  signal tag_region_r : region_t := R_RIGHT_ZERO;
  signal tag_index_r : mdct_data_addr_t := (others => '0');

  -- Tầng 1: chốt PCM và hệ số cửa sổ, đã xếp đúng cặp cho hai bộ nhân.
  signal s1_valid_r, s1_last_r : std_logic := '0';
  signal s1_region_r : region_t := R_RIGHT_ZERO;
  signal s1_index_r : mdct_data_addr_t := (others => '0');
  signal s1_pcm_a_r, s1_pcm_b_r : mdct_pcm_t := (others => '0');
  signal s1_coeff_a_r, s1_coeff_b_r : mdct_coeff_t := (others => '0');

  -- Tầng 2: chốt hai tích; s2_zero_r là mẫu PCM đi thẳng (vùng không nhân).
  signal s2_valid_r, s2_last_r : std_logic := '0';
  signal s2_region_r : region_t := R_RIGHT_ZERO;
  signal s2_index_r : mdct_data_addr_t := (others => '0');
  signal s2_product_a_r, s2_product_b_r : mdct_data_t := (others => '0');
  signal s2_zero_r : mdct_data_t := (others => '0');

  signal rom_valid_s : std_logic;
  signal rom_re_s, rom_im_s : mdct_coeff_t;
begin
  busy <= '1' when state_r = S_RUN else '0';
  pcm_rd_en <= request_valid_r;
  pcm_rd_addr_a <= request_addr_a_s;
  pcm_rd_addr_b <= request_addr_b_s;
  out_exp <= to_unsigned(2, out_exp'length);

  -----------------------------------------------------------------------------
  -- Address generator, step 1: region, offset and origins.  Only adds/subtracts
  -- and comparisons are used; there is no divider or multiplier.
  --
  --   vùng            địa chỉ A                  địa chỉ B
  --   R_RIGHT_WINDOW  base + L + nr + i          base + 2L - nr - 1 - i
  --   R_RIGHT_ZERO    base + L + i               (không dùng)
  --   R_LEFT_ZERO     base + L - 1 - i           (không dùng)
  --   R_LEFT_WINDOW   base + nl + i              base + L - nl - 1 - i
  --
  -- Phần không chứa i là địa chỉ gốc, tính ở bước này; cộng/trừ i ở bước 2.
  -----------------------------------------------------------------------------
  issue_s <= '1' when state_r = S_RUN and issue_index_r < transform_len_r
             else '0';

  process(clk, rst_n)
    variable j, length_v, half_v, nl_v, nr_v : natural;
  begin
    if rst_n = '0' then
      request_valid_r <= '0';
      request_last_r <= '0';
    elsif rising_edge(clk) then
      request_valid_r <= issue_s;
      request_last_r <= '0';

      if issue_s = '1' then
        j := issue_index_r;
        length_v := transform_len_r;
        half_v := length_v / 2;
        nl_v := (length_v - fl_r) / 2;
        nr_v := (length_v - fr_r) / 2;

        request_index_r <= to_unsigned(j, request_index_r'length);
        if j = length_v - 1 then request_last_r <= '1'; end if;

        if j < fr_r / 2 then
          -- Fourth loop of mdct_block(), traversed backwards to keep j natural.
          request_region_r <= R_RIGHT_WINDOW;
          request_i_r <= fr_r / 2 - 1 - j;
          request_origin_a_r <= base_r + length_v + nr_v;
          request_origin_b_r <= base_r + 2 * length_v - nr_v - 1;
          if fr_r = MDCT_FRAME_LEN then
            request_rom_size_r <= MDCT_FFT512;
          else
            request_rom_size_r <= MDCT_FFT64;
          end if;
          request_rom_shape_r <= right_shape_r;
        elsif j < half_v then
          -- Third loop: right-side zero-slope region.
          request_region_r <= R_RIGHT_ZERO;
          request_i_r <= half_v - 1 - j;
          request_origin_a_r <= base_r + length_v;
        elsif j < half_v + nl_v then
          -- First loop: left-side zero-slope region.
          request_region_r <= R_LEFT_ZERO;
          request_i_r <= j - half_v;
          request_origin_a_r <= base_r + length_v - 1;
        else
          -- Second loop: windowed left slope.
          request_region_r <= R_LEFT_WINDOW;
          request_i_r <= j - (half_v + nl_v);
          request_origin_a_r <= base_r + nl_v;
          request_origin_b_r <= base_r + length_v - nl_v - 1;
          if fl_r = MDCT_FRAME_LEN then
            request_rom_size_r <= MDCT_FFT512;
          else
            request_rom_size_r <= MDCT_FFT64;
          end if;
          request_rom_shape_r <= left_shape_r;
        end if;
      end if;
    end if;
  end process;

  -----------------------------------------------------------------------------
  -- Address generator, step 2: one add or subtract per address.
  -----------------------------------------------------------------------------
  process(all)
    variable addr_a_v, addr_b_v : natural;
  begin
    request_addr_a_s <= (others => '0');
    request_addr_b_s <= (others => '0');
    request_rom_en_s <= '0';
    request_rom_addr_s <= to_unsigned(request_i_r, request_rom_addr_s'length);

    if request_valid_r = '1' then
      addr_b_v := 0;
      if request_region_r = R_LEFT_ZERO then
        addr_a_v := request_origin_a_r - request_i_r;
      else
        addr_a_v := request_origin_a_r + request_i_r;
      end if;

      -- Chỉ hai vùng có cửa sổ mới đọc mẫu thứ hai và hệ số.
      if request_region_r = R_RIGHT_WINDOW or
         request_region_r = R_LEFT_WINDOW then
        addr_b_v := request_origin_b_r - request_i_r;
        request_rom_en_s <= '1';
      end if;

      assert addr_a_v < MDCT_SNAPSHOT_N and addr_b_v < MDCT_SNAPSHOT_N
        report "mdct_window_fold: generated PCM address outside snapshot"
        severity failure;
      request_addr_a_s <= to_unsigned(addr_a_v, request_addr_a_s'length);
      request_addr_b_s <= to_unsigned(addr_b_v, request_addr_b_s'length);
    end if;
  end process;

  u_window_rom : entity work.mdct_window_rom
    port map (
      clk => clk,
      en => request_rom_en_s,
      size_mode => request_rom_size_r,
      shape => request_rom_shape_r,
      addr => request_rom_addr_s,
      valid => rom_valid_s,
      coeff_re => rom_re_s,
      coeff_im => rom_im_s
    );

  -----------------------------------------------------------------------------
  -- Pipeline control and arithmetic response stages.
  --
  -- Sau khi BRAM/ROM trả dữ liệu có ba tầng, mỗi clock vẫn ra một mẫu:
  --   tầng 1: chốt dữ liệu và chọn hệ số
  --   tầng 2: nhân
  --   tầng 3: cộng/trừ, đổi dấu, đưa ra out_data
  -----------------------------------------------------------------------------
  process(clk, rst_n)
  begin
    if rst_n = '0' then
      state_r <= S_IDLE;
      issue_index_r <= 0;
      tag_valid_r <= '0';
      s1_valid_r <= '0';
      s2_valid_r <= '0';
      done <= '0';
      out_valid <= '0';
      out_last <= '0';
    elsif rising_edge(clk) then
      done <= '0';
      out_valid <= '0';
      out_last <= '0';
      tag_valid_r <= request_valid_r;
      s1_valid_r <= '0';
      s2_valid_r <= s1_valid_r;

      if issue_s = '1' then
        issue_index_r <= issue_index_r + 1;
      end if;

      -- Nhãn đi cùng dữ liệu trong lúc chờ BRAM/ROM trả lời.
      if request_valid_r = '1' then
        tag_region_r <= request_region_r;
        tag_index_r <= request_index_r;
        tag_last_r <= request_last_r;
      end if;

      assert pcm_rd_valid = tag_valid_r
        report "mdct_window_fold: PCM response/tag misalignment"
        severity failure;

      -- Tầng 1: chốt dữ liệu BRAM/ROM.
      if pcm_rd_valid = '1' and tag_valid_r = '1' then
        if tag_region_r = R_RIGHT_WINDOW or tag_region_r = R_LEFT_WINDOW then
          assert rom_valid_s = '1'
            report "mdct_window_fold: missing window coefficient response"
            severity failure;
        else
          assert rom_valid_s = '0'
            report "mdct_window_fold: unexpected coefficient in zero-slope region"
            severity failure;
        end if;

        s1_pcm_a_r <= pcm_rd_data_a;
        s1_pcm_b_r <= pcm_rd_data_b;
        if tag_region_r = R_LEFT_WINDOW then
          s1_coeff_a_r <= rom_im_s;
          s1_coeff_b_r <= rom_re_s;
        else
          s1_coeff_a_r <= rom_re_s;
          s1_coeff_b_r <= rom_im_s;
        end if;
        s1_region_r <= tag_region_r;
        s1_index_r <= tag_index_r;
        s1_last_r <= tag_last_r;
        s1_valid_r <= '1';
      end if;

      -- Tầng 2: nhân.
      if s1_valid_r = '1' then
        s2_product_a_r <= mdct_mul_q15_q15(s1_pcm_a_r,
                                           mdct_pcm_t(s1_coeff_a_r));
        s2_product_b_r <= mdct_mul_q15_q15(s1_pcm_b_r,
                                           mdct_pcm_t(s1_coeff_b_r));
        s2_zero_r <= mdct_pcm_shift15(s1_pcm_a_r);
        s2_region_r <= s1_region_r;
        s2_index_r <= s1_index_r;
        s2_last_r <= s1_last_r;
      end if;

      -- Tầng 3: cộng/trừ và đưa ra ngoài.
      if s2_valid_r = '1' then
        case s2_region_r is
          when R_RIGHT_WINDOW =>
            out_data <= mdct_neg_q31(mdct_add_q31(s2_product_a_r,
                                                  s2_product_b_r));

          when R_RIGHT_ZERO | R_LEFT_ZERO =>
            out_data <= mdct_neg_q31(s2_zero_r);

          when R_LEFT_WINDOW =>
            out_data <= mdct_sub_q31(s2_product_a_r, s2_product_b_r);
        end case;

        out_index <= s2_index_r;
        out_valid <= '1';
        out_last <= s2_last_r;
        if s2_last_r = '1' then
          done <= '1';
          state_r <= S_IDLE;
        end if;
      end if;

      if start = '1' then
        assert state_r = S_IDLE
          report "mdct_window_fold: start while busy"
          severity failure;
        assert to_integer(left_slope_len) = MDCT_SHORT_LEN or
               to_integer(left_slope_len) = MDCT_FRAME_LEN
          report "mdct_window_fold: left slope must be 128 or 1024"
          severity failure;
        assert to_integer(right_slope_len) = MDCT_SHORT_LEN or
               to_integer(right_slope_len) = MDCT_FRAME_LEN
          report "mdct_window_fold: right slope must be 128 or 1024"
          severity failure;

        if size_mode = MDCT_FFT512 then
          transform_len_r <= MDCT_FRAME_LEN;
          assert to_integer(left_slope_len) <= MDCT_FRAME_LEN and
                 to_integer(right_slope_len) <= MDCT_FRAME_LEN
            report "mdct_window_fold: invalid long slope geometry"
            severity failure;
        else
          transform_len_r <= MDCT_SHORT_LEN;
          assert to_integer(left_slope_len) <= MDCT_SHORT_LEN and
                 to_integer(right_slope_len) <= MDCT_SHORT_LEN
            report "mdct_window_fold: invalid short slope geometry"
            severity failure;
        end if;

        size_mode_r <= size_mode;
        base_r <= to_integer(input_base);
        fl_r <= to_integer(left_slope_len);
        fr_r <= to_integer(right_slope_len);
        left_shape_r <= left_shape;
        right_shape_r <= right_shape;
        issue_index_r <= 0;
        tag_valid_r <= '0';
        state_r <= S_RUN;
      end if;
    end if;
  end process;
end architecture rtl;
