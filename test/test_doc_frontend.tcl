# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

lappend auto_path [file dirname [file dirname [file normalize [info script]]]]
package require aurig::doc

proc equal {actual expected label} {
    if {$actual ne $expected} { error "$label: expected <$expected>, got <$actual>" }
}

proc write_file {path contents} {
    set ch [open $path w]
    puts -nonewline $ch $contents
    close $ch
}

proc scan_enter {command operation} {
    lappend ::calls [lrange $command 1 end]
}

proc context_enter {command operation} {
    lassign $command name context scannerArgs receipt
    upvar 1 $receipt observation
    equal $observation {} fresh-receipt
    lappend ::contexts [list $context $scannerArgs]
}

proc edit_source_after_scan {command code result operation} {
    set path [lindex [lindex $command 2] 1]
    set ch [open $path a]
    puts $ch "-- changed after discovery"
    close $ch
}

proc exercise {root} {
    set src [file join $root leaf.vhd]
    write_file $src {entity leaf is
end entity leaf;
architecture rtl of leaf is
begin
end architecture rtl;
}
    set manifest [file join $root project.yaml]
    write_file $manifest {project_name: frontend-test
top: leaf
file_sets:
  rtl:
    - lib: work
      vhdl_std: "2008"
      src: [leaf.vhd, leaf.vhd]
}
    set legacy ::aurig::core::analyze::vhdlscan
    trace add execution $legacy enter scan_enter
    set args [list -config $manifest -outdir [file join $root legacy] -format md]
    set ::calls {}
    ::aurig::doc::project_documenter {*}$args
    equal $::calls [list [list -in $src -verbosity 0]] default-one-scan
    set ::calls {}
    ::aurig::doc::project_documenter {*}$args --vhdl-frontend legacy
    equal $::calls [list [list -in $src -verbosity 0]] explicit-legacy-one-scan

    set scanner ::aurig::core::analyze::vhdlscan_with_context
    set out [file join $root experimental]
    set args [list -config $manifest -outdir $out -format md --vhdl-frontend experimental]
    if {![llength [info commands $scanner]]} {
        set ::calls {}
        equal [catch {::aurig::doc::project_documenter {*}$args} msg opts] 1 missing-capability
        equal [dict get $opts -errorcode] {AURIG DOC FRONTEND CAPABILITY} capability-code
        equal $::calls {} no-scan-on-config-error
        equal [file exists $out] 0 no-output-on-config-error
        return
    }

    trace add execution $scanner enter context_enter
    set ::calls {}
    set ::contexts {}
    equal [::aurig::doc::project_documenter {*}$args] $out project-return
    equal $::calls {} admitted-no-legacy
    equal [llength $::contexts] 1 discovery-reused
    lassign [lindex $::contexts 0] context scanArgs
    equal $scanArgs [list -in $src -verbosity 0] original-argv
    equal [dict get $context source fileset] rtl bound-fileset
    equal [dict get $context source library] work bound-library
    equal [dict get $context edition kind] fileset provenance-kind
    equal [file isfile [file join $out leaf.md]] 1 page-rendered

    set second [file join $root another.yaml]
    write_file $second {project_name: conflict-test
file_sets:
  rtl:
    - lib: work
      vhdl_std: "2008"
      src: [leaf.vhd]
  sim:
    - lib: work
      vhdl_std: "1993"
      src: [leaf.vhd]
}
    set ::calls {}
    set ::contexts {}
    ::aurig::doc::project_documenter {*}$args -config $second
    equal $::calls [list [list -in $src -verbosity 0]] refused-once
    equal [dict get [lindex $::contexts 0 0] edition state] conflicting conflicting-membership

    set ::calls {}
    set ::contexts {}
    ::aurig::doc::documenter -input $src -output [file join $root single.html] -format html \
        --vhdl-frontend experimental -vhdl-std 2008
    equal $::calls {} explicit-file-admitted
    equal [dict get [lindex $::contexts 0 0] edition kind] explicit-file file-provenance

    set ::calls {}
    trace add execution $scanner leave edit_source_after_scan
    set code [catch {::aurig::doc::project_documenter {*}$args -config $manifest} msg opts]
    trace remove execution $scanner leave edit_source_after_scan
    equal $code 1 changed-source-rejected
    equal [dict get $opts -errorcode] {AURIG DOC FRONTEND SOURCE_CHANGED} changed-source-code
    equal $::calls {} changed-source-no-legacy
    if {[dict exists $opts -errorstack]} {
        equal [string first "architecture rtl of leaf is" [dict get $opts -errorstack]] -1 no-snapshot-in-error-stack
    }
}

set root [file normalize [file join [pwd] doc_frontend_[pid]_[clock clicks]]]
file mkdir $root
set failed [catch {exercise $root} msg opts]
file delete -force $root
if {$failed} {
    puts stderr [dict get $opts -errorinfo]
    exit 1
}
puts "PASS: Doc frontend selection and routing"
