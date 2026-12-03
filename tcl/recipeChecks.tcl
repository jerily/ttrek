# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::recipe {}

proc ::ttrek::recipe::checksum {recipe} {
    if {[field $recipe recipeChecksum] eq {}} {return {}}
    return [::ttrek::digestValue [str $recipe recipeChecksum]]
}

proc ::ttrek::recipe::fetch {name version os arch} {
    foreach part [list $name $version] {
        if {![::ttrek::client::validComponent $part]} {error "Invalid package name or version"}
    }
    set url [::ttrek::registryInfo root]/$name/$version/$os/$arch
    set text [::ttrek::client::planRead $url]
    if {[catch {::ttrek::jsonio::decode $text} node] || [lindex $node 0] ne "M"} {error "Could not read build recipe for $name@$version"}
    if {[lindex [field $node install_script] 0] ne "L"} {error "$name@$version: build instructions must be an array"}
    if {[field $node iuse] eq {}} {lset node 1 [concat [lindex $node 1] {iuse {L {}}}]}
    ::ttrek::useflags::values [::ttrek::jsonio::convert label [field $node iuse]] iuse
    return $node
}

proc ::ttrek::recipe::report {message} {return "printf '%s\\n' [sq $message] >&2\n"}

proc ::ttrek::recipe::externalChecks {label external} {
    if {$external ne {} && [lindex $external 0] ne "M"} {error "externalDependencies must be an object"}
    set checks {}
    foreach {dep node} [lindex $external 1] {
        lassign $node type fields
        if {$dep eq {} || $type ne "M"} {error "externalDependencies entries must be named objects"}
        set key externalDependencies.$dep
        set platforms [dict getdef $fields platforms {}]
        if {$platforms ne {} && [lindex $platforms 0] ne "L"} {error "$key.platforms must be an array"}
        set check [dict getdef $fields check {}]
        set files [field $check files]
        if {[lindex $check 0] ne "M" || [lindex $files 0] ne "L" || ![llength [lindex $files 1]]} {
            error "$key.check.files must be a nonempty array of paths"
        }
        foreach optional {installHint url} {
            if {[dict exists $fields $optional] && [lindex [dict get $fields $optional] 0] ne "S"} {error "$key.$optional must be a string"}
        }
        dict for {test value} [lindex $check 1] {if {$test ne "files"} {error "$key.check contains an unsupported check"}}
        set patterns {}
        foreach platform [lindex $platforms 1] {
            lassign $platform type os
            if {$type ne "S" || $os eq {}} {error "$key.platforms entries must be nonempty strings"}
            if {![regexp {^[a-z0-9_-]+$} $os]} {error "platforms must contain lowercase operating system names"}
            set pattern {}
            foreach ch [split $os {}] {
                append pattern [expr {[string is lower $ch] ? "\[$ch[string toupper $ch]\]" : $ch}]
            }
            lappend patterns $pattern
        }
        set body "_ttrek_dependency_missing=0\n"
        foreach item [lindex $files 1] {
            lassign $item type path
            if {$type ne "S" || $path eq {}} {error "$key.check.files entries must be nonempty strings"}
            append body "if \[ ! -f [sq $path] \]; then\n" [report "ttrek: $label requires $dep; missing file: $path"] \
                "_ttrek_dependency_missing=1\n_ttrek_missing=1\nfi\n"
        }
        append body {if [ "$_ttrek_dependency_missing" = 1 ]; then} \n [report "Install the external dependency before retrying."]
        foreach optional {installHint url} {set value [str $node $optional]; if {$value ne {}} {append body [report "  $value"]}}
        append body "fi\n"
        if {$platforms eq {}} {append checks $body} elseif {[llength $patterns]} {
            append checks {case "$(uname -s)" in} \n [join $patterns |] ")\n" $body ";;\nesac\n"
        }
    }
    return $checks
}

