# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::sources {}

proc ::ttrek::sources::children {dir} {
    set children {}
    foreach name [glob -nocomplain -directory $dir -tails -- * .*] {
        if {$name ni {. ..}} {lappend children $name}
    }
    return $children
}

proc ::ttrek::sources::git {args} {
    if {[catch {exec git {*}$args 2>@1} output]} {error "git failed: $output"}
    return [string trimright $output "\r\n"]
}

proc ::ttrek::sync {args} {
    if {[llength $args] > 1} {error {Usage: ttrek sync [directory]}}
    if {[llength $args]} {
        set path [lindex $args 0]
    } elseif {[info exists ::env(HOME)] && $::env(HOME) ne ""} {
        set path [file join $::env(HOME) .local ttrek-registry]
    } else {set path ""}
    if {$path eq ""} {error "Set HOME or specify a registry directory"}
    if {[string match -* $path]} {error {Usage: ttrek sync [directory]}}
    set path [file normalize $path]
    set origin https://github.com/jerily/ttrek-registry.git
    if {[file exists [file join $path .git]]} {
        if {[sources::git -C $path config --get remote.origin.url] ne $origin} {
            error "Destination is not a jerily/ttrek-registry checkout"
        }
        if {[sources::git -C $path symbolic-ref --short HEAD] ne "main"} {
            error "Registry checkout must be on main before syncing"
        }
        if {[sources::git -C $path status --porcelain] ne ""} {
            error "Registry checkout has local changes; commit or remove them before syncing"
        }
        sources::git -C $path pull --ff-only origin main
    } else {
        if {[file exists $path] && (![file isdirectory $path] || [llength [sources::children $path]])} {
            error "Registry destination must be empty or an existing registry checkout"
        }
        file mkdir [file dirname $path]
        sources::git clone --depth 1 --branch main --single-branch $origin $path
    }
    set gitDir [sources::git -C $path rev-parse --absolute-git-dir]
    set revision [sources::git -C $path rev-parse HEAD]
    if {[catch {set ch [open [file join $gitDir ttrek-last-sync] w]}]} {
        error "Registry synced, but could not record its sync time"
    }
    try {puts $ch $revision} finally {close $ch}
    puts "Registry synced to $path"
    afterRead
}

proc ::ttrek::checksum {args} {
    if {[llength $args] == 1} {
        puts [::thashlib::sha256_file -hex [lindex $args 0]]
    } elseif {[llength $args] == 2 && [lindex $args 0] eq "-recipe"} {
        set path [lindex $args 1]
        set spec [jsonio::decode [documents::readText [file normalize $path]]]
        lassign [recipe::field $spec build] type variants
        if {$type ne "M"} {error "Expected a build object in $path"}
        set input {}
        foreach variant [lsort -ascii [dict keys $variants]] {
            lassign [dict get $variants $variant] type steps
            if {$type ne "L"} {error "Expected build.$variant to be an array in $path"}
            foreach step $steps {
                if {[recipe::str $step cmd] ne "download"} continue
                append input [digestValue [recipe::str $step sha256]] \n
            }
        }
        if {$input ne {}} {puts [::thashlib::sha256 -hex $input]}
    } else {error "Usage: ttrek checksum ?-recipe? FILE"}
}

proc ::ttrek::digestValue {value} {
    if {![regexp {^[0-9a-fA-F]{64}$} $value]} {error "Invalid SHA-256 checksum: expected 64 hexadecimal digits"}
    return [string tolower $value]
}

proc ::ttrek::fetchFile {url output {expected {}}} {
    set channel [openDownload $output]
    try {
        try {
            if {[catch {http::request GET $url -headers {User-Agent {}} -follow 1 \
                -protocols {} -failhttp 1 -channel $channel} reply]} {
                error "error while downloading \"$url\": $reply"
            }
            set status [dict get $reply status]
            if {$status >= 400} {error "bad HTTP status code ($status) while downloading \"$url\""}
        } finally {
            if {[catch {close $channel} message]} {error "error while closing output channel: $message"}
        }
        if {$expected ne {}} {
            set actual [::thashlib::sha256_file -hex $output]
            if {$expected ne $actual} {
                return -code error -errorcode {TTREK CHECKSUM MISMATCH} \
                    "SHA-256 mismatch for $url: expected $expected, got $actual"
            }
        }
    } on error {message options} {
        catch {file delete -- $output}
        return -options $options $message
    }
}

