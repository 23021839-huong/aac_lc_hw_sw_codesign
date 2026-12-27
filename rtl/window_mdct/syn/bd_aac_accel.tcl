# =============================================================================
# bd_aac_accel.tcl: nối PS -> AXI DMA -> aac_accel trong Vivado 2021.2
#
# Cách chạy, từ thư mục window_mdct:
#
#   vivado -mode batch -source syn/bd_aac_accel.tcl     (chỉ in kết quả)
#   vivado -source syn/bd_aac_accel.tcl                 (mở luôn giao diện)
#
# Script chỉ tạo project và block design, nối dây, rồi kiểm tra kết nối.
# KHÔNG tổng hợp, KHÔNG tạo bitstream.
#
# Kết quả nằm trong syn/bd_prj:
#   aac_system.xpr   project, mở lại bằng Vivado
#   bd_summary.txt   bảng kiểm tra kết nối, giống phần in ra màn hình
#
# SƠ ĐỒ
#
#   Đường điều khiển (AXI4-Lite), CPU ghi và đọc thanh ghi:
#     ps7_0/M_AXI_GP0 -> axi_ctrl -> dma_0/S_AXI_LITE      0x4040_0000
#                                 -> aac_accel_0/s_axi     0x43C0_0000
#
#   Đường dữ liệu, DMA tự đọc và ghi DDR:
#     DDR -> ps7_0/S_AXI_HP0 -> axi_data -> dma_0 (MM2S) -> aac_accel_0/s_axis
#     aac_accel_0/m_axis -> dma_0 (S2MM) -> axi_data -> ps7_0/S_AXI_HP0 -> DDR
#
#   Ngắt:
#     dma_0/mm2s_introut, dma_0/s2mm_introut, aac_accel_0/irq
#       -> irq_concat -> ps7_0/IRQ_F2P
#
#   Cả hệ chạy một clock: FCLK_CLK0 = 100 MHz.
# =============================================================================

set part     xc7z020clg400-1    ;# chip của board PYNQ-Z2
set bd_name  aac_system

set here [file dirname [file normalize [info script]]]   ;# .../window_mdct/syn
set root [file dirname $here]                            ;# .../window_mdct

# tb/system/sim_system.tcl gọi lại script này để dựng đúng hệ thống này cho mô
# phỏng, ở thư mục khác và bằng Verilog. Chạy riêng thì dùng hai giá trị sau.
if {![info exists bd_prj_dir]}  { set bd_prj_dir  $here/bd_prj }
if {![info exists bd_language]} { set bd_language VHDL }
set prj $bd_prj_dir

# Không ghi đè project cũ, vì có thể bạn đã sửa tay trong giao diện.
if {[file exists $prj]} {
  error "Da co $prj. Hay doi ten hoac xoa thu muc do roi chay lai."
}

# -----------------------------------------------------------------------------
# 1. Tạo project và thêm mã nguồn VHDL
# -----------------------------------------------------------------------------
# Các file con dùng VHDL-2008.
set files_2008 {}
foreach f {
  fft_radix2_pkg fft_radix2_addr_gen fft_radix2_butterfly fft_radix2_control
  fft_radix2_twiddle_rom fft_radix2_memory fft_radix2_core
} {
  lappend files_2008 $root/fft_radix2_core/rtl/$f.vhd
}
foreach f {
  mdct_pkg mdct_window_rom mdct_rotation_rom
  mdct_pcm_memory mdct_work_memory mdct_fft_cache_memory mdct_spectrum_memory
  mdct_control mdct_window_fold mdct_dct4_pre mdct_dct4_post mdct_core
} {
  lappend files_2008 $root/rtl/$f.vhd
}
foreach f [concat $files_2008 $root/rtl/aac_accel.vhd] {
  if {![file exists $f]} { error "Thieu file $f" }
}

create_project $bd_name $prj -part $part
set_property target_language $bd_language [current_project]

add_files -norecurse $files_2008
set_property file_type {VHDL 2008} [get_files $files_2008]

