# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::telemetry {
    variable identity {}
    variable registered 0
    variable pending {}
}

proc ::ttrek::telemetry::environment {} {
    variable ::ttrek::buildVersion
    set platform [::ttrek::hostInfo]
    set uname {}
    foreach key {release version machine} {
        if {[dict exists $platform $key]} {dict set uname $key [list string [dict get $platform $key]]}
    }
    set versions {}
    set variables {}
    foreach {var name compiler} {CC cc gcc CXX cpp g++} {
        if {[info exists ::env($var)]} {
            set compiler $::env($var)
            dict set variables $var [list string $compiler]
        }
        set description {}
        foreach option {-dumpfullversion -dumpversion --version} {
            set status [catch {exec -- $compiler $option 2>@1} output details]
            # A compiler that could not be started supplied no version text.
            if {$status && [lindex [dict get $details -errorcode] 0] eq "POSIX"} continue
            set description $output
            if {!$status && $description ne ""} break
        }
        dict set versions $name [list string $description]
    }
    if {[dict exists $platform glibc]} {dict set versions glibc [list string [dict get $platform glibc]]}
    switch -glob -- $::tcl_platform(os) {
        Linux {set os linux}
        Darwin {set os macos}
        *BSD {set os bsd}
        Windows* {set os windows}
        default {set os unknown}
    }
    set object [dict create os [list string $os] ttrek_version [list string $buildVersion]]
    if {$os eq "linux"} {
        dict set object is_docker_env [list boolean [file exists /.dockerenv]]
        if {[dict size $uname]} {dict set object uname [list object $uname]}
    }
    dict set object environment [list object $variables]
    dict set object versions [list object $versions]
    return [list object $object]
}

proc ::ttrek::telemetry::send {path node} {
    if {![::ttrek::telemetryEnabled] || [llength [info commands ::ttrek::fixtureRead]]} return
    set id [machineId]
    set headers [dict create Content-Type application/json]
    if {$id ne ""} {dict set headers TTrek-Environment-Id $id}
    set base [string range [::ttrek::registryInfo root] 0 end-9]
    catch {
        ::ttrek::http::request POST $base/telemetry/$path -headers $headers -connect 0 -timeout 0 -discard 1 -failhttp 1 \
            -body [encoding convertto utf-8 [::ttrek::json encode $node]]
    }
}

proc ::ttrek::telemetry::headers {} {
    variable registered
    set id [machineId]
    if {$id eq ""} {return {}}
    if {!$registered} {
        set registered 1
        catch {send register/$id [environment]}
    }
    return [dict create TTrek-Environment-Id $id]
}

proc ::ttrek::telemetry::installed {name version os arch outcome toplevel} {
    variable pending
    set event [dict create action {string install} outcome [list string [expr {$outcome ? "success" : "failure"}]] \
        is_toplevel [list boolean $toplevel] os [list string $os] arch [list string $arch]]
    set source [list public [::ttrek::registryInfo root]]
    if {[::ttrek::client::supportsBatch $source]} {
        dict set event name [list string $name]
        dict set event version [list string $version]
        lappend pending [list object $event]
        if {[llength $pending] == 64} {flush}
    } else {send collect/$name/$version [list object $event]}
}

proc ::ttrek::telemetry::flush {} {
    variable pending
    if {[llength $pending]} {
        set node [list object [dict create events [list array $pending]]]
        set pending {}
        send collect/batch $node
    }
}

proc ::ttrek::telemetryEnabled {} {
    expr {(![info exists ::env(TTREK_TELEMETRY)] || [string is true -strict $::env(TTREK_TELEMETRY)]) &&
          ![reg configured]}
}

proc ::ttrek::telemetry::readId {path} {
    set channel [open $path r]
    try {return [read -nonewline $channel]} finally {close $channel}
}

proc ::ttrek::beforeRead {} {
    variable telemetry::identity
    if {![telemetryEnabled]} return
    if {[info exists ::env(HOME)] &&
        ![catch {telemetry::readId [file join $::env(HOME) .ttrek machine-id]} saved] && $saved ne ""} {
        set identity $saved
        return
    }
    if {$identity ne ""} return
    catch {
        switch -glob -- $::tcl_platform(os) {
            Linux {
                set raw {}
                if {![file exists /.dockerenv]} {
                    foreach path {/var/lib/dbus/machine-id /etc/machine-id} {
                        if {![catch {telemetry::readId $path} value] && $value ne ""} {set raw $value; break}
                    }
                }
                if {$raw eq ""} {
                    set info [hostInfo]
                    set raw [dict get $info monotonic]
                    foreach key {release version machine} {append raw [dict get $info $key]}
                }
            }
            Darwin {set raw [exec /usr/sbin/ioreg -rd1 -c IOPlatformExpertDevice 2>@1]}
            *BSD {
                if {[catch {telemetry::readId /etc/hostid} raw] || $raw eq ""} {
                    set raw [exec /bin/kenv -q smbios.system.uuid 2>@1]
                }
            }
            default {return}
        }
        if {$raw ne ""} {set identity [::thashlib::sha256 -hex $raw]}
    }
}

proc ::ttrek::telemetry::saveId {} {
    variable identity
    if {![::ttrek::telemetryEnabled] || $identity eq "" || ![info exists ::env(HOME)]} return
    catch {
        set directory [file join $::env(HOME) .ttrek]
        file mkdir $directory
        set path [file join $directory machine-id]
        set channel [open $path {WRONLY CREAT EXCL} 0644]
        try {puts -nonewline $channel $identity} finally {close $channel}
    }
}

proc ::ttrek::telemetry::machineId {} {
    variable identity
    expr {[::ttrek::telemetryEnabled] ? $identity : ""}
}
