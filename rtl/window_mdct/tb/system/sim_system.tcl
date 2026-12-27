# =============================================================================
# sim_system.tcl: mô phỏng cả hệ PS + DMA + aac_accel bằng Vivado Simulator
#
# Chạy từ thư mục window_mdct, sau khi đã có tb/system/vectors.hex:
#
#   vivado -source tb/system/sim_system.tcl               (có giao diện, xem sóng)
#   vivado -mode batch -source tb/system/sim_system.tcl   (chỉ in kết quả)
#
# Lần đầu, script dựng lại đúng block design của syn/bd_aac_accel.tcl trong
# tb/system/sim_prj. Các lần sau nó mở lại project đó, nên sửa testbench hoặc
# VHDL xong chỉ cần chạy lại. Project syn/bd_prj không bị đụng tới.
#
# Vì sao cần project riêng: testbench phải gọi hàm nằm trong khối PS, mà
# SystemVerilog không đi xuyên qua một khối VHDL được (UG900, Restrictions on
# Mixed Language in Simulation). Nên ở đây lớp vỏ của block design được sinh
# bằng Verilog. aac_accel vẫn là VHDL của bạn.
# =============================================================================

set sim_dir [file dirname [file normalize [info script]]]    ;# .../tb/system
set top_dir [file dirname [file dirname $sim_dir]]           ;# .../window_mdct
set sim_prj $sim_dir/sim_prj
set vectors $sim_dir/vectors.hex

if {![file exists $vectors]} {
  error "Chua co $vectors. Hay chay gen_vectors.py truoc."
}

# -----------------------------------------------------------------------------
# 1. Project mô phỏng
# -----------------------------------------------------------------------------
if {[file exists $sim_prj/READY]} {
  open_project $sim_prj/aac_system.xpr
} else {
  if {[file exists $sim_prj]} {
    error "$sim_prj dang do dang. Hay doi ten hoac xoa thu muc do roi chay lai."
  }
  set bd_prj_dir  $sim_prj
  set bd_language Verilog
  source $top_dir/syn/bd_aac_accel.tcl
  if {$fails != 0} { error "Block design chua dat, xem bang SUMMARY o tren." }

  set bd [get_files aac_system.bd]
  generate_target all $bd
  add_files -norecurse [make_wrapper -files $bd -top]
  set_property top aac_system_wrapper [current_fileset]

  add_files -fileset sim_1 -norecurse $sim_dir/tb_aac_system.sv
  set_property top tb_aac_system [get_filesets sim_1]
  update_compile_order -fileset sources_1
  update_compile_order -fileset sim_1
  close [open $sim_prj/READY w]
}

# -----------------------------------------------------------------------------
# 2. Bật phần theo dõi đường đi của testbench nếu tên dây đúng như nó cần
# -----------------------------------------------------------------------------
set trace 0
set netlist $sim_prj/aac_system.gen/sources_1/bd/aac_system/sim/aac_system.v
if {[file exists $netlist]} {
  set fp [open $netlist]
  set text [read $fp]
  close $fp
  set trace 1
  foreach net {
    ps7_0_FCLK_CLK0
    dma_0_M_AXIS_MM2S_TVALID dma_0_M_AXIS_MM2S_TREADY dma_0_M_AXIS_MM2S_TLAST
    aac_accel_0_m_axis_TVALID aac_accel_0_m_axis_TREADY aac_accel_0_m_axis_TLAST
    axi_data_M00_AXI_RVALID axi_data_M00_AXI_RREADY
    axi_data_M00_AXI_WVALID axi_data_M00_AXI_WREADY
  } {
    if {![regexp "wire \[^;\]*\\m$net;" $text]} {
      puts "Khong thay day $net trong $netlist"
      set trace 0
    }
  }
}
if {$trace} {
  set_property verilog_define TRACE_PATH=1 [get_filesets sim_1]
} else {
  puts "Testbench se khong in thoi diem tung doan duong, van so ket qua voi FDK."
  set_property verilog_define {} [get_filesets sim_1]
}

