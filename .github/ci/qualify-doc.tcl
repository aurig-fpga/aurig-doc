# SPDX-License-Identifier: Apache-2.0
# Copyright 2024-2026 LogiMentor S.r.l.

# Hosted qualification for the published Doc checkout. This helper belongs
# to the workflow checkout so the tested source can stay at its exact pin.
proc equal {actual expected label} {
    if {$actual ne $expected} { error "$label: expected <$expected>, got <$actual>" }
}

proc checkout_identity {root expected label} {
    equal [exec git -C $root rev-parse HEAD] $expected "$label revision"
    puts "$label revision: $expected"
}

proc loaded_source {command code result operation} {
    if {$code != 0} { return }
    set path [file normalize [lindex $command end]]
    lappend ::loaded $path
    # Observe the real analyzer after the context scanner loads it lazily.
    if {$path eq [file join $::core experimental vhdl frontend.tcl]} {
        trace add execution ::vhdl_index::analyze_with_reader enter record_attempt
    }
}

proc record_legacy {command operation} {
    lappend ::legacyCalls [lrange $command 1 end]
}

proc record_context {command operation} {
    lappend ::contextCalls [lindex $command 2]
}

proc record_attempt {command operation} {
    lappend ::analysisCalls [lrange $command 1 2]
}

proc write_fixture {path text} {
    set channel [open $path w]
    fconfigure $channel -encoding utf-8 -translation lf
    try { puts -nonewline $channel $text } finally { close $channel }
}

proc require_fragment {path fragment} {
    set channel [open $path r]
    fconfigure $channel -encoding utf-8
    try { set content [read $channel] } finally { close $channel }
    if {[string first $fragment $content] < 0} {
        error "Missing expected RC3C-03 content in [file tail $path]: $fragment"
    }
}

proc qualify_routes {root capability} {
    # The accepted RC3C-03 fixture. The block's first instance is absent
    # from legacy hierarchy and restored by the admitted context route.
    set top [file join $root top.vhd]
    set leaf [file join $root leaf.vhd]
    set config [file join $root project.yaml]
    write_fixture $top {entity e is end entity;
architecture rtl of e is
begin
B : block is
begin
    U : entity work.leaf port map (d => x, q => open);
end block B;
end architecture rtl;
}
    write_fixture $leaf {entity leaf is
    port (d : in integer; q : out integer);
end entity leaf;

architecture rtl of leaf is
begin
    q <= d;
end architecture rtl;
}
    write_fixture $config {schema_version: "1"
project_name: approved_hierarchy
top: e
file_sets:
  rtl:
    - lib: work
      vhdl_std: "2008"
      src:
        - top.vhd
        - leaf.vhd
}
    set leafArgs [list -in $leaf -verbosity 0]
    set topArgs [list -in $top -verbosity 0]
    trace add execution ::aurig::core::analyze::vhdlscan enter record_legacy
    if {$capability eq "1"} {
        trace add execution ::aurig::core::analyze::vhdlscan_with_context enter record_context
    }
    foreach format {html md} {
        set legacyDir [file join $root "legacy-$format"]
        set optDir [file join $root "experimental-$format"]
        set args [list -config $config -format $format]
        set ::legacyCalls {}
        set ::contextCalls {}
        set ::analysisCalls {}
        ::aurig::doc::project_documenter {*}$args -outdir $legacyDir
        equal $::legacyCalls [list $leafArgs $topArgs] "$format default scan vectors"
        equal $::contextCalls {} "$format default context calls"
        equal $::analysisCalls {} "$format default native attempts"
        equal [file exists [file join $legacyDir "leaf.$format"]] 0 "$format legacy hierarchy"

        set ::legacyCalls {}
        if {$capability eq "absent"} {
            set code [catch {
                ::aurig::doc::project_documenter {*}$args -outdir $optDir --vhdl-frontend experimental
            } message options]
            equal $code 1 "$format unavailable opt-in completion"
            equal [dict get $options -errorcode] {AURIG DOC FRONTEND CAPABILITY} "$format unavailable opt-in code"
            equal $::legacyCalls {} "$format unavailable opt-in calls"
            equal [file exists $optDir] 0 "$format unavailable opt-in output"
            puts "QUALIFICATION $format capability-absent rejected before scanning"
            continue
        }

        ::aurig::doc::project_documenter {*}$args -outdir $optDir --vhdl-frontend experimental
        equal $::contextCalls [list $leafArgs $topArgs] "$format context scan vectors"
        equal $::analysisCalls [list [list $leaf 2008] [list $top 2008]] "$format native attempts"
        equal $::legacyCalls [list $leafArgs] "$format fallback scan vector"
        equal [file isfile [file join $optDir "leaf.$format"]] 1 "$format restored child"
        equal [file isfile [file join $optDir src_leaf.vhd.html]] 1 "$format restored child viewer"
        if {$format eq "html"} {
            require_fragment [file join $optDir index.html] {href='leaf.html'>work.leaf</a>}
            require_fragment [file join $optDir e.html] {<td>U</td><td>6</td>}
            require_fragment [file join $optDir leaf.html] {href='e.html'>e</a>}
        } else {
            require_fragment [file join $optDir index.md] {[work.leaf](leaf.md)}
            require_fragment [file join $optDir e.md] {| U | work.leaf |}
        }
        puts "QUALIFICATION $format native_attempts=2 edition=2008 admission=top.vhd legacy_calls=0 fallback=leaf.vhd legacy_calls=1 argv=unchanged RC3C-03=PASS"
    }
}

