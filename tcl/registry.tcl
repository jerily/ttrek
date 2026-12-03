# SPDX-License-Identifier: BSD-3-Clause

namespace eval ::ttrek::resolver {
    variable warnedRegistries {}
}

# A linked worktree keeps its sync stamp in its own Git metadata directory.
proc ::ttrek::resolver::inspectCheckout {directory warn defaultDirectory} {
    variable warnedRegistries
    set metadata [file join $directory .git]
    if {[file isfile $metadata] && [catch {::tgit2::repository path $directory} metadata]} {return 0}
    set stamp [file join $metadata ttrek-last-sync]
    if {![file isfile $stamp]} {return 0}
    if {!$warn || [dict exists $warnedRegistries $directory]} {return 1}

    set behind 0
    if {![catch {::tgit2::repository ahead_behind $directory HEAD refs/remotes/origin/main} counts]} {
        set behind [lindex $counts 1]
    }
    if {$behind} {
        set reason "is behind the last fetched origin/main by $behind commit(s)"
    } elseif {![catch {file mtime $stamp} mtime] && [clock seconds] - $mtime > 86400} {
        set reason "may be out of date (last synced over 24 hours ago)"
    } else {
        return 1
    }
    set command {ttrek sync .}
    set where { from that directory}
    if {![catch {file stat $directory source}] && ![catch {file stat $defaultDirectory default}] &&
        $source(dev) == $default(dev) && $source(ino) == $default(ino)} {
        set command {ttrek sync}
        set where {}
    }
    puts stderr "Local registry $directory $reason; run '$command'$where to refresh it."
    dict set warnedRegistries $directory 1
    return 1
}

proc ::ttrek::resolver::value {node type message} {
    if {[lindex $node 0] ne $type} {error $message}
    return [lindex $node 1]
}

proc ::ttrek::resolver::readObject {path optional message} {
    if {$optional && ![file exists $path]} {return {object {}}}
    set channel [open $path r]
    try {
        fconfigure $channel -encoding utf-8
        set json [read $channel]
    } finally {
        close $channel
    }
    if {[catch {::ttrek::json project $json} node] || [lindex $node 0] ne "object"} {
        error $message
    }
    return $node
}

# Tcl_ParseArgsObjv accepts unique option prefixes and retains unrecognized
# arguments. In particular, these two v1 commands have no '--' option.
proc ::ttrek::resolver::options {global arguments command} {
    set options {-registry -add-pubreg}
    if {$command eq "pretend"} {lappend options -strategy -force}
    if {$command eq "clone"} {lappend options -outdir}
    set outdir {}
    set registry $global
    set positional {}
    set strategy favored
    set force 0
    for {set i 0} {$i < [llength $arguments]} {incr i} {
        set word [lindex $arguments $i]
        set matches {}
        if {[string length $word] > 1 && [string match -* $word]} {
            foreach opt $options {
                if {[string first $word $opt] == 0} {lappend matches $opt}
            }
        }
        if {[llength $matches] > 1} {error "ambiguous option \"$word\""}
        switch -- [lindex $matches 0] {
            -registry {
                if {[incr i] == [llength $arguments]} {error "-registry requires a directory or API URL"}
                lappend registry -registry [lindex $arguments $i]
            }
            -add-pubreg {lappend registry -add-pubreg}
            -outdir {
                if {[incr i] == [llength $arguments]} {error "\"$word\" option requires an additional argument"}
                set outdir [list [lindex $arguments $i]]
            }
            -strategy {
                if {[incr i] == [llength $arguments]} {error "\"$word\" option requires an additional argument"}
                set strategy [lindex $arguments $i]
            }
            -force {set force 1}
            default {lappend positional $word}
        }
    }
    return [list $registry $positional $strategy $force $outdir]
}

