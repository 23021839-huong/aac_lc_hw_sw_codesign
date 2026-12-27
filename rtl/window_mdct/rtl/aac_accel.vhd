-------------------------------------------------------------------------------
-- aac_accel: IP tăng tốc AAC, bản đầu chỉ có MDCT.
--
-- Mỗi lần START xử lý một frame stereo:
--
--   1. Nhận gói PCM qua s_axis: 2048 mẫu kênh L, rồi 2048 mẫu kênh R.
--      Mỗi beat 16 bit, TLAST ở beat thứ 4096.
--   2. Chạy mdct_core cho từng kênh.
--   3. Gửi gói phổ qua m_axis: 1024 hệ số kênh L, rồi 1024 hệ số kênh R.
--      Mỗi beat 32 bit, TLAST ở beat thứ 2048.
--   4. Bật cờ DONE, và kéo ngắt irq lên nếu đã cho phép.
--
-- mdct_core chỉ có một bộ nhớ PCM và một bộ nhớ phổ, nên thứ tự thật là:
-- nhận L, tính L, gửi L, nhận R, tính R, gửi R. Trong lúc tính, s_axis_tready
-- ở mức 0 và DMA tự chờ. Bộ nhớ của mdct_core đã đóng vai trò bộ đệm, nên
-- chưa cần thêm FIFO.
--
-- BẢN ĐỒ THANH GHI (AXI4-Lite, 32 bit)
--
--   0x000 CTRL      ghi; đọc luôn ra 0
--           bit 0   START: chạy một frame với WIN hiện tại
--           bit 1   CLEAR: xóa lịch sử cửa sổ của cả L và R trước frame tới;
--                   có thể ghi riêng hoặc ghi cùng START
--           bit 2   SOFT_RESET: dừng ngay và đưa IP về trạng thái ban đầu,
--                   chỉ giữ lại WIN và IRQ_EN. Dùng khi DMA không gửi đủ dữ
--                   liệu và IP đang chờ mãi. Phải reset cả DMA cùng lúc.
--   0x004 STATUS    đọc; ghi 1 vào bit 1..4 để xóa bit đó
--           bit 0   BUSY: đang xử lý (không xóa được)
--           bit 1   DONE: đã gửi xong hệ số cuối
--           bit 2   ERR_SHORT: TLAST tới trước mẫu thứ 4096
--           bit 3   ERR_LONG: mẫu thứ 4096 không có TLAST
--           bit 4   ERR_START: có START trong lúc BUSY, lệnh đó bị bỏ qua
--   0x008 WIN       đọc, ghi; được chốt lại tại START
--           bit 1:0   kiểu khối của L: 0 LONG, 1 START, 2 SHORT, 3 STOP
--           bit 2     dạng cửa sổ của L: 0 sine, 1 KBD
--           bit 9:8   kiểu khối của R
--           bit 10    dạng cửa sổ của R
--   0x014 MDCT_EXP  đọc
--           bit 4:0   số mũ của L
--           bit 12:8  số mũ của R
--   0x018 IRQ_EN    đọc, ghi
--           bit 0   cho phép ngắt khi DONE
--           bit 1   cho phép ngắt khi có một trong ba cờ lỗi
--
--   Để dành cho các khối sau: 0x00C và 0x010 (BITS), 0x020 (MS_MASK),
--   0x100 trở đi (SF). Hiện tại đọc các địa chỉ này ra 0, ghi không có tác dụng.
--
--   START được nhận sẽ xóa DONE và các cờ lỗi của frame trước.
--   irq là ngắt theo mức: giữ mức 1 tới khi phần mềm xóa cờ trong STATUS.
--
-- KHI GÓI PCM SAI ĐỘ DÀI
--
--   Thiếu mẫu: các mẫu còn lại được coi là 0. Thừa mẫu: phần thừa bị bỏ.
--   Cả hai trường hợp vẫn gửi đủ 2048 hệ số để DMA không bị treo. Phổ của
--   frame đó không dùng được, frame sau vẫn đúng vì lịch sử cửa sổ chỉ phụ
--   thuộc WIN, không phụ thuộc PCM.
--
-- PHẦN MỀM PHẢI TỰ BẢO ĐẢM thứ tự kiểu khối hợp lệ trong mỗi kênh:
--   LONG  -> LONG, START        START -> SHORT, STOP
--   SHORT -> SHORT, STOP        STOP  -> LONG, START
--
-- File này chỉ dùng cú pháp VHDL-93, vì Vivado (UG994) không cho đưa khối có
-- file trên cùng là VHDL-2008 vào block design. Các file bên dưới vẫn là
-- VHDL-2008.
-------------------------------------------------------------------------------
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.mdct_pkg.all;

