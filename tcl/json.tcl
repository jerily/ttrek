# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::jsonio {}

# Return just the current node. Containers hold child handles so duplicate
# keys and the order of older documents survive until serialization.
proc ::ttrek::jsonio::handleNode {handle} {
    if {[::tjson::is_object $handle]} {
        set entries {}
        foreach child [::tjson::get_child_items $handle] {
            lappend entries [::tjson::get_string $child] $child
        }
        return [list M $entries]
    }
    if {[::tjson::is_array $handle]} {return [list L [::tjson::get_child_items $handle]]}
    if {[::tjson::is_null $handle]} {return {N null}}
    set node [::tjson::to_typed $handle]
    # tjson's legacy handle represents a nonfinite number as an empty string
    # in to_typed. A v1 project writer serializes this cJSON number as null.
    if {[lindex $node 0] eq "S" && [::tjson::is_number $handle]} {return {N null}}
    return $node
}

# Children are converted before their container. An explicit stack lets a
# document use the full nesting depth accepted by tjson, regardless of how
# deeply the command dispatcher has already nested its Tcl procedure calls.
proc ::ttrek::jsonio::convert {mode root} {
    set labels {M object L array S string N number BOOL boolean}
    set tags {object M array L string S number N null N boolean BOOL}
    set pending [list [list visit $root]]
    set count 0
    while {[llength $pending]} {
        lassign [lpop pending] op node keys size
        if {$op eq "visit"} {
            if {$mode eq "handles"} {set node [handleNode $node]}
            lassign $node tag value
            if {$mode eq "unlabel"} {
                if {$tag eq "null"} {set value null}
                set tag [dict get $tags $tag]
            }
            if {$tag in {M L}} {
                set keys {}
                if {$tag eq "M"} {
                    set children {}
                    set seen {}
                    foreach {key item} $value {
                        if {$mode eq "label"} {
                            if {[dict exists $seen $key]} continue
                            dict set seen $key 1
                        }
                        lappend keys $key
                        lappend children $item
                    }
                } else {
                    set children $value
                }
                lappend pending [list assemble $tag $keys [llength $children]]
                foreach item [lreverse $children] {lappend pending [list visit $item]}
                continue
            }
        } else {
            set tag $node
            set first [expr {$count - $size}]
            set value {}
            for {set i 0} {$i < $size} {incr i} {
                set index [expr {$first + $i}]
                if {$tag eq "M"} {lappend value [lindex $keys $i]}
                lappend value $output($index)
                unset output($index)
            }
            set count $first
        }
        switch -- $mode {
            label {
                set type [dict get $labels $tag]
                if {$tag eq "N" && $value eq "null"} {set type null; set value {}}
                set result [list $type $value]
            }
            compact {
                switch -- $tag {
                    M {
                        set fields {}
                        foreach {key item} $value {
                            lappend fields "[::tjson::typed_to_json [list S $key]]:$item"
                        }
                        set result \{[join $fields ,]\}
                    }
                    L {set result \[[join $value ,]\]}
                    default {set result [::tjson::typed_to_json [list $tag $value]]}
                }
            }
            handles - unlabel {set result [list $tag $value]}
        }
        set output($count) $result
        incr count
    }
    return $output(0)
}

# State files historically accept the first complete value even when extra
# text follows it. On failure only, use the pinned tjson parser's character
# position to retry the prefix. Protocol documents require the complete body.
proc ::ttrek::jsonio::decode {text {allowTrailing 0}} {
    if {![catch {::tjson::json_to_typed $text} node]} {return $node}
    if {[catch {::tjson::parse $text} root]} {
        if {$allowTrailing && [regexp {^invalid json at line ([0-9]+), column ([0-9]+):} $root -> line column]} {
            set start 0
            for {set i 1} {$i < $line} {incr i} {
                set start [expr {1 + [string first "\n" $text $start]}]
            }
            set end [expr {$start + $column - 2}]
            if {$end >= 0 && $end < [string length $text] - 1} {
                return [decode [string range $text 0 $end]]
            }
        }
        error "Invalid JSON"
    }
    try {
        # The handle parser preserves the same legacy representations as v1,
        # including duplicate object members and cJSON's numeric conversions.
        return [convert handles $root]
    } finally {
        ::tjson::destroy $root
    }
}

# tjson's typed object is a dict. Serialize repeated members individually
# when an existing project needs a lossless rewrite.
proc ::ttrek::jsonio::serialize {node pretty duplicates} {
    if {$duplicates} {
        set json [convert compact $node]
    } else {
        set json [::tjson::typed_to_json $node]
    }
    if {!$pretty} {return $json}
    set handle [::tjson::parse $json]
    try {return [::tjson::to_pretty_json $handle]} finally {::tjson::destroy $handle}
}

proc ::ttrek::json {operation value} {
    switch -- $operation {
        typed {return [jsonio::convert label [jsonio::decode $value]]}
        project {return [jsonio::convert label [jsonio::decode $value 1]]}
        strict {return [jsonio::convert label [::tjson::json_to_typed $value]]}
        parse {
            if {![catch {::tjson::json_to_typed $value} node]} {return [::tjson::typed_to_simple $node]}
            return [::tjson::typed_to_simple [jsonio::convert unlabel [jsonio::convert label [jsonio::decode $value]]]]
        }
        encode {return [::tjson::typed_to_json [jsonio::convert unlabel $value]]}
    }
    error "Unknown JSON operation"
}

# Older project documents allow repeated keys and cJSON folds only ASCII letters.
proc ::ttrek::jsonio::memberIndex {node name {foldCase 0}} {
    set alphabet {A a B b C c D d E e F f G g H h I i J j K k L l M m
                  N n O o P p Q q R r S s T t U u V v W w X x Y y Z z}
    if {$foldCase} {set name [string map $alphabet $name]}
    set index 0
    foreach {key child} [lindex $node 1] {
        if {$foldCase} {set key [string map $alphabet $key]}
        if {$key eq $name} {return $index}
        incr index 2
    }
    return -1
}

proc ::ttrek::jsonio::member {node name {foldCase 0}} {
    set index [memberIndex $node $name $foldCase]
    if {$index < 0} {return {}}
    return [lrange [lindex $node 1] $index $index+1]
}