proc ::ttrek::sources::download {args} {
    set expected {}
    if {[lindex $args 0] eq "-sha256"} {
        lassign $args _ value
        set expected [::ttrek::digestValue $value]
        set args [lrange $args 2 end]
    }
    if {[llength $args] < 2 || [llength $args] > 4} {
        error {usage: ttrek download ?-sha256 HEX? URL FILE ?RECIPE-VERSION ?FILENAME??}
    }
    lassign $args url output recipe
    if {[llength $args] >= 3 && ![regexp {^[a-zA-Z0-9][a-zA-Z0-9._+-]{0,199}$} $recipe]} {
        error "recipe identifier must start with a letter or digit and contain only letters, digits, '.', '_', '+', '-'"
    }
    if {$expected eq {}} {
        return [downloadTo $url $output $recipe [lrange $args 3 3] {}]
    }
    if {[file isdirectory $output]} {error "Download destination is a directory: $output"}
    set channel [file tempfile temporary [file join [file dirname [file normalize $output]] .ttrek-download-XXXXXX]]
    try {
        close $channel
        downloadTo $url $temporary $recipe [lrange $args 3 3] $expected
        ::ttrek::renameEntry $temporary $output
    } finally {file delete -force -- $temporary}
}

proc ::ttrek::sources::downloadTo {url output recipe filename expected} {
    for {set attempt 1} {$attempt <= 3} {incr attempt} {
        if {$attempt > 1} {
            puts "Attempt $attempt of 3 to download file: $url ..."
            flush stdout
        }
        if {![catch {::ttrek::fetchFile $url $output $expected} message options]} {return}
        if {[dict get $options -errorcode] eq {TTREK CHECKSUM MISMATCH}} {
            puts stderr $message
            break
        }
        if {$attempt < 3} {
            puts stderr "WARNING: download failed with: $message"
            flush stderr
        }
    }
    if {$recipe eq {}} {error $message}
    set mirror [::ttrek::mirrorUrl $url $recipe {*}$filename]
    puts "Attempt to use a fallback URL to download the file ..."
    flush stdout
    ::ttrek::fetchFile $mirror $output $expected
}

proc ::ttrek::mirrorUrl {url recipe args} {
    set root [string range [registryInfo root] 0 end-9]/download
    if {$::ttrek::testReleases && [info exists ::env(TTREK_TEST_DOWNLOAD_ROOT)] && $::env(TTREK_TEST_DOWNLOAD_ROOT) ne ""} {
        set root $::env(TTREK_TEST_DOWNLOAD_ROOT)
    }
    set result "$root/$recipe-[::thashlib::sha256 -hex [encoding convertto utf-8 $url]].archive"
    if {[llength $args]} {
        append result ?filename=
        binary scan [encoding convertto utf-8 [lindex $args 0]] cu* bytes
        foreach byte $bytes {
            set char [format %c $byte]
            append result [expr {[regexp {^[A-Za-z0-9._~-]$} $char] ? $char : [format "%%%02X" $byte]}]
        }
    }
    return $result
}

proc ::ttrek::download {args} {
    beforeRead
    sources::download {*}$args
}

proc ::ttrek::sources::extracting {entry path} {
    puts "Extracting entry: '$entry' -> '$path'"
}

proc ::ttrek::sources::archiveWarning {category message} {
    set prefix [dict get {reader {WARNING READER} writer {WARNING WRITER} data WARNING} $category]
    puts stderr "$prefix: $message"
}

proc ::ttrek::extractArchive {filename directory} {
    set options [list -stripcomponents 1 -keeptoplevel 1 -onwarning ::ttrek::sources::archiveWarning]
    if {[info exists ::env(TTREK_DEBUG)]} {lappend options -onentry ::ttrek::sources::extracting}
    ::tarchive::extract {*}$options -- $filename $directory
}

proc ::ttrek::unpack {args} {
    beforeRead
    if {[llength $args] != 2} {error "not enough arguments"}
    extractArchive {*}$args
}