entity aac_accel is
  port (
    aclk    : in std_logic;
    aresetn : in std_logic; -- reset đồng bộ, mức 0

    -- AXI4-Lite slave: thanh ghi điều khiển, 4 KB địa chỉ.
    s_axi_awaddr  : in  std_logic_vector(11 downto 0);
    s_axi_awprot  : in  std_logic_vector(2 downto 0);
    s_axi_awvalid : in  std_logic;
    s_axi_awready : out std_logic;
    s_axi_wdata   : in  std_logic_vector(31 downto 0);
    s_axi_wstrb   : in  std_logic_vector(3 downto 0);
    s_axi_wvalid  : in  std_logic;
    s_axi_wready  : out std_logic;
    s_axi_bresp   : out std_logic_vector(1 downto 0);
    s_axi_bvalid  : out std_logic;
    s_axi_bready  : in  std_logic;
    s_axi_araddr  : in  std_logic_vector(11 downto 0);
    s_axi_arprot  : in  std_logic_vector(2 downto 0);
    s_axi_arvalid : in  std_logic;
    s_axi_arready : out std_logic;
    s_axi_rdata   : out std_logic_vector(31 downto 0);
    s_axi_rresp   : out std_logic_vector(1 downto 0);
    s_axi_rvalid  : out std_logic;
    s_axi_rready  : in  std_logic;

    -- AXI4-Stream slave: PCM có dấu 16 bit, từ kênh MM2S của AXI DMA.
    s_axis_tdata  : in  std_logic_vector(15 downto 0);
    s_axis_tlast  : in  std_logic;
    s_axis_tvalid : in  std_logic;
    s_axis_tready : out std_logic;

    -- AXI4-Stream master: phổ có dấu 32 bit, tới kênh S2MM của AXI DMA.
    m_axis_tdata  : out std_logic_vector(31 downto 0);
    m_axis_tkeep  : out std_logic_vector(3 downto 0);
    m_axis_tlast  : out std_logic;
    m_axis_tvalid : out std_logic;
    m_axis_tready : in  std_logic;

    irq : out std_logic
  );
end entity aac_accel;