# aac_accel.vhd phải để kiểu VHDL thường: block design không nhận khối RTL có
# file trên cùng là VHDL-2008 (UG994, Limitations of the Module Reference).
add_files -norecurse $root/rtl/aac_accel.vhd
set_property file_type VHDL [get_files $root/rtl/aac_accel.vhd]
update_compile_order -fileset sources_1

# -----------------------------------------------------------------------------
# 2. Đặt các khối vào block design
# -----------------------------------------------------------------------------
create_bd_design $bd_name

# --- 2a. PS (CPU ARM, bộ điều khiển DDR) -------------------------------------
# Các giá trị lấy từ base.tcl của Pynq-Z2, kho Xilinx/PYNQ, bản v2.7.0.
#
# Vì sao phải khai báo thạch anh 50 MHz và các ngoại vi của board:
#   Khi nạp overlay, PYNQ chỉ ghi hai bộ chia của FCLK_CLK0 (lấy từ file .hwh)
#   và không đổi IO PLL. IO PLL trên board chạy 1000 MHz, nên hai bộ chia phải
#   có tích bằng 10. Vivado lại tự chọn tần số IO PLL theo những ngoại vi đang
#   bật. Nếu không bật cái nào, nó chọn 1600 MHz với bộ chia 4 x 4, và trên
#   board FCLK_CLK0 chỉ còn 1000 / 16 = 62.5 MHz.
#   Ethernet cần 125 MHz và QSPI cần 200 MHz, nên khi bật cả hai, IO PLL phải
#   là 1000 MHz. Các ngoại vi này nằm trong PS, không tốn tài nguyên FPGA.
#
# Khi chạy ảnh PYNQ, DDR đã được cấu hình lúc khởi động từ thẻ SD. Phần DDR
# dưới đây giúp Vivado biết đúng dung lượng 512 MB.
set ps7_0 [create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7_0]
set_property -dict [list \
  CONFIG.PCW_CRYSTAL_PERIPHERAL_FREQMHZ   {50} \
  CONFIG.PCW_APU_PERIPHERAL_FREQMHZ       {650} \
  CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ     {100} \
  CONFIG.PCW_USE_M_AXI_GP0                {1} \
  CONFIG.PCW_USE_S_AXI_HP0                {1} \
  CONFIG.PCW_S_AXI_HP0_DATA_WIDTH         {64} \
  CONFIG.PCW_USE_FABRIC_INTERRUPT         {1} \
  CONFIG.PCW_IRQ_F2P_INTR                 {1} \
  CONFIG.PCW_PRESET_BANK0_VOLTAGE         {LVCMOS 3.3V} \
  CONFIG.PCW_PRESET_BANK1_VOLTAGE         {LVCMOS 1.8V} \
  CONFIG.PCW_QSPI_PERIPHERAL_ENABLE       {1} \
  CONFIG.PCW_QSPI_QSPI_IO                 {MIO 1 .. 6} \
  CONFIG.PCW_QSPI_GRP_SINGLE_SS_ENABLE    {1} \
  CONFIG.PCW_QSPI_GRP_SINGLE_SS_IO        {MIO 1 .. 6} \
  CONFIG.PCW_QSPI_GRP_FBCLK_ENABLE        {1} \
  CONFIG.PCW_QSPI_GRP_FBCLK_IO            {MIO 8} \
  CONFIG.PCW_QSPI_PERIPHERAL_FREQMHZ      {200} \
  CONFIG.PCW_ENET0_PERIPHERAL_ENABLE      {1} \
  CONFIG.PCW_ENET0_ENET0_IO               {MIO 16 .. 27} \
  CONFIG.PCW_ENET0_GRP_MDIO_ENABLE        {1} \
  CONFIG.PCW_ENET0_GRP_MDIO_IO            {MIO 52 .. 53} \
  CONFIG.PCW_ENET0_PERIPHERAL_FREQMHZ     {1000 Mbps} \
  CONFIG.PCW_SD0_PERIPHERAL_ENABLE        {1} \
  CONFIG.PCW_SD0_SD0_IO                   {MIO 40 .. 45} \
  CONFIG.PCW_SD0_GRP_CD_ENABLE            {1} \
  CONFIG.PCW_SD0_GRP_CD_IO                {MIO 47} \
  CONFIG.PCW_SDIO_PERIPHERAL_FREQMHZ      {50} \
  CONFIG.PCW_UART0_PERIPHERAL_ENABLE      {1} \
  CONFIG.PCW_UART0_UART0_IO               {MIO 14 .. 15} \
  CONFIG.PCW_UART_PERIPHERAL_FREQMHZ      {100} \
  CONFIG.PCW_USB0_PERIPHERAL_ENABLE       {1} \
  CONFIG.PCW_USB0_USB0_IO                 {MIO 28 .. 39} \
  CONFIG.PCW_UIPARAM_DDR_PARTNO           {Custom} \
  CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE      {DDR 3} \
  CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH        {16 Bit} \
  CONFIG.PCW_UIPARAM_DDR_DRAM_WIDTH       {16 Bits} \
  CONFIG.PCW_UIPARAM_DDR_DEVICE_CAPACITY  {4096 MBits} \
  CONFIG.PCW_UIPARAM_DDR_ROW_ADDR_COUNT   {15} \
  CONFIG.PCW_UIPARAM_DDR_COL_ADDR_COUNT   {10} \
  CONFIG.PCW_UIPARAM_DDR_BANK_ADDR_COUNT  {3} \
  CONFIG.PCW_UIPARAM_DDR_SPEED_BIN        {DDR3_1066F} \
  CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ         {525} \
  CONFIG.PCW_UIPARAM_DDR_CL               {7} \
  CONFIG.PCW_UIPARAM_DDR_CWL              {6} \
  CONFIG.PCW_UIPARAM_DDR_T_FAW            {40.0} \
  CONFIG.PCW_UIPARAM_DDR_T_RAS_MIN        {35.0} \
  CONFIG.PCW_UIPARAM_DDR_T_RC             {50.625} \
  CONFIG.PCW_UIPARAM_DDR_T_RCD            {13.125} \
  CONFIG.PCW_UIPARAM_DDR_T_RP             {13.125} \
] $ps7_0

