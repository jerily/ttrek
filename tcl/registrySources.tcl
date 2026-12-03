# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::registries {
    variable entries {}
    variable public 0
    variable implicit 0
    variable websites 0
}

proc ::ttrek::registryInfo {op} {
    if {$op eq "root"} {return $::ttrek::registryRoot}
    return [lmap entry $::ttrek::registries::entries {lrange $entry 0 1}]
}

proc ::ttrek::registries::checkout {} {
    if {[info exists ::env(HOME)] && $::env(HOME) ne {}} {return [file join $::env(HOME) .local ttrek-registry]}
    return {}
}

proc ::ttrek::registries::add {argument {project {}} {publicEntry 0}} {
    variable entries
    variable websites
    variable implicit
    if {$argument eq {}} {error "-registry requires a directory or API URL"}
    if {[string first :// $argument] >= 0} {
        if {[regexp {[?#]} $argument]} {
            error "Registry URLs must not contain a query or fragment; use the registry API base URL"
        }
        lassign [::ttrek::parseRegistryUrl $argument] scheme location
        if {$scheme ni {https http}} {error "Registry URLs must use HTTP or HTTPS"}
        set location [string trimright $location /]
        set kind http
        set argument $location
    } else {
        if {$websites} {
            if {$project ne {}} return
            error "ttrek search -registry requires an HTTP(S) registry API URL supporting GET BASE/search?q=QUERY"
        }
        set location [file dirname [file normalize [file join $project $argument .anchor]]]
        if {![file isdirectory $location]} {error "Registry is not a directory: $location"}
        ::ttrek::resolver::inspectCheckout $location 1 [checkout]
        set kind directory
    }
    lappend entries [list $kind $location $argument $publicEntry]
    set implicit 0
}

proc ::ttrek::initRegistry {} {
    variable registries::entries
    variable registries::public
    variable registries::implicit
    variable registries::websites
    if {$websites} {
        if {![llength $entries] || ($public && [lsearch -exact -index 1 $entries [registryInfo root]] < 0)} {
            registries::add [registryInfo root]
        }
        return
    }
    set appendPublic [expr {$public && [lsearch -exact -index 3 $entries 1] < 0}]
    if {[llength $entries] && !$appendPublic} return
    set dir [registries::checkout]
    set synced [expr {$dir ne {} && [resolver::inspectCheckout $dir 0 $dir]}]
    if {$appendPublic} {
        registries::add [expr {$synced ? $dir : [registryInfo root]}] {} 1
    } elseif {$synced} {registries::add $dir; set implicit 1}
}

proc ::ttrek::registries::saved {} {
    variable entries
    variable implicit
    if {$implicit || ![llength $entries]} {return {}}
    if {[llength $entries] == 1 && [lindex $entries 0 0] eq "directory" && ![lindex $entries 0 3]} {
        return [list registry [list S [lindex $entries 0 2]]]
    }
    set nodes {}
    foreach entry $entries {
        lassign $entry kind location argument publicEntry
        if {$publicEntry} {lappend nodes {M {public {BOOL true}}}} else {
            set field [expr {$kind eq "http" ? "url" : "directory"}]
            lappend nodes [list M [list $field [list S $argument]]]
        }
    }
    return [list registries [list L $nodes]]
}

proc ::ttrek::registries::load {home lock} {
    variable public
    lassign [::ttrek::jsonio::member $lock registry] _ legacy
    lassign [::ttrek::jsonio::member $lock registries] _ list
    if {$legacy ne {} && $list ne {}} {error "Lock file must not contain both registry and registries"}
    if {$legacy ne {}} {
        if {[lindex $legacy 0] ne "S" || [lindex $legacy 1] eq {}} {error "Lock file registry must be a nonempty directory or URL string"}
        add [lindex $legacy 1] $home
    } elseif {$list ne {}} {
        lassign $list type items
        if {$type ne "L" || ![llength $items]} {error "Lock file registries must be a nonempty array"}
        set index 0
        foreach item $items {
            incr index
            lassign $item type fields
            if {$type eq "M" && [dict exists $fields public]} {
                lassign [dict get $fields public] tag flag
                if {[llength $fields] != 2 || $tag ne "BOOL" || !$flag || $index != [llength $items]} {
                    error "Public registry must be the final entry, with only public set to true"
                }
                set public 1
                continue
            }
            set kinds {}
            foreach kind {directory url} {if {$type eq "M" && [dict exists $fields $kind]} {lappend kinds $kind}}
            if {[llength $kinds] != 1} {error "Each registry must have one nonempty directory or url"}
            lassign [dict get $fields $kinds] tag value
            if {$tag ne "S" || $value eq {}} {error "Each registry must have one nonempty directory or url"}
            if {($kinds eq "url") != ([string first :// $value] >= 0)} {error "Registry directory and URL fields must match their source type"}
            if {[llength $fields] != 2} {error "Unknown registry setting; store only directory or url"}
            add $value $home
        }
    }
}

proc ::ttrek::registries::plan {selected kind} {
    set items {}
    dict for {name version} $selected {lappend items [list $name $version $kind]}
    ::ttrek::client::plan $items $::tcl_platform(os) $::tcl_platform(machine)
}

proc ::ttrek::registries::label {name version} {
    if {[catch {
        set body [::ttrek::client::planRead [::ttrek::registryInfo root]/$name/$version/languages]
        ::ttrek::installation::languageLabel [::ttrek::json typed $body]
    } label]} {return {}}
    return $label
}

proc ::ttrek::reg {op args} {
    variable registries::entries
    variable registries::public
    variable registries::websites
    switch -- $op {
        searchMode {set websites 1}
        configure {
            set options [lindex $args 0]
            while {[llength $options]} {
                switch -- [lpop options 0] {
                    -registry {if {![llength $options]} {error "-registry requires a directory or API URL"}; registries::add [lpop options 0]}
                    -add-pubreg {set public 1}
                    default {error "Invalid registry option"}
                }
            }
        }
        select {
            if {![llength $entries]} {
                if {[info exists ::ttrek::documents::paths(home)]} {
                    set home [stateOp projectHome]
                    set lock [stateRead lock raw]
                } elseif {![catch {projectRoot} home] && [file exists [set path [file join $home ttrek-lock.json]]]} {
                    if {[catch {jsonio::decode [documents::readText $path]} lock] || [lindex $lock 0] ne "M"} {error "Invalid JSON object in $path"}
                }
                if {[info exists lock]} {
                    try {registries::load $home $lock} on error {msg opts} {set entries {}; return -options $opts $msg}
                }
            }
            initRegistry
        }
        configured {return [expr {[llength $entries] != 0}]}
        local {return [expr {[llength $entries] && [lsearch -exact -index 0 $entries http] < 0}]}
        legacyLabel {if {[reg local]} {return [registries::label {*}$args]}}
        languages {
            set selected [lindex $args 0]
            registries::plan $selected languages
            return [dict map {name version} $selected {registries::label $name $version}]
        }
        default {error "Unknown registry operation"}
    }
}

proc ::ttrek::registries::spec {directory} {
    set path [file join $directory ttrek.json]
    if {[catch {::ttrek::documents::readText $path} text]} {error "Cannot read $path"}
    if {[catch {::ttrek::jsonio::decode $text} spec] || [lindex $spec 0] ne "M"} {error "Invalid JSON object in $path"}
    if {[lindex [::ttrek::jsonio::member $spec dependencies] 1 0] ne "M"} {error "dependencies must be an object in $path"}
    return $spec
}

proc ::ttrek::registries::validLanguages {node} {
    expr {$node eq {} || ([lindex $node 0] eq "L" && (![llength [lindex $node 1]] ||
        [::ttrek::installation::languageLabel [::ttrek::jsonio::convert label $node]] ne {}))}
}

proc ::ttrek::readLocalRegistry {dir url} {
    set prefix [registryInfo root]/
    if {[string first $prefix $url] != 0} {error "Unsupported local registry request: $url"}
    set parts [split [string range $url [string length $prefix] end] /]
    foreach part $parts {if {![client::validComponent $part]} {error "Invalid registry path component: $part"}}
    lassign $parts name version os arch
    if {![file isdirectory $dir]} {error "Registry directory is unavailable: $dir"}
    set package [file join $dir $name]
    if {![file exists $package]} {return {404 {}}}
    switch -- [llength $parts] {
        1 {
            if {![file isdirectory $package]} {error "Package path is not a directory: $package"}
            set versions {}
            foreach path [lsort [glob -nocomplain -types d -directory $package *]] {
                set v [file tail $path]
                if {![client::validComponent $v]} {error "Invalid version directory: $path"}
                lappend versions $v [lindex [jsonio::member [registries::spec $path] dependencies] 1]
            }
            set result [list M $versions]
        }
        3 - 4 {
            set directory [file join $package $version]
            set spec [registries::spec $directory]
            set fields [lindex $spec 1]
            set languages [dict getdef $fields languages {L {}}]
            if {[llength $parts] == 3} {
                if {$os ne "languages"} {error "Invalid registry request"}
                if {![registries::validLanguages $languages]} {error "Invalid recipe languages"}
                set result $languages
            } else {
                set build [lindex [dict getdef $fields build {}] 1]
                set platform [string tolower $os.$arch]
                set steps [dict getdef $build $platform [dict getdef $build default {}]]
                if {[lindex $steps 0] ne "L"} {error "No build instruction array for $platform in $directory"}
                if {![registries::validLanguages $languages]} {error "Invalid recipe languages in $directory"}
                set output [list version [list S $version] languages $languages dependencies [dict get $fields dependencies] install_script $steps]
                if {[dict exists $fields recipeChecksum]} {lappend output recipeChecksum [dict get $fields recipeChecksum]}
                if {[dict exists $fields externalDependencies]} {lappend output externalDependencies [dict get $fields externalDependencies]}
                lappend output scripts [scriptCLI::registryScripts [dict getdef $fields scripts {M {}}] $directory] iuse [useflags::recipeNames $spec]
                set patches {}
                foreach path [lsort [glob -nocomplain -types f -directory $directory *.diff]] {
                    set filename [file tail $path]
                    if {![client::validComponent $filename]} {error "Invalid patch filename: $path"}
                    set ch [open $path rb]
                    try {lappend patches $filename [list S [binary encode base64 [read $ch]]]} finally {close $ch}
                }
                lappend output patches [list M $patches]
                set result [list M $output]
            }
        }
        default {error "Invalid registry request"}
    }
    list 200 [jsonio::serialize $result 0 1]
}

if {$::ttrek::testReleases} {
    proc ::ttrek::fixtureRead {url} {
        if {![info exists ::env(TTREK_TEST_REGISTRY)]} {error ""}
        set fixture [jsonio::decode [documents::readText $::env(TTREK_TEST_REGISTRY)]]
        set path [string range $url [string first /registry/ $url] end]
        lassign [jsonio::member $fixture $path] _ node
        if {$node eq {}} {error ""}
        return [jsonio::serialize $node 0 1]
    }
}