proc ::ttrek::recipe::checks {name version external steps flags} {
    set label $name@$version
    try {
        set script [externalChecks $label $external]
        if {$steps ne {} && [lindex $steps 0] ne "L"} {error "build instructions must be an array"}
        set tools {}
        foreach step [lindex $steps 1] {
            if {![enabled $flags $step]} continue
            set cmd [str $step cmd]
            if {$cmd eq {}} {error "build instruction needs a cmd string"}
            if {$cmd in {cmake_config cmake_make cmake_install}} {dict set tools cmake 1}
            if {$cmd eq "autogen" && [str $step path] eq "autoconf"} {dict set tools autoconf 1}
        }
        foreach tool {cmake autoconf} {
            if {![dict exists $tools $tool]} continue
            append script "if ! command -v [sq $tool] >/dev/null 2>&1; then\n" \
                [report "ttrek: $label requires $tool, but it was not found on PATH."] \
                [report "  macOS: brew install $tool"] [report "  Ubuntu/Debian: sudo apt install $tool"] "_ttrek_missing=1\nfi\n"
        }
        return $script
    } on error {message} {error "$label: $message"}
}

proc ::ttrek::recipe::runChecks {script} {
    append script {[ "$_ttrek_missing" = 0 ]} \n
    if {[catch {::ttrek::nativeProcess run [list /bin/sh -c $script]}]} {error "external dependency check failed"}
}

proc ::ttrek::recipe::patches {recipe name version} {
    set patches [field $recipe patches]
    if {$patches ne {} && [lindex $patches 0] ne "M"} {error "patches must be an object"}
    set result {}
    foreach {file content} [lindex $patches 1] {
        lassign $content type encoded
        if {![::ttrek::client::validComponent $file] || $type ne "S"} {error "Invalid patch entry"}
        if {[regexp {[^A-Za-z0-9+/=\r\n]} $encoded]} {error "Invalid base64 patch: $file"}
        dict set result patch-$name-$version-$file $encoded
    }
    return $result
}

proc ::ttrek::render {op args} {
    switch -- $op {
        header {
            set shell [lindex $args 0]
            set header [expr {$shell eq "bash" ? "#!/usr/bin/env bash\nset -eo pipefail" : "#!/bin/sh\nset -e"}]
            return "$header\n\n[resource script_header.sh]\n[resource install_common_static.sh]"
        }
        prefetch {registries::plan [lindex $args 0] recipe; return}
    }
    set script {}
    set flags [lindex $args 0]
    set os $::tcl_platform(os)
    set arch $::tcl_platform(machine)
    if {$op eq "project"} {
        set doc [stateRead spec raw]
        set build [recipe::field $doc build]
        set name [recipe::str $doc name project]
        set version [recipe::str $doc version unknown]
        set steps {}
        set current 1
        set total 1
        if {$build ne {}} {
            set platform [string tolower $os.$arch]
            set steps [recipe::field $build $platform]
            if {$steps eq {}} {set steps [recipe::field $build default]}
            if {$steps eq {}} {error "No build recipe for $platform"}
            if {[lindex [recipe::field $doc name] 0] ne "S" || [lindex [recipe::field $doc version] 0] ne "S"} {error "Project build needs name and version strings"}
            if {![client::validComponent $name] || ![client::validComponent $version]} {error "Invalid project name or version"}
        }
    } else {
        lassign $args flags name version current total
        set doc [recipe::fetch $name $version $os $arch]
        set steps [recipe::field $doc install_script]
        dict for {file encoded} [recipe::patches $doc $name $version] {
            append script [format {printf '%%s' %s | base64 -d > "$PATCH_DIR"/%s} [recipe::sq $encoded] [recipe::sq $file]] \n
        }
    }
    set checks [recipe::checks $name $version [recipe::field $doc externalDependencies] $steps $flags]
    if {$steps ne {}} {
        append script "\n(\n\nPKG_CUR=\"$current\"\nPKG_TOT=\"$total\"\n" [recipe::compile $name $version $steps $flags [expr {$op eq "project"}] 1] ")\n"
    }
    return [list $checks $script]
}