architecture rtl of aac_accel is
  -----------------------------------------------------------------------------
  -- Địa chỉ thanh ghi, tính theo word 32 bit (địa chỉ byte chia 4).
  -----------------------------------------------------------------------------
  constant REG_CTRL     : natural := 16#000# / 4;
  constant REG_STATUS   : natural := 16#004# / 4;
  constant REG_WIN      : natural := 16#008# / 4;
  constant REG_MDCT_EXP : natural := 16#014# / 4;
  constant REG_IRQ_EN   : natural := 16#018# / 4;

  -----------------------------------------------------------------------------
  -- AXI4-Lite. Địa chỉ ghi và dữ liệu ghi có thể tới lệch nhau, nên mỗi phần
  -- được giữ riêng tới khi có đủ cả hai.
  -----------------------------------------------------------------------------
  signal bus_on_r : std_logic := '0'; -- '0' trong lúc aresetn = '0'
  signal aw_held_r, w_held_r : std_logic := '0';
  signal aw_word_r : unsigned(9 downto 0) := (others => '0');
  signal w_data_r : std_logic_vector(31 downto 0) := (others => '0');
  signal w_strb_r : std_logic_vector(3 downto 0) := (others => '0');
  signal awready_s, wready_s, arready_s : std_logic;
  signal bvalid_r, rvalid_r : std_logic := '0';
  signal rdata_r : std_logic_vector(31 downto 0) := (others => '0');
  signal write_s : std_logic; -- '1' trong đúng một chu kỳ cho mỗi lần ghi

  -----------------------------------------------------------------------------
  -- Nội dung thanh ghi.
  -----------------------------------------------------------------------------
  signal win_l_r, win_r_r : std_logic_vector(2 downto 0) := (others => '0');
  signal irq_en_r : std_logic_vector(1 downto 0) := (others => '0');
  signal clear_pending_r : std_logic := '0'; -- CLEAR đang chờ frame tới
  signal done_r : std_logic := '0';
  signal err_short_r, err_long_r, err_start_r : std_logic := '0';
  signal exp_l_r, exp_r_r : std_logic_vector(4 downto 0) := (others => '0');
  signal irq_r : std_logic := '0';
  signal busy_s : std_logic;

  -----------------------------------------------------------------------------
  -- Điều khiển frame.
  -----------------------------------------------------------------------------
  type state_t is (
    S_RESET, -- giữ mdct_core ở reset trong vài chu kỳ
    S_IDLE,  -- chờ START
    S_LOAD,  -- nhận 2048 mẫu của một kênh
    S_DRAIN, -- gói quá dài: bỏ các mẫu thừa tới khi gặp TLAST
    S_START, -- ra lệnh start cho mdct_core
    S_RUN,   -- chờ mdct_core tính xong
    S_SEND   -- gửi 1024 hệ số của kênh vừa tính
  );
  signal state_r : state_t := S_RESET;
  signal reset_count_r : unsigned(1 downto 0) := (others => '0');

  -- WIN và CLEAR của frame đang chạy, chốt tại START.
  signal frame_win_l_r, frame_win_r_r : std_logic_vector(2 downto 0) :=
    (others => '0');
  signal frame_clear_r : std_logic := '0';

  signal channel_r : std_logic := '0';                      -- 0 = L, 1 = R
  signal load_count_r : unsigned(10 downto 0) := (others => '0'); -- 0..2047
  signal padding_r : std_logic := '0'; -- gói đã hết sớm, điền số 0
  signal send_count_r : unsigned(10 downto 0) := (others => '0'); -- 0..1024

  signal pcm_ready_s : std_logic; -- '1' khi đang nhận một mẫu từ s_axis

  -- Bộ nhớ phổ trả dữ liệu sau một chu kỳ và giữ nguyên khi không đọc, nên đầu
  -- ra của nó dùng thẳng làm m_axis_tdata. Hai thanh ghi dưới đây đi cùng nó.
  signal send_valid_r, send_last_r : std_logic := '0';
  signal send_advance_s, send_read_s : std_logic;

  -----------------------------------------------------------------------------
  -- Nối với mdct_core.
  -----------------------------------------------------------------------------
  signal core_rst_n_r : std_logic := '0';
  signal core_win_s : std_logic_vector(2 downto 0);
  signal core_pcm_valid_s, core_pcm_ready_s : std_logic;
  signal core_pcm_data_s : mdct_pcm_t;
  signal core_start_s, core_clear_s, core_done_s : std_logic;
  signal core_block_s : mdct_block_t;
  signal core_exp_s : unsigned(4 downto 0);
  signal core_spec_s : mdct_data_t;
