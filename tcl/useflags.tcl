# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::useflags {}

proc ::ttrek::useflags::validName {name} {regexp {^[A-Za-z0-9_.][A-Za-z0-9_.-]*$} $name}

proc ::ttrek::useflags::validSigned {flag} {
    expr {[string index $flag 0] in {+ -} && [validName [string range $flag 1 end]]}
}

proc ::ttrek::useflags::values {node field} {
    set nodes [::ttrek::resolver::value $node array "$field must be an array of USE flag strings"]
    set result {}
    foreach item $nodes {
        set flag [::ttrek::resolver::value $item string "Invalid USE flag in $field"]
        if {$field eq "iuse" ? ![validName $flag] : ![validSigned $flag]} {error "Invalid USE flag in $field"}
        lappend result $flag
    }
    return $result
}

proc ::ttrek::useflags::settings {signed} {
    set flags {}
    foreach flag $signed {
        if {![validSigned $flag]} {error "Invalid USE flag: $flag"}
        set name [string range $flag 1 end]
        set enabled [string match +* $flag]
        if {[dict exists $flags $name] && [dict get $flags $name] != $enabled} {
            error "Conflicting USE flags for $name"
        }
        dict set flags $name $enabled
    }
    return $flags
}

proc ::ttrek::useflags::tokens {condition} {
    set text [::ttrek::resolver::value $condition string "'if' must be a USE flag string"]
    set tokens [regexp -all -inline {\S+} $text]
    if {![llength $tokens]} {error "'if' must contain a USE flag"}
    foreach flag $tokens {
        if {![validSigned $flag]} {error "Invalid USE flag: $flag"}
    }
    return $tokens
}

proc ::ttrek::useflags::enabled {flags condition} {
    foreach flag [tokens $condition] {
        if {[dict getdef $flags [string range $flag 1 end] 0] != [string match +* $flag]} {return 0}
    }
    return 1
}

proc ::ttrek::useflags::signed {name flags} {
    expr {[dict getdef $flags $name 0] ? "+$name" : "-$name"}
}

proc ::ttrek::stateSetFlags {args} {
    if {[llength $args]} {
        set flags [useflags::settings [lindex $args 0]]
        set nodes [lmap name [dict keys $flags] {list S [useflags::signed $name $flags]}]
    }
    documents::field delete manifest useFlags
    if {[info exists nodes]} {documents::field append manifest useFlags [list L $nodes]}
    stateOp saveManifest
}

# A directory registry advertises the union of declared flags and all recipe conditions.
proc ::ttrek::useflags::recipeNames {recipe} {
    set flags {}
    set pending [list $recipe]
    while {[llength $pending]} {
        lassign [lpop pending] type children
        if {$type eq "L"} {lappend pending {*}$children}
        if {$type ne "M"} continue
        foreach {key child} $children {
            if {$key eq "if"} {
                if {[lindex $child 0] ne "S"} {error "Recipe 'if' must be a USE flag string"}
                set tokens [regexp -all -inline {\S+} [lindex $child 1]]
                if {![llength $tokens]} {error "Recipe 'if' must contain a USE flag"}
                foreach flag $tokens {
                    if {![validSigned $flag]} {error "Invalid USE flag in recipe 'if': $flag"}
                    dict set flags [string range $flag 1 end] 1
                }
            }
            lappend pending $child
        }
    }
    set declared [lindex [::ttrek::jsonio::member $recipe iuse] 1]
    if {$declared ne "" && [lindex $declared 0] ne "L"} {error "iuse must be an array of unsigned USE flag names"}
    foreach item [lindex $declared 1] {
        lassign $item type name
        if {$type ne "S" || ![validName $name]} {error "Invalid unsigned USE flag name in iuse"}
        dict set flags $name 1
    }
    return [list L [lmap name [lsort [dict keys $flags]] {list S $name}]]
}
