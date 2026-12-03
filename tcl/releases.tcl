# SPDX-License-Identifier: BSD-3-Clause
proc ::ttrek::releaseRequest {url timeout limit args} {
    set protocols https
    set redirects https
    if {$::ttrek::testReleases} {
        set protocols http,https
        set redirects http,https
    } elseif {[info exists ::env(ENV)] && $::env(ENV) eq "LOCAL" &&
              [string match http://localhost:8080/* $url]} {
        set protocols http,https
    }
    set reply [http::request GET $url -timeout $timeout -connect [expr {min(5000, $timeout)}] \
        -protocols $protocols -redirectprotocols $redirects -follow 1 -maxredirects 5 \
        -limit $limit -failhttp 1 {*}$args]
    if {[dict get $reply status] >= 400} {error "Release request failed"}
    return [dict get $reply body]
}

proc ::ttrek::releaseLatest {timeout} {
    variable releaseTarget
    if {$releaseTarget eq "unknown"} {error "No release distribution for this platform"}
    set root https://ttrek.sh
    if {[info exists ::env(ENV)] && $::env(ENV) eq "LOCAL"} {set root http://localhost:8080}
    if {$::ttrek::testReleases && [info exists ::env(TTREK_TEST_RELEASE_ROOT)]} {
        set root $::env(TTREK_TEST_RELEASE_ROOT)
    }
    if {[catch {releaseRequest $root/releases/latest/$releaseTarget $timeout 65536} data]} {
        error "Could not check ttrek.sh for a release"
    }
    # Use the first occurrence of each field, matching existing release manifests.
    if {[catch {jsonio::decode [encoding convertfrom utf-8 $data]} node] || [lindex $node 0] ne "M"} {
        error "Invalid release metadata"
    }
    set record {}
    foreach {name field} [lindex $node 1] {
        if {$name ni {version url sha256 target} || [dict exists $record $name]} {continue}
        if {[lindex $field 0] ne "S"} {error "Invalid release metadata"}
        dict set record $name [lindex $field 1]
    }
    if {[dict size $record] != 4} {error "Invalid release metadata"}
    if {[dict get $record target] ne $releaseTarget ||
        ![regexp {^[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}$} [dict get $record version]] ||
        ![regexp {^[0-9a-f]{64}$} [dict get $record sha256]]} {
        error "Invalid release version, platform or checksum"
    }
    return $record
}

proc ::ttrek::releaseDownload {url channel} {
    releaseRequest $url 120000 134217728 -channel $channel
}

proc ::ttrek::self-update {args} {
    variable buildVersion
    if {$args eq "-version"} {puts $buildVersion; return}
    if {[llength $args] && $args ne "-check"} {error "Usage: ttrek self-update \[-check|-version\]"}
    set record [releaseLatest 5000]
    set available [dict get $record version]
    if {[::satdepsolver::compare $available $buildVersion] <= 0} {
        puts "ttrek is up to date."
    } elseif {$args eq "-check"} {
        puts "ttrek $available is available; run 'ttrek self-update' to upgrade."
    } else {
        release install $available [dict get $record url] [dict get $record sha256]
    }
}

# Opportunistic checks are silent if the cache or the website is unavailable.
proc ::ttrek::afterRead {} {
    variable buildVersion
    if {![release interactive] || [info exists ::env(TTREK_NO_UPDATE_CHECK)] ||
        ![info exists ::env(HOME)] || $::env(HOME) eq ""} {return}
    catch {
        set stamp [file join $::env(HOME) .local state ttrek update-check]
        if {[file exists $stamp] && [clock seconds] - [file mtime $stamp] < 86400} {return}
        file mkdir [file dirname $stamp]
        set channel [open $stamp w]
        try {puts $channel checked} finally {close $channel}
        set available [dict get [releaseLatest 1000] version]
        if {[::satdepsolver::compare $available $buildVersion] > 0} {
            puts stderr "ttrek $available is available; run 'ttrek self-update' to upgrade."
        }
    }
}
