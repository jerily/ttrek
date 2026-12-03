# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::client {
    variable configured {}
    variable owners {}
    variable capabilities {}
    variable payloads {}
}

proc ::ttrek::client::sources {} {
    variable configured
    variable owners
    variable payloads
    set current [::ttrek::registryInfo sources]
    if {$current ne $configured} {
        set configured $current
        set owners {}
        set payloads {}
    }
    if {![llength $current]} {return [list [list public [::ttrek::registryInfo root]]]}
    return $current
}

# Only send identifiers from the public registry to the public archive mirror.
proc ::ttrek::client::useMirror {name} {
    variable owners
    if {$::ttrek::testReleases && [info exists ::env(TTREK_TEST_DOWNLOAD_ROOT)] && $::env(TTREK_TEST_DOWNLOAD_ROOT) ne {}} {return 1}
    set entries $::ttrek::registries::entries
    if {![llength $entries] || $::ttrek::registries::implicit} {return 1}
    set owner [dict get $owners $name]
    foreach entry $entries {
        if {[lrange $entry 0 1] eq $owner} {
            return [expr {[lindex $entry 3] || $owner eq [list http [::ttrek::registryInfo root]]}]
        }
    }
    return 0
}

proc ::ttrek::client::validComponent {value} {
    expr {$value ni {. ..} && [regexp {^[A-Za-z0-9._+-]+$} $value]}
}

proc ::ttrek::client::missing {name} {
    set sources [sources]
    if {[lindex $sources 0 0] eq "public"} {
        return "Package \"$name\" was not found in [::ttrek::registryInfo root]"
    }
    set noun [expr {[llength $sources] == 1 ? "registry" : "registries"}]
    set locations [lmap source $sources {format {"%s"} [lindex $source 1]}]
    set hint [expr {[::ttrek::reg local] ? "DIRECTORY" : "SOURCE"}]
    return "Package \"$name\" was not found in $noun [join $locations {, }]. Check the package name or use -registry $hint to select another registry."
}

# An absent package and an oversized batch are recoverable protocol outcomes.
# All other failures must stop lookup, including private registry auth failures.
proc ::ttrek::client::fetch {source suffix {probe 0} {body {}}} {
    lassign $source kind base
    set url $base/$suffix
    if {$kind eq "directory"} {
        return [::ttrek::readLocalRegistry $base [::ttrek::registryInfo root]/$suffix]
    }
    set method [expr {$body eq {} ? "GET" : "POST"}]
    set headers {}
    if {$kind eq "public"} {
        if {[llength [info commands ::ttrek::fixtureRead]]} {
            if {$probe} {return {404 {}}}
            return [list 200 [::ttrek::fixtureRead $url]]
        }
        set headers [::ttrek::telemetry::headers]
        set options {-connect 0 -timeout 0}
    } else {
        set options {-connect 10000 -timeout 30000}
    }
    if {$method eq "POST"} {
        dict set headers Content-Type application/json
        lappend options -body [encoding convertto utf-8 [::ttrek::json encode $body]]
    }
    if {[catch {::ttrek::http::request $method $url -headers $headers -failhttp 1 {*}$options} reply]} {
        error "Could not read registry: $reply"
    }
    set status [dict get $reply status]
    if {$kind ne "public"} {
        switch $status {
            401 {error "Registry requires authentication (HTTP 401)"}
            403 {error "Registry access denied (HTTP 403)"}
            404 {return {404 {}}}
        }
        if {$status >= 300 && $status < 400} {
            error "Registry redirected the request; configure its final API URL with -registry"
        }
    }
    if {$probe && $status in {404 405 501}} {return {404 {}}}
    if {$method eq "POST" && $status == 413} {return {413 {}}}
    if {$status >= 400} {error "Could not read registry: HTTP response code said error"}
    if {$kind ne "public" && ($status < 200 || $status >= 300)} {error "Unexpected registry HTTP response"}
    return [list 200 [encoding convertfrom utf-8 [dict get $reply body]]]
}

proc ::ttrek::client::readFrom {source suffix} {
    try {
        fetch $source $suffix
    } on error {message opts} {
        if {[lindex $source 0] eq "http"} {append message " (registry \"[lindex $source 1]\")"}
        return -options $opts $message
    }
}

proc ::ttrek::client::decode {text type diagnostic} {
    if {[catch {::ttrek::json typed $text} node] || [lindex $node 0] ne $type} {error $diagnostic}
    return [lindex $node 1]
}