# --- 2b. Bộ tạo reset đồng bộ với clock 100 MHz ------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset:5.0 rst_100m

# --- 2c. AXI DMA -------------------------------------------------------------
#   c_include_sg 0              chế độ đơn giản, không dùng scatter-gather
#   c_sg_length_width 14        gói dài nhất 2^14 - 1 = 16383 byte; mỗi frame
#                               stereo cần 8192 byte ở mỗi chiều
#   c_m_axis_mm2s_tdata_width   16 bit: mỗi beat là một mẫu PCM
# Stream S2MM rộng 32 bit theo m_axis của aac_accel. Mục 5 kiểm tra lại.
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_dma:7.1 dma_0
set_property -dict [list \
  CONFIG.c_include_sg               {0} \
  CONFIG.c_sg_include_stscntrl_strm {0} \
  CONFIG.c_sg_length_width          {14} \
  CONFIG.c_include_mm2s             {1} \
  CONFIG.c_include_s2mm             {1} \
  CONFIG.c_m_axi_mm2s_data_width    {32} \
  CONFIG.c_m_axis_mm2s_tdata_width  {16} \
  CONFIG.c_m_axi_s2mm_data_width    {32} \
] [get_bd_cells dma_0]

# --- 2d. IP của mình, lấy thẳng từ mã VHDL -----------------------------------
create_bd_cell -type module -reference aac_accel aac_accel_0

# --- 2e. Bộ nối AXI ----------------------------------------------------------
# axi_ctrl: một master (CPU), hai slave (thanh ghi của DMA và của aac_accel).
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_interconnect:2.1 axi_ctrl
set_property -dict [list CONFIG.NUM_SI {1} CONFIG.NUM_MI {2}] [get_bd_cells axi_ctrl]

# axi_data: hai master (hai kênh của DMA), một slave (cổng HP0 vào DDR).
create_bd_cell -type ip -vlnv xilinx.com:ip:smartconnect:1.0 axi_data
set_property -dict [list CONFIG.NUM_SI {2} CONFIG.NUM_MI {1}] [get_bd_cells axi_data]