# -----------------------------------------------------------------------------
# 3. Biên dịch và nạp mô phỏng, chưa chạy
# -----------------------------------------------------------------------------
set_property -name xsim.simulate.runtime -value {} -objects [get_filesets sim_1]
set_property -name xsim.simulate.xsim.more_options \
  -value "-testplusarg VECTORS=$vectors" -objects [get_filesets sim_1]
launch_simulation

# -----------------------------------------------------------------------------
# 4. Nhóm sóng theo đúng thứ tự đường đi (chỉ khi có giao diện)
# -----------------------------------------------------------------------------
# Mỗi nhóm: tên nhóm, khối, rồi các cặp {tín hiệu, cách hiển thị số}.
set sys /tb_aac_system/dut/aac_system_i
set waves {
  "1. CPU ghi thanh ghi (M_AXI_GP0)" ps7_0 {
    FCLK_CLK0 bin   M_AXI_GP0_AWADDR hex   M_AXI_GP0_AWVALID bin
    M_AXI_GP0_WDATA hex   M_AXI_GP0_WVALID bin   M_AXI_GP0_WREADY bin
    M_AXI_GP0_ARADDR hex  M_AXI_GP0_ARVALID bin
    M_AXI_GP0_RDATA hex   M_AXI_GP0_RVALID bin
  }
  "2. DMA doc DDR (S_AXI_HP0)" ps7_0 {
    S_AXI_HP0_ARADDR hex  S_AXI_HP0_ARVALID bin  S_AXI_HP0_ARREADY bin
    S_AXI_HP0_RDATA hex   S_AXI_HP0_RVALID bin   S_AXI_HP0_RREADY bin
  }
  "3. PCM: DMA -> IP (s_axis)" aac_accel_0 {
    s_axis_tdata dec   s_axis_tvalid bin   s_axis_tready bin   s_axis_tlast bin
  }
  "4. Ben trong aac_accel" aac_accel_0/U0 {
    state_r default   channel_r bin   load_count_r unsigned
    core_start_s bin  core_done_s bin   send_count_r unsigned
  }
  "5. Ben trong mdct_core" aac_accel_0/U0/u_mdct_core {
    fold_start_s bin  fold_done_s bin   pre_start_s bin   pre_done_s bin
    fft_start_s bin   fft_done_s bin    post_start_s bin  post_done_s bin
  }
  "6. Pho: IP -> DMA (m_axis)" aac_accel_0 {
    m_axis_tdata dec   m_axis_tvalid bin   m_axis_tready bin   m_axis_tlast bin
  }
  "7. DMA ghi DDR (S_AXI_HP0)" ps7_0 {
    S_AXI_HP0_AWADDR hex  S_AXI_HP0_AWVALID bin  S_AXI_HP0_AWREADY bin
    S_AXI_HP0_WDATA hex   S_AXI_HP0_WVALID bin   S_AXI_HP0_WREADY bin
    S_AXI_HP0_BVALID bin
  }
  "8. Ngat" irq_concat {
    In0 bin   In1 bin   In2 bin   dout bin
  }
}
if {$rdi::mode eq "gui"} {
  create_wave_config aac_system
  foreach {title block signals} $waves {
    set group [add_wave_group $title]
    foreach {signal radix} $signals {
      # Tên bên trong một khối có thể khác giữa các bản Vivado: bỏ qua tín hiệu
      # không có, không dừng script.
      if {[catch {
        add_wave -into $group -radix $radix $sys/$block/$signal
      } msg]} {
        puts "Bo qua song $block/$signal: $msg"
      }
    }
  }
}

# -----------------------------------------------------------------------------
# 5. Chạy tới khi testbench gọi $finish
# -----------------------------------------------------------------------------
run all
