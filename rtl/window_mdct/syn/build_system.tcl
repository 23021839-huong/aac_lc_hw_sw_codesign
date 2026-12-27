# =============================================================================
# build_system.tcl: từ block design ra file nạp cho PYNQ (Vivado 2021.2)
#
# Chạy sau khi bd_aac_accel.tcl đã báo PASS, từ thư mục window_mdct:
#
#   vivado -mode batch -source syn/build_system.tcl
#
# Nhớ đóng project aac_system trong giao diện Vivado trước khi chạy.
#
# CÁC BƯỚC
#   1. Tạo file VHDL bao ngoài block design (wrapper), dùng làm khối trên cùng
#   2. Tổng hợp cả hệ: PS, DMA, bộ nối AXI, aac_accel
#   3. Place & route
#   4. Kiểm tra timing. Nếu KHÔNG đạt 100 MHz thì dừng, không tạo bitstream
#   5. Tạo bitstream và chép hai file cho PYNQ
#
# KẾT QUẢ, trong syn/out_sys:
#   aac_system.bit        cấu hình FPGA
#   aac_system.hwh        mô tả phần cứng (địa chỉ, clock) để PYNQ đọc;
#                         phải cùng tên và cùng thư mục với file .bit
#   build_summary.txt     bảng tổng kết, giống phần in ra màn hình
#   timing_summary.rpt, timing_worst.rpt, util.rpt, util_hier.rpt
# =============================================================================

set name  aac_system
set jobs  4                 ;# số tiến trình Vivado chạy song song
set clock clk_fpga_0        ;# tên Vivado đặt cho FCLK_CLK0

set here [file dirname [file normalize [info script]]]   ;# .../window_mdct/syn
set prj  $here/bd_prj
set out  $here/out_sys

if {![file exists $prj/$name.xpr]} {
  error "Chua co $prj/$name.xpr. Hay chay bd_aac_accel.tcl truoc."
}
file mkdir $out
# Xóa kết quả của lần trước, để không nhầm bản cũ với bản vừa tạo.
file delete $out/$name.bit $out/$name.hwh $out/build_summary.txt

# Dừng với thông báo rõ ràng nếu một bước chưa chạy xong.
proc need_complete {run step} {
  set status [get_property STATUS [get_runs $run]]
  puts "$run: $status"
  if {![string match "*$step Complete*" $status]} {
    foreach r [get_runs] {
      puts "  $r: [get_property STATUS $r]   [get_property DIRECTORY $r]/runme.log"
    }
    error "$run chua xong buoc $step. Xem dong ERROR trong runme.log o tren."
  }
}

# -----------------------------------------------------------------------------
# 1. Wrapper
# -----------------------------------------------------------------------------
open_project $prj/$name.xpr
set bd [get_files $name.bd]
generate_target all $bd                     ;# sinh mã của các IP và file .hwh
if {[get_files -quiet ${name}_wrapper.vhd] eq ""} {
  add_files -norecurse [make_wrapper -files $bd -top]
}
set_property top ${name}_wrapper [current_fileset]
update_compile_order -fileset sources_1

# -----------------------------------------------------------------------------
# 2. Tổng hợp
# -----------------------------------------------------------------------------
reset_run synth_1
launch_runs synth_1 -jobs $jobs
wait_on_run synth_1
need_complete synth_1 synth_design

# -----------------------------------------------------------------------------
# 3. Place & route
# -----------------------------------------------------------------------------
launch_runs impl_1 -to_step route_design -jobs $jobs
wait_on_run impl_1
need_complete impl_1 route_design

# -----------------------------------------------------------------------------
# 4. Timing và tài nguyên
# -----------------------------------------------------------------------------
open_run impl_1
report_timing_summary -file $out/timing_summary.rpt
report_timing -setup -max_paths 10 -file $out/timing_worst.rpt
report_utilization -file $out/util.rpt
report_utilization -hierarchical -file $out/util_hier.rpt

# Vivado in câu này khi mọi ràng buộc (setup, hold, độ rộng xung) đều đạt.
set met [string match "*All user specified timing constraints are met.*" \
  [report_timing_summary -return_string]]

set setup  [lindex [get_timing_paths -setup -max_paths 1] 0]
set hold   [lindex [get_timing_paths -hold -max_paths 1] 0]
set period [get_property PERIOD [get_clocks $clock]]

set lines {}
lappend lines "SUMMARY $name, ca he PS + DMA + aac_accel"
lappend lines "Clock $clock : $period ns (can 10.000)"
lappend lines "WNS (setup)      : [get_property SLACK $setup] ns"
lappend lines "WHS (hold)       : [get_property SLACK $hold] ns"
lappend lines "Duong cham nhat  : [get_property STARTPOINT_PIN $setup]"
lappend lines "            toi  : [get_property ENDPOINT_PIN $setup]"
lappend lines "So tang logic    : [get_property LOGIC_LEVELS $setup]"

# Tài nguyên cả hệ. Cột "Util%" là phần trăm đã dùng của chip.
foreach row [split [report_utilization -return_string] "\n"] {
  if {[regexp {^\| (Site Type|Slice LUTs|Slice Registers|Block RAM Tile|DSPs)\*? +\|} $row]} {
    if {[lsearch -exact $lines $row] < 0} { lappend lines $row }
  }
}

set ok [expr {$met && $period == 10}]
if {$ok} {
  lappend lines "TIMING: PASS, dat 100 MHz"
} else {
  lappend lines "TIMING: FAIL, khong tao bitstream"
}

# -----------------------------------------------------------------------------
# 5. Bitstream và file cho PYNQ (chỉ khi timing đạt)
# -----------------------------------------------------------------------------
if {$ok} {
  close_design
  launch_runs impl_1 -to_step write_bitstream -jobs $jobs
  wait_on_run impl_1
  need_complete impl_1 write_bitstream

  file copy -force $prj/$name.runs/impl_1/${name}_wrapper.bit $out/$name.bit
  file copy -force $prj/$name.gen/sources_1/bd/$name/hw_handoff/$name.hwh $out/$name.hwh
  foreach ext {bit hwh} {
    lappend lines "$name.$ext : [file size $out/$name.$ext] byte"
  }
  lappend lines "KET QUA: PASS, hai file nam trong $out"
} else {
  lappend lines "KET QUA: FAIL"
}

set fp [open $out/build_summary.txt w]
puts $fp [join $lines "\n"]
close $fp
puts "\n[join $lines "\n"]\n"
