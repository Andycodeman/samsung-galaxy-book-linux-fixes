#!/bin/bash
#
# system-sleep hook: save the PL1 time window before suspend and pulse it
# after resume. Installed to /lib/systemd/system-sleep/.
#
# systemd calls this with two arguments:
#   $1 = pre  | post
#   $2 = suspend | hibernate | hybrid-sleep | suspend-then-hibernate
#

case "$2" in
    suspend|hybrid-sleep|suspend-then-hibernate)
        case "$1" in
            pre|post)
                /usr/local/sbin/rapl-tau-pulse.sh "$1" || true
                ;;
        esac
        ;;
esac