proc ::ttrek::client::get {url} {
    variable owners
    set sources [sources]
    set prefix [::ttrek::registryInfo root]/
    if {[string first $prefix $url] != 0} {error "Unsupported registry request"}
    set suffix [string range $url [string length $prefix] end]
    if {[lindex $sources 0 0] eq "public"} {return [lindex [fetch [lindex $sources 0] $suffix] 1]}
    set parts [split $suffix /]
    foreach part $parts {
        if {![validComponent $part]} {error "Invalid registry path component: $part"}
    }
    if {[llength $parts] ni {1 4} && !([llength $parts] == 3 && [lindex $parts end] eq "languages")} {
        error "Invalid registry request"
    }
    set name [lindex $parts 0]
    if {![dict exists $owners $name]} {
        foreach source $sources {
            lassign [readFrom $source $name] status text
            if {$status == 404} continue
            decode $text object "Invalid registry metadata for $name in registry \"[lindex $source 1]\""
            dict set owners $name $source
            if {[llength $parts] == 1} {return $text}
            break
        }
        if {![dict exists $owners $name]} {error [missing $name]}
    }
    set owner [dict get $owners $name]
    lassign [readFrom $owner $suffix] status text
    if {$status == 404} {
        error "Package or build recipe \"$suffix\" was not found in registry \"[lindex $owner 1]\""
    }
    return $text
}

proc ::ttrek::client::supportsBatch {source {feature batch}} {
    variable capabilities
    if {[lindex $source 0] eq "directory"} {return 0}
    if {![dict exists $capabilities $source]} {
        if {[catch {fetch $source batch/capabilities 1} response]} {
            error "Could not check batch capabilities at [lindex $source 1]: $response"
        }
        lassign $response status text
        set object {}
        if {$status == 200} {catch {set object [decode $text object {}]}}
        dict set capabilities $source $object
    }
    lassign [dict getdef [dict get $capabilities $source] $feature {}] type value
    expr {$type eq "number" && $value == 1}
}

proc ::ttrek::client::postBatch {source path body count} {
    set base [lindex $source 1]
    if {[catch {fetch $source $path 0 [list object $body]} response]} {
        error "Registry batch failed at $base: $response"
    }
    lassign $response status text
    if {$status == 413} {return -code error -errorcode {TTREK REGISTRY TOO_LARGE} "Registry batch too large"}
    if {$status != 200} {error "Registry batch failed at $base: $text"}
    set message "Invalid registry batch response from $base"
    # Check the wire member count before first-key lookup collapses duplicates.
    if {[catch {::ttrek::jsonio::decode $text} node] || [lindex $node 0] ne "M" ||
        [llength [lindex $node 1]] != 2 * $count} {error $message}
    return [lindex [::ttrek::jsonio::convert label $node] 1]
}

proc ::ttrek::client::batches {items operation} {
    set result {}
    set limit 64
    for {set first 0} {$first < [llength $items]} {} {
        set chunk [lrange $items $first [expr {$first + $limit - 1}]]
        try {
            set result [dict merge $result [{*}$operation $chunk]]
        } trap {TTREK REGISTRY TOO_LARGE} {} {
            if {[llength $chunk] == 1} {error "Registry cannot serve a single batch item within its size limit"}
            set limit [expr {[llength $chunk] / 2}]
            continue
        }
        incr first [llength $chunk]
    }
    return $result
}

proc ::ttrek::client::packageChunk {source exists names} {
    set mode [expr {$exists ? "exists" : "versions"}]
    set entries [lmap name $names {list string $name}]
    set rows [postBatch $source batch/packages [dict create mode [list string $mode] names [list array $entries]] [llength $names]]
    set found {}
    foreach name $names {
        set node [dict getdef $rows $name {}]
        lassign $node type value
        if {$type eq "boolean" && !$value} continue
        if {$exists && $type eq "boolean" && $value} {
            dict set found $name {}
        } elseif {!$exists && $type eq "object"} {
            dict set found $name [::ttrek::json encode $node]
        } else {error "Invalid registry batch entry for $name"}
    }
    return $found
}

proc ::ttrek::client::readPackages {source names {exists 0}} {
    if {![llength $names]} {return {}}
    if {[supportsBatch $source]} {return [batches $names [list packageChunk $source $exists]]}
    set found {}
    foreach name $names {
        if {[catch {readFrom $source $name} reply]} {
            if {$reply eq ""} {set reply "Could not read registry metadata for $name"}
            error $reply
        }
        lassign $reply status text
        if {$status == 404} continue
        decode $text object "Invalid registry metadata for $name in [lindex $source 1]"
        dict set found $name [expr {$exists ? "" : $text}]
    }
    return $found
}

