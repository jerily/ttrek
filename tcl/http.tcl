# SPDX-License-Identifier: BSD-3-Clause
namespace eval ::ttrek::http {}

proc ::ttrek::http::trustOptions {} {
    if {$::tcl_platform(os) ne "Linux"} {return {}}
    foreach var {CURL_CA_BUNDLE SSL_CERT_FILE} {
        if {[info exists ::env($var)] && $::env($var) ne ""} {
            return [list -cafile $::env($var) -exclusive_ca]
        }
    }
    foreach path {/etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem /etc/ssl/cert.pem} {
        if {[file readable $path]} {return [list -cafile $path]}
    }
    return {}
}

# Return an HTTP status and raw bytes. A channel sink consumes the body as
# libcurl receives it and leaves response content empty.
proc ::ttrek::http::request {method url args} {
    set options [dict create -protocols http,https -follow 0 {*}$args]
    set headers [dict create User-Agent ttrek/$::ttrek::buildVersion]
    set requestOptions [list -guess_scheme -decode_content false {*}[trustOptions]]
    dict for {option value} $options {
        switch -- $option {
            -headers {set headers [dict merge $headers $value]}
            -body {lappend requestOptions -data_binary $value}
            -connect {lappend requestOptions -timeout_connect $value}
            -timeout {lappend requestOptions -timeout $value}
            -follow {lappend requestOptions -allow_redirects $value}
            -protocols {if {$value ne ""} {lappend requestOptions -protocols $value}}
            -redirectprotocols {lappend requestOptions -redirect_protocols $value}
            -maxredirects {lappend requestOptions -max_redirects $value}
            -limit {lappend requestOptions -max_bytes $value}
            -discard {lappend requestOptions -buffer_response [expr {!$value}]}
            -channel {lappend requestOptions -output_channel $value}
            -failhttp {if {$value} {lappend requestOptions -fail_http}}
            default {error "Unknown request option $option"}
        }
    }
    set reply [::trequests::request $method $url -headers $headers {*}$requestOptions]
    try {
        set status [$reply status_code]
        if {[$reply state] eq "error" && !([dict getdef $options -failhttp 0] && $status >= 400)} {
            error [$reply transfer_error]
        }
        return [dict create status $status body [$reply content]]
    } finally {
        $reply destroy
    }
}
