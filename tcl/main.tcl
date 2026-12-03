# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek {
    variable commands {
        init install uninstall run activate update ls download unpack checksum help
        use-flags scripts pretend gen-script sync self-update search clone version
    }
}

proc ::ttrek::projectRoot {} {
    set path [pwd]
    while {![file exists [file join $path ttrek.json]]} {
        set parent [file dirname $path]
        if {$parent eq $path} {error "ttrek.json does not exist, run 'ttrek init' first"}
        set path $parent
    }
    return $path
}

proc ::ttrek::helpText {topic} {
    set topics {general checksum install pretend gen-script uninstall init run activate scripts use-flags update ls clone search sync self-update version}
    if {$topic ni $topics} {
        set matches [lmap name $topics {if {[string first $topic $name] != 0} continue; set name}]
        if {[llength $matches] != 1} {error "Unknown help topic"}
        set topic [lindex $matches 0]
    }
    return [regsub {\n$} [resource help_$topic.txt] {}]
}

proc ::ttrek::help {args} {
    set topic [lindex $args 0]
    if {![llength $args] || $topic eq "help"} {set topic general}
    if {[catch {helpText $topic} text]} {
        puts stderr "error: unknown subcommand \"$topic\"\n"
        set text [helpText general]
    }
    puts $text
}

proc ::ttrek::version {args} {
    variable buildVersion
    variable releaseTarget
    variable debugBuild
    if {[llength $args]} {error "Usage: ttrek version"}
    set telemetry off
    if {[telemetryEnabled]} {
        if {[catch {reg select} message]} {
            puts stderr "warning: telemetry status unavailable: $message"
            set telemetry "unknown (cannot read registry configuration)"
        } elseif {[telemetryEnabled]} {
            set telemetry on
        }
    }
    puts "ttrek $buildVersion"
    puts "Platform: $releaseTarget"
    puts "Telemetry: $telemetry"
    puts "Debug: [expr {[info exists ::env(TTREK_DEBUG)] ? {on} : {off}}] (TTREK_DEBUG)"
    puts "Debug build: $debugBuild"
}

proc ::ttrek::main {argv} {
    variable commands
    set i 0
    while {$i < [llength $argv]} {
        switch -exact -- [lindex $argv $i] {
            -registry {
                incr i
                if {$i == [llength $argv]} {
                    puts stderr "error: -registry requires a directory or API URL"
                    return 1
                }
            }
            -add-pubreg {}
            default break
        }
        incr i
    }
    set globals [lrange $argv 0 [expr {$i - 1}]]
    set token [lindex $argv $i]
    set rest [lrange $argv [expr {$i + 1}] end]
    if {$i == [llength $argv]} {
        set cmd help
    } elseif {$token in $commands} {
        set cmd $token
    } else {
        set matches {}
        foreach name $commands {
            if {[string first $token $name] == 0} {lappend matches $name}
        }
        if {$token eq "" || [llength $matches] != 1} {
            puts stderr "Error: unknown subcommand \"$token\"\n"
            puts stderr {Usage: ttrek [-registry SOURCE]... <subcommand> [options]}
            return 1
        }
        set cmd [lindex $matches 0]
    }
    if {$cmd eq "search"} {reg searchMode}
    if {[catch {reg configure $globals} message]} {
        puts stderr "error: $message"
        return 1
    }
    try {
        switch -- $cmd {
            use-flags {useFlags {*}$rest}
            install - update {changePackages $cmd {*}$rest}
            default {::ttrek::$cmd {*}$rest}
        }
    } on error {message options} {
        set prefixes {use-flags use ls list download run unpack run init init uninstall uninstall}
        if {[dict exists $prefixes $cmd]} {
            puts stderr "error: [dict get $prefixes $cmd] subcommand failed: $message"
        } else {
            puts stderr "error: $message"
        }
        return 1
    } finally {
        catch {telemetry::flush}
    }
    return 0
}