proc ::ttrek::client::packages {names} {
    variable owners
    set needed [lsort -unique $names]
    foreach name $needed {if {![validComponent $name]} {error "Invalid registry path component: $name"}}
    set found {}
    foreach source [sources] {
        if {![llength $needed]} break
        set rows [readPackages $source $needed]
        dict for {name text} $rows {dict set owners $name $source}
        set found [dict merge $found $rows]
        set needed [lmap name $needed {if {[dict exists $rows $name]} continue; set name}]
        if {[lindex $source 0] eq "public"} {
            foreach name $needed {dict set found $name {{}}}
        }
    }
    return $found
}

# Only installed packages need an identity comparison. GET-only registries
# can carry the digest in the full recipe without implementing batch lookup.
proc ::ttrek::client::recipeChecksums {selected manifest} {
    variable owners
    set registries [sources]
    set result {}
    set groups {}
    dict for {name version} $selected {
        if {![dict exists $manifest $name]} continue
        set source [expr {[lindex $registries 0 0] eq "public" ? [lindex $registries 0] : [dict get $owners $name]}]
        if {[lindex $source 0] eq "directory"} {
            set spec [::ttrek::registries::spec [file join [lindex $source 1] $name $version]]
            dict set result $name [::ttrek::recipe::checksum $spec]
        } elseif {[supportsBatch $source recipeChecksum]} {
            dict lappend groups $source [list $name $version]
        } elseif {[lindex $source 0] eq "http" || [dict exists [lindex [dict get $manifest $name] 1] recipeChecksum]} {
            set recipe [::ttrek::recipe::fetch $name $version $::tcl_platform(os) $::tcl_platform(machine)]
            dict set result $name [::ttrek::recipe::checksum $recipe]
        }
    }
    dict for {source pairs} $groups {
        set result [dict merge $result [batches $pairs [list checksumChunk $source]]]
    }
    return $result
}

proc ::ttrek::client::checksumChunk {source pairs} {
    set items {}
    foreach pair $pairs {
        lassign $pair name version
        lappend items [list object [dict create name [list string $name] version [list string $version] field {string recipeChecksum}]]
    }
    set body [dict create os [list string $::tcl_platform(os)] arch [list string $::tcl_platform(machine)] items [list array $items]]
    set rows [postBatch $source batch/plan $body [llength $items]]
    set result {}
    foreach pair $pairs {
        lassign $pair name version
        lassign [dict get $rows $name@$version] type value
        switch $type {
            null {dict set result $name {}}
            string {dict set result $name [::ttrek::digestValue $value]}
            default {error "Missing or invalid recipe checksum metadata for $name@$version"}
        }
    }
    return $result
}

proc ::ttrek::client::planChunk {source os arch entries} {
    set items {}
    set needRecipe 0
    foreach entry $entries {
        lassign $entry name version field
        if {$field eq "recipe"} {set needRecipe 1}
        lappend items [list object [dict create name [list string $name] version [list string $version] field [list string $field]]]
    }
    set body [dict create os [list string $os] arch [list string $arch] items [list array $items]]
    try {
        set rows [postBatch $source batch/plan $body [llength $items]]
    } trap {TTREK REGISTRY TOO_LARGE} {msg opts} {
        if {$needRecipe || [llength $items] > 1} {return -options $opts $msg}
        set rows {}
    } on error {msg opts} {
        if {$needRecipe} {return -options $opts $msg}
        set rows {}
    }
    set cache {}
    foreach entry $entries {
        lassign $entry name version field
        set key $name@$version
        set row [dict getdef $rows $key {}]
        set prefix [::ttrek::registryInfo root]/$name/$version
        if {$field eq "recipe"} {
            lassign $row type fields
            if {$type ne "object" || [dict getdef $fields version {}] ne [list string $version]} {
                error "Missing or invalid build recipe for $key in [lindex $source 1]"
            }
            dict set cache $prefix/$os/$arch [::ttrek::json encode $row]
            set row [dict getdef $fields languages {}]
        }
        dict set cache $prefix/languages [expr {[lindex $row 0] eq "array" ? [::ttrek::json encode $row] : "null"}]
    }
    return $cache
}

proc ::ttrek::client::plan {items os arch} {
    variable payloads
    variable owners
    set sources [sources]
    set payloads {}
    set groups {}
    foreach entry $items {
        lassign $entry name version field
        if {![validComponent $name] || ![validComponent $version]} {error "Invalid package name or version"}
        set source [expr {[lindex $sources 0 0] eq "public" ? [lindex $sources 0] : [dict get $owners $name]}]
        dict lappend groups $source $entry
    }
    foreach source $sources {
        if {![dict exists $groups $source]} continue
        set entries [dict get $groups $source]
        dict unset groups $source
        if {[supportsBatch $source]} {
            set payloads [dict merge $payloads [batches $entries [list planChunk $source $os $arch]]]
        }
    }
}

