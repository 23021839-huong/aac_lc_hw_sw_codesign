// ============================================================================
// tb_aac_system: mô phỏng cả hệ, đúng đường đi của dữ liệu trên board
//
//   DDR -> axi_data -> dma_0 (MM2S) -> aac_accel_0 -> dma_0 (S2MM) -> axi_data -> DDR
//
// Khối nào là thật, khối nào là mô hình:
//   dma_0, aac_accel_0, axi_ctrl, axi_data, ...  đúng khối trong block design
//   ps7_0   khi mô phỏng, Vivado tự thay bằng Zynq VIP: một mô hình có CPU giả
//           và DDR giả. Testbench ra lệnh cho nó qua các hàm:
//             write_data, read_data   CPU ghi, đọc thanh ghi qua M_AXI_GP0
//             write_mem, read_mem     đặt, lấy dữ liệu trong DDR, không tốn
//                                     thời gian mô phỏng
//             read_interrupt          đọc các dây ngắt IRQ_F2P
//
// Testbench đóng vai phần mềm chạy trên CPU. Mỗi frame gồm 5 bước, xem task
// run_frame. Kết quả được so từng bit với FDK (file vectors.hex).
//
// File này là SystemVerilog vì các hàm của Zynq VIP là task Verilog, VHDL
// không gọi được.
// ============================================================================
`timescale 1ns / 1ps

`define SYS dut.aac_system_i
`define PS  dut.aac_system_i.ps7_0.inst

module tb_aac_system;
  // Địa chỉ thanh ghi, giống Address Editor.
  localparam [31:0] DMA = 32'h4040_0000;
  localparam [31:0] IP  = 32'h43C0_0000;

  // Thanh ghi của AXI DMA, chế độ đơn giản (PG021).
  localparam [31:0] MM2S_DMACR  = DMA + 32'h00;
  localparam [31:0] MM2S_DMASR  = DMA + 32'h04;
  localparam [31:0] MM2S_SA     = DMA + 32'h18;  // địa chỉ nguồn trong DDR
  localparam [31:0] MM2S_LENGTH = DMA + 32'h28;  // ghi vào đây là bắt đầu chạy
  localparam [31:0] S2MM_DMACR  = DMA + 32'h30;
  localparam [31:0] S2MM_DMASR  = DMA + 32'h34;
  localparam [31:0] S2MM_DA     = DMA + 32'h48;  // địa chỉ đích trong DDR
  localparam [31:0] S2MM_LENGTH = DMA + 32'h58;  // ghi vào đây là bắt đầu chạy

  // Thanh ghi của aac_accel.
  localparam [31:0] CTRL     = IP + 32'h00;
  localparam [31:0] STATUS   = IP + 32'h04;
  localparam [31:0] WIN      = IP + 32'h08;
  localparam [31:0] MDCT_EXP = IP + 32'h14;
  localparam [31:0] IRQ_EN   = IP + 32'h18;

  // Hai vùng đệm trong DDR.
  localparam [31:0] PCM_ADDR  = 32'h0100_0000;
  localparam [31:0] SPEC_ADDR = 32'h0200_0000;
  localparam WORDS = 2048;           // số word 32 bit của mỗi vùng
  localparam BYTES = 4 * WORDS;      // 8192 byte
  localparam [31:0] EMPTY = 32'hDEAD_BEEF;  // đánh dấu ô nhớ chưa được ghi

  integer errors = 0;

  // --------------------------------------------------------------------------
  // Hệ thống cần mô phỏng. Các chân DDR để trống vì DDR nằm trong Zynq VIP.
  // FCLK_CLK0 100 MHz cũng do Zynq VIP tạo ra.
  // --------------------------------------------------------------------------
  reg ps_clk = 1'b0;    // thạch anh 50 MHz của board
  reg ps_reset_n;       // nút reset của board, mức 0
  always #10 ps_clk = ~ps_clk;

  // Các chân này của PS là inout nên phải nối bằng wire.
  wire ps_clk_w = ps_clk;
  wire ps_porb_w = ps_reset_n;
  wire ps_srstb_w = ps_reset_n;

  aac_system_wrapper dut (
    .FIXED_IO_ps_clk   (ps_clk_w),
    .FIXED_IO_ps_porb  (ps_porb_w),
    .FIXED_IO_ps_srstb (ps_srstb_w)
  );

  // --------------------------------------------------------------------------
  // Theo dõi đường đi: đếm beat và ghi lại thời điểm trên từng đoạn dây.
  // sim_system.tcl chỉ bật phần này khi tên dây trong file do Vivado sinh ra
  // đúng như dưới đây.
  // --------------------------------------------------------------------------
  integer pcm_beats, spec_beats, ddr_rd_beats, ddr_wr_beats, last_errors;
  real pcm_first [0:1], pcm_last [0:1];    // chỉ số 0 = kênh L, 1 = kênh R
  real spec_first [0:1], spec_last [0:1];

  task clear_trace;
    begin
      pcm_beats = 0;
      spec_beats = 0;
      ddr_rd_beats = 0;
      ddr_wr_beats = 0;
      last_errors = 0;
    end
  endtask

`ifdef TRACE_PATH
  wire clk = `SYS.ps7_0_FCLK_CLK0;

  initial clear_trace;

  always @(posedge clk) begin
    // DMA -> IP: 4096 mẫu PCM 16 bit, 2048 mẫu đầu là kênh L
    if (`SYS.dma_0_M_AXIS_MM2S_TVALID === 1'b1 &&
        `SYS.dma_0_M_AXIS_MM2S_TREADY === 1'b1) begin
      if (pcm_beats % 2048 == 0 && pcm_beats < 4096)
        pcm_first[pcm_beats / 2048] = $realtime;
      if (pcm_beats < 4096) pcm_last[pcm_beats / 2048] = $realtime;
      pcm_beats = pcm_beats + 1;
      // TLAST phải nằm ở đúng mẫu cuối cùng
      if (`SYS.dma_0_M_AXIS_MM2S_TLAST !== (pcm_beats == 4096))
        last_errors = last_errors + 1;
    end

    // IP -> DMA: 2048 hệ số 32 bit, 1024 hệ số đầu là kênh L
    if (`SYS.aac_accel_0_m_axis_TVALID === 1'b1 &&
        `SYS.aac_accel_0_m_axis_TREADY === 1'b1) begin
      if (spec_beats % 1024 == 0 && spec_beats < 2048)
        spec_first[spec_beats / 1024] = $realtime;
      if (spec_beats < 2048) spec_last[spec_beats / 1024] = $realtime;
      spec_beats = spec_beats + 1;
      if (`SYS.aac_accel_0_m_axis_TLAST !== (spec_beats == 2048))
        last_errors = last_errors + 1;
    end

    // axi_data <-> DDR, qua cổng S_AXI_HP0 rộng 64 bit
    if (`SYS.axi_data_M00_AXI_RVALID === 1'b1 &&
        `SYS.axi_data_M00_AXI_RREADY === 1'b1)
      ddr_rd_beats = ddr_rd_beats + 1;
    if (`SYS.axi_data_M00_AXI_WVALID === 1'b1 &&
        `SYS.axi_data_M00_AXI_WREADY === 1'b1)
      ddr_wr_beats = ddr_wr_beats + 1;
  end
`endif

  // --------------------------------------------------------------------------
  // CPU ghi, đọc một thanh ghi: M_AXI_GP0 -> axi_ctrl -> dma_0 hoặc aac_accel_0
  // --------------------------------------------------------------------------
  task reg_write(input [31:0] address, input [31:0] data);
    reg [1:0] response;
    begin
      `PS.write_data(address, 4, data, response);
      if (response !== 2'b00) begin
        errors = errors + 1;
        $display("  LOI: ghi 0x%08h, BRESP = %b", address, response);
      end
    end
  endtask

  task reg_read(input [31:0] address, output [31:0] data);
    reg [1:0] response;
    begin
      `PS.read_data(address, 4, data, response);
      if (response !== 2'b00) begin
        errors = errors + 1;
        $display("  LOI: doc 0x%08h, RRESP = %b", address, response);
      end
    end
  endtask

  // So một giá trị với giá trị cần có, sai thì báo lỗi.
  task check(input [8*24-1:0] name, input [31:0] got, input [31:0] want);
    if (got !== want) begin
      errors = errors + 1;
      $display("  LOI: %0s = 0x%0h, can 0x%0h", name, got, want);
    end
  endtask

  // Đọc thanh ghi nhiều lần tới khi bit `mask` lên 1, tối đa khoảng 2 ms.
  task wait_bit(input [8*24-1:0] name, input [31:0] address,
                input [31:0] mask);
    reg [31:0] data;
    integer tries;
    begin
      data = 0;
      for (tries = 0; tries < 2000 && (data & mask) !== mask; tries = tries + 1)
        begin
          #1000;
          reg_read(address, data);
        end
      if ((data & mask) !== mask) begin
        $display("  LOI: cho mai khong xong, %0s = 0x%08h", name, data);
        show_status;
        $display("\nKET QUA: FAIL, he thong bi treo");
        $finish;
      end
    end
  endtask

  // In trạng thái hai kênh DMA và IP để tìm chỗ bị treo.
  task show_status;
    reg [31:0] data;
    begin
      reg_read(MM2S_DMASR, data);
      $display("  MM2S_DMASR = 0x%08h", data);
      reg_read(S2MM_DMASR, data);
      $display("  S2MM_DMASR = 0x%08h", data);
      reg_read(STATUS, data);
      $display("  STATUS     = 0x%08h", data);
    end
  endtask

  // --------------------------------------------------------------------------
  // Một frame stereo
  // --------------------------------------------------------------------------
  integer vectors;              // file vectors.hex
  reg [31:0] pcm [0:WORDS-1];
  reg [31:0] want [0:WORDS-1];

  // Đọc số hex kế tiếp trong vectors.hex.
  task next_word(output [31:0] word);
    integer count;
    begin
      count = $fscanf(vectors, "%h", word);
      if (count != 1) begin
        $display("\nKET QUA: FAIL, vectors.hex bi thieu du lieu");
        $finish;
      end
    end
  endtask

  function [8*5-1:0] block_name(input [1:0] block);
    case (block)
      2'd0: block_name = "LONG";
      2'd1: block_name = "START";
      2'd2: block_name = "SHORT";
      2'd3: block_name = "STOP";
    endcase
  endfunction

  task run_frame(input integer frame);
    reg [31:0] win, clear, exponent, data;
    reg [15:0] irq;
    integer i, wrong;
    real t0, t_done, t_idle;
    begin
      next_word(win);
      next_word(clear);
      next_word(exponent);
      for (i = 0; i < WORDS; i = i + 1) begin
        next_word(data);
        pcm[i] = data;
      end
      for (i = 0; i < WORDS; i = i + 1) begin
        next_word(data);
        want[i] = data;
      end
      $display("\nFRAME %0d: L = %0s, R = %0s", frame,
               block_name(win[1:0]), block_name(win[9:8]));
      clear_trace;

      // Bước 1. CPU đặt PCM vào DDR. Vùng kết quả được điền EMPTY, thêm một
      // word phía sau để biết DMA có ghi quá không.
      for (i = 0; i < WORDS; i = i + 1)
        `PS.write_mem(pcm[i], PCM_ADDR + 4 * i, 4);
      for (i = 0; i <= WORDS; i = i + 1)
        `PS.write_mem(EMPTY, SPEC_ADDR + 4 * i, 4);

      // Bước 2. CPU cho DMA chạy: bit 0 = RS, bit 12 = cho phép ngắt khi xong.
      // Kênh nhận (S2MM) mở trước, để IP có chỗ gửi phổ.
      reg_write(S2MM_DMACR, 32'h0001_1001);
      reg_write(S2MM_DA, SPEC_ADDR);
      reg_write(S2MM_LENGTH, BYTES);
      reg_write(MM2S_DMACR, 32'h0001_1001);
      reg_write(MM2S_SA, PCM_ADDR);
      reg_write(MM2S_LENGTH, BYTES);

      // Bước 3. CPU cho IP chạy: kiểu cửa sổ, cho phép ngắt, rồi START.
      reg_write(WIN, win);
      reg_write(IRQ_EN, 1);
      t0 = $realtime;
      reg_write(CTRL, clear[0] ? 3 : 1);

      // Bước 4. CPU chờ IP xong (DONE), rồi chờ DMA ghi hết vào DDR (Idle).
      wait_bit("STATUS", STATUS, 32'h2);
      t_done = $realtime;
      wait_bit("MM2S_DMASR", MM2S_DMASR, 32'h2);
      wait_bit("S2MM_DMASR", S2MM_DMASR, 32'h2);
      t_idle = $realtime;

      // Bước 5. Kiểm tra.
      reg_read(STATUS, data);
      check("STATUS", data, 32'h2);
      reg_read(MDCT_EXP, data);
      check("MDCT_EXP", data, exponent);
      reg_read(MM2S_DMASR, data);
      check("loi MM2S_DMASR", data & 32'h770, 0);
      reg_read(S2MM_DMASR, data);
      check("loi S2MM_DMASR", data & 32'h770, 0);

      // Ba dây ngắt: bit 0 = MM2S, bit 1 = S2MM, bit 2 = IP. Xong thì đều là 1,
      // xóa cờ thì đều về 0.
      `PS.read_interrupt(irq);
      check("IRQ_F2P khi xong", irq[2:0], 3'b111);
      reg_write(MM2S_DMASR, 32'h1000);
      reg_write(S2MM_DMASR, 32'h1000);
      reg_write(STATUS, 32'h2);
      #200;
      `PS.read_interrupt(irq);
      check("IRQ_F2P sau khi xoa", irq[2:0], 3'b000);

      // Phổ trong DDR so với FDK, từng bit.
      wrong = 0;
      for (i = 0; i < WORDS; i = i + 1) begin
        `PS.read_mem(SPEC_ADDR + 4 * i, 4, data);
        if (data !== want[i]) begin
          wrong = wrong + 1;
          if (wrong <= 5)
            $display("  LOI: %0s X[%0d] = %h, FDK %h", i < 1024 ? "L" : "R",
                     i % 1024, data, want[i]);
        end
      end
      if (wrong != 0) errors = errors + 1;
      `PS.read_mem(SPEC_ADDR + BYTES, 4, data);
      check("word sau vung pho", data, EMPTY);

`ifdef TRACE_PATH
      check("so beat PCM", pcm_beats, 4096);
      check("so beat pho", spec_beats, 2048);
      check("vi tri TLAST sai", last_errors, 0);
      $display("  us tu luc ghi START   doan duong");
      $display("  %8.2f .. %8.2f  dma_0 -> aac_accel_0  PCM kenh L, 2048 beat",
               (pcm_first[0] - t0) / 1000, (pcm_last[0] - t0) / 1000);
      $display("  %8.2f .. %8.2f  aac_accel_0 tinh kenh L",
               (pcm_last[0] - t0) / 1000, (spec_first[0] - t0) / 1000);
      $display("  %8.2f .. %8.2f  aac_accel_0 -> dma_0  pho kenh L, 1024 beat",
               (spec_first[0] - t0) / 1000, (spec_last[0] - t0) / 1000);
      $display("  %8.2f .. %8.2f  dma_0 -> aac_accel_0  PCM kenh R, 2048 beat",
               (pcm_first[1] - t0) / 1000, (pcm_last[1] - t0) / 1000);
      $display("  %8.2f .. %8.2f  aac_accel_0 tinh kenh R",
               (pcm_last[1] - t0) / 1000, (spec_first[1] - t0) / 1000);
      $display("  %8.2f .. %8.2f  aac_accel_0 -> dma_0  pho kenh R, 1024 beat",
               (spec_first[1] - t0) / 1000, (spec_last[1] - t0) / 1000);
      $display("  S_AXI_HP0: doc DDR %0d beat, ghi DDR %0d beat (64 bit)",
               ddr_rd_beats, ddr_wr_beats);
`endif
      $display("  CPU thay DONE sau %0.2f us, DMA xong sau %0.2f us",
               (t_done - t0) / 1000, (t_idle - t0) / 1000);
      $display("  %0d / %0d he so khop FDK", WORDS - wrong, WORDS);
    end
  endtask

  // --------------------------------------------------------------------------
  // Kịch bản chính
  // --------------------------------------------------------------------------
  string file_name;
  reg [31:0] frames;
  integer n;

  initial begin
    if (!$value$plusargs("VECTORS=%s", file_name)) file_name = "vectors.hex";
    vectors = $fopen(file_name, "r");
    if (vectors == 0) begin
      $display("KET QUA: FAIL, khong mo duoc file %s", file_name);
      $finish;
    end

    // Reset như lúc bật nguồn, sau đó CPU nhả reset của phần FPGA
    // (FCLK_RESET0_N), rst_100m đồng bộ nó và phát cho mọi khối.
    ps_reset_n = 1'b0;
    #400 ps_reset_n = 1'b1;
    #400;
    `PS.set_debug_level_info(1'b0);  // không in từng lần đọc, ghi
    `PS.fpga_soft_reset(32'h1);
    #400;
    `PS.fpga_soft_reset(32'h0);
    #2000;

    next_word(frames);
    for (n = 0; n < frames; n = n + 1) run_frame(n);

    if (errors == 0)
      $display("\nKET QUA: PASS, %0d frame stereo di het duong va khop FDK",
               frames);
    else
      $display("\nKET QUA: FAIL, %0d loi", errors);
    $finish;
  end
endmodule
