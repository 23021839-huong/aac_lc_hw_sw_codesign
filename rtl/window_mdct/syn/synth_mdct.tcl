# Out-of-context synthesis and implementation of mdct_core (Vivado 2021.2).
#
#   cd syn
#   vivado -mode batch -source synth_mdct.tcl
#
# Out-of-context: the ports are not pins, so only register-to-register paths
# are timed.  Reports and the routed checkpoint are written to syn/out.

set part   xc7z020clg400-1
set period 10.000           ;# ns, 100 MHz

set here [file dirname [file normalize [info script]]]
set root [file dirname $here]
set out  $here/out
file mkdir $out

# Bottom-up order: a file comes after everything it uses.
foreach f {
  fft_radix2_pkg fft_radix2_addr_gen fft_radix2_butterfly fft_radix2_control
  fft_radix2_twiddle_rom fft_radix2_memory fft_radix2_core
} {
  read_vhdl -vhdl2008 $root/fft_radix2_core/rtl/$f.vhd
}
foreach f {
  mdct_pkg mdct_window_rom mdct_rotation_rom
  mdct_pcm_memory mdct_work_memory mdct_fft_cache_memory mdct_spectrum_memory
  mdct_control mdct_window_fold mdct_dct4_pre mdct_dct4_post mdct_core
} {
  read_vhdl -vhdl2008 $root/rtl/$f.vhd
}

# The clock must be known before synthesis, so that synthesis is timing driven.
set fp [open $out/clock.xdc w]
puts $fp "create_clock -name clk -period $period \[get_ports clk\]"
close $fp
read_xdc $out/clock.xdc

synth_design -top mdct_core -part $part -mode out_of_context
report_utilization -hierarchical -file $out/util_synth_hier.rpt

opt_design
place_design
phys_opt_design
route_design

report_utilization -file $out/util_route.rpt
report_utilization -hierarchical -file $out/util_route_hier.rpt
report_timing_summary -file $out/timing_summary.rpt
report_timing -setup -max_paths 10 -file $out/timing_worst.rpt
write_checkpoint -force $out/mdct_core_routed.dcp

# Short summary, also saved to out/summary.txt.
set setup [get_timing_paths -setup -max_paths 1]
set hold  [get_timing_paths -hold -max_paths 1]
set wns   [get_property SLACK $setup]
set lines {}
lappend lines "SUMMARY mdct_core, $part, clock $period ns"
lappend lines "WNS (setup): $wns ns"
lappend lines "WHS (hold) : [get_property SLACK $hold] ns"
lappend lines [format "Fmax       : %.1f MHz" [expr {1000.0 / ($period - $wns)}]]
lappend lines "Worst from : [get_property STARTPOINT_PIN $setup]"
lappend lines "Worst to   : [get_property ENDPOINT_PIN $setup]"
lappend lines "Logic lvls : [get_property LOGIC_LEVELS $setup]"
foreach row [split [report_utilization -return_string] "\n"] {
  if {[regexp {^\| (Site Type|Slice LUTs|Slice Registers|Block RAM Tile|DSPs)\*? +\|} $row]} {
    if {[lsearch -exact $lines $row] < 0} { lappend lines $row }
  }
}

# Slack xấu nhất của từng khối con, để biết còn khối nào chưa đạt.
# Mỗi điểm cuối (thanh ghi, BRAM, DSP) có một đường, xếp từ xấu tới tốt, nên
# đường đầu tiên gặp ở một khối chính là đường xấu nhất đi vào khối đó.
# Slack âm = chưa đạt; "levels" = số tầng logic trên đường.
lappend lines "Worst setup path into each block:"
set seen {}
foreach path [get_timing_paths -setup -nworst 1 -max_paths 20000] {
  set from [get_property STARTPOINT_PIN $path]
  set to   [get_property ENDPOINT_PIN $path]
  if {![regexp {^(u_[^/]+)/} $to -> block]} { set block "(top)" }
  if {[lsearch -exact $seen $block] >= 0} { continue }
  lappend seen $block
  lappend lines [format "  %-18s slack %7.3f ns, levels %2d" $block \
    [get_property SLACK $path] [get_property LOGIC_LEVELS $path]]
  lappend lines "      $from -> $to"
}
set fp [open $out/summary.txt w]
puts $fp [join $lines "\n"]
close $fp
puts "\n[join $lines "\n"]\n"