begin
  -----------------------------------------------------------------------------
  -- AXI4-Lite: bắt tay trên năm kênh.
  -----------------------------------------------------------------------------
  awready_s <= bus_on_r and not aw_held_r;
  wready_s  <= bus_on_r and not w_held_r;
  arready_s <= '1' when bus_on_r = '1' and rvalid_r = '0' and
                        state_r /= S_RESET else '0';

  s_axi_awready <= awready_s;
  s_axi_wready  <= wready_s;
  s_axi_bvalid  <= bvalid_r;
  s_axi_bresp   <= "00"; -- OKAY
  s_axi_arready <= arready_s;
  s_axi_rvalid  <= rvalid_r;
  s_axi_rdata   <= rdata_r;
  s_axi_rresp   <= "00"; -- OKAY

  -- Ghi khi đã có cả địa chỉ lẫn dữ liệu và lần ghi trước đã được trả lời.
  -- Cả ghi lẫn đọc đều chờ trong S_RESET (4 chu kỳ), để không mất lệnh START
  -- ghi ngay sau SOFT_RESET và STATUS đọc ra sau reset luôn là 0.
  write_s <= '1' when aw_held_r = '1' and w_held_r = '1' and
                      bvalid_r = '0' and state_r /= S_RESET else '0';

  p_axi_lite : process(aclk)
  begin
    if rising_edge(aclk) then
      if aresetn = '0' then
        bus_on_r <= '0';
        aw_held_r <= '0';
        w_held_r <= '0';
        bvalid_r <= '0';
        rvalid_r <= '0';
      else
        bus_on_r <= '1';

        -- Kênh ghi.
        if s_axi_awvalid = '1' and awready_s = '1' then
          aw_word_r <= unsigned(s_axi_awaddr(11 downto 2));
          aw_held_r <= '1';
        end if;
        if s_axi_wvalid = '1' and wready_s = '1' then
          w_data_r <= s_axi_wdata;
          w_strb_r <= s_axi_wstrb;
          w_held_r <= '1';
        end if;
        if write_s = '1' then
          aw_held_r <= '0';
          w_held_r <= '0';
          bvalid_r <= '1';
        elsif s_axi_bready = '1' then
          bvalid_r <= '0';
        end if;

        -- Kênh đọc.
        if s_axi_arvalid = '1' and arready_s = '1' then
          rvalid_r <= '1';
          rdata_r <= (others => '0');
          case to_integer(unsigned(s_axi_araddr(11 downto 2))) is
            when REG_STATUS =>
              rdata_r(4 downto 0) <= err_start_r & err_long_r & err_short_r &
                                     done_r & busy_s;
            when REG_WIN =>
              rdata_r(2 downto 0) <= win_l_r;
              rdata_r(10 downto 8) <= win_r_r;
            when REG_MDCT_EXP =>
              rdata_r(4 downto 0) <= exp_l_r;
              rdata_r(12 downto 8) <= exp_r_r;
            when REG_IRQ_EN =>
              rdata_r(1 downto 0) <= irq_en_r;
            when others =>
              null; -- CTRL và các địa chỉ để dành đọc ra 0
          end case;
        elsif s_axi_rready = '1' then
          rvalid_r <= '0';
        end if;
      end if;
    end if;
  end process p_axi_lite;

  -----------------------------------------------------------------------------
  -- Tín hiệu suy ra từ trạng thái.
  -----------------------------------------------------------------------------
  busy_s <= '0' when state_r = S_IDLE else '1';

  -- Nhận PCM. Khi gói đã hết sớm (padding_r = '1') thì tự điền số 0.
  pcm_ready_s <= '1' when state_r = S_LOAD and padding_r = '0' and
                          core_pcm_ready_s = '1' else '0';
  s_axis_tready <= '1' when pcm_ready_s = '1' or state_r = S_DRAIN else '0';
  core_pcm_valid_s <= '1' when state_r = S_LOAD and
                               (padding_r = '1' or s_axis_tvalid = '1')
                      else '0';
  core_pcm_data_s <= signed(s_axis_tdata) when padding_r = '0'
                     else (others => '0');

  -- Lệnh cho mdct_core.
  core_start_s <= '1' when state_r = S_START else '0';
  core_clear_s <= core_start_s and frame_clear_r;
  core_win_s <= frame_win_l_r when channel_r = '0' else frame_win_r_r;
  core_block_s <= unsigned(core_win_s(1 downto 0));

  -- Gửi phổ. Được đọc hệ số kế tiếp khi beat đang chờ (nếu có) đã được nhận.
  send_advance_s <= '1' when send_valid_r = '0' or m_axis_tready = '1'
                    else '0';
  send_read_s <= '1' when state_r = S_SEND and send_advance_s = '1' and
                          send_count_r < MDCT_FRAME_LEN else '0';
  m_axis_tdata <= std_logic_vector(core_spec_s);
  m_axis_tkeep <= "1111";
  m_axis_tlast <= send_last_r;
  m_axis_tvalid <= send_valid_r;

  irq <= irq_r;

  -----------------------------------------------------------------------------
  -- Thanh ghi và FSM.
  --
  -- Trong một process, phép gán đứng sau thắng phép gán đứng trước. Thứ tự ở
  -- đây vì vậy là: phần mềm xóa cờ, FSM bật cờ, rồi tới lệnh ghi vào CTRL.
  -----------------------------------------------------------------------------
  p_main : process(aclk)
    variable last_sample_v : boolean;
  begin
    if rising_edge(aclk) then
      if aresetn = '0' then
        state_r <= S_RESET;
        reset_count_r <= (others => '0');
        core_rst_n_r <= '0';
        win_l_r <= (others => '0');
        win_r_r <= (others => '0');
        irq_en_r <= (others => '0');
        irq_r <= '0';
        clear_pending_r <= '0';
        done_r <= '0';
        err_short_r <= '0';
        err_long_r <= '0';
        err_start_r <= '0';
        exp_l_r <= (others => '0');
        exp_r_r <= (others => '0');
        send_valid_r <= '0';
        send_last_r <= '0';
      else
        -- Ngắt theo mức, có thanh ghi để không bị xung nhiễu.
        irq_r <= (irq_en_r(0) and done_r) or
                 (irq_en_r(1) and (err_short_r or err_long_r or err_start_r));

        -----------------------------------------------------------------------
        -- Ghi STATUS, WIN, IRQ_EN.
        -----------------------------------------------------------------------
        if write_s = '1' then
          case to_integer(aw_word_r) is
            when REG_STATUS =>
              if w_strb_r(0) = '1' then
                if w_data_r(1) = '1' then done_r <= '0'; end if;
                if w_data_r(2) = '1' then err_short_r <= '0'; end if;
                if w_data_r(3) = '1' then err_long_r <= '0'; end if;
                if w_data_r(4) = '1' then err_start_r <= '0'; end if;
              end if;
            when REG_WIN =>
              if w_strb_r(0) = '1' then win_l_r <= w_data_r(2 downto 0); end if;
              if w_strb_r(1) = '1' then win_r_r <= w_data_r(10 downto 8); end if;
            when REG_IRQ_EN =>
              if w_strb_r(0) = '1' then irq_en_r <= w_data_r(1 downto 0); end if;
            when others =>
              null; -- CTRL được xử lý ở cuối process
          end case;
        end if;

        -----------------------------------------------------------------------
        -- FSM của một frame.
        -----------------------------------------------------------------------
        case state_r is
          when S_RESET =>
            reset_count_r <= reset_count_r + 1;
            if reset_count_r = 3 then
              core_rst_n_r <= '1';
              state_r <= S_IDLE;
            end if;

          when S_IDLE =>
            null; -- START được xử lý ở cuối process

          when S_LOAD =>
            if core_pcm_valid_s = '1' and core_pcm_ready_s = '1' then
              -- Tự quay về 0 sau mẫu 2047.
              load_count_r <= load_count_r + 1;
              last_sample_v := load_count_r = MDCT_SNAPSHOT_N - 1;

              if last_sample_v then
                state_r <= S_START;
              end if;

              -- Kiểm tra vị trí của TLAST.
              if padding_r = '0' then
                if s_axis_tlast = '1' and
                   not (last_sample_v and channel_r = '1') then
                  err_short_r <= '1';
                  padding_r <= '1';
                elsif s_axis_tlast = '0' and last_sample_v and
                      channel_r = '1' then
                  err_long_r <= '1';
                  state_r <= S_DRAIN;
                end if;
              end if;
            end if;

          when S_DRAIN =>
            if s_axis_tvalid = '1' and s_axis_tlast = '1' then
              state_r <= S_START;
            end if;

          when S_START =>
            state_r <= S_RUN;

          when S_RUN =>
            if core_done_s = '1' then
              if channel_r = '0' then
                exp_l_r <= std_logic_vector(core_exp_s);
              else
                exp_r_r <= std_logic_vector(core_exp_s);
              end if;
              send_count_r <= (others => '0');
              state_r <= S_SEND;
            end if;

          when S_SEND =>
            if send_advance_s = '1' then
              send_valid_r <= send_read_s;
              send_last_r <= '0';
            end if;

            if send_read_s = '1' then
              send_count_r <= send_count_r + 1;
              if channel_r = '1' and send_count_r = MDCT_FRAME_LEN - 1 then
                send_last_r <= '1';
              end if;
            end if;

            -- Đã đọc hết và beat cuối cùng vừa được nhận.
            if send_count_r = MDCT_FRAME_LEN and send_valid_r = '1' and
               m_axis_tready = '1' then
              if channel_r = '0' then
                channel_r <= '1';
                state_r <= S_LOAD;
              else
                done_r <= '1';
                state_r <= S_IDLE;
              end if;
            end if;
        end case;

        -----------------------------------------------------------------------
        -- Ghi CTRL.
        -----------------------------------------------------------------------
        if write_s = '1' and to_integer(aw_word_r) = REG_CTRL and
           w_strb_r(0) = '1' then
          if w_data_r(2) = '1' then
            -- SOFT_RESET, ưu tiên hơn START và CLEAR.
            state_r <= S_RESET;
            reset_count_r <= (others => '0');
            core_rst_n_r <= '0';
            clear_pending_r <= '0';
            done_r <= '0';
            err_short_r <= '0';
            err_long_r <= '0';
            err_start_r <= '0';
            exp_l_r <= (others => '0');
            exp_r_r <= (others => '0');
            send_valid_r <= '0';
            send_last_r <= '0';
          elsif w_data_r(0) = '1' then
            if state_r = S_IDLE then
              frame_win_l_r <= win_l_r;
              frame_win_r_r <= win_r_r;
              frame_clear_r <= clear_pending_r or w_data_r(1);
              clear_pending_r <= '0';
              done_r <= '0';
              err_short_r <= '0';
              err_long_r <= '0';
              err_start_r <= '0';
              channel_r <= '0';
              load_count_r <= (others => '0');
              padding_r <= '0';
              state_r <= S_LOAD;
            else
              err_start_r <= '1'; -- bỏ qua cả lệnh, kể cả bit CLEAR
            end if;
          elsif w_data_r(1) = '1' then
            clear_pending_r <= '1';
          end if;
        end if;
      end if;
    end if;
  end process p_main;

  -----------------------------------------------------------------------------
  -- Khối tính toán. Các cổng trace_* không dùng nên không nối.
  -----------------------------------------------------------------------------
  u_mdct_core : entity work.mdct_core
    port map (
      clk => aclk,
      rst_n => core_rst_n_r,
      pcm_valid => core_pcm_valid_s,
      pcm_ready => core_pcm_ready_s,
      pcm_index => load_count_r,
      pcm_data => core_pcm_data_s,
      start => core_start_s,
      block_type => core_block_s,
      right_shape => core_win_s(2),
      clear_history => core_clear_s,
      channel => channel_r,
      busy => open,
      done => core_done_s,
      mdct_exp => core_exp_s,
      spec_rd_en => send_read_s,
      spec_rd_index => send_count_r(9 downto 0),
      spec_rd_valid => open,
      spec_rd_data => core_spec_s
    );
end architecture rtl;