if {[llength $argv] != 1} {
    error "usage: qualify-doc.tcl <core-checkout>"
}
set doc [file normalize [pwd]]
set core [file normalize [lindex $argv 0]]
set workflow [file dirname [file dirname [file dirname [file normalize [info script]]]]]
checkout_identity $workflow $::env(GITHUB_SHA) Workflow
checkout_identity $doc $::env(DOC_REVISION) Doc
checkout_identity $core $::env(CORE_REVISION) Core

set ::loaded {}
set ::auto_path [linsert $::auto_path 0 $doc]
trace add execution ::source leave loaded_source
set docVersion [package require -exact aurig::doc 0.2.0]
set coreVersion [package present -exact aurig::core 0.2.0]
set yamlVersion [package require yaml]
set jsonVersion [package require json]
set hashVersion [package require sha256]
set loader [package ifneeded aurig::core $coreVersion]
equal [llength $loader] 2 "Core loader arguments"
equal [lindex $loader 0] source "Core loader command"
equal [file normalize [lindex $loader 1]] [file join $core core.tcl] "Core loader path"
puts "QUALIFICATION RUNTIME Tcl=[info patchlevel] YAML=$yamlVersion JSON=$jsonVersion SHA256=$hashVersion Doc=$docVersion Core=$coreVersion"
puts "QUALIFICATION EXECUTABLE [info nameofexecutable]"

set probe ::aurig::core::analyze::vhdlscan_context_capability
set scanner ::aurig::core::analyze::vhdlscan_with_context
set capability absent
if {[llength [info commands $probe]]} { set capability [$probe] }
equal $capability $::env(CORE_CAPABILITY) "Core capability revision"
equal [llength [info commands $probe]] [expr {$capability eq "1"}] "Core capability command"
equal [llength [info commands $scanner]] [expr {$capability eq "1"}] "Core context command"
puts "QUALIFICATION CAPABILITY $capability"

set root [file normalize [file join $::env(RUNNER_TEMP) "Doc qualification [pid]-[clock clicks]"]]
file mkdir $root
try {
    qualify_routes $root $capability
} finally {
    file delete -force $root
    trace remove execution ::source leave loaded_source
}

set required {core.tcl util/project_files.tcl util/vhdl_source.tcl analyze/vhdlscan.tcl}
if {$capability eq "1"} {
    lappend required analyze/context_scan.tcl experimental/vhdl/compatibility_route.tcl \
        experimental/vhdl/frontend.tcl experimental/vhdl/compatibility.tcl
}
foreach rel $required {
    if {[file join $core $rel] ni $::loaded} { error "Core did not load $rel from $core" }
}
set sourceCount 0
foreach path [lsort -unique $::loaded] {
    if {[string first "$core/" $path] != 0} continue
    set relative [string range $path [expr {[string length $core] + 1}] end]
    set expected [exec git -C $core rev-parse "$::env(CORE_REVISION):$relative"]
    set actual [exec git -C $core hash-object --no-filters -- $path]
    equal $actual $expected "Live file blob $relative"
    set sha256 [string tolower [::sha2::sha256 -hex -filename $path]]
    puts [join [list QUALIFICATION_CORE_SOURCE $relative $path $actual $sha256] "\t"]
    incr sourceCount
}
puts "QUALIFICATION PASS capability=$capability core_sources=$sourceCount"
