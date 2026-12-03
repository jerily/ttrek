# SPDX-License-Identifier: BSD-3-Clause

namespace eval ::ttrek::installation {}

proc ::ttrek::installation::modeArguments {arguments allowSeparator} {
    set user 0
    set global 0
    set options 1
    set rest {}
    foreach word $arguments {
        if {$options && $word eq "-u"} {
            set user 1
        } elseif {$options && $word eq "-g"} {
            set global 1
        } elseif {$options && $allowSeparator && $word eq "--"} {
            set options 0
        } else {
            lappend rest $word
        }
    }
    if {$user && $global} {puts stderr "error: conflicting options -u and -g"; error ""}
    return [list [expr {$user ? "user" : $global ? "global" : "local"}] $rest]
}

proc ::ttrek::installation::languageLabel {node} {
    if {[lindex $node 0] ne "array"} {return ""}
    set names {}
    foreach language [lindex $node 1] {
        lassign $language type name
        if {$type ne "string" || $name eq "" || [string length [encoding convertto utf-8 $name]] > 255 ||
            [regexp {[\x00-\x1f\x7f]} $name]} {return ""}
        lappend names $name
    }
    if {![llength $names]} {return ""}
    return " \[[join [lsort -unique $names] {, }]\]"
}

proc ::ttrek::ls {args} {
    beforeRead
    lassign [installation::modeArguments $args 0] mode patterns
    if {![llength $patterns]} {set patterns [list *]}
    state $mode 0 {
        set lock [lindex [stateRead lock] 1]
        if {![dict exists $lock packages]} {
            puts stderr "error: getting direct dependencies failed"
            error ""
        }
        set packages [resolver::value [dict get $lock packages] object "Invalid locked packages"]
        dict for {name package} $packages {
            if {![dict exists [lindex $package 1] languages]} {
                # A missing saved registry must not prevent an offline listing.
                catch {reg select}
                break
            }
        }
        foreach pattern $patterns {
            dict for {name package} $packages {
                if {![string match $pattern $name]} continue
                set fields [lindex $package 1]
                set version [resolver::value [dict getdef $fields version {}] string "Invalid locked version for $name"]
                set label ""
                if {[dict exists $fields languages]} {
                    set label [installation::languageLabel [dict get $fields languages]]
                } elseif {[reg local]} {
                    set label [reg legacyLabel $name $version]
                }
                puts "$name@$version$label"
            }
        }
    }
    afterRead
}

proc ::ttrek::installation::savedFlags {manifest} {
    # Listing preserves the saved order, including duplicates in older files.
    ::ttrek::resolver::globalFlags $manifest
    set flags {}
    foreach node [lindex [dict getdef $manifest useFlags {}] 1] {
        lappend flags [lindex $node 1]
    }
    return $flags
}

proc ::ttrek::useFlags {args} {
    beforeRead
    if {![llength $args]} {puts stderr "error: missing option"; error ""}
    set word [lindex $args 0]
    set subcommands {add del set ls}
    set matches {}
    foreach subcommand $subcommands {
        if {[string first $word $subcommand] == 0} {lappend matches $subcommand}
    }
    if {[llength $matches] != 1} {
        puts stderr "Error: unknown option \"$word\"\n"
        set reason [expr {[llength $matches] ? "ambiguous" : "bad"}]
        error "$reason option \"$word\": must be add, del, set, or ls"
    }
    set command [lindex $matches 0]
    lassign [installation::modeArguments [lrange $args 1 end] 1] mode flags
    state $mode [expr {$command ne "ls"}] {
        if {$command in {add del} && ![llength $flags]} {puts stderr "error: missing use flags"; error ""}
        if {$command eq "ls" && [llength $flags]} {puts stderr "error: too many arguments"; error ""}
        if {$command eq "set"} {
            # Replacement can repair an invalid setting in an otherwise valid manifest.
            stateSetFlags $flags
        } else {
            set manifest [resolver::value [stateRead manifest] object "Invalid installed manifest JSON"]
            if {[catch {installation::savedFlags $manifest} saved options]} {
                if {$command eq "ls"} {puts stderr "error: getting use flags failed"}
                return -options $options $saved
            }
            if {$command eq "ls"} {
                foreach flag $saved {puts $flag}
            } else {
                array set current {}
                foreach flag $saved {set current([string range $flag 1 end]) $flag}
                foreach flag $flags {
                    if {![useflags::validSigned $flag]} {
                        error "Invalid USE flag: $flag"
                    }
                    set name [string range $flag 1 end]
                    if {$command eq "add"} {
                        set current($name) $flag
                    } else {
                        unset -nocomplain current($name)
                    }
                }
                set updated {}
                foreach name [array names current] {lappend updated $current($name)}
                stateSetFlags $updated
            }
        }
    }
}
