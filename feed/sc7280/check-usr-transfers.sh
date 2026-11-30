#!/bin/sh
# Hard gate: the usr, usr-verity, usr-verity-sig and UKI transfers must be live
# in a sysupdate.d directory (phone /etc/sysupdate.d or the phone bundle).
#
# Why (28 Nov 2026): /etc/sysupdate.d/10/11/12 were symlinks to /dev/null from
# a hand install. `cp -a` wrote the bundle files through those symlinks into
# /dev/null, so systemd-sysupdate installed the 0.26.1127.1 UKI and sysexts but
# no usr. The UKI then waited forever for BengalOS-0.26.1127.1 and the screen
# stayed black.
#
# usage: check-usr-transfers.sh DIR
# Exit 0 = USR_TRANSFERS_OK. Exit 1 = CHECK_FAILED (one line per problem).
set -eu
DIR=${1:?usage: check-usr-transfers.sh DIR}
rc=0
bad() { echo "CHECK_FAILED: $*" >&2; rc=1; }
check_one() {
    f=$DIR/$1; part=$2; pat=$3
    if [ -L "$f" ]; then
        bad "$1 is a symlink (-> $(readlink "$f")); a masked transfer means no $part"
        return
    fi
    [ -e "$f" ] || { bad "$1 missing"; return; }
    [ -f "$f" ] || { bad "$1 is not a regular file"; return; }
    [ -s "$f" ] || { bad "$1 is empty"; return; }
    if [ -n "$part" ]; then
        grep -Eq "^MatchPartitionType=$part\$" "$f" || bad "$1 lacks MatchPartitionType=$part"
    fi
    grep -Eq "^MatchPattern=.*$pat" "$f" || bad "$1 has no MatchPattern for $pat"
}
check_one 10-usr-verity-sig.transfer usr-verity-sig 'usr-verity-sig\.raw\.xz'
check_one 11-usr-verity.transfer usr-verity 'usr-verity\.raw\.xz'
check_one 12-usr.transfer usr 'usr\.raw\.xz'
check_one 20-uki.transfer '' 'efi\.xz'
[ "$rc" = 0 ] && echo "USR_TRANSFERS_OK $DIR"
exit "$rc"
