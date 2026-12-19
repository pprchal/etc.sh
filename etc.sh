#!/bin/bash
# dir is a slice of a target root (default /), one directory per machine.
#   conf/cpark/etc/fstab  <->  /etc/fstab
#
#   etc.sh -d conf/cpark          dir -> root, print paths whose content changes
#   etc.sh -l conf/cpark          root -> dir, print those paths, then record
#                                 mode and owner into dir/owners.txt
#   etc.sh -r /mnt -d conf/cpark  another root
#
# Identical content is not rewritten. -d still aligns owner and mode on an
# identical file (install -C). A symlink is compared by its target, without
# following.
#
# owners.txt, one record per line, rewritten by -l:
#   644 root:root etc/fstab
# The path is relative to dir. Mode is octal, as stat %a prints it.
# A path that is not on the target keeps its previous line, so -l does not
# drop an owner recorded for a file that is not deployed yet.
#
# shortcut: a symlink's mode is only recorded (on Linux it is always 777
# and chmod would change the link target). Empty directories are not tracked.

set -euo pipefail

root=/
action=
dir=

usage() {
    cat >&2 <<'EOF'
usage: etc.sh [-r root] -d|-l dir

  -r root   target root (default /)
  -d        deploy dir onto the root (install -o/-g, needs root)
  -l        load the root back into dir and record mode and owner
Both print relative paths whose content actually changes.
EOF
    exit 2
}

while getopts ':r:dl' opt; do
    case $opt in
    r) root=$OPTARG ;;
    d | l)
	[[ -z $action ]] || usage
	action=$opt
	;;
    *) usage ;;
    esac
done
shift $((OPTIND - 1))
[[ $# -eq 1 && -n $action ]] || usage
dir=$1

root=${root%/}
[[ -n $root ]] || root=/
dir=${dir%/}
[[ -d $dir ]] || { echo "missing directory: $dir" >&2; exit 1; }

declare -A owners modes

# root=/ and rel=etc/fstab gives /etc/fstab. Another -r is prefixed the same way.
live() {
    printf '%s/%s\n' "${root%/}" "$1"
}

# Regular files and symlinks. Directories are created by install -D.
list_paths() {
    find "$dir" -mindepth 1 \( -type f -o -type l \) ! -path "$dir/owners.txt" | sort
}

walk() {
    local src rel
    while IFS= read -r src; do
	[[ -n $src ]] || continue
	rel=${src#"$dir"/}
	"$@" "$src" "$rel"
    done < <(list_paths)
}

# Global, so the EXIT trap can see it if snapshot stops halfway.
snapshot_tmp=

snapshot_one() {
    local src=$1 rel=$2 live_path record parent
    live_path=$(live "$rel")
    if [[ ! -e $live_path && ! -L $live_path ]]; then
	# An unreadable directory also fails -e. That is not "file missing".
	parent=$(dirname -- "$live_path")
	if [[ -e $parent && ! -x $parent ]]; then
	    echo "cannot enter $parent" >&2
	    return 1
	fi
	# Keep a line already recorded for a file that is not on the target yet.
	if [[ -n ${owners[$rel]:-} ]]; then
	    printf '%s %s %s\n' "${modes[$rel]}" "${owners[$rel]}" "$rel"
	fi
	return 0
    fi
    # stat without -L: for a symlink, the link itself, not the target.
    record=$(stat -c '%a %U:%G' "$live_path")
    printf '%s %s\n' "$record" "$rel"
}

snapshot() {
    snapshot_tmp=$(mktemp)
    # On failure the old owners.txt stays, and the partial file is removed.
    trap 'rm -f "$snapshot_tmp"' EXIT
    [[ -f $dir/owners.txt ]] && read_owners
    walk snapshot_one > "$snapshot_tmp"
    mv "$snapshot_tmp" "$dir/owners.txt"
    snapshot_tmp=
    trap - EXIT
}

read_owners() {
    local mode og path
    [[ -f $dir/owners.txt ]] || { echo "missing $dir/owners.txt (run -l first)" >&2; exit 1; }
    while read -r mode og path; do
	[[ -n ${path:-} ]] || continue
	[[ $mode =~ ^[0-7]{3,4}$ ]] || { echo "bad mode ($mode) for $path" >&2; exit 1; }
	[[ $og == *:* ]] || { echo "bad owner ($og) for $path" >&2; exit 1; }
	modes[$path]=$mode
	owners[$path]=$og
    done < "$dir/owners.txt"
}

# 0 = content differs or the target is missing, 1 = same. A read error exits.
content_differs() {
    local a=$1 b=$2 rc=0
    if [[ ! -e $b && ! -L $b ]]; then
	return 0
    fi
    if [[ -L $a || -L $b ]]; then
	if [[ -L $a && -L $b && $(readlink -- "$a") == $(readlink -- "$b") ]]; then
	    return 1
	fi
	return 0
    fi
    cmp -s -- "$a" "$b" || rc=$?
    [[ $rc -eq 0 ]] && return 1
    [[ $rc -eq 1 ]] && return 0
    echo "cannot compare $a and $b" >&2
    exit 1
}

deploy_one() {
    local src=$1 rel=$2 dst og user group mode differs=0
    dst=$(live "$rel")
    if [[ -z ${owners[$rel]:-} ]]; then
	echo "skipped, missing from owners.txt: $rel" >&2
	return 0
    fi
    og=${owners[$rel]}
    user=${og%%:*}
    group=${og#*:}

    # install would copy a symlink's target as a file (breaks systemd .wants).
    if [[ -L $src ]]; then
	mkdir -p -- "$(dirname -- "$dst")"
	if content_differs "$src" "$dst"; then
	    ln -sfn "$(readlink -- "$src")" "$dst"
	    printf '%s\n' "$rel"
	fi
	chown -h "$user:$group" "$dst"
	return 0
    fi

    content_differs "$src" "$dst" && differs=1
    # A symlink at the destination would be followed by install and overwrite another file.
    [[ -L $dst ]] && rm -f -- "$dst"
    mode=${modes[$rel]}
    # -C leaves the destination alone when content, owner, and mode already match.
    install -C -D -o "$user" -g "$group" -m "$mode" -- "$src" "$dst"
    if [[ $differs -eq 1 ]]; then
	printf '%s\n' "$rel"
    fi
}

load_one() {
    local src=$1 rel=$2 from mode parent
    from=$(live "$rel")
    if [[ ! -e $from && ! -L $from ]]; then
	parent=$(dirname -- "$from")
	if [[ -e $parent && ! -x $parent ]]; then
	    echo "cannot enter $parent" >&2
	    return 1
	fi
	echo "skipped, not on target: $from" >&2
	return 0
    fi
    # shortcut: identical content is not loaded again, so the mode of the copy in dir stays.
    content_differs "$from" "$src" || return 0
    rm -f -- "$src"
    if [[ -L $from ]]; then
	ln -s "$(readlink -- "$from")" "$src"
    else
	mode=$(stat -c %a "$from")
	install -D -m "$mode" -- "$from" "$src"
    fi
    printf '%s\n' "$rel"
}

case $action in
d)
    read_owners
    walk deploy_one
    ;;
l)
    walk load_one
    snapshot
    ;;
esac