proc ::ttrek::sources::archive {recipe} {
    set fields [::ttrek::resolver::value $recipe object "Invalid source recipe"]
    set steps [::ttrek::resolver::value [dict getdef $fields install_script {}] array \
        "Source recipe must contain an install_script array"]
    set downloads {}
    foreach node $steps {
        set step [::ttrek::resolver::value $node object "Invalid source recipe command"]
        set cmd [::ttrek::resolver::value [dict getdef $step cmd {}] string "Invalid source recipe command"]
        if {$cmd ni {unpack download}} {continue}
        set key ""
        set filename {}
        if {[dict exists $step filename]} {
            set key [::ttrek::resolver::value [dict get $step filename] string "Source archive filename must be a nonempty string"]
            if {$key eq ""} {error "Source archive filename must be a nonempty string"}
            set filename [list $key]
        }
        if {$cmd eq "download"} {
            dict set downloads $key $step
        } elseif {![dict exists $step destination]} {
            if {![dict exists $downloads $key]} {error "Source unpack step has no matching download"}
            set download [dict get $downloads $key]
            if {[dict exists $step if] || [dict exists $download if]} {
                error "Cannot clone a conditional source archive without USE flag selection"
            }
            set url [::ttrek::resolver::value [dict getdef $download url {}] string "Source download URL must be a nonempty string"]
            if {$url eq ""} {error "Source download URL must be a nonempty string"}
            set options {}
            if {[dict exists $download sha256]} {
                set value [::ttrek::resolver::value [dict get $download sha256] string "Invalid source download SHA-256"]
                set options [list -sha256 [::ttrek::digestValue $value]]
            }
            return [list $url $filename $options]
        }
    }
    error "Package has no source archive to download and unpack"
}

proc ::ttrek::sources::checkDestination {path} {
    if {![catch {file type $path} type] &&
        ($type ne "directory" || [llength [children $path]])} {
        error "Clone destination must be a new or empty directory: $path"
    }
}

proc ::ttrek::sources::metadata {path missing invalid} {
    if {[catch {::ttrek::client::get [::ttrek::registryInfo root]/$path} response]} {
        if {$response eq ""} {error $missing}
        error $response
    }
    if {[catch {::ttrek::json typed $response} data]} {error $invalid}
    return $data
}

proc ::ttrek::clone {args} {
    lassign [resolver::options {} $args clone] registry positional _ _ outdir
    reg configure $registry
    if {[llength $positional] != 1} {error {Usage: ttrek clone [-outdir DIRECTORY] PACKAGE[@VERSION]}}
    set target [lindex $positional 0]
    set separator [string first @ $target]
    set name $target
    set range ""
    if {$separator >= 0} {
        set name [string range $target 0 $separator-1]
        set range [string range $target $separator+1 end]
    }
    if {![regexp {^[a-zA-Z0-9][a-zA-Z0-9._+-]{0,127}$} $name]} {error "Invalid package name"}
    if {$outdir eq {{}}} {error "-outdir must not be empty"}
    set path [expr {[llength $outdir] ? [lindex $outdir 0] : $name}]
    set path [file normalize $path]
    sources::checkDestination $path
    # Validate the requested range before any provider access, including for an empty package.
    ::satdepsolver::satisfies 0.0.0 $range
    reg select
    set invalid "Invalid registry metadata for $name"
    set versions [resolver::value [sources::metadata $name "Could not read registry metadata for $name" $invalid] object $invalid]
    set selected ""
    foreach version [lsort [dict keys $versions]] {
        set dependencies [resolver::value [dict get $versions $version] object "Invalid dependency metadata for $name"]
        resolver::activeRequirements $dependencies {} $name
        if {[::satdepsolver::satisfies $version $range] &&
            ($selected eq "" || [::satdepsolver::compare $version $selected] > 0)} {
            set selected $version
        }
    }
    if {$selected eq ""} {error "No matching version for $target"}
    if {[string length "$name-$selected"] > 200 || ![regexp {^[a-zA-Z0-9._+-]+$} $selected]} {
        error "Invalid source version identifier"
    }
    set suffix "$name/$selected/$::tcl_platform(os)/$::tcl_platform(machine)"
    set recipe [sources::metadata $suffix "Could not read source recipe" "Invalid source recipe"]
    set source [sources::archive $recipe]

    file mkdir [file dirname $path]
    set staging [file tempdir [file join [file dirname $path] .ttrek-clone-]]
    try {
        set archive [file join $staging source.archive]
        set tree [file join $staging source]
        file mkdir $tree
        puts "Downloading $name@$selected..."
        flush stdout
        lassign $source url filename options
        set mirror {}
        if {[client::useMirror $name]} {set mirror [list "$name-$selected" {*}$filename]}
        sources::download {*}$options $url $archive {*}$mirror
        extractArchive $archive $tree
        set children [sources::children $tree]
        if {![llength $children]} {error "Source archive is empty"}
        sources::checkDestination $path
        if {[file exists $path]} {
            set moved {}
            try {
                foreach child $children {
                    renameEntry [file join $tree $child] [file join $path $child]
                    lappend moved $child
                }
            } on error {message options} {
                foreach child $moved {file delete -force -- [file join $path $child]}
                return -options $options $message
            }
        } else {
            renameEntry $tree $path
        }
    } finally {file delete -force -- $staging}
    puts "Cloned $name@$selected into $path"
}