# --- 2f. Gộp ba dây ngắt thành một bus ---------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:xlconcat:2.1 irq_concat
set_property CONFIG.NUM_PORTS {3} [get_bd_cells irq_concat]

# --- 2g. Chân cố định của PS ra ngoài chip -----------------------------------
create_bd_intf_port -mode Master -vlnv xilinx.com:interface:ddrx_rtl:1.0 DDR
create_bd_intf_port -mode Master \
  -vlnv xilinx.com:display_processing_system7:fixedio_rtl:1.0 FIXED_IO

# -----------------------------------------------------------------------------
# 3. Nối dây
# -----------------------------------------------------------------------------
connect_bd_intf_net [get_bd_intf_pins ps7_0/DDR]      [get_bd_intf_ports DDR]
connect_bd_intf_net [get_bd_intf_pins ps7_0/FIXED_IO] [get_bd_intf_ports FIXED_IO]

# Mỗi dòng: chân phát, chân nhận. Bảng này cũng được dùng để kiểm tra ở mục 5.
set intf_links {
  ps7_0/M_AXI_GP0     axi_ctrl/S00_AXI
  axi_ctrl/M00_AXI    dma_0/S_AXI_LITE
  axi_ctrl/M01_AXI    aac_accel_0/s_axi
  dma_0/M_AXI_MM2S    axi_data/S00_AXI
  dma_0/M_AXI_S2MM    axi_data/S01_AXI
  axi_data/M00_AXI    ps7_0/S_AXI_HP0
  dma_0/M_AXIS_MM2S   aac_accel_0/s_axis
  aac_accel_0/m_axis  dma_0/S_AXIS_S2MM
}
foreach {from to} $intf_links {
  connect_bd_intf_net [get_bd_intf_pins $from] [get_bd_intf_pins $to]
}

# Clock, reset và ngắt: một chân phát, nhiều chân nhận.
set wire_links {
  ps7_0/FCLK_CLK0 {
    ps7_0/M_AXI_GP0_ACLK ps7_0/S_AXI_HP0_ACLK
    rst_100m/slowest_sync_clk
    axi_ctrl/ACLK axi_ctrl/S00_ACLK axi_ctrl/M00_ACLK axi_ctrl/M01_ACLK
    axi_data/aclk
    dma_0/s_axi_lite_aclk dma_0/m_axi_mm2s_aclk dma_0/m_axi_s2mm_aclk
    aac_accel_0/aclk
  }
  ps7_0/FCLK_RESET0_N {
    rst_100m/ext_reset_in
  }
  rst_100m/interconnect_aresetn {
    axi_ctrl/ARESETN axi_data/aresetn
  }
  rst_100m/peripheral_aresetn {
    axi_ctrl/S00_ARESETN axi_ctrl/M00_ARESETN axi_ctrl/M01_ARESETN
    dma_0/axi_resetn
    aac_accel_0/aresetn
  }
  dma_0/mm2s_introut { irq_concat/In0 }
  dma_0/s2mm_introut { irq_concat/In1 }
  aac_accel_0/irq    { irq_concat/In2 }
  irq_concat/dout    { ps7_0/IRQ_F2P }
}
foreach {from sinks} $wire_links {
  foreach to $sinks {
    connect_bd_net [get_bd_pins $from] [get_bd_pins $to]
  }
}