proc ::ttrek::client::planRead {url} {
    variable payloads
    if {![dict exists $payloads $url]} {return [get $url]}
    set text [dict get $payloads $url]
    dict unset payloads $url
    return $text
}

proc ::ttrek::client::searchRows {base query claimedVar} {
    upvar 1 $claimedVar claimed
    # A validated query contains only URI-unreserved characters, spaces and +.
    set escaped [string map [list { } %20 + %2B] $query]
    lassign [fetch [list http $base] search?q=$escaped] status text
    if {$status == 404} {error "Registry does not provide a search endpoint: $base"}
    set rows [decode $text array "Invalid registry search response"]
    set results {}
    foreach row $rows {
        set diagnostic "Invalid registry search result"
        set fields [::ttrek::resolver::value $row object $diagnostic]
        foreach field {name description match} {
            set $field [::ttrek::resolver::value [dict getdef $fields $field {}] string $diagnostic]
        }
        if {![validComponent $name]} {error $diagnostic}
        if {[string length [encoding convertto utf-8 $description]] > 4096 || [regexp {[\x00-\x1f\x7f]} $description]} {
            error "Invalid registry search description"
        }
        set tier [lsearch -exact {exact prefix substring description {} fuzzy description-fuzzy} $match]
        if {$tier < 0 || $match eq ""} {error "Invalid registry search match type"}
        foreach {field max} {distance 2 coverage 1} {
            set number [::ttrek::resolver::value [dict getdef $fields $field {number 0}] number "Invalid registry search $field"]
            if {$number < 0 || $number > $max || ($field eq "distance" && int($number) != $number)} {
                error "Invalid registry search $field"
            }
            set $field $number
        }
        if {[dict exists $claimed $name]} continue
        dict set claimed $name 1
        set languages [dict getdef $fields languages {array {}}]
        set label [::ttrek::installation::languageLabel $languages]
        if {[lindex $languages 0] ne "array" || ([llength [lindex $languages 1]] && $label eq "")} {
            error "Invalid registry search languages"
        }
        if {[dict exists $fields field]} {
            if {[dict get $fields field] ne {string tags} || $tier ni {3 6}} {error "Invalid registry search field"}
            incr tier
        }
        set unmatched 0
        if {$tier in {1 2}} {
            set unmatched [expr {[string length $name] - [string length $query]}]
            if {$unmatched < 0} {error "Invalid registry search name match"}
        }
        lappend results [list $tier $distance [expr {-$coverage}] $unmatched $name $description $label]
    }
    return $results
}

proc ::ttrek::client::searchOrder {left right} {
    foreach i {0 1 2 3} {
        set a [lindex $left $i]
        set b [lindex $right $i]
        if {$a != $b} {return [expr {$a < $b ? -1 : 1}]}
    }
    return [string compare [lindex $left 4] [lindex $right 4]]
}

proc ::ttrek::client::search {query} {
    if {[string length $query] > 255 || ![regexp {^[A-Za-z0-9._+ -]*$} $query]} {
        error "Search query must contain 1 to 255 ASCII letters, digits, spaces, '.', '_', '+' or '-'"
    }
    set query [string tolower [string trim $query " "]]
    if {$query eq ""} {error "Search query must not be empty"}
    if {$query in {. ..}} {error "Invalid search query"}
    ::ttrek::reg select
    set sources [sources]
    set rowsBySource {}
    set claimed {}
    foreach source $sources {
        lappend rowsBySource [searchRows [lindex $source 1] $query claimed]
    }
    set hidden {}
    set visible {}
    for {set i 0} {$i < [llength $sources]} {incr i} {
        foreach row [lindex $rowsBySource $i] {
            if {![dict exists $hidden [lindex $row 4]]} {lappend visible $row}
        }
        set candidates {}
        foreach rows [lrange $rowsBySource [expr {$i + 1}] end] {
            foreach row $rows {
                set name [lindex $row 4]
                if {![dict exists $hidden $name]} {lappend candidates $name}
            }
        }
        set hidden [dict merge $hidden [readPackages [lindex $sources $i] $candidates 1]]
    }
    return [lmap row [lsort -command [namespace which searchOrder] $visible] {lrange $row 4 end}]
}