proc ::ttrek::search {args} {
    lassign [resolver::options {} $args search] registry positional
    reg configure $registry
    if {[llength $positional] != 1} {
        error {Usage: ttrek search [-registry URL]... [-add-pubreg] QUERY}
    }
    foreach row [client::search [lindex $positional 0]] {
        lassign $row name description label
        set line $name$label
        if {$description ne ""} {append line "\t" $description}
        puts $line
    }
}

proc ::ttrek::resolver::validateName {name} {
    if {[string equal -nocase $name useFlags]} {
        error "useFlags is reserved for installation settings"
    }
}

proc ::ttrek::resolver::flagValues {object field} {
    if {![dict exists $object $field]} {return {}}
    return [lsort -unique [::ttrek::useflags::values [dict get $object $field] $field]]
}

proc ::ttrek::resolver::globalFlags {manifest} {
    return [::ttrek::useflags::settings [flagValues $manifest useFlags]]
}

proc ::ttrek::resolver::activeRequirements {dependencies flags {package ""}} {
    set result {}
    dict for {name node} $dependencies {
        set version $node
        set enabled 1
        if {[lindex $node 0] eq "object"} {
            set fields [lindex $node 1]
            set version [dict getdef $fields version {}]
            if {[dict exists $fields if]} {
                set enabled [::ttrek::useflags::enabled $flags [dict get $fields if]]
            }
        }
        if {[lindex $version 0] ne "string"} {
            if {$package ne ""} {error "Invalid dependency $name for $package"}
            error "Dependency must be a version string or an object with a version string"
        }
        if {$enabled} {
            validateName $name
            dict set result $name [lindex $version 1]
        }
    }
    return $result
}

# Each solve has its own provider, including its speculative misses and cache
# of raw version maps. Registry ownership remains with that invocation's source
# selection, so a subsequent recipe lookup uses the source that supplied it.
oo::class create ::ttrek::resolver::Provider {
    variable flags locked requested strategy favorOthers metadata lookedUp

    constructor {globalFlags lockedVersions requestedPackages selection preferOthers} {
        set flags $globalFlags
        set locked $lockedVersions
        set requested $requestedPackages
        set strategy $selection
        set favorOthers $preferOthers
        set metadata {}
        set lookedUp {}
    }

    method candidates {name pending} {
        if {[string match use:* $name]} {
            set rows {}
            if {[dict exists $flags [string range $name 4 end]]} {
                # v1 presents the enabled candidate first in a flag conflict.
                set rows {{version 1.2.3} {version 0.0.0}}
            }
            return [dict create candidates $rows]
        }
        set fetch {}
        foreach other [lsort -unique [linsert $pending 0 $name]] {
            if {![dict exists $lookedUp $other] && ![string match use:* $other]} {lappend fetch $other}
        }
        if {[llength $fetch]} {
            set metadata [dict merge $metadata [::ttrek::client::packages $fetch]]
            foreach other $fetch {dict set lookedUp $other 1}
        }
        if {![dict exists $metadata $name]} {error [::ttrek::client::missing $name]}
        set message "Invalid registry metadata for $name"
        if {[catch {::ttrek::json typed [dict get $metadata $name]} node]} {error $message}
        set versions [::ttrek::resolver::value $node object $message]
        set rows {}
        foreach version [lsort [dict keys $versions]] {
            set dependencies [::ttrek::resolver::value [dict get $versions $version] object \
                "Invalid dependency metadata for $name"]
            set active [::ttrek::resolver::activeRequirements $dependencies $flags $name]
            set requirements {}
            dict for {dep range} $active {lappend requirements [list $dep $range]}
            lappend rows [dict create version $version requirements $requirements]
        }
        set result [dict create candidates $rows]
        if {[dict exists $locked $name]} {
            if {$strategy eq "locked"} {
                dict set result locked [dict get $locked $name]
            } elseif {$strategy eq "favored" || ($favorOthers && ![dict exists $requested $name])} {
                dict set result favored [dict get $locked $name]
            }
        }
        return $result
    }
}