# -----------------------------------------------------------------------------
# 4. Bản đồ địa chỉ
# -----------------------------------------------------------------------------
# CPU nhìn thấy hai vùng thanh ghi. aac_accel dùng 12 bit địa chỉ, tức 4 KB.
set cpu [get_bd_addr_spaces ps7_0/Data]
assign_bd_address -offset 0x40400000 -range 64K -target_address_space $cpu \
  [get_bd_addr_segs dma_0/S_AXI_LITE/*]
assign_bd_address -offset 0x43C00000 -range 4K -target_address_space $cpu \
  [get_bd_addr_segs aac_accel_0/s_axi/*]
# Phần còn lại: hai kênh của DMA nhìn thấy toàn bộ DDR qua HP0.
assign_bd_address

# -----------------------------------------------------------------------------
# 5. Kiểm tra
# -----------------------------------------------------------------------------
regenerate_bd_layout
set validate_error ""
if {[catch {validate_bd_design} msg]} { set validate_error $msg }
save_bd_design          ;# lưu cả khi có lỗi, để mở giao diện xem chỗ sai

set lines {}
set fails 0
# Hai chân có chung ít nhất một dây hay không.
proc same_net {nets_a nets_b} {
  foreach n $nets_a { if {[lsearch -exact $nets_b $n] >= 0} { return 1 } }
  return 0
}
# Ghi một dòng OK hoặc FAIL vào bảng tổng kết.
proc check {ok text} {
  global lines fails
  if {$ok} { lappend lines "  OK    $text" } else { lappend lines "  FAIL  $text"; incr fails }
}

lappend lines "SUMMARY $bd_name, $part"
check [expr {$validate_error eq ""}] "validate_bd_design $validate_error"

lappend lines "Duong AXI:"
foreach {from to} $intf_links {
  set net  [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins $from]]
  set net2 [get_bd_intf_nets -quiet -of_objects [get_bd_intf_pins $to]]
  check [same_net $net $net2] "$from -> $to"
}

lappend lines "Clock, reset, ngat:"
foreach {from sinks} $wire_links {
  set net [get_bd_nets -quiet -of_objects [get_bd_pins $from]]
  foreach to $sinks {
    set net2 [get_bd_nets -quiet -of_objects [get_bd_pins $to]]
    check [same_net $net $net2] "$from -> $to"
  }
}

lappend lines "Do rong stream (byte moi beat):"
foreach {pin want} {
  dma_0/M_AXIS_MM2S   2
  aac_accel_0/s_axis  2
  aac_accel_0/m_axis  4
  dma_0/S_AXIS_S2MM   4
} {
  set got [get_property CONFIG.TDATA_NUM_BYTES [get_bd_intf_pins $pin]]
  check [expr {$got eq $want}] "$pin = $got (can $want)"
}

lappend lines "Clock:"
set hz [get_property CONFIG.FREQ_HZ [get_bd_pins aac_accel_0/aclk]]
check [expr {$hz == 100000000}] "aac_accel_0/aclk = $hz Hz (can 100000000)"
# PYNQ ghi hai bộ chia này vào phần cứng khi nạp overlay. IO PLL của board là
# 1000 MHz, nên tích hai bộ chia phải bằng 10 mới ra 100 MHz.
set div0 [get_property CONFIG.PCW_FCLK0_PERIPHERAL_DIVISOR0 $ps7_0]
set div1 [get_property CONFIG.PCW_FCLK0_PERIPHERAL_DIVISOR1 $ps7_0]
set pll  [get_property CONFIG.PCW_IO_IO_PLL_FREQMHZ $ps7_0]
check [expr {$div0 * $div1 == 10 && $pll == 1000}] \
  "FCLK0 = IO PLL $pll MHz / ($div0 x $div1) (can 1000 / 10)"

lappend lines "Dia chi:"
foreach space {ps7_0/Data dma_0/Data_MM2S dma_0/Data_S2MM} {
  set segs [get_bd_addr_segs -quiet -of_objects [get_bd_addr_spaces $space]]
  check [expr {[llength $segs] > 0}] "$space co [llength $segs] vung"
  foreach seg $segs {
    lappend lines "          $seg  offset [get_property OFFSET $seg]  range [get_property RANGE $seg]"
  }
}

lappend lines "CRITICAL WARNING: [get_msg_config -count -severity {CRITICAL WARNING}]"
if {$fails == 0} {
  lappend lines "KET QUA: PASS"
} else {
  lappend lines "KET QUA: FAIL ($fails muc)"
}

set fp [open $prj/bd_summary.txt w]
puts $fp [join $lines "\n"]
close $fp
puts "\n[join $lines "\n"]\n"
