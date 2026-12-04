#!/usr/bin/env bash
# gs-transfer (POSIX) - single-deployable client+server. See ../PROTOCOL.md
# for the wire format.
#
# -l selects server (responder) mode, exactly like gs-netcat's own -l.
# Without -l, this runs the client.
#
# Usage:
#   gs-transfer.sh -l [-s <secret>|-k <file>] [-T]
#       Server mode. Launches gs-netcat itself (-l, plus whatever secret/
#       proxy flags were given) with -e pointing back at this same script -
#       no gs-netcat command line to construct by hand. Can also still be
#       driven manually, exactly as before this script could launch
#       gs-netcat on its own:
#         GSTRANSFER_WORKER=1 gs-netcat -s <secret> -l -e /path/to/gs-transfer.sh
#       (see the GSTRANSFER_WORKER check below - that path never sets -l,
#       it re-execs this same script with no args at all, so
#       GSTRANSFER_WORKER=1 has to be set explicitly to tell it to run as
#       a worker instead of a client).
#
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] ls [-r] [-1] [-a] [--] [path]
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] get [-r] [-f] [--] <remote-path> [local-path]
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] put [-r] [-f] [--] <local-path> [remote-path]
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] pwd
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] mkdir <remote-path>
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] stat [path] [expected-bytes]
#   gs-transfer.sh [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] hash [-r] [--] <path-or-glob>
#       Client mode (default, no -l). pwd reports the responder's own
#       starting directory - what "." means on the wire. mkdir always
#       creates the whole tree (mkdir -p semantics) - the responder's
#       MKDIR already works that way unconditionally (see do_mkdir's own
#       comment), so there's no flag needed to ask for it. stat prints
#       type/size/mtime/atime/birthtime, plus immediate file/dir counts
#       for a directory - no LIST/RECURSE pagination involved. If the
#       target doesn't exist but an interrupted put left a partial, stat
#       reports that instead (the type is "partial" - file, directory or
#       partial - with the staging file's name in parentheses); give it
#       the file's expected total size and it also says how much is
#       remaining. stat is read-only.
#
#       hash prints "<sha256>  <remote path>" - sha256sum's own format - for
#       each file it is given, so the digests can be compared with a local
#       copy's (sha256sum -c reads the lines as they are). The operand is a
#       file, a glob (* ? ** [...] {...}: every file it matches) or, with -r,
#       a directory (every file under it); one operand only. hash is
#       read-only. A glob that matches no file is ENOENT; a file that cannot
#       be hashed is reported and counted while the others are still hashed,
#       and the status is the first failure's errno (../PROTOCOL.md, "HASH").
#       While the responder reads a big file nothing arrives, so on a
#       terminal "hashing <path>" shows on stderr (not under -q).
#
#       Where an option may stand: anywhere on the command line, up to a
#       "--". The line is read in one pass, so `get things -f` and
#       `get -f things` are the same command, and so are `-s blah get things`
#       and `get things -s blah`. A word that starts with a dash and has more
#       after it is a cluster of options (-rf, -qs secret, -t30); every other
#       word - a lone "-" too - is an operand, and the first operand is the
#       subcommand. A literal "--" ends the options: every word after it is
#       an operand, a dash or not - `ls -- -oddly-named-file` for a remote
#       file that starts with a dash, `get things -- -f` to save things into
#       a local file called -f. Which letters are valid where:
#         -l                    before the subcommand only (server mode)
#         -r -1 -a -f           after the subcommand only: its own flags
#                               (`-r ls` is an error)
#         -s -k -T -t -q -h     anywhere
#       An unknown option (a long one, --force, too), an option without its
#       value, and -a with any subcommand but ls are EINVAL, before anything
#       is sent. The PowerShell client does the same: its parameter binder
#       takes the options anywhere (see its header for the one place it
#       cannot take "--").
#
#   gs-transfer.sh -h
#       Prints the usage to stdout and exits 0 (a usage *error* prints it
#       to stderr and exits EINVAL).
#
# get/put never silently clobber. When the destination already exists it is
# compared with the source (STAT, then a HASH of the content - both read-only):
#   identical     skipped (a note on stderr);
#   a prefix      the source is larger, is not older (mtime, whole seconds) and
#                 begins with exactly the destination's bytes (an empty one
#                 counts): the destination is APPENDED TO - only the missing tail
#                 travels, into a staging copy that replaces the destination once
#                 it is complete. The whole new file must fit on the disk beside
#                 the old one; if it does not, nothing is copied (ENOSPC);
#   anything else (same size but different, a smaller or older source, first
#                 bytes that differ) is refused (EEXIST) and left untouched,
#                 unless -f is given.
# -f is permission to start over: a refused destination is sent again from byte
# 0 (replaced only once complete); one that can be appended to is still appended
# to, and a valid partial is still resumed. For a single named file -f also
# re-sends an identical one; in a -r or glob run it changes nothing for a file
# that is complete (skipped) or appendable - only refused files restart - so an
# interrupted `put -r -f` carries on where it stopped. A partial larger than
# the complete source can't be a prefix of it: that is an error without -f, and
# -f discards it. A valid partial next to a destination that may not be replaced
# (an interrupted -f, say) is warned about, finished, and not installed - EEXIST,
# the finished copy stays, and a later -f installs it with no data sent. In a -r
# or glob run a refused file is reported, the run goes on, and it ends with a
# count and EEXIST.
#
# Symbolic links are not served: a responder never lists, reads or writes through
# one (../PROTOCOL.md, "Symbolic links"). A link named on the command line is
# followed; links inside a `put -r` tree are skipped with a warning; a `get` onto
# a local link replaces the link itself with the finished file (a link to nothing
# is refused without -f). A glob that matches no file is ENOENT, for get as for
# hash.
#
# What is printed where: stdout carries results only, so it can be
# redirected to a file or piped on - for get/put one line per file that was
# actually transferred, the way cp -v writes it: 'source' -> 'destination'
# (GNU quoting). A file skipped as already complete prints nothing there.
# Everything else goes to stderr: where every transfer starts before any
# data moves ("starting <dest> (<staging>) at 0 of Y", or for a resume
# "resuming <dest> (<staging>) at X of Y", or "appending ..." for an append),
# the skipped/overwriting notes, how far an interrupted transfer got (see
# ../PROTOCOL.md's "Client behavior around existing targets and partials"),
# and every error. -q silences those notes and nothing else: errors, refusals,
# the interrupted-transfer summaries and all of stdout stay.
#
# get/put take independent local and remote paths (sftp/scp-style) - the
# local path is whatever this machine's file is actually at (any valid
# local path, no restrictions), the remote path is what gets sent on the
# wire (subject to ../PROTOCOL.md's "Path rules"). Each defaults to the
# other's basename if omitted, e.g. `put /home/me/report.txt` uploads to
# plain "report.txt" remotely, and `get logs/data.bin` saves to plain
# "data.bin" locally. Passing the same absolute local path as the remote
# path (e.g. `put /home/me/report.txt /home/me/report.txt`) will fail -
# the remote responder only ever accepts relative paths.
#
# -r recurses into directories for ls/get/put, rsync -r style - the
# source path's trailing slash controls whether its own basename becomes
# an extra destination directory level:
#   put -r photos     dst  ->  dst/photos/...   (no trailing slash: source's
#                                                 name is kept as a level)
#   put -r photos/    dst  ->  dst/...          (trailing slash: only the
#                                                 contents move, flattened
#                                                 into dst itself)
# identically for `get -r <remote> [local]`, with remote/local swapped.
# -r on a plain file (not a directory) is a no-op; the single-file path
# is used as-is. This is entirely a client-side concern - the wire
# protocol has no recursion of its own; MKDIR plus repeated LIST/GET/PUT
# calls do all of it (see ../PROTOCOL.md).
#
# ls leaves out the names that start with a dot (and, under -r, everything
# below a directory named so) - what a shell's own `ls` does, and what keeps
# this tool's own .<name>.partial staging files out of a listing. That rule is
# this client's own: the responder lists every name, and list_paginated /
# remote_walk drop the dot ones, so the wire has no word for it. ls -a keeps
# them (`ls -a`, `ls -ar`); "." and ".." are never listed. A glob follows the
# shell's rule instead (glob_name_matches): * ? [...] and ** never match a
# leading dot, a pattern component that starts with a dot does - `ls '.*'`
# finds the dot names, `ls '*'` does not - and ls -a, which a glob takes like
# dotglob, lets every wildcard match them. get and hash take the same globs
# with no -a. Only ls takes -a: get -r and hash -r still leave dot-names out (a
# staging file is not something to download), and every other command refuses
# the option.
#
# get/put resume automatically whenever an interrupted attempt left a
# usable partial behind - no flag needed. See ../PROTOCOL.md's
# "Partial-file safety" for the full mechanism; the short version: a
# deterministic .<basename>.partial sibling, created with bash's
# noclobber (atomic - never follows or overwrites a pre-existing path,
# symlink included), and never trusted for a resume without hashing the
# overlap - the bytes already transferred - against the same range on
# the other side first.
#
# -s/-k/-T are gs-netcat's own flags, passed straight through to the
# gs-netcat subprocess unchanged - no new secret-handling or proxy
# mechanism invented here. -k <file> reads the secret from a file
# instead of argv (gs-netcat's own man page recommends this specifically
# because a secret on the command line is visible in `ps`/shell history
# - -k wins if both -s and -k are given, same precedence gs-netcat's own
# GS_user_secret() already applies, not reimplemented here). -T routes
# the connection through a SOCKS5 proxy (normally TOR on 127.0.0.1:9050,
# overridable via GSOCKET_SOCKS_IP/GSOCKET_SOCKS_PORT - gs-netcat's own
# env vars, not this script's). If none of -s/-k are given, falls
# through to gs-netcat's own GSOCKET_ARGS/interactive prompt handling -
# same convention as every other gsocket tool.
#
# -t sets how long (seconds, client only) to wait for a control-line
# response before giving up - default 30. Without this, a request the
# responder never answers (a crash, a protocol mismatch, a dead
# connection) left this script blocked forever. Actual data transfer (a
# GET/PUT payload) gets its own, larger bound - DATA_TIMEOUT below - and
# that one is an *idle* bound, not a cap on the whole transfer: the payload
# moves in chunks (each sized to about a second of data at the pace the one
# before it ran at), every chunk under its own timeout. A transfer that keeps
# moving is never cut off however long it takes; one that stops for
# DATA_TIMEOUT seconds is. The chunks are also where a progress meter (on a
# terminal only) gets to advance.
#
# Exit status (client mode; ../PROTOCOL.md's "Exit status" has the detail).
# 0 is success, including a transfer skipped as already complete. Every
# failure exits with the errno.h value that names it, so a status reads the
# way a C program's would (the first column is what failed):
#     EINVAL        22  bad option/operand/number; responder: invalid path
#     ENOENT         2  nothing there: local source, remote path, or gs-netcat
#     EISDIR        21  a directory where a file is needed
#     ENOTDIR       20  a file where a directory is needed
#     EACCES        13  permission denied - a local file, or on the responder
#                       (gs-netcat not executable)
#     ENOSPC        28  disk full, here or on the responder (EROFS 30:
#                       read-only filesystem)
#     ENAMETOOLONG  38  name too long for the filesystem that has to hold it
#     EILSEQ        42  a name that filesystem refuses (not valid in its encoding)
#     EEXIST        17  refused to overwrite: the destination exists and differs
#                       in a way that is not an append, its finished copy was
#                       held back, or a partial is oversized (-f overrides)
#     EBUSY         16  the responder's staging path is blocked
#     EAGAIN        11  the responder had been answering, then the connection
#                       reset or stalled: run the same command again (a
#                       cut-short transfer keeps its partial and resumes)
#     ECONNREFUSED 107  no server is listening for this secret (gs-netcat's 61)
#     ENETUNREACH  118  gs-netcat couldn't reach the gsocket network (its 203)
#     ETIMEDOUT    138  the responder never answered in time (or gs-netcat's
#                       own alarm fired, its 202)
#     ECONNRESET   108  the connection ended before the responder ever answered
#     EPROTO       134  a reply (or the responder's view of a request) that
#                       doesn't follow the protocol
#     ERANGE        34  offset/range out of bounds
#     ENOSYS        40  the responder doesn't implement the verb
#     EIO            5  any other I/O failure, local or the responder's
# A responder's ERR <reason> is turned into the errno that says the same thing
# (server_errno below), and a failed local file operation into the errno the OS
# reported (local_errno) - not one catch-all. A connection that fails is told
# apart by whether the responder had ever answered (EAGAIN if it had) and, if
# not, by gs-netcat's own exit status (net_code below). The numbers are the
# Windows UCRT errno.h's (checked against the header): every platform agrees up
# to 34, above that they differ (ETIMEDOUT is 138 there, 110 on Linux), so
# they're fixed here - and in the PowerShell script - so both report the same
# number everywhere. EPERM (1) is never used on purpose: it is what PowerShell
# exits with on an unhandled error. Listener mode (-l) just becomes gs-netcat,
# so its status is gs-netcat's. A signal's status (128+n) is the shell's, not
# this script's.
#
# Names are byte strings: UTF-8 by convention, but any bytes except NUL are
# carried unchanged, well-formed or not (../PROTOCOL.md's "Names are bytes").
set -u

# So this script runs in the C locale: every ${var:i:1}, ${#var}, case pattern
# and regex then works on bytes whatever locale the caller has. A UTF-8 locale
# would make the C library's regex engine reject a name containing an invalid
# sequence (and `.` stop matching it), which would turn "badly-formed UTF-8"
# into "ERR invalid request" or a silently missing file. UTF-8 awareness is
# explicit where it matters (a glob's "?" matches one whole character - see
# glob_to_regex_body). Side effect relied on below: strerror text from the
# tools we run is English, which local_errno matches on.
export LC_ALL=C

# Computed once, not per-check - uname -o spawns a subprocess, and
# is_safe_partial below can run many times during a transfer. uname -o
# is a GNU/MSYS/Cygwin extension (absent on macOS/BSD, where the
# lookup fails safely to "no") - it's what distinguishes a real MSYS/
# Cygwin environment from a native Linux/macOS one.
case "$(uname -o 2>/dev/null)" in
	Msys | Cygwin) IS_MSYS_LIKE=1 ;;
	*) IS_MSYS_LIKE=0 ;;
esac

DATA_TIMEOUT=300
# How the data phase is cut into chunks (recv_data / send_data): the first is
# CHUNK_FIRST bytes, each later one about CHUNK_SECS seconds of data at the pace
# the one before it ran at - at most four times that one, always between
# CHUNK_MIN and CHUNK_MAX bytes. Every chunk has its own DATA_TIMEOUT, so a chunk
# that does not finish in that long is a stall (a chunk sized this way takes
# about a second). Starting a chunk costs a few dozen milliseconds of process
# starts (on MSYS/Cygwin), which is why they are sized by time and not kept
# small - and why a file of CHUNK_FIRST bytes or less goes as a single chunk,
# exactly as it always did.
CHUNK_FIRST=65536 CHUNK_MIN=4096 CHUNK_MAX=67108864 CHUNK_SECS=1

# Exit statuses - errno.h's names and (UCRT) values, the table in the header
# comment. Everything the client exits with goes through these, so
# renumbering is one block. gs-transfer has no failure errno.h can't describe,
# so there is no private numbering.
ENOENT=2 EIO=5 ENOEXEC=8 EAGAIN=11 EACCES=13 EBUSY=16 EEXIST=17 ENOTDIR=20 EISDIR=21
EINVAL=22 ENOSPC=28 EROFS=30 ERANGE=34 ENAMETOOLONG=38 ENOSYS=40 EILSEQ=42
ECONNREFUSED=107 ECONNRESET=108 ENETUNREACH=118 EPROTO=134 ETIMEDOUT=138

# Prints the message (if any) to stderr and exits with the given status. A status
# line that is on screen (the progress meter, the hash note) is wiped first, so
# the message starts on a clean line.
die() {
	local rc="$1"
	shift
	progress_clear
	(( $# )) && echo >&2 "$*"
	exit "$rc"
}

# The errno.h value for a responder's ERR <reason> (SE_CODE), so the exit
# status says what the responder said: not found -> ENOENT, invalid path ->
# EINVAL, is a directory -> EISDIR, and so on. The responder reports what *its*
# filesystem said in the same words (errno_reason below), so a full disk over
# there is ENOSPC here, not a lost connection. A reason this client doesn't know
# (a newer responder, or "i/o error", which doesn't say more) is EIO.
SE_CODE=""
server_errno() {
	# A reason may carry a hint after " - " ("is a directory - use recursive
	# get (-r) instead"); the reason proper is what comes before it.
	case "${1%% - *}" in
		"not found") SE_CODE=$ENOENT ;;
		"invalid path") SE_CODE=$EINVAL ;;
		"is a directory") SE_CODE=$EISDIR ;;
		"not a directory") SE_CODE=$ENOTDIR ;;
		"permission denied") SE_CODE=$EACCES ;;
		"file exists") SE_CODE=$EEXIST ;;
		"no space left on device") SE_CODE=$ENOSPC ;;
		"read-only file system") SE_CODE=$EROFS ;;
		"file name too long") SE_CODE=$ENAMETOOLONG ;;
		"illegal byte sequence") SE_CODE=$EILSEQ ;;
		"resource busy") SE_CODE=$EBUSY ;;
		"invalid range" | "invalid offset") SE_CODE=$ERANGE ;;
		"staging blocked") SE_CODE=$EBUSY ;;
		"incomplete") SE_CODE=$EAGAIN ;;       # the data stream ended early: the transfer was interrupted
		"unknown command") SE_CODE=$ENOSYS ;;
		"invalid request" | "unexpected reply" | "offset mismatch" | "resume mismatch") SE_CODE=$EPROTO ;;
		*) SE_CODE=$EIO ;;
	esac
}

# die with the errno for responder reason $1 and message $2.
server_die() {
	server_errno "$1"
	if [[ "$SE_CODE" == "$EAGAIN" ]]; then
		die "$SE_CODE" "$2 - run the same command again"
	fi
	die "$SE_CODE" "$2"
}

# The errno.h value for what a failed local file operation reported (LE_CODE).
# $1 is the text the failing command printed - English, because the script
# runs in the C locale. Using the OS's own words means a full disk exits
# ENOSPC, a missing parent ENOENT, a read-only filesystem EROFS, a name the
# filesystem refuses outright (macOS APFS and ZFS utf8only reject byte
# sequences that aren't valid UTF-8) EILSEQ - rather than one "local error".
LE_CODE=""
local_errno() {
	# Only the OS's own words count: the last ": "-separated piece of the last
	# line ("mkdir: cannot create directory 'x': File exists" -> "File exists").
	# The front of the message echoes a path, which can say anything - a
	# directory called "File exists" must not change what the failure was.
	local t=${1##*$'\n'}
	t=${t##*: }
	case "$t" in
		*"No such file or directory"*) LE_CODE=$ENOENT ;;
		*"Permission denied"* | *"Operation not permitted"* | *"Access is denied"*) LE_CODE=$EACCES ;;
		*"File exists"* | *"cannot overwrite existing file"*) LE_CODE=$EEXIST ;;
		*"Not a directory"*) LE_CODE=$ENOTDIR ;;
		*"Is a directory"*) LE_CODE=$EISDIR ;;
		*"No space left on device"* | *"Disk quota exceeded"*) LE_CODE=$ENOSPC ;;
		*"Read-only file system"*) LE_CODE=$EROFS ;;
		*"File name too long"*) LE_CODE=$ENAMETOOLONG ;;
		*"Illegal byte sequence"* | *"Invalid or incomplete multibyte or wide character"*) LE_CODE=$EILSEQ ;;
		*"Device or resource busy"* | *"Text file busy"*) LE_CODE=$EBUSY ;;
		*"Invalid argument"*) LE_CODE=$EINVAL ;;
		*) LE_CODE=$EIO ;;
	esac
}

# While several files are being fetched (a glob, -r) a name the *local*
# filesystem refuses - too long, an illegal byte sequence, an invalid name - is
# a fact about that one file, not about the transfer: it is skipped and
# counted, the run goes on, and it ends with the first such name's errno.
# Anything else (a full disk, permissions) stays fatal, and so does every
# failure of a single-file get.
MULTI_GET=0 SKIPPED=0
declare -A SKIP_SEEN=()
name_error_skippable() {   # name_error_skippable <errno>
	[[ "$MULTI_GET" == "1" ]] || return 1
	[[ "$1" == "$ENAMETOOLONG" || "$1" == "$EILSEQ" || "$1" == "$EINVAL" ]]
}
skip_name() {   # skip_name <what was refused> <remote> <errno> <reason>
	[[ -z "${SKIP_SEEN[$1]:-}" ]] || return 0      # one report per refused name, however many files hang off it
	SKIP_SEEN[$1]=1
	echo >&2 "skipping $2: this filesystem can't hold the name: $4"
	SKIPPED=$((SKIPPED + 1))
	(( RUN_CODE )) || RUN_CODE=$3
}

# A file the existing-target rules do not allow to be replaced (it exists and
# differs, or its finished copy is held back). One named file ends the run with
# EEXIST. In a run of several (get -r, a glob, put -r: MULTI_RUN) it is a fact
# about that one file: it is reported, counted, and the run goes on; the run
# ends with a summary and the status of the first file that failed (RUN_CODE),
# so what was refused is never lost among the files that were copied.
MULTI_RUN=0 REFUSED=0 RUN_CODE=0
refuse_file() {   # refuse_file <message>
	if (( MULTI_RUN )); then
		echo >&2 "$1"
		REFUSED=$((REFUSED + 1))
		(( RUN_CODE )) || RUN_CODE=$EEXIST
		return 0
	fi
	die "$EEXIST" "$1"
}

# What goes where. stdout carries results only, so it can be redirected to a
# file or piped on: one line per file a get/put actually transferred, written
# the way cp -v and mv -v write it, 'source' -> 'destination'. Everything else
# - the starting/resuming notices, skips, announcements, errors - goes to
# stderr. QUIET (-q) silences the notices (note); errors, the interrupted-
# transfer summaries and every stdout result are never silenced.
QUIET=0
note() {
	(( QUIET )) || echo >&2 "$*"
}

# The progress meter (progress_begin .. progress_end, drawn by progress_update
# between the data phase's chunks): ONE line on stderr, rewritten in place with
# a carriage return, only when stderr is a terminal and not under -q - so
# nothing but a person ever sees it, and stdout never does. progress_clear
# blanks it; it runs before anything else is written (quit calls it too, so a
# Ctrl-C leaves a clean line).
PROG_ON=0 PROG_LEN=0 PROG_T0=0 PROG_LAST=0 PROG_BASE=0 PROG_TOTAL=0 PROG_TOTAL_H=""
is_tty_err() { [[ -t 2 ]]; }
progress_clear() {
	(( PROG_LEN > 0 )) && printf '\r%*s\r' "$PROG_LEN" '' >&2
	PROG_LEN=0
}

# A name as cp -v shows it (GNU's shell-escape quoting), in QD: 'name'; "name"
# when it holds an apostrophe and nothing a double quote would still
# interpret; control characters as $'\t' pieces, so a result is always exactly
# one line; a byte that isn't part of well-formed UTF-8 as $'\377'. Well-formed
# UTF-8 is printed as it is. Display only: never sent anywhere.
# (U8_MB/U8_VALID_RE are defined with the glob helpers further down.)
QD=""
quote_display() {
	local s="$1" i=0 n=${#1} ch m esc out="'" open=1 eopen=0 sq="'\\''"
	if [[ "$s" != *[[:cntrl:]]* ]] && { [[ "$s" != *[![:print:]]* ]] || [[ "$s" =~ $U8_VALID_RE ]]; }; then
		if [[ "$s" != *\'* ]]; then
			QD="'$s'"
		else
			case "$s" in
				*[\"\$\`\\]*) QD="'${s//\'/$sq}'" ;;
				*) QD="\"$s\"" ;;
			esac
		fi
		return 0
	fi
	# The walk starts inside a '...' run, as GNU's does - so a name that begins with a
	# control character comes out as ''$'\t'...
	while (( i < n )); do
		ch=${s:i:1} m="" esc=""
		if [[ "$ch" == [[:cntrl:]] ]]; then
			case "$ch" in
				$'\a') esc='\a' ;; $'\b') esc='\b' ;; $'\t') esc='\t' ;; $'\n') esc='\n' ;;
				$'\v') esc='\v' ;; $'\f') esc='\f' ;; $'\r') esc='\r' ;;
				*) printf -v esc '\\%03o' "'$ch" ;;
			esac
		elif [[ "$ch" == [![:print:]] ]]; then            # a byte of 0x80 or more
			if [[ "${s:i:4}" =~ ^$U8_MB ]]; then m=${BASH_REMATCH[0]}; else printf -v esc '\\%03o' "'$ch"; fi
		fi
		if [[ -n "$esc" ]]; then
			(( open )) && { out+="'"; open=0; }
			(( eopen )) || { out+="\$'"; eopen=1; }
			out+=$esc; i=$((i + 1))
		else
			(( eopen )) && { out+="'"; eopen=0; }
			if [[ "$ch" == "'" ]]; then
				# inside a '...' run the quote is '\'' (close, escaped quote, reopen); outside one it
				# is \' followed by the reopening quote - the way GNU writes it
				if (( open )); then out+=$sq; else out+="\\''"; open=1; fi
				i=$((i + 1))
			else
				(( open )) || { out+="'"; open=1; }
				if [[ -n "$m" ]]; then out+=$m; i=$((i + ${#m})); else out+=$ch; i=$((i + 1)); fi
			fi
		fi
	done
	(( open || eopen )) && out+="'"
	QD=$out
}

# The one stdout line of a transferred file: 'source' -> 'destination'.
result_line() {   # result_line <source> <destination>
	local a
	quote_display "$1"; a=$QD
	quote_display "$2"
	printf '%s -> %s\n' "$a" "$QD"
}

# die with the errno for the local failure whose output was $2, message $1.
# Only the OS's reason (what follows the last ": " - "mkdir: cannot create
# directory 'x': Not a directory" -> "Not a directory") is appended.
local_die() {
	local_errno "$2"
	die "$LE_CODE" "$1${2:+: ${2##*: }}"
}

# The responder's side of that: what its own filesystem refused, said in the
# words a client turns back into the same errno (server_errno above). The
# reason is one of a fixed few; what the OS actually printed follows it as the
# hint (" - Permission denied"), unless that only repeats the reason. An
# errno there is no reason for ("I/O error", ...) is reported as "i/o error",
# which the client reads as EIO.
ER_REASON=""
errno_reason() {   # errno_reason <errno> -> ER_REASON
	case "$1" in
		"$ENOENT") ER_REASON="not found" ;;
		"$EACCES") ER_REASON="permission denied" ;;
		"$EEXIST") ER_REASON="file exists" ;;
		"$ENOTDIR") ER_REASON="not a directory" ;;
		"$EISDIR") ER_REASON="is a directory" ;;
		"$ENOSPC") ER_REASON="no space left on device" ;;
		"$EROFS") ER_REASON="read-only file system" ;;
		"$ENAMETOOLONG") ER_REASON="file name too long" ;;
		"$EILSEQ") ER_REASON="illegal byte sequence" ;;
		"$EBUSY") ER_REASON="resource busy" ;;
		"$EINVAL") ER_REASON="invalid path" ;;
		*) ER_REASON="i/o error" ;;
	esac
}
# Replies "ERR <reason>[ - <hint>]" for the failed filesystem operation whose
# output was $1 (and leaves its errno in LE_CODE, for a caller that goes on to
# end the session).
reply_fs_error() {
	local text="$1" hint
	local_errno "$text"
	errno_reason "$LE_CODE"
	hint=${text##*$'\n'}               # the last line: what the failing command said last
	hint=${hint##*: }                  # ... and only the OS's own words
	hint=${hint//$'\r'/}
	hint=${hint:0:200}                 # one short line, whatever the OS said
	if [[ -z "$hint" || "${hint,,}" == "$ER_REASON" ]]; then
		printf 'ERR %s\n' "$ER_REASON"
	else
		printf 'ERR %s - %s\n' "$ER_REASON" "$hint"
	fi
}

# ============================================================================
# Shared helpers - identical between what used to be the separate client and
# server scripts, kept as one copy here.
# ============================================================================

# Deterministic staging path for a GET/PUT target - known in advance,
# never scanned for. Safety against a planted symlink at this exact,
# guessable path comes from create_exclusive's atomicity and
# is_safe_partial's vetting below, not from making the name
# unpredictable (see ../PROTOCOL.md's "Partial-file safety").
partial_path() {
	local target="$1" dir base leaf
	# Parameter expansion, not dirname/basename: those run inside $(...), which
	# strips trailing newlines, and a name may end in one (the staging name would
	# then differ from PowerShell's, and from the name it stands for).
	case "$target" in
		*/*) dir=${target%/*}; base=${target##*/} ;;
		*) dir="."; base=$target ;;
	esac
	staging_leaf "$base"
	leaf=$SL_NAME
	if [[ "$dir" == "." ]]; then
		printf '%s\n' "$leaf"
	else
		printf '%s/%s\n' "$dir" "$leaf"
	fi
}

# The directory part of a path (PARENT), as dirname says it - by parameter expansion,
# for the reason given in partial_path: dirname's output comes back through $(...),
# which strips a trailing newline, and a directory's name may end in one.
PARENT=""
parent_of() {
	local p="$1"
	while [[ "$p" == */ && "$p" != / ]]; do p=${p%/}; done
	case "$p" in
		/) PARENT=/ ;;
		*/*) PARENT=${p%/*}; [[ -n "$PARENT" ]] || PARENT=/ ;;
		*) PARENT=. ;;
	esac
}

# The staging file's own name for a target called $1 (SL_NAME): ".NAME.partial".
# That is 9 bytes longer than NAME, so a name close to a filesystem's limit
# would be refused *because of the staging file* although the filesystem holds
# the name itself - not a refusal that is the filesystem's to make. A name
# longer than 128 bytes therefore gets a shorter, still deterministic staging
# name: ".<its first 100 bytes>~<16 hex of its SHA-256>.partial" (at most 126
# bytes, so it is never longer than the name it stands for). The cut is
# moved back to a character boundary so a well-formed name does not get a
# stray byte; the hash covers the whole name, so two long names that share a
# start still stage separately. Both scripts compute the same name from the
# same bytes (the client needs the responder's staging name in advance, for
# `stat` and the resume notices). Bytewise: this script runs in the C locale.
STAGING_PLAIN_MAX=128
STAGING_PREFIX=100
SL_NAME=""
staging_leaf() {
	local name="$1" cut
	if (( ${#name} <= STAGING_PLAIN_MAX )); then
		SL_NAME=".$name.partial"
		return
	fi
	cut=$STAGING_PREFIX
	while (( cut > 0 )); do
		case "${name:cut:1}" in
			[$'\x80'-$'\xbf']) cut=$((cut - 1)) ;;   # a UTF-8 continuation byte: don't cut inside a character
			*) break ;;
		esac
	done
	SL_NAME=".${name:0:cut}~$(printf '%s' "$name" | sha256sum | cut -c1-16).partial"
}

# On MSYS/Cygwin only: their own symlink emulation (distinct from a
# native Windows reparse point) represents a symlink as an ordinary
# file starting with the literal bytes "!<symlink>", followed by a
# UTF-16LE BOM and the target path - invisible to both Windows itself
# and to -f/-L, which see nothing but a plain regular file.
is_cygwin_symlink() {
	local p="$1"
	[[ "$IS_MSYS_LIKE" == "1" ]] || return 1
	# tr strips NUL bytes: a binary partial starts with arbitrary bytes, and
	# bash warns ("ignored null byte in input") for every one a command
	# substitution swallows - it can never equal the all-ASCII marker anyway.
	[[ "$(head -c 10 -- "$p" 2>/dev/null | tr -d '\000')" == '!<symlink>' ]]
}

# A partial is only trustworthy if it's a plain regular file - never a
# symlink, even one pointing at a legitimate file (it could be swapped
# out from under us, or planted by another party on a shared
# directory). is_cygwin_symlink above covers the other kind of
# "symlink" -L can't see at all.
is_safe_partial() {
	local p="$1"
	[[ -f "$p" && ! -L "$p" ]] || return 1
	! is_cygwin_symlink "$p"
}

# Atomically creates $1 only if nothing exists there yet - never
# follows or overwrites a pre-existing path of any kind, symlink
# included. This is bash's documented noclobber behavior: the same
# O_EXCL-style exclusive create mktemp relies on, just at a path we
# chose ourselves instead of one it randomized - a pre-planted symlink
# at this exact path is refused outright, not written through. What the
# shell said when it refused is left in CE_ERR, for local_errno.
CE_ERR=""
create_exclusive() {
	local p="$1"
	CE_ERR=$( { set -C; : > "$p"; } 2>&1 )
}

# Hash of just the first $2 bytes of $1 - bounded by how much has
# actually been transferred so far, never the whole file, so resume
# validation never costs more than the resume itself already did.
prefix_hash() {
	local path="$1" n="$2"
	head -c "$n" -- "$path" | sha256sum | awk '{print $1}'
}

# Hash of $3 bytes of $1 starting at byte offset $2 - the general form
# of prefix_hash (offset 0 simply is prefix_hash). Used by HASH's
# optional range; the caller has already validated that the range fits
# inside the file.
range_hash() {
	local path="$1" offset="$2" length="$3"
	if [ "$offset" = "0" ]; then
		prefix_hash "$path" "$length"
	else
		tail -c "+$((offset + 1))" -- "$path" | head -c "$length" | sha256sum | awk '{print $1}'
	fi
}

# Free space, in KiB, on the filesystem that holds directory $1 (FREE_KB). Returns
# 1 when that cannot be told - callers go on then: a disk that cannot be measured
# is no reason to refuse. The figure wanted is the "Available" column, the one
# just before the capacity token (NN%): the first column is a filesystem NAME and
# can hold spaces ("C:/Program Files/Git" on this very host), so counting fields
# from the left would hand back "Used".
FREE_KB=""
free_kb() {
	FREE_KB=$(df -Pk -- "$1" 2>/dev/null | awk 'NR == 2 { for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+%$/) { print $(i - 1); exit } }')
	[[ "$FREE_KB" =~ ^[0-9]+$ ]]
}

# True when $2 more bytes fit on the filesystem of directory $1 - or when that
# cannot be told (see free_kb).
space_for() {
	free_kb "$1" || return 0
	(( FREE_KB >= ($2 + 1023) / 1024 ))
}

# ============================================================================
# Worker mode - gs-netcat's own -e exec'd this same script fresh, with
# stdin/stdout now wired to the tunnel. Checked first, unconditionally,
# before any argv parsing: gs-netcat's -e passes no arguments at all, so
# this has to be detected from the environment, not from -l - the -l
# launcher branch below sets GSTRANSFER_WORKER=1 itself right before
# exec'ing gs-netcat, so it's inherited by every worker -e spawns.
#
# This used to also accept "stdin is a pipe" ([[ -p /dev/stdin ]]) as a
# second, fallback signal, to keep the old manual-launch style working
# without requiring the env var:
#   gs-netcat -s <secret> -l -e /path/to/gs-transfer.sh
# Dropped: a pipe-type (or pipe-like) stdin is not unique to gs-netcat's
# -e - e.g. `parallel -j1 --ungroup gs-transfer.sh -s secret ls {} ::: ...`
# triggered this for an ordinary client invocation, which then read EOF
# immediately and exited instead of running the client at all. The
# manual-launch style above now needs GSTRANSFER_WORKER=1 set explicitly
# (see the server-mode header comment above) - the single unambiguous
# signal, not a heuristic that happens to also match other tools.
# ============================================================================
if [[ "${GSTRANSFER_WORKER:-}" == "1" ]]; then
	# What goes to the operator's terminal carries nothing a peer wrote that could act
	# on it: control bytes (an ESC sequence in a request, or a name, could set the
	# window title or clear the screen; a newline could forge a log line) become '?'.
	log() { local m="$*"; printf '%s\n' "${m//[[:cntrl:]]/?}" >&2; }

	# Keeps every path confined to the responder's starting directory - see
	# ../PROTOCOL.md's "Path rules". These are confinement rules, not a list of
	# names the filesystem may not hold: an absolute path, a ".." component or
	# an empty one would leave (or confuse) the starting directory, whatever the
	# characters in between are. Whether a *name* can be stored is the
	# filesystem's to say, and it does when the file is created.
	# On a real POSIX host a backslash is an ordinary filename character. Under
	# MSYS/Cygwin the responder is a Windows one: there a backslash is a path
	# separator ("..\x" would walk out of the directory) and "C:/x" or "C:x" is
	# a drive path, so both are refused.
	is_safe_path() {
		local p="$1"
		[ -n "$p" ] || return 1
		case "$p" in
			/* | */ ) return 1 ;;   # absolute, or trailing slash
		esac
		if [[ "$IS_MSYS_LIKE" == "1" ]]; then
			case "$p" in
				*'\'*) return 1 ;;          # Windows' separator
				[A-Za-z]:*) return 1 ;;     # a drive: "C:/Windows", "C:x" (drive-relative)
			esac
		fi
		# No ".." and no empty component - judged on the whole string, never by
		# splitting it with `read`: a name may contain a newline (the wire carries it
		# as \n), `read` stops at the first one, and a ".." after it would never
		# be looked at - "ok<LF>../../x" walks out of the directory on a POSIX host,
		# where "ok<LF>.." is an ordinary directory name. (A case pattern's `*`
		# matches a newline like any other character.) The sentinel slashes make a
		# leading or trailing component look like any other.
		case "/$p/" in
			*/../* | *//*) return 1 ;;
		esac
		return 0
	}

	# Links are not part of what is served (PROTOCOL.md, "Symbolic links"). A link can
	# point anywhere, so a request that went through one could read, list or write
	# outside the starting directory, and the protocol can neither create a link nor
	# describe one: a path with a link in it - in any component, the last included - is
	# a path that does not exist. (A symbolic link and, under MSYS/Cygwin, a junction
	# both answer to -L.) The path is one is_safe_path accepted: no empty or ".."
	# components, nothing absolute.
	has_link() {
		local p="$1" acc=""
		while :; do
			acc+=${p%%/*}
			[ -L "$acc" ] && return 0
			[[ "$p" == */* ]] || return 1
			p=${p#*/}
			acc+=/
		done
	}

	# True only if nothing exists at $1, or what's there is a plain regular
	# file we can safely remove ourselves. Never touches a symlink or
	# anything else - that might not be ours to remove.
	reset_partial() {
		local p="$1"
		if [ -e "$p" ] || [ -L "$p" ]; then
			is_safe_partial "$p" || return 1
			rm -f -- "$p"
		fi
		return 0
	}

	# Reports the responder's own starting directory - what "." on the
	# wire actually resolves to from the caller's side, since every path
	# LIST/GET/PUT/MKDIR accepts is relative to it.
	do_pwd() {
		printf 'OK %s\n' "$(pwd)"
	}

	# May $1 be read? Opening it is the only honest test, so that is what this
	# does (and closes it again). If the filesystem refuses, the refusal is the
	# reply - sent *before* anything else of the answer, so the client never
	# waits for bytes that cannot come (GET) or takes the hash of nothing for
	# the hash of the file (HASH) - and this fails.
	readable_or_reply() {
		local err
		err=$( { : < "$1"; } 2>&1 )
		[ -z "$err" ] && return 0
		reply_fs_error "$err"
		return 1
	}

	# Shared by do_list/do_recurse: reads a newline-separated, already
	# LC_ALL=C-sorted list of names relative to $dir from stdin (bare
	# basenames for do_list, full /-joined relpaths for do_recurse), and
	# streams "<type> <size> <mtime> <name>" per entry - honoring an
	# optional <maxcount>/<cursor> page window - then a plain "END" or
	# "MORE <cursor>" if more remain. Sort order must be stable across
	# calls for cursor-skipping to mean anything, which is why the two
	# callers both force LC_ALL=C rather than the locale-dependent default.
	#
	# Cursor matching is exact-equality, never an ordering comparison
	# ([[ a < b ]] in bash is itself locale-collation-dependent, which
	# would silently disagree with the LC_ALL=C sort that produced this
	# list) - skip everything through the line equal to <cursor>, resume
	# right after. Known, accepted edge case: if the tree changed between
	# pages and <cursor>'s exact value no longer exists, the rest of this
	# page is skipped entirely (nothing after it will ever match) rather
	# than guessing a nearby resume point - same "document it, don't
	# engineer around it" spirit as this file's other edge-case notes.
	emit_paginated_listing() {
		local dir="$1" maxcount="$2" cursor="$3"
		local name full type size mtime count=0 last="" skipping=0 next_name
		[ -n "$cursor" ] && skipping=1
		while IFS= read -r name; do
			[ -n "$name" ] || continue
			if [ "$skipping" = "1" ]; then
				[ "$name" = "$cursor" ] && skipping=0
				continue
			fi
			if [ "$dir" = "." ]; then
				full="$name"
			else
				full="$dir/$name"
			fi
			if [ -L "$full" ]; then
				continue   # links are not served (-d / -f would follow them)
			elif [ -d "$full" ]; then
				type="D"; size=0
			elif [ -f "$full" ]; then
				type="F"
				size=$(stat --format='%s' -- "$full" 2>/dev/null) || continue
			else
				continue   # skip devices/etc.
			fi
			mtime=$(stat --format='%Y' -- "$full" 2>/dev/null) || continue
			printf '%s %s %s %s\n' "$type" "$size" "$mtime" "$name"
			last="$name"
			count=$((count + 1))
			if [ -n "$maxcount" ] && [ "$count" -ge "$maxcount" ]; then
				# Peek for anything left; each page re-walks from scratch
				# so discarding this one peeked line costs nothing - it's
				# simply re-produced (and re-skipped-past-cursor) next page.
				if IFS= read -r next_name; then
					printf 'MORE %s\n' "$last"
					return
				fi
				break
			fi
		done
		printf 'END\n'
	}

	# A trailing "/" is meaningful here (unlike every other verb, which
	# just trims it) - it's what disambiguates "list this directory's
	# own entry" from "list its contents", the same distinction real
	# shells make (`ls junk` vs `ls junk/`). "." (root) has no parent to
	# show it relative to, so it always means contents, slash or not.
	do_list() {
		local dir="${1:-.}" maxcount="${2:-}" cursor="${3:-}" f want_contents=0
		[ "$dir" = "." ] && want_contents=1
		if [[ "$dir" == */ ]] && [ "$dir" != "." ]; then
			dir="${dir%/}"
			want_contents=1
		fi
		if [ "$dir" != "." ]; then
			if ! is_safe_path "$dir"; then
				printf 'ERR invalid path\n'
				return
			fi
			if has_link "$dir"; then
				printf 'ERR not found\n'
				return
			fi
			if [ -f "$dir" ]; then
				if [ "$want_contents" = "1" ]; then
					# Trailing "/" on a path that's actually a file -
					# mirrors real `ls file.txt/` rather than silently
					# falling back to a single-file listing.
					printf 'ERR not a directory\n'
					return
				fi
				# A single file, not a directory - matches real `ls
				# <file>`: list just that one entry instead of erroring,
				# reusing the exact same emission emit_paginated_listing
				# already does for a directory's own contents.
				emit_paginated_listing "$(dirname -- "$dir")" "$maxcount" "$cursor" < <(basename -- "$dir")
				return
			fi
			if [ ! -d "$dir" ]; then
				printf 'ERR not found\n'
				return
			fi
			if [ "$want_contents" != "1" ]; then
				# Bare directory name, no trailing "/": list just this
				# one entry (the directory itself), same as the
				# single-file case above - a trailing "/" is what asks
				# for contents instead.
				emit_paginated_listing "$(dirname -- "$dir")" "$maxcount" "$cursor" < <(basename -- "$dir")
				return
			fi
		fi
		# Every name in the directory, the ones that start with a dot too: leaving
		# those out is the client's rule (list_paginated), not the responder's. They
		# are spelled out as patterns rather than shopt dotglob, whose handling of "."
		# and ".." differs between bash versions: ".[!.]*" is a dot and one more
		# character that is not a dot, "..?*" two dots and at least one more - neither
		# is "." or "..".
		emit_paginated_listing "$dir" "$maxcount" "$cursor" < <(
			for f in "$dir"/* "$dir"/.[!.]* "$dir"/..?*; do
				[ -e "$f" ] || continue   # an unmatched pattern (empty directory)
				basename -- "$f"
			done | LC_ALL=C sort
		)
	}

	# Recursive counterpart of do_list - walks the whole subtree natively
	# (never follows symlinks by default, same as the glob loop above
	# never descends into one either) instead of the client doing a BFS
	# via repeated LIST calls. Every name at any depth is listed, the ones
	# that start with a dot too, as in do_list: leaving them out (this
	# project's own .<name>.partial staging files among them) is the
	# client's rule, see remote_walk.
	do_recurse() {
		local dir="${1:-.}" maxcount="${2:-}" cursor="${3:-}"
		dir="${dir%/}"
		if [ "$dir" != "." ]; then
			if ! is_safe_path "$dir"; then
				printf 'ERR invalid path\n'
				return
			fi
			if has_link "$dir" || [ ! -d "$dir" ]; then
				printf 'ERR not found\n'
				return
			fi
		fi
		# find reads a leading "-" as the start of its expression, so a
		# directory literally named "-foo" gets an explicit "./".
		case "$dir" in -*) dir="./$dir" ;; esac
		emit_paginated_listing "$dir" "$maxcount" "$cursor" < <(
			find "$dir" -mindepth 1 -printf '%P\n' 2>/dev/null | LC_ALL=C sort
		)
	}

	# Cheap single-path metadata - every field exists to let the client
	# make some specific decision without an extra round trip (see
	# docs/gs-transfer-backend-plan.md for the full per-field reasoning,
	# not just "it was available"): <type> decides GET vs
	# RECURSE/LIST next; <size> decides whether to even attempt a
	# transfer; <mtime> enables sync-style skip-if-unchanged logic;
	# <atime> is included but known-unreliable on both platforms (Linux
	# noatime/relatime, Windows disables last-access tracking by default
	# since Vista) - don't trust it for anything load-bearing; <birthtime>
	# is GNU stat's own "%W ... 0 if unknown" fallback passed straight
	# through, no translation needed; <file_count>/<dir_count> (immediate
	# children only, directories only - 0/0 for a file; links are not
	# counted, every other name is, the ones that start with a dot too: a
	# listing has them all) size whether a client should bother paginating
	# a later LIST/RECURSE at all.
	#
	# Two checks, strictly read-only (nothing is created, removed, or
	# touched): the target itself first, then - only if the target isn't
	# found - whether a partial left by an interrupted PUT exists for it
	# (same is_safe_partial vetting PUT applies before trusting one).
	# That second case is reported as type "P" in the same 7-field
	# record: <size> is the partial's bytes so far, the times are the
	# partial file's own, counts are 0 0. A path that is itself named
	# like a partial (.x.partial) is just an ordinary file here - its
	# own partial would be ..x.partial.partial by the same rule.
	do_stat() {
		local path="$1" type size mtime atime btime file_count=0 dir_count=0 f
		local stat_target partial
		path="${path%/}"
		if ! is_safe_path "$path"; then
			printf 'ERR invalid path\n'
			return
		fi
		if has_link "$path"; then
			printf 'ERR not found\n'
			return
		fi
		stat_target="$path"
		if [ -d "$path" ]; then
			type="D"; size=0
			for f in "$path"/* "$path"/.[!.]* "$path"/..?*; do
				[ -e "$f" ] || continue
				[ -L "$f" ] && continue   # links are not served: not counted either
				if [ -d "$f" ]; then
					dir_count=$((dir_count + 1))
				elif [ -f "$f" ]; then
					file_count=$((file_count + 1))
				fi
			done
		elif [ -f "$path" ]; then
			type="F"
			size=$(stat --format='%s' -- "$path" 2>&1) || { reply_fs_error "$size"; return; }
		else
			partial=$(partial_path "$path")
			if ! is_safe_partial "$partial"; then
				printf 'ERR not found\n'
				return
			fi
			type="P"
			stat_target="$partial"
			size=$(stat --format='%s' -- "$partial" 2>&1) || { reply_fs_error "$size"; return; }
		fi
		mtime=$(stat --format='%Y' -- "$stat_target" 2>&1) || { reply_fs_error "$mtime"; return; }
		atime=$(stat --format='%X' -- "$stat_target" 2>/dev/null) || atime=0
		btime=$(stat --format='%W' -- "$stat_target" 2>/dev/null) || btime=0
		printf 'OK %s %s %s %s %s %s %s\n' "$type" "$size" "$mtime" "$atime" "$btime" "$file_count" "$dir_count"
	}

	# Deliberately separate from do_stat, not an optional extra on it -
	# reading a whole file to hash it costs O(file size), the opposite of
	# do_stat's cheap-lookup nature. Reuses prefix_hash completely
	# unchanged: hashing the whole file is just n = the full size instead
	# of a resume offset, not new crypto code.
	#
	# Optional <offset> <length> (both passed, or neither): hash just
	# bytes [offset, offset+length) instead of the whole file - cost is
	# O(length), and the range has to fit inside the file
	# ("ERR invalid range" otherwise). Read-only like every other check.
	do_hash() {
		local path="$1" offset="${2:-}" length="${3:-}" size
		path="${path%/}"
		if ! is_safe_path "$path"; then
			printf 'ERR invalid path\n'
			return
		fi
		if has_link "$path"; then
			printf 'ERR not found\n'
			return
		fi
		if [ -d "$path" ]; then
			printf 'ERR is a directory\n'
			return
		fi
		if [ ! -f "$path" ]; then
			printf 'ERR not found\n'
			return
		fi
		size=$(stat --format='%s' -- "$path" 2>&1) || { reply_fs_error "$size"; return; }
		readable_or_reply "$path" || return
		if [ -z "$offset" ]; then
			printf 'OK %s\n' "$(prefix_hash "$path" "$size")"
			return
		fi
		# 18 digits keeps the arithmetic below inside bash's 64-bit ints.
		if ! [[ "$offset" =~ ^[0-9]{1,18}$ ]] || ! [[ "$length" =~ ^[0-9]{1,18}$ ]] \
			|| [ "$((offset + length))" -gt "$size" ]; then
			printf 'ERR invalid range\n'
			return
		fi
		printf 'OK %s\n' "$(range_hash "$path" "$offset" "$length")"
	}

	# A GET promised <size> bytes. `head -c` of a file that has been truncated since
	# says nothing and succeeds with what was left, so the client would wait for the rest
	# (and read the next reply as payload): after the payload, the file must still be at
	# least as long as it was promised to be - if not, the session ends and the client
	# sees the connection drop at once, with its partial intact.
	sent_all_of() {
		local now
		now=$(stat --format='%s' -- "$1" 2>/dev/null) || now=0
		[ "$now" -ge "$2" ] && return 0
		log "gs-transfer: GET for '$1': the file became shorter ($now bytes) while its $2 bytes were being sent - ending the session"
		return 1
	}

	do_get() {
		local path="$1" offset="${2:-}" claimed_hash="${3:-}" size actual_hash remaining
		local -a st
		path="${path%/}"
		if ! is_safe_path "$path"; then
			printf 'ERR invalid path\n'
			return
		fi
		if has_link "$path"; then
			printf 'ERR not found\n'
			return
		fi
		if [ -d "$path" ]; then
			printf 'ERR is a directory - use recursive get (-r) instead\n'
			return
		fi
		if [ ! -f "$path" ]; then
			printf 'ERR not found\n'
			return
		fi
		size=$(stat --format='%s' -- "$path" 2>&1) || { reply_fs_error "$size"; return; }
		# "OK <n>" promises <n> bytes: a file the filesystem won't let us open
		# has to be refused *now*, not after the client has been told to wait.
		readable_or_reply "$path" || return
		# Once the promise is made, a read that fails part-way (an I/O error)
		# leaves the client short of bytes with no way to resynchronize on
		# this connection: end the session rather than answer its next request
		# into the middle of a payload.
		if [ -z "$offset" ]; then
			printf 'OK %s\n' "$size"
			head -c "$size" -- "$path" || { log "gs-transfer: GET for '$path': the file could not be read to the end - ending the session"; exit 1; }
			sent_all_of "$path" "$size" || exit 1
			return
		fi
		# Resume request: offset/claimed_hash describe the bytes the client
		# already has. Only the overlap gets hashed here, never the whole
		# file - see ../PROTOCOL.md's "Partial-file safety".
		if ! [[ "$offset" =~ ^[0-9]+$ ]] || [ "$offset" -gt "$size" ]; then
			printf 'ERR invalid offset\n'
			return
		fi
		actual_hash=$(prefix_hash "$path" "$offset")
		if [ "$actual_hash" != "$claimed_hash" ]; then
			printf 'ERR resume mismatch\n'
			return
		fi
		remaining=$((size - offset))
		printf 'OK %s\n' "$remaining"
		if [ "$remaining" -gt 0 ]; then
			# Exactly $remaining bytes, no more: the file may have grown since the
			# stat above, and anything past the promised count would be read by the
			# client as the start of the next reply. tail being killed by SIGPIPE
			# (141) is just head having had its fill of a file that did grow.
			tail -c "+$((offset + 1))" -- "$path" | head -c "$remaining"
			st=("${PIPESTATUS[@]}")
			if { [ "${st[0]}" != 0 ] && [ "${st[0]}" != 141 ]; } || [ "${st[1]}" != 0 ]; then
				log "gs-transfer: GET for '$path': the file could not be read to the end - ending the session"
				exit 1
			fi
			sent_all_of "$path" "$size" || exit 1
		fi
	}

	do_mkdir() {
		local path="$1" err
		path="${path%/}"
		if ! is_safe_path "$path"; then
			printf 'ERR invalid path\n'
			return
		fi
		# mkdir -p would create what is missing around a link and leave the link
		# alone: what is in the way is a file the protocol cannot see
		if has_link "$path"; then
			printf 'ERR file exists\n'
			return
		fi
		if err=$(mkdir -p -- "$path" 2>&1); then
			printf 'OK\n'
		else
			reply_fs_error "$err"
		fi
	}

	# Copies the next $1 bytes of the request stream into file $2 ($3 is ">" to
	# write it from the start, ">>" to append). If the filesystem refuses a
	# write (a full disk, a quota, an I/O error) there is no telling how much of
	# the stream the copy had consumed - so the stream can no longer be told
	# apart from the next request - and the only safe thing left is to say what
	# the filesystem said and end the session. (The staging file stays: a later
	# PUT resumes it.) A stream that merely ends early is not a failure here: it
	# is caught by the size check in do_put.
	put_copy() {
		local n="$1" file="$2" mode="$3" err
		if [ "$mode" = ">>" ]; then
			err=$( { head -c "$n" >> "$file"; } 2>&1 )
		else
			err=$( { head -c "$n" > "$file"; } 2>&1 )
		fi || {
			log "gs-transfer: PUT: writing '$file' failed (${err##*: }) - ending the session, the request stream is out of step"
			reply_fs_error "$err"
			exit "$LE_CODE"
		}
	}

	# PUT is a 4-step handshake, not a single fire-and-forget request -
	# see ../PROTOCOL.md's "Wire format". Unlike GET, the client can't
	# unilaterally decide whether to resume: the partial lives on *this*
	# side, so this side has to offer its state first, before any bytes
	# flow, which is also why path/size validation can fail here with no
	# draining needed at all (nothing's been sent yet):
	#   1. client:  PUT <path> <size>
	#   2. us:      FRESH | RESUME <offset> <hash> | ERR <reason>
	#   3. client:  RESTART | RESUME <offset>
	#   4. client streams <size> bytes (RESTART) or <size-offset> bytes
	#      (RESUME); us: OK | OK staged | ERR <reason>
	#
	# What is offered is the staging file's bytes (a resume) or - when the staging
	# file holds nothing - the first bytes of an existing, shorter target, as the
	# start of an append: accepting that offer makes a staging copy of those
	# bytes (checked against the offered hash before any of the payload is read)
	# and only the rest of the file is sent. This side keeps no policy about
	# whether a file may be replaced; it only refuses to *surprise* the client:
	# an existing target is never replaced because a data phase ended ("OK
	# staged": the copy is complete and waits), only by the ordinary resume
	# handshake at offset == size - the client asking for the install, with a
	# zero-byte send. A new copy of an existing file needs room for itself while
	# the old one still stands, so that is checked before anything is offered.
	do_put() {
		local path="$1" size="$2" partial offer_offset offer_hash offer_kind offer_sig
		local decision dec_verb dec_offset remaining dir got mverr operr copyerr
		local soff tsize need resume_ok=0

		if ! is_safe_path "$path" || ! [[ "$size" =~ ^[0-9]+$ ]]; then
			printf 'ERR invalid path\n'
			return
		fi
		# A link above the file means the directory is not there (as far as the protocol
		# goes); a link where the file belongs is something in the way that must not be
		# replaced - or written through.
		case "$path" in
			*/*) if has_link "${path%/*}"; then printf 'ERR not found\n'; return; fi ;;
		esac
		if [ -L "$path" ]; then
			printf 'ERR file exists\n'
			return
		fi
		# The final step is a mv, and mv into an existing directory moves
		# the file *inside* it - a PUT onto a directory would report OK with
		# the data in the wrong place.
		if [ -d "$path" ]; then
			printf 'ERR is a directory\n'
			return
		fi

		partial=$(partial_path "$path")
		offer_kind=none offer_offset=0 offer_hash="" offer_sig="" soff=0
		if is_safe_partial "$partial"; then
			soff=$(stat --format='%s' -- "$partial" 2>/dev/null) || soff=0
			# Offered when it is a prefix candidate (not longer than the file) - or
			# empty for an empty file, where "all of it" is nothing to send.
			if [ "$soff" -le "$size" ] && { [ "$soff" -gt 0 ] || [ "$size" -eq 0 ]; }; then
				offer_kind=staged offer_offset=$soff
			fi
		fi

		# Replacing an existing file means holding the old and the new at once:
		# the new copy has to fit before a byte of it is accepted. Anything at the
		# path counts as existing (a symlink, a file we cannot stat); only a
		# definite absence does not. A staging file already there is resumed, or
		# removed to start over - either way what it holds is not needed again.
		if [ -e "$path" ] || [ -L "$path" ]; then
			need=$size
			[ "$offer_kind" = staged ] && need=$((size - offer_offset))
			case "$partial" in */*) dir=${partial%/*} ;; *) dir=. ;; esac
			if ! space_for "$dir" "$need"; then
				printf 'ERR no space left on device - %s bytes needed, %s available\n' "$need" "$((FREE_KB * 1024))"
				return
			fi
			# With nothing in the staging file to resume, a plain file that is
			# shorter than the new one may be the start of it: offer its bytes.
			# What the offer is made of (size and modification time to the fraction
			# of a second) is remembered, to notice if the file changes before the
			# answer comes.
			if [ "$offer_kind" = none ] && [ "$soff" -eq 0 ] && [ -f "$path" ] && [ ! -L "$path" ]; then
				offer_sig=$(stat --format='%s:%y' -- "$path" 2>/dev/null) || offer_sig=""
				tsize=${offer_sig%%:*}
				if [[ "$tsize" =~ ^[0-9]+$ ]] && [ "$tsize" -gt 0 ] && [ "$tsize" -lt "$size" ]; then
					offer_kind=target offer_offset=$tsize
				fi
			fi
		fi

		case "$offer_kind" in
			staged) offer_hash=$(prefix_hash "$partial" "$offer_offset") ;;
			target) offer_hash=$(prefix_hash "$path" "$offer_offset") ;;
		esac
		if [ "$offer_kind" != none ]; then
			printf 'RESUME %s %s\n' "$offer_offset" "$offer_hash"
		else
			printf 'FRESH\n'
		fi

		if ! read -r decision; then
			log "gs-transfer: client vanished mid-PUT handshake for '$path'"
			return
		fi

		dec_verb=${decision%% *}
		dec_offset=${decision#"$dec_verb"}
		dec_offset=${dec_offset# }
		if [ "$dec_verb" = "RESTART" ]; then
			dec_offset=0
		elif [ "$dec_verb" = "RESUME" ] && [[ "$dec_offset" =~ ^[0-9]{1,18}$ ]] && dec_offset=$((10#$dec_offset)) && [ "$dec_offset" -le "$size" ]; then
			: # dec_offset parsed (decimal: 010 is ten)
		else
			log "gs-transfer: unexpected PUT handshake reply '$decision'"
			printf 'ERR unexpected reply\n'
			return
		fi
		remaining=$((size - dec_offset))

		if [ "$dec_verb" = "RESUME" ] && [ "$offer_kind" != none ] && [ "$dec_offset" = "$offer_offset" ]; then
			if [ "$offer_kind" = target ]; then
				# The offer was made from the target: its first bytes become the
				# start of the staging file. Every refusal here happens before any
				# payload is read, so each drains it and the session carries on in step.
				if [ "$(stat --format='%s:%y' -- "$path" 2>/dev/null)" != "$offer_sig" ]; then
					head -c "$remaining" >/dev/null
					log "gs-transfer: PUT for '$path': the file changed between the offer and the answer"
					printf 'ERR offset mismatch\n'
					return
				fi
				if ! reset_partial "$partial"; then
					head -c "$remaining" >/dev/null
					printf 'ERR staging blocked\n'
					return
				fi
				if ! create_exclusive "$partial"; then
					head -c "$remaining" >/dev/null
					reply_fs_error "$CE_ERR"
					return
				fi
				# The copy is only worth keeping if it is exactly what was offered:
				# what the client checked against its own bytes. The file may have
				# been changed (or removed) after all - the staged bytes are hashed
				# once more, here, before any tail is accepted onto them.
				if ! copyerr=$( { head -c "$offer_offset" -- "$path" > "$partial"; } 2>&1 ); then
					rm -f -- "$partial"
					head -c "$remaining" >/dev/null
					reply_fs_error "$copyerr"
					return
				fi
				got=$(stat --format='%s' -- "$partial" 2>/dev/null) || got=-1
				if [ "$got" != "$offer_offset" ] || [ "$(prefix_hash "$partial" "$offer_offset")" != "$offer_hash" ]; then
					rm -f -- "$partial"
					head -c "$remaining" >/dev/null
					log "gs-transfer: PUT for '$path': the file changed while its first bytes were copied"
					printf 'ERR offset mismatch\n'
					return
				fi
			fi
			is_safe_partial "$partial" && resume_ok=1
		fi

		if [ "$resume_ok" = 1 ]; then
			# Open it for appending *before* reading any of the payload: if the
			# filesystem refuses, nothing has been consumed yet, so the payload
			# can be drained and the session carries on in step.
			if ! operr=$( { : >> "$partial"; } 2>&1 ); then
				head -c "$remaining" >/dev/null
				reply_fs_error "$operr"
				return
			fi
			put_copy "$remaining" "$partial" ">>"
		elif [ "$dec_verb" = "RESUME" ]; then
			# Client echoed an offset we never offered (stale/confused) -
			# drain to stay in sync, but don't write anything anywhere: the
			# incoming bytes are only the *tail* past some offset, never
			# safe to treat as if they were the whole file.
			head -c "$remaining" >/dev/null
			log "gs-transfer: PUT resume offset mismatch for '$path' (offered $offer_offset, client said $dec_offset)"
			printf 'ERR offset mismatch\n'
			return
		else
			# The staging file is a sibling of the target, so the target's
			# directory has to exist before it can be created: a PUT creates
			# any missing parents (a resume never needs this - its partial
			# is already there).
			# Every refusal below happens before any payload is read, so each
			# drains it and the session carries on in step. What the filesystem
			# said is what the client is told - except when the staging path is
			# occupied by something that isn't ours to remove (a symlink, a
			# directory): that is our own safety rule, "staging blocked".
			parent_of "$path"; dir=$PARENT
			if [ "$dir" != "." ] && ! operr=$(mkdir -p -- "$dir" 2>&1); then
				head -c "$remaining" >/dev/null
				reply_fs_error "$operr"
				return
			fi
			if ! reset_partial "$partial"; then
				head -c "$remaining" >/dev/null
				printf 'ERR staging blocked\n'
				return
			fi
			if ! create_exclusive "$partial"; then
				head -c "$remaining" >/dev/null
				reply_fs_error "$CE_ERR"
				return
			fi
			put_copy "$remaining" "$partial" ">"
		fi

		# head exits 0 on an early EOF, so a connection that dies mid-upload
		# would otherwise be renamed into place as if it were complete (and
		# the partial that resume depends on would be gone). Only a staging
		# file holding exactly the announced size is ever completed - a
		# short one is kept as the partial for a later resume.
		got=$(stat --format='%s' -- "$partial" 2>/dev/null) || got=0
		if [ "$got" != "$size" ]; then
			log "gs-transfer: PUT for '$path' ended early ($got of $size bytes) - partial kept for a later resume"
			printf 'ERR incomplete\n'
			return
		fi

		# An existing file is not replaced because a transfer ended: the copy is
		# complete and waits ("OK staged"), and the client - which knows what it
		# was asked to do, and what is at the other end now - asks for the
		# install with the ordinary resume handshake at the full size, no bytes
		# following. Looked at *now*, not as it was when the transfer started.
		if { [ -e "$path" ] || [ -L "$path" ]; } && ! { [ "$dec_verb" = "RESUME" ] && [ "$remaining" -eq 0 ]; }; then
			printf 'OK staged\n'
			return
		fi

		# Only an install that actually happened is OK: the move can still be
		# refused (the target is a directory, a permission, the filesystem's
		# own rules about the name) and the client must hear that - the
		# staging file stays, so a later PUT can resume it. A file that replaces
		# another takes its permission bits - at this point, not earlier: a
		# read-only copy could no longer be opened for appending.
		if [ -f "$path" ] && [ ! -L "$path" ]; then
			chmod --reference="$path" -- "$partial" 2>/dev/null || true
		fi
		if ! mverr=$(mv -f -- "$partial" "$path" 2>&1); then
			log "gs-transfer: PUT for '$path' could not be installed: ${mverr##*: }"
			reply_fs_error "$mverr"
			return
		fi
		printf 'OK\n'
	}

	# Request arguments. Every path - and the LIST/RECURSE cursor - arrives
	# double-quoted, so a path can never be mistaken for the numeric/hash
	# fields that follow it, whatever it contains:
	#     "<text>"   \\ = a backslash, \" = a double quote, \n / \r = a
	#                newline / carriage return; any other \x reads as x
	# wire_unquote decodes the quoted token at the front of $1 into
	# WQ_VALUE and leaves what follows it (minus the one separating space)
	# in WQ_REST; it fails unless $1 starts with a well-formed quoted token.
	#
	# A name is bytes, well-formed UTF-8 or not, so this never runs a regex
	# over the name: it walks the token with parameter expansion (which is
	# bytewise in the C locale this script runs in), cutting at each
	# backslash or quote. A regex would make the result depend on the C
	# library's idea of a character - and glibc's, in a UTF-8 locale, refuses
	# to match `.` or `[^x]` against an invalid sequence, which would turn a
	# Latin-1 name into "ERR invalid request".
	WQ_VALUE="" WQ_REST=""
	wire_unquote() {
		local s="$1" out="" chunk ch
		[[ "${s:0:1}" == '"' ]] || return 1
		s=${s:1}
		while true; do
			chunk=${s%%[\\\"]*}                   # everything up to the next backslash or quote
			[[ "$chunk" == "$s" ]] && return 1    # neither: the quote never closes
			out+=$chunk
			s=${s:${#chunk}}
			if [[ "${s:0:1}" == '"' ]]; then
				s=${s:1}
				break
			fi
			ch=${s:1:1}                           # s starts with a backslash
			[[ -n "$ch" ]] || return 1            # ... that has nothing after it
			case "$ch" in
				n) out+=$'\n' ;;
				r) out+=$'\r' ;;
				*) out+=$ch ;;
			esac
			s=${s:2}
		done
		if [[ -z "$s" ]]; then
			WQ_REST=""
		elif [[ "${s:0:1}" == " " ]]; then
			WQ_REST=${s:1}
		else
			return 1                              # something glued to the closing quote
		fi
		WQ_VALUE=$out
	}

	# What may follow the quoted path of a LIST/RECURSE request:
	# [<maxcount> ["<cursor>"]]. Sets PQ_MAX / PQ_CUR; fails if malformed.
	# Only the digits get a regex; the cursor (a name) goes through
	# wire_unquote.
	PQ_MAX="" PQ_CUR=""
	parse_paged_tail() {
		local t="$1" max
		PQ_MAX="" PQ_CUR=""
		[[ -z "$t" ]] && return 0
		max=${t%% *}
		[[ "$max" =~ ^[0-9]{1,18}$ ]] || return 1
		max=$((10#$max))
		(( max > 0 )) || return 1                 # a page of no entries could never get anywhere
		if [[ "$t" == "${t%% *}" ]]; then
			PQ_MAX=$max
			return 0
		fi
		wire_unquote "${t#* }" && [[ -z "$WQ_REST" ]] || return 1
		PQ_MAX=$max PQ_CUR=$WQ_VALUE
	}

	# No legitimate request is anywhere near this long (a path of PATH_MAX bytes, every
	# byte of it escaped, plus a cursor of the same size); decoding one that is - the
	# decoder is quadratic in the number of escapes - would only keep this responder busy.
	MAX_REQUEST_LINE=32768
	while IFS= read -r line; do
		if (( ${#line} > MAX_REQUEST_LINE )); then
			log "gs-transfer: request line of ${#line} bytes refused (the limit is $MAX_REQUEST_LINE)"
			printf 'ERR invalid request\n'
			continue
		fi
		cmd=${line%% *}
		rest=${line#"$cmd"}
		rest=${rest# }
		# Every verb that takes a path takes it as the first, quoted
		# argument: decode it once here and keep whatever follows it for the
		# verb's own trailing fields. A request that doesn't fit is answered
		# right here - every request gets a response.
		qpath="" qtail=""
		case "$cmd" in
			LIST|RECURSE|GET|PUT|MKDIR|STAT|HASH)
				if ! wire_unquote "$rest"; then
					log "gs-transfer: malformed $cmd request (path must be a quoted argument)"
					printf 'ERR invalid request\n'
					continue
				fi
				qpath="$WQ_VALUE" qtail="$WQ_REST"
				;;
		esac
		case "$cmd" in
			PWD) do_pwd ;;
			LIST)
				# "<path>" [<maxcount> ["<cursor>"]]
				if parse_paged_tail "$qtail"; then
					do_list "$qpath" "$PQ_MAX" "$PQ_CUR"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			RECURSE)
				# Same argument shape as LIST.
				if parse_paged_tail "$qtail"; then
					do_recurse "$qpath" "$PQ_MAX" "$PQ_CUR"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			STAT)
				# "<path>" and nothing else.
				if [[ -z "$qtail" ]]; then
					do_stat "$qpath"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			HASH)
				# "<path>" [<offset> <length>]
				if [[ -z "$qtail" ]]; then
					do_hash "$qpath" "" ""
				elif [[ "$qtail" =~ ^([0-9]{1,18})\ ([0-9]{1,18})$ ]]; then
					# decimal, whatever the leading zeros ($(( )) would read 010 as octal)
					do_hash "$qpath" "$((10#${BASH_REMATCH[1]}))" "$((10#${BASH_REMATCH[2]}))"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			GET)
				# "<path>" [<offset> <sha256>]
				if [[ -z "$qtail" ]]; then
					do_get "$qpath" "" ""
				elif [[ "$qtail" =~ ^([0-9]{1,18})\ ([0-9a-f]{64})$ ]]; then
					do_get "$qpath" "$((10#${BASH_REMATCH[1]}))" "${BASH_REMATCH[2]}"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			MKDIR)
				# "<path>" and nothing else.
				if [[ -z "$qtail" ]]; then
					do_mkdir "$qpath"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			PUT)
				# "<path>" <size>
				if [[ "$qtail" =~ ^([0-9]{1,18})$ ]]; then
					do_put "$qpath" "$((10#${BASH_REMATCH[1]}))"
				else
					printf 'ERR invalid request\n'
				fi
				;;
			QUIT) log "gs-transfer: QUIT"; exit 0 ;;
			*)
				# Every request must get a response, even a bad one - otherwise
				# the client's read blocks forever waiting for something that
				# will never arrive.
				log "gs-transfer: unknown command '$cmd'"
				printf 'ERR unknown command\n'
				;;
		esac
	done
	log "gs-transfer: EOF on stdin, exiting"
	exit 0
fi

# ============================================================================
# Argv parsing - shared between server (launcher) mode and client mode.
# -l is the discriminator: present -> server, absent -> client.
# ============================================================================
GS_NETCAT_BIN="gs-netcat"
# Prefer a gs-netcat sitting next to this script.
BIN="$(cd "$(dirname -- "${0}")" >/dev/null 2>&1 && pwd)/${GS_NETCAT_BIN}"
[[ -f "${BIN}" ]] && GS_NETCAT_BIN="${BIN}"

# Called once the command line has parsed and gs-netcat is actually about to
# be needed - not up front, so -h and usage errors work without it installed.
# The two ways exec(2) fails for a program that can't be run: ENOENT when it
# isn't there, EACCES when it is but isn't executable.
require_netcat() {
	if ! command -v "${GS_NETCAT_BIN}" >/dev/null 2>&1; then
		if [[ -e "${GS_NETCAT_BIN}" ]]; then
			die "$EACCES" "${GS_NETCAT_BIN} is not executable"
		fi
		die "$ENOENT" "${GS_NETCAT_BIN} not found. Check PATH=?"
	fi
}

print_usage() {
	echo "Usage: $0 -l [-s <secret>|-k <file>] [-T]"
	echo "       $0 [-s <secret>|-k <file>] [-T] [-t <timeout>] [-q] ls [-r] [-1] [-a] [--] [path] | get [-r] [-f] [--] <remote-path> [local-path] | put [-r] [-f] [--] <local-path> [remote-path] | hash [-r] [--] <path-or-glob> | pwd | mkdir <remote-path> | stat [path] [expected-bytes]"
}

# A usage error: the reason (if one is given) and the usage on stderr, then
# EINVAL. -h asks for the usage on purpose instead - that goes to stdout and
# succeeds.
usage() {
	(( $# )) && echo >&2 "$0: $*"
	print_usage >&2
	exit "$EINVAL"
}

# The whole command line is read in one pass, and an option is recognized wherever it stands, up to a "--":
#   gs-transfer -s blah get things -f        -f is the flag and things the operand, as in  get -f things
# A word that starts with a dash and has more after it is a cluster of options (-rf, -qs secret, -t30); every other word is an
# operand (a bare "-" too); the first operand is the command, the rest are its own. A lone "--" ends the options: every word
# after it is an operand, a dash or not (`get things -- -f` saves things as a file called -f). Which options are valid depends on
# which side of the command they stand: -l (server mode) only before it, the command's own flags (-r -1 -a -f) only after it;
# the connection options (-s -k -T -t), -q and -h anywhere. (getopts is not used: it stops at the first operand.)
LISTEN=0
SECRET=""
SECFILE=""
USE_TOR=0
TIMEOUT=30
RECURSIVE=0
SHOW_FULL_PATH=0
LIST_ALL=0
FORCE=0
OPERANDS=()
while (( $# )); do
	opt_word=$1; shift
	if [[ "$opt_word" == -- ]]; then
		OPERANDS+=("$@")
		break
	fi
	if [[ "$opt_word" == --* ]]; then
		usage "unknown option${OPERANDS[0]+ for ${OPERANDS[0],,}}: $opt_word"
	fi
	if [[ "$opt_word" != -?* ]]; then
		OPERANDS+=("$opt_word")
		continue
	fi
	opt_rest=${opt_word#-}
	while [[ -n "$opt_rest" ]]; do
		opt_ch=${opt_rest:0:1}
		opt_rest=${opt_rest:1}
		if (( ${#OPERANDS[@]} )); then opt_valid=hqskTtr1af; else opt_valid=hqskTtl; fi
		[[ "$opt_valid" == *"$opt_ch"* ]] || usage "unknown option${OPERANDS[0]+ for ${OPERANDS[0],,}}: -$opt_ch"
		case "$opt_ch" in
			h) print_usage; exit 0 ;;
			l) LISTEN=1 ;;
			q) QUIET=1 ;;
			T) USE_TOR=1 ;;
			r) RECURSIVE=1 ;;
			1) SHOW_FULL_PATH=1 ;;
			a) LIST_ALL=1 ;;
			f) FORCE=1 ;;
			s|k|t)
				# the value is what is left of this word (-t30), else the next word (-t 30)
				if [[ -n "$opt_rest" ]]; then
					opt_val=$opt_rest opt_rest=""
				elif (( $# )); then
					opt_val=$1; shift
				else
					usage "option -$opt_ch needs a value"
				fi
				case "$opt_ch" in
					s) SECRET=$opt_val ;;
					k) SECFILE=$opt_val ;;
					t) TIMEOUT=$opt_val ;;
				esac
				;;
		esac
	done
done
set -- ${OPERANDS[@]+"${OPERANDS[@]}"}
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] && (( 10#$TIMEOUT > 0 )) || usage "-t needs a whole number of seconds greater than 0, not '$TIMEOUT'"

if [[ "$LISTEN" == "1" ]]; then
	# --- Server (launcher) mode: become gs-netcat -l, which will later
	# exec a fresh copy of this same script (in worker mode, via -e) for
	# each connection it accepts. ---
	require_netcat
	GSNC_ARGS=(-l)
	[[ -n "$SECRET" ]] && GSNC_ARGS+=(-s "$SECRET")
	[[ -n "$SECFILE" ]] && GSNC_ARGS+=(-k "$SECFILE")
	[[ "$USE_TOR" == "1" ]] && GSNC_ARGS+=(-T)

	SELF="$(cd "$(dirname -- "${0}")" >/dev/null 2>&1 && pwd)/$(basename -- "${0}")"
	BASH_BIN="$(command -v bash)"

	# -e's value becomes whatever the underlying gs-netcat execs - never
	# bare "$SELF": a shebang is a #!-line convention the *kernel*
	# interprets on exec(), which a Windows CreateProcess (what
	# gs-netcat.exe actually calls) has no concept of at all. Explicitly
	# naming the interpreter works unconditionally on real POSIX too. Only
	# the *path style* depends on platform: on MSYS/Cygwin, $SELF and
	# $BASH_BIN are POSIX-style (/c/Users/...), which Windows'
	# CreateProcess can't resolve at all - cygpath -w converts both to the
	# Windows-style path CreateProcess actually needs.
	if [[ "$IS_MSYS_LIKE" == "1" ]]; then
		SELF="$(cygpath -w "$SELF")"
		BASH_BIN="$(cygpath -w "$BASH_BIN")"
	fi
	E_VALUE="\"$BASH_BIN\" \"$SELF\""

	export GSTRANSFER_WORKER=1
	exec "$GS_NETCAT_BIN" "${GSNC_ARGS[@]}" -e "$E_VALUE"
fi

# --- Client mode (default, no -l) ---

# Not exposed as a flag, same reasoning as DATA_TIMEOUT above: rarely the
# right thing to tune per-invocation. Used as <maxcount> for every
# LIST/RECURSE call this client makes - large enough that a typical
# directory completes in one round trip, small enough to bound
# worst-case response size for a pathological one.
PAGE_SIZE=1000

cmd="${1:-}"
[[ -n "$cmd" ]] || usage "no command given"
cmd="${cmd,,}"
shift

# -r/-1/-a/-f are the command's own flags (-r for ls/get/put/hash, -1 and -a for ls, -f for get/put); the pass over the command
# line above has read them, and left $@ as just this command's operands. -1/-r/-f are not checked against the command (the
# ones that do not use a flag ignore it); -a is, because it changes what a listing shows.
[[ "$LIST_ALL" == "0" || "$cmd" == "ls" ]] || usage "-a lists the names that start with a dot: it is for ls only"

# Usage errors and unusable local operands are settled here, before
# gs-netcat is started: a typo shouldn't cost a connection attempt (nor the
# wait in quit() for gs-netcat to wind down). Nothing below needs to check
# these again.
case "$cmd" in
	ls) (( $# <= 1 )) || usage "ls takes one path or glob, not $# (a glob lists many files)" ;;
	pwd) (( $# == 0 )) || usage "pwd takes no arguments, not $#" ;;
	get)
		[[ -n "${1:-}" ]] || usage "get requires a remote path"
		(( $# <= 2 )) || usage "get takes a remote path and an optional local path, not $# arguments (a glob gets many files)"
		;;
	put)
		[[ -n "${1:-}" ]] || usage "put requires a local path"
		(( $# <= 2 )) || usage "put takes a local path and an optional remote path, not $# arguments"
		[[ -e "$1" ]] || die "$ENOENT" "no such file or directory: $1"
		# -r on a directory recurses; anything else has to be a plain file.
		if ! { [[ "$RECURSIVE" == "1" ]] && [[ -d "$1" ]]; } && [[ ! -f "$1" ]]; then
			[[ -d "$1" ]] && die "$EISDIR" "$1 is a directory (use put -r to send a directory)"
			die "$EINVAL" "not a regular file: $1"
		fi
		;;
	mkdir)
		[[ -n "${1:-}" ]] || usage "mkdir requires a remote path"
		(( $# == 1 )) || usage "mkdir takes one remote path, not $#"
		;;
	hash)
		[[ -n "${1:-}" ]] || usage "hash requires a remote path or glob"
		(( $# == 1 )) || usage "hash takes one path or glob, not $# (a glob hashes many files)"
		;;
	stat)
		(( $# <= 2 )) || usage "stat takes a path and an optional expected size, not $# arguments"
		if [[ -n "${2:-}" ]] && ! [[ "$2" =~ ^[0-9]{1,18}$ ]]; then
			usage "stat's expected size must be a whole number of bytes (at most 18 digits), not '$2'"
		fi
		;;
	*) usage "unknown command: $cmd" ;;
esac

require_netcat
GSNC_ARGS=()
[[ -n "$SECRET" ]] && GSNC_ARGS+=(-s "$SECRET")
[[ -n "$SECFILE" ]] && GSNC_ARGS+=(-k "$SECFILE")
[[ "$USE_TOR" == "1" ]] && GSNC_ARGS+=(-T)

# (exec: the coprocess IS gs-netcat, so its pid - NC_PID below - is the one quit
# can kill; a shell standing in between would die and leave gs-netcat running.)
coproc GSNC { exec "$GS_NETCAT_BIN" "${GSNC_ARGS[@]}"; }
# Duplicate to stable fd numbers immediately - the standard, robust bash
# coproc idiom (the raw ${GSNC[0]}/${GSNC[1]} indices aren't safe to reuse
# across multiple redirections).
exec 3<&"${GSNC[0]}" 4>&"${GSNC[1]}"
# bash unsets GSNC_PID itself as soon as the coprocess has ended and been
# reaped (which, under set -u, would make every later "$GSNC_PID" an error),
# so keep our own copy: net_code asks for gs-netcat's exit status with it, and
# quit has to be able to wait for it however it ended.
NC_PID=$GSNC_PID
# Every write to gs-netcat goes through here. A gs-netcat that has gone away
# turns the next write to it into SIGPIPE, which would end this script with the
# *shell's* status (141) instead of one of ours. So SIGPIPE is ignored for the
# length of the write, and only that: the write just fails, and the read that
# follows it finds the connection gone - which is classified like any other lost
# connection (net_code), whenever it happens, not only before the first request.
# Everywhere else SIGPIPE keeps its default, so a reader of our own output that
# has had enough (`gs-transfer ls | head`) ends us quietly, as it ends any other
# filter - rather than a "write error: Broken pipe" for every line it left unread.
send() {   # send <printf format> [argument...]
	local rc
	trap '' PIPE
	printf "$@" >&4 2>/dev/null
	rc=$?
	trap - PIPE
	return "$rc"
}

# Set when the connection has been abandoned in the middle of a data phase: a
# data timeout declared it dead (the peer has stopped reading, so gs-netcat's
# input can be full, and then even the 5-byte QUIT write would not return - a
# write has no timeout of its own), or Ctrl-C ended the data phase (the responder
# is busy streaming the payload and would not read a QUIT either). Nobody could
# read a QUIT, so quit sends none: gs-netcat is simply ended, and not waited for.
# The same holds when the script is ended from outside in the middle of a data phase
# (SIGTERM from `kill` or `timeout`, SIGHUP from a closing terminal run this EXIT trap
# too): chunk writers are still filling the pipe to gs-netcat, a QUIT written now lands
# INSIDE the payload, and the responder - which takes exactly the announced number of
# bytes - installs a file of the right size with those five bytes in it.
# (IN_DATA is set around every data phase, see on_int below; it has to exist before
# the first moment this trap can run.)
ABANDONED=0 IN_DATA=0
quit() {
	progress_clear
	if (( ABANDONED || IN_DATA )); then
		kill "$NC_PID" 2>/dev/null
		exec 3<&- 4>&- 2>/dev/null
		return
	fi
	send 'QUIT\n'
	exec 3<&- 4>&- 2>/dev/null
	# Give gs-netcat a few seconds to exit on its own after QUIT; if it
	# doesn't, kill this exact PID - never by image name (a shared-machine
	# "taskkill by name" mistake took down unrelated processes earlier in
	# this project; this only ever targets the specific PID this script
	# itself captured when it spawned the coproc).
	# (The watchdog's output goes nowhere: killing the subshell leaves its `sleep 3`
	# behind, and a sleep that still holds our stdout open keeps `gs-transfer ls | cat`
	# and `$(gs-transfer ls)` waiting for its end - three seconds after we were done.)
	( sleep 3; kill -0 "$NC_PID" 2>/dev/null && kill "$NC_PID" 2>/dev/null ) > /dev/null 2>&1 &
	local watchdog=$!
	wait "$NC_PID" 2>/dev/null
	kill "$watchdog" 2>/dev/null
	wait "$watchdog" 2>/dev/null
}
trap quit EXIT

# Ctrl-C. A terminal sends SIGINT to the whole foreground process group: this
# shell as well as the `head` of a transfer's chunk and gs-netcat. Bash's own
# answer to a foreground child that was ended by SIGINT is to end the script on
# the spot - and where timeout re-raises the signal it was ended by (GNU's does,
# unless it cannot switch core dumps off) that is what happens here: the report
# of how far a transfer got is skipped, and quit writes a QUIT that nobody reads
# (the responder is busy with the payload) and then waits for gs-netcat. So SIGINT
# is trapped. In the data phase (IN_DATA) it is only noted: the chunk loops look
# at INT_SEEN, return 130, and the code that called them reports and exits. At any
# other moment it ends the run right here - without a QUIT, gs-netcat was sent the
# same signal. (A script started with SIGINT ignored, as a background job without
# job control is, cannot trap it: nothing reaches us then, and head's own 130 is
# what the chunk loops see.)
IN_DATA=0 INT_SEEN=0
on_int() {
	if (( IN_DATA )); then
		INT_SEEN=1
		return 0
	fi
	ABANDONED=1
	exit 130
}
trap on_int INT

# Bytes -> "118K"/"3.4M" style. Falls back to the raw byte count if
# numfmt isn't available, rather than failing outright.
human_size() {
	numfmt --to=iec --suffix=B --format='%.1f' -- "$1" 2>/dev/null || printf '%sB' "$1"
}

# Unix epoch -> "2026-11-02 14:30" style, local time. Same raw-fallback
# philosophy as human_size.
human_date() {
	date -d "@$1" '+%Y-%m-%d %H:%M' 2>/dev/null || printf '%s' "$1"
}

# Same, to the second - for the newer/older comparison messages, where a
# minute-resolution date can show two different mtimes as equal.
human_date_s() {
	date -d "@$1" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || printf '%s' "$1"
}

# Quotes one request argument for the wire (see PROTOCOL.md's "Quoted
# arguments"): wrapped in double quotes, with a backslash and a double
# quote backslash-escaped and a newline/carriage return written as \n / \r.
# That is what keeps a path from ever being mistaken for the numeric/hash
# fields after it ("Chapter 1 Notes" vs <maxcount>), and from smuggling a
# second request line in through an embedded newline. Result in $WQ, not
# printed - a $(...) here would fork a subshell per request, which is
# painfully slow on MSYS/Cygwin in a `get -r` over thousands of files.
WQ=""
wire_quote() {
	local s="$1"
	s=${s//\\/\\\\}
	s=${s//\"/\\\"}
	s=${s//$'\n'/\\n}
	s=${s//$'\r'/\\r}
	WQ="\"$s\""
}

# --- When the connection to the responder fails ---------------------------
#
# What the status says depends on whether the responder had ever answered:
#
#  - It had (CONNECTED, set by read_response): the session was working and got
#    interrupted - a reset, or a stall. That is EAGAIN: nothing is wrong with
#    the request, run the same command again (a transfer keeps its partial and
#    resumes; one that had finished is skipped). The message still says what
#    actually happened.
#  - It never had: nothing shows the other end is there at all. A stall is
#    ETIMEDOUT. A connection that ended is what gs-netcat's own exit status says
#    it was (tools/common.h): 61 no server is listening for this secret
#    (ECONNREFUSED - a mistyped secret looks exactly like this), 203 a TCP error
#    reaching the gsocket network (ENETUNREACH), 202 its own alarm fired
#    (ETIMEDOUT); anything else (0, 255, a signal) says no more than "it ended"
#    (ECONNRESET).
CONNECTED=0
GSNC_STATUS=""       # (NC_PID, gs-netcat's pid, was set where the coprocess was started - above)

# Waits a moment for gs-netcat to have ended and leaves its exit status in
# GSNC_STATUS. Fails (status unknown) if it is still running after that, or its
# status can no longer be had.
netcat_ended() {
	local i
	GSNC_STATUS=""
	[[ -n "$NC_PID" ]] || return 1
	for ((i = 0; i < 20; i++)); do
		kill -0 "$NC_PID" 2>/dev/null || break
		sleep 0.1
	done
	kill -0 "$NC_PID" 2>/dev/null && return 1
	wait "$NC_PID" 2>/dev/null
	GSNC_STATUS=$?
	(( GSNC_STATUS != 127 )) || { GSNC_STATUS=""; return 1; }   # 127: not ours to wait for - unknown
}

# NET_CODE / NET_MSG: the status and the message for a failed connection.
# $1 is "stalled" (nothing arrived in time) or "lost" (the connection ended),
# $2 what we were doing, as a message.
NET_CODE=0 NET_MSG=""
net_code() {
	local kind="$1" msg="$2"
	NET_CODE=$ECONNRESET NET_MSG="$msg"
	if [[ "$kind" == "lost" ]] && netcat_ended && [[ "$GSNC_STATUS" != "0" ]]; then
		NET_MSG="$msg (gs-netcat exited $GSNC_STATUS)"
	fi
	if [[ "$CONNECTED" == "1" ]]; then
		NET_CODE=$EAGAIN NET_MSG="$NET_MSG - run the same command again"
		return
	fi
	if [[ "$kind" == "stalled" ]]; then
		NET_CODE=$ETIMEDOUT
		return
	fi
	case "$GSNC_STATUS" in
		61) NET_CODE=$ECONNREFUSED NET_MSG="no server is listening for this secret (gs-netcat exited 61)" ;;
		203) NET_CODE=$ENETUNREACH NET_MSG="cannot reach the gsocket network (gs-netcat exited 203)" ;;
		202) NET_CODE=$ETIMEDOUT NET_MSG="gs-netcat gave up waiting for the connection (its alarm fired: exit 202)" ;;
	esac
}
net_fail() {   # net_fail <stalled|lost> <message>
	net_code "$@"
	die "$NET_CODE" "$NET_MSG"
}

# Reads one control line with the configured timeout into the variable
# named by $1. On failure it exits with a clear message instead of leaving the
# caller blocked - every caller did exactly that with a failure anyway, so
# there is no failure to return (net_fail says which status: read -t reports a
# timeout as a status above 128, anything else is the connection ending).
# IFS= so a listing line is kept verbatim: read would otherwise trim
# leading/trailing whitespace, silently turning a name that ends in a space
# into a different (nonexistent) one.
read_response() {
	local rc
	IFS= read -t "$TIMEOUT" -r "$1" <&3
	rc=$?
	if (( rc == 0 )); then
		CONNECTED=1
		return 0
	fi
	(( rc > 128 )) && net_fail stalled "timed out (${TIMEOUT}s) waiting for a response"
	net_fail lost "lost connection waiting for a response"
}

# Joins a wire-format remote path, collapsing a "." (or empty) base so
# the result doesn't carry an ugly "./" prefix - "." and "" both mean
# "the responder's own starting directory" on the wire. A base that ends in
# "/" ("sub/" - ls dir/ means the directory's contents) doesn't get the slash
# doubled: the responder refuses an empty path component, so a printed "sub//x"
# could never be asked for again.
join_path() {
	local base="$1" name="$2" joined
	while [[ "$base" == */ ]]; do base=${base%/}; done
	if [[ -z "$base" || "$base" == "." ]]; then
		joined=$name
	else
		joined=$base/$name
	fi
	# Given a variable's name, sets it instead of printing: $(join_path ...) would drop a trailing
	# newline of the name itself (a local file can be called "x<newline>").
	if [[ -n "${3:-}" ]]; then
		printf -v "$3" '%s' "$joined"
	else
		printf '%s\n' "$joined"
	fi
}

# rsync -r trailing-slash semantics: if $src ends with /, its own
# contents land directly in $dest_root; otherwise $src's basename is
# appended as an extra destination directory level.
effective_dest() {
	local src="$1" dest_root="${2%/}"
	[[ -n "$dest_root" ]] || dest_root="."
	case "$src" in
		*/)
			printf '%s\n' "$dest_root"
			;;
		*)
			if [[ "$dest_root" == "." ]]; then
				basename -- "$src"
			else
				printf '%s/%s\n' "$dest_root" "$(basename -- "$src")"
			fi
			;;
	esac
}

print_listing_line() {
	local type="$1" size="$2" mtime="$3" name="$4"
	if [[ "$type" == "D" ]]; then
		printf '%-10s  %-16s  %s/\n' "-" "$(human_date "$mtime")" "$name"
	else
		printf '%-10s  %-16s  %s\n' "$(human_size "$size")" "$(human_date "$mtime")" "$name"
	fi
}

# -1's "no columns, just the path" renderer - the point is a clean,
# one-path-per-line list that's safe to capture/redirect and reuse
# later, matching real bash `ls -1`'s own bare-name-per-line output
# (just using the full server-relative path instead of a bare name,
# since gs-transfer's glob/recursive listings can span multiple
# directories where a bare name alone would be ambiguous). Applies
# uniformly to every listing path - plain, glob, and recursive - not
# just the plain case; see each callback below.
print_path_only_line() {
	printf '%s\n' "$4"
}

print_recursive_listing_line() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5"
	local full
	full=$(join_path "$root" "$relpath")
	if [[ "$SHOW_FULL_PATH" == "1" ]]; then
		print_path_only_line "$type" "$size" "$mtime" "$full"
	else
		print_listing_line "$type" "$size" "$mtime" "$full"
	fi
}

# True if $1 contains an *unescaped* glob metacharacter (*, ?, [, or {)
# anywhere - the trigger for glob matching in ls/get. A backslash
# escapes the very next character unconditionally (bash's own rule,
# not just before a special char), so an escaped "\*" etc. never
# counts. Deliberately conservative about [ and {: even a malformed
# one (no matching close, or otherwise unparseable) still triggers
# "treat as glob" here - glob_to_regex below degrades a malformed one
# back to a literal character anyway, so at worst this costs an
# unnecessary LIST/RECURSE round trip for what turns out to be an
# exact match, never an incorrect result. Accepted tradeoff, same one
# every shell glob already makes: a real remote filename literally
# containing one of these (unescaped) can no longer be fetched by
# exact name - escaping is the way out.
is_glob() {
	local s="$1"
	local i=0 n=${#s} c
	while ((i < n)); do
		c="${s:i:1}"
		if [[ "$c" == '\' ]] && ((i + 1 < n)); then
			i=$((i + 2))
			continue
		fi
		case "$c" in
			'*' | '?' | '[' | '{') return 0 ;;
		esac
		i=$((i + 1))
	done
	return 1
}

# Strips backslash-escapes from a path that is_glob already said isn't
# a glob at all - a user may still type e.g. "weird\*file" to be
# unambiguous about a literal special character even when the path as
# a whole has no real wildcard elsewhere, and that escaping backslash
# must never reach the wire: it belongs to the pattern language, not to
# the name (a name that really contains a backslash is written "\\"
# here, and goes out as one backslash), so every non-glob path ls/get
# actually sends - plain or -r - runs through this first.
glob_unescape() {
	local s="$1"
	local out="" i=0 n=${#s} c
	while ((i < n)); do
		c="${s:i:1}"
		if [[ "$c" == '\' ]] && ((i + 1 < n)); then
			out+="${s:i+1:1}"
			i=$((i + 2))
			continue
		fi
		out+="$c"
		i=$((i + 1))
	done
	printf '%s' "$out"
}

# Splits $1 (a glob pattern) into GLOB_PREFIX (literal segments before
# the first wildcard segment, "." if none) and GLOB_SUFFIX (that segment
# through the end) - see docs/gs-transfer-client-plan.md (kept local,
# not part of this repo) for the full design. Plain globals, not a
# return value - same "simplest way to hand extra context" idiom this
# file already uses for LOCAL_DEST. Per-segment wildcard test reuses
# is_glob directly, so escaping stays consistent between "where does
# the literal prefix end" and "is this a glob at all" - one
# implementation, no drift between the two checks.
# GLOB_PREFIX is a path as the responder knows it - the pattern's own
# backslash escapes are removed ("br\{1\}/*" -> "br{1}"), they are not part of
# any name. GLOB_LIST_DIR is how to LIST what is inside it: "sub/", because a
# bare "sub" lists the entry for the directory itself (PROTOCOL.md's LIST);
# "." when there is no prefix.
GLOB_PREFIX=""
GLOB_LIST_DIR=""
GLOB_SUFFIX=""
glob_split() {
	local pattern="$1"
	local -a segs
	local IFS='/'
	read -ra segs <<< "$pattern"
	local i=0
	local -a prefix_parts=()
	while [[ $i -lt ${#segs[@]} ]]; do
		is_glob "${segs[$i]}" && break
		prefix_parts+=("$(glob_unescape "${segs[$i]}")")
		i=$((i + 1))
	done
	if [[ ${#prefix_parts[@]} -eq 0 ]]; then
		GLOB_PREFIX="." GLOB_LIST_DIR="."
	else
		GLOB_PREFIX="${prefix_parts[*]}"
		GLOB_LIST_DIR="$GLOB_PREFIX/"
	fi
	GLOB_SUFFIX="${segs[*]:$i}"
}

# Converts an ASCII letter code back to its character, for brace
# sequence expressions ({a..e} etc.) - a plain lookup table, not
# printf's own octal/hex escape tricks, which are fragile to transcribe
# correctly and not needed when the only inputs are A-Z/a-z (bash's own
# restriction for brace letter ranges too).
chr_letter() {
	local code="$1"
	if ((code >= 97 && code <= 122)); then
		local alphabet="abcdefghijklmnopqrstuvwxyz"
		printf '%s' "${alphabet:code-97:1}"
	elif ((code >= 65 && code <= 90)); then
		local alphabet="ABCDEFGHIJKLMNOPQRSTUVWXYZ"
		printf '%s' "${alphabet:code-65:1}"
	fi
}

# Splits $1 on unescaped "," into GLOB_BRACE_ALTS (global array,
# consumed immediately by the caller - same dynamic-scoping idiom as
# GLOB_PREFIX/GLOB_SUFFIX above). An escaped comma (\,) stays part of
# its own alternative untouched, so the recursive glob_to_regex_body
# call on that alternative is what actually interprets the escape.
GLOB_BRACE_ALTS=()
glob_split_commas() {
	local s="$1"
	local i=0 n=${#s} c cur=""
	GLOB_BRACE_ALTS=()
	while ((i < n)); do
		c="${s:i:1}"
		if [[ "$c" == '\' ]] && ((i + 1 < n)); then
			cur+="${s:i:2}"
			i=$((i + 2))
			continue
		fi
		if [[ "$c" == "," ]]; then
			GLOB_BRACE_ALTS+=("$cur")
			cur=""
			i=$((i + 1))
			continue
		fi
		cur+="$c"
		i=$((i + 1))
	done
	GLOB_BRACE_ALTS+=("$cur")
}

# Parses $1 as a brace sequence expression ("x..y" or "x..y..incr") into
# GLOB_SEQ_TERMS (global array, same idiom as GLOB_BRACE_ALTS) - bash's
# own rule: x and y must be the same type (both integer or both a
# single letter); if either has a leading zero, every generated term is
# zero-padded to match the widest of the two; the default increment is 1
# (direction inferred from x <= y), an explicit increment's magnitude is
# used with the inferred direction (not replicating bash's exact
# behavior for a *given* increment whose sign already contradicts the
# x/y direction - vanishingly rare, not worth chasing). Returns 1
# (GLOB_SEQ_TERMS untouched) if $1 isn't a valid sequence expression at
# all. Integer parsing forces base 10 (10#...) throughout - bash
# arithmetic otherwise treats a leading-zero numeral as octal, which
# would misparse "08"/"09" or outright error.
GLOB_SEQ_TERMS=()
glob_brace_sequence_regex() {
	local inner="$1"
	local x y incr_raw incr x_num y_num width=0 step i term
	GLOB_SEQ_TERMS=()
	if [[ ! "$inner" =~ ^(-?[0-9]+|[A-Za-z])\.\.(-?[0-9]+|[A-Za-z])(\.\.(-?[0-9]+))?$ ]]; then
		return 1
	fi
	x="${BASH_REMATCH[1]}"
	y="${BASH_REMATCH[2]}"
	incr_raw="${BASH_REMATCH[4]}"
	if [[ "$x" =~ ^-?[0-9]+$ ]]; then
		[[ "$y" =~ ^-?[0-9]+$ ]] || return 1
		local xa="${x#-}" ya="${y#-}"
		if [[ ("$xa" == 0* && ${#xa} -gt 1) || ("$ya" == 0* && ${#ya} -gt 1) ]]; then
			width=${#xa}
			((${#ya} > width)) && width=${#ya}
		fi
		x_num=$((10#$xa)); [[ "$x" == -* ]] && x_num=$((-x_num))
		y_num=$((10#$ya)); [[ "$y" == -* ]] && y_num=$((-y_num))
		incr=1
		[[ -n "$incr_raw" ]] && incr=$((10#${incr_raw#-}))
		((incr == 0)) && incr=1
		if ((x_num <= y_num)); then step=$incr; else step=$((-incr)); fi
		i=$x_num
		while :; do
			if ((step > 0 && i > y_num)); then break; fi
			if ((step < 0 && i < y_num)); then break; fi
			local neg=0 absterm="$i"
			if ((i < 0)); then neg=1; absterm="${i#-}"; fi
			term="$absterm"
			while ((width > 0 && ${#term} < width)); do term="0$term"; done
			((neg)) && term="-$term"
			GLOB_SEQ_TERMS+=("$term")
			i=$((i + step))
		done
	else
		[[ "$x" =~ ^[A-Za-z]$ ]] || return 1
		[[ "$y" =~ ^[A-Za-z]$ ]] || return 1
		local xo yo stepc co
		xo=$(printf '%d' "'$x")
		yo=$(printf '%d' "'$y")
		stepc=1
		[[ -n "$incr_raw" ]] && stepc=$((10#${incr_raw#-}))
		((stepc == 0)) && stepc=1
		if ((xo <= yo)); then step=$stepc; else step=$((-stepc)); fi
		co=$xo
		while :; do
			if ((step > 0 && co > yo)); then break; fi
			if ((step < 0 && co < yo)); then break; fi
			GLOB_SEQ_TERMS+=("$(chr_letter "$co")")
			co=$((co + step))
		done
	fi
	return 0
}

# ---- Characters, not bytes, in a glob ---------------------------------------
# A name is bytes (see the header), but a glob's "?" and "[!...]" mean one
# *character*, and this script runs in the C locale, where a regex "." is one
# byte - so "caf?" would match "caf" plus half of an e-acute and then fail.
# These byte-level pieces make a character mean what it does in UTF-8:
#   U8_MB       one well-formed multibyte character (no overlong forms, no
#               surrogates, nothing above U+10FFFF)
#   GLOB_CHAR   any one character except "/": ASCII, or a U8_MB
# And a name that ISN'T well-formed UTF-8 (a Latin-1 e-acute is the single
# byte E9) still has to be matchable, so for *matching only* each byte that
# isn't part of a well-formed sequence is replaced by a placeholder character
# (utf8_scrub) - one stray byte is one character. What gets printed,
# requested or written is always the original bytes.
U8_MB=$'([\xc2-\xdf][\x80-\xbf]|\xe0[\xa0-\xbf][\x80-\xbf]|[\xe1-\xec\xee\xef][\x80-\xbf][\x80-\xbf]|\xed[\x80-\x9f][\x80-\xbf]|\xf0[\x90-\xbf][\x80-\xbf][\x80-\xbf]|[\xf1-\xf3][\x80-\xbf][\x80-\xbf][\x80-\xbf]|\xf4[\x80-\x8f][\x80-\xbf][\x80-\xbf])'
GLOB_CHAR=$'([\x01-\x2e\x30-\x7f]|'"$U8_MB"')'
U8_HIGH=$'\x80-\xff'
U8_VALID_RE=$'^([\x01-\x7f]|'"$U8_MB"')*$'
U8_PREFIX_RE=$'^(([\x01-\x7f]|'"$U8_MB"')*)'
U8_PLACEHOLDER=$'\xef\x9f\xbf'   # U+F7FF, a private-use character
# While a name is matched (glob_name_matches) a dot that starts the name, or one of
# its path components, is GLOB_MARK: no wildcard matches it, a literal dot at the start
# of a pattern component does (glob_to_regex_body) - the shell's rule for a leading
# dot. 0xFF is never part of well-formed UTF-8, and a name that isn't well-formed is
# scrubbed before the mark goes in.
GLOB_MARK=$'\xff'

# $1 with every byte that isn't part of a well-formed UTF-8 sequence
# replaced by the placeholder, in U8_SCRUBBED (see above).
U8_SCRUBBED=""
utf8_scrub() {
	local s="$1" out="" m
	while [[ -n "$s" ]]; do
		[[ "$s" =~ $U8_PREFIX_RE ]]
		m=${BASH_REMATCH[1]}                # the longest well-formed prefix (maybe empty)
		out+=$m
		s=${s:${#m}}
		[[ -z "$s" ]] || { out+=$U8_PLACEHOLDER; s=${s:1}; }   # the byte that stopped it
	done
	U8_SCRUBBED=$out
}

# Does name $1 match the glob regex in $GLOB_REGEX? A name that is plain
# ASCII - nearly every one - goes straight to the regex; one with other bytes
# is checked, and scrubbed only if it isn't well-formed UTF-8.
glob_name_matches() {
	local name="$1"
	if [[ "$name" == *[![:print:]]* && ! "$name" =~ $U8_VALID_RE ]]; then
		utf8_scrub "$name"
		name=$U8_SCRUBBED
	fi
	# The names that start with a dot are the ones the shell's rule is about: unless ls -a
	# asked for dotglob, the dot that starts the name or a path component becomes the mark.
	if [[ "$LIST_ALL" != "1" && ( "$name" == .* || "$name" == */.* ) ]]; then
		name=${name//"/."/"/$GLOB_MARK"}
		if [[ "$name" == .* ]]; then name=$GLOB_MARK${name:1}; fi
	fi
	[[ "$name" =~ $GLOB_REGEX ]]
}

# The regex for the inside of one glob bracket expression ($1: what sits
# between "[" and "]", with any leading "!"/"^"), one whole character wide,
# in GLOB_BR. Returns 1 for a form it can't express, and the caller then
# treats the "[" as a literal like any other malformed bracket. Supported:
# a set of ASCII members and ranges (negated or not); a set that also lists
# non-ASCII characters outright. Not supported: negating a set that has
# non-ASCII members, or a range with a non-ASCII end - a byte-level regex
# can't compare characters.
GLOB_BR=""
glob_bracket_regex() {
	local body="$1" neg=0 i=0 n c ch ascii="" alts="" prev_mb=0
	if [[ "${body:0:1}" == "!" || "${body:0:1}" == "^" ]]; then
		neg=1
		body=${body:1}
	fi
	if [[ "$body" != *[![:print:]]* ]]; then
		if ((neg)); then
			GLOB_BR="([^${body}/${U8_HIGH}]|${U8_MB})"
		else
			GLOB_BR="[${body}]"
		fi
		return 0
	fi
	((neg)) && return 1
	n=${#body}
	while ((i < n)); do
		c=${body:i:1}
		if [[ "$c" == [[:print:]] ]]; then
			if [[ "$c" == "-" ]] && ((i > 0 && i + 1 < n)); then
				# a range: neither end may be a multibyte character
				((prev_mb)) && return 1
				[[ "${body:i+1:1}" == [[:print:]] ]] || return 1
			fi
			ascii+=$c
			prev_mb=0
			i=$((i + 1))
			continue
		fi
		[[ "${body:i}" =~ ^${U8_MB} ]] || return 1       # a stray byte or a control character
		ch=${BASH_REMATCH[1]}
		alts+="|$ch"
		prev_mb=1
		i=$((i + ${#ch}))
	done
	if [[ -n "$ascii" ]]; then
		GLOB_BR="([${ascii}]${alts})"
	else
		GLOB_BR="(${alts#|})"
	fi
	return 0
}

# Translates $1 (a glob suffix - see glob_split) into a POSIX ERE body
# (no anchors - glob_to_regex below adds ^...$ at the top level;
# recursive calls for brace alternatives call this directly to get just
# the body). * -> [^/]*, ? -> one whole character but "/" (GLOB_CHAR),
# **/ -> zero-or-more whole segments
# ((.*/)?) - makes **/*.txt match both readme.txt (root) and
# a/b/readme.txt (any depth) - bare ** (no following /) -> .*,
# everything else escaped as a literal. Known, accepted asymmetry: a
# *trailing* bare ** with nothing after it (photos/**) falls through to
# the generic .* branch rather than getting the same "optional"
# treatment, so it requires an actual / plus something after photos -
# not worth special-casing for a pattern shape nobody asked for.
#
# \X escapes the very next character unconditionally, not just before
# a special one - the escaping backslash is discarded, same rule bash
# itself uses.
#
# [...] bracket expressions translate almost verbatim - POSIX ERE
# already supports the same plain set/range/negation syntax bash's own
# bracket expressions use. Only normalization needed: bash accepts
# *either* "!" or "^" for negation, ERE only recognizes "^". A "]"
# immediately after "[" or after a leading "!"/"^" is a literal member
# of the set, not the closing bracket (bash's own rule). No matching
# "]" at all -> malformed, falls through to a literal "\[" (matches
# bash's "incorrectly formed... left unchanged" philosophy). No POSIX
# named-class ([:alpha:] etc.) support - a literal "[:" sequence just
# becomes ordinary bracket-set characters in the output, a known,
# accepted quirk rather than an error.
#
# {...} brace expansion - one, non-nested, same-segment group per
# pattern (no "/" inside an alternative - that would need a different
# prefix/suffix per alternative, which is exactly the rearchitecture
# this design deliberately avoids). No matching "}", or a "/" inside ->
# malformed, same literal "\{" fallback as a bad bracket. Comma-list
# alternatives (glob_split_commas) and sequence expressions
# (glob_brace_sequence_regex) are the two recognized forms - neither ->
# malformed, same fallback. Each alternative/term is recursively run
# back through this same function (so "*.{txt,log}" or
# "img{1,[2-4]}.png" work - an alternative can itself contain
# "*"/"?"/"[...]", just not another "{...}" or a "/"), joined with "|".
# POSIX ERE (bash's own [[ =~ ]] engine) rejects an *empty* alternative
# inside a group outright ("(|txt)" is a syntax error, not a zero-width
# match the way PCRE would allow) - an empty alternative (e.g. "{,txt}")
# instead makes the whole group optional over the remaining ones
# ("(txt)?"); if every alternative was empty, the group contributes
# nothing at all.
#
# A leading dot: in a shell a dot that starts a name (or a path component) is
# matched only by a dot written at the start of the pattern's component - * ?
# [...] and ** do not match it, so "*.txt" does not match ".txt" while ".*" and
# ".*.txt" do. glob_name_matches puts GLOB_MARK in the name for such a dot;
# the wildcards here (* ** and the classes behind ? and [^...]) never match the
# mark, and "start" - true for a whole pattern, after a "/", and for the
# alternatives of a brace group that begins a component - lets a literal dot
# there match it too ("[.MARK]"; elsewhere a literal dot is "\.").
glob_to_regex_body() {
	local pattern="$1" start="${2:-1}"
	local out="" i=0 n=${#pattern} c
	while ((i < n)); do
		c="${pattern:i:1}"
		if [[ "$c" == '\' ]] && ((i + 1 < n)); then
			local nc="${pattern:i+1:1}"
			if [[ "$nc" == "." ]]; then
				if ((start)); then out+="[.${GLOB_MARK}]"; else out+='\.'; fi
			else
				case "$nc" in
					'[' | ']' | '(' | ')' | '{' | '}' | '+' | '^' | '$' | '|' | '\' | '*' | '?') out+="\\$nc" ;;
					*) out+="$nc" ;;
				esac
			fi
			if [[ "$nc" == "/" ]]; then start=1; else start=0; fi
			i=$((i + 2))
			continue
		fi
		if [[ "$c" == "*" && "${pattern:i:2}" == "**" ]]; then
			if [[ "${pattern:i+2:1}" == "/" ]]; then
				out+="([^${GLOB_MARK}]*/)?"
				start=1
				i=$((i + 3))
			else
				out+="[^${GLOB_MARK}]*"
				start=0
				i=$((i + 2))
			fi
			continue
		fi
		if [[ "$c" == "*" ]]; then
			out+="[^/${GLOB_MARK}]*"
			start=0
			i=$((i + 1))
			continue
		fi
		if [[ "$c" == "?" ]]; then
			out+=$GLOB_CHAR
			start=0
			i=$((i + 1))
			continue
		fi
		if [[ "$c" == "[" ]]; then
			start=0
			local j=$((i + 1)) close=-1
			if ((j < n)) && [[ "${pattern:j:1}" == "!" || "${pattern:j:1}" == "^" ]]; then
				j=$((j + 1))
			fi
			if ((j < n)) && [[ "${pattern:j:1}" == "]" ]]; then
				j=$((j + 1))
			fi
			while ((j < n)); do
				[[ "${pattern:j:1}" == "]" ]] && { close=$j; break; }
				j=$((j + 1))
			done
			if ((close < 0)); then
				out+="\\["
				i=$((i + 1))
				continue
			fi
			local inner="${pattern:i+1:close-i-1}"
			if glob_bracket_regex "$inner"; then
				out+=$GLOB_BR
				i=$((close + 1))
			else
				out+="\\["
				i=$((i + 1))
			fi
			continue
		fi
		if [[ "$c" == "{" ]]; then
			local group_start=$start
			start=0
			local j=$((i + 1)) close=-1
			while ((j < n)); do
				local cj="${pattern:j:1}"
				if [[ "$cj" == '\' ]] && ((j + 1 < n)); then
					j=$((j + 2))
					continue
				fi
				if [[ "$cj" == "}" ]]; then
					close=$j
					break
				fi
				j=$((j + 1))
			done
			local inner="" has_slash=0
			if ((close >= 0)); then
				inner="${pattern:i+1:close-i-1}"
				[[ "$inner" == */* ]] && has_slash=1
			fi
			if ((close < 0)) || ((has_slash == 1)); then
				out+="\\{"
				i=$((i + 1))
				continue
			fi
			local -a sub_regexes=()
			local matched=0
			if [[ "$inner" == *,* ]]; then
				glob_split_commas "$inner"
				local alt
				for alt in "${GLOB_BRACE_ALTS[@]}"; do
					sub_regexes+=("$(glob_to_regex_body "$alt" "$group_start")")
				done
				matched=1
			elif glob_brace_sequence_regex "$inner"; then
				local term
				for term in "${GLOB_SEQ_TERMS[@]}"; do
					sub_regexes+=("$(glob_to_regex_body "$term" "$group_start")")
				done
				matched=1
			fi
			if ((matched == 0)); then
				out+="\\{"
				i=$((i + 1))
				continue
			fi
			local -a nonempty=()
			local has_empty=0 sr
			for sr in "${sub_regexes[@]}"; do
				if [[ -z "$sr" ]]; then
					has_empty=1
				else
					nonempty+=("$sr")
				fi
			done
			if ((${#nonempty[@]} > 0)); then
				local joined="" first=1
				for sr in "${nonempty[@]}"; do
					[[ $first -eq 1 ]] || joined+="|"
					joined+="$sr"
					first=0
				done
				if ((has_empty)); then
					out+="($joined)?"
				else
					out+="($joined)"
				fi
			fi
			if ((has_empty)); then start=$group_start; fi
			i=$((close + 1))
			continue
		fi
		case "$c" in
			'.') if ((start)); then out+="[.${GLOB_MARK}]"; else out+='\.'; fi ;;
			'[' | ']' | '(' | ')' | '{' | '}' | '+' | '^' | '$' | '|' | '\') out+="\\$c" ;;
			*) out+="$c" ;;
		esac
		if [[ "$c" == "/" ]]; then start=1; else start=0; fi
		i=$((i + 1))
	done
	printf '%s' "$out"
}

glob_to_regex() {
	printf '^%s$\n' "$(glob_to_regex_body "$1")"
}

# True if $1 (a glob suffix) needs a full recursive walk (RECURSE)
# rather than a single-level LIST - either it spans multiple segments,
# or it contains an unescaped "**" anywhere (a bare "**" is itself one
# segment but still needs the full walk, since it can match any
# depth). Escape-aware like is_glob above, so a literal "\*\*" (an
# actual two-asterisk filename) doesn't get misread as the trigger.
glob_is_complex() {
	local s="$1"
	local i=0 n=${#s} c
	while ((i < n)); do
		c="${s:i:1}"
		if [[ "$c" == '\' ]] && ((i + 1 < n)); then
			i=$((i + 2))
			continue
		fi
		[[ "$c" == "/" ]] && return 0
		if [[ "$c" == "*" && "${s:i:2}" == "**" ]]; then
			return 0
		fi
		i=$((i + 1))
	done
	return 1
}

# Context for the glob callbacks below - set once by ls)/get) just
# before calling remote_walk/list_paginated, same dynamic-scoping idiom
# as LOCAL_DEST/get_one.
GLOB_REGEX=""
GLOB_DEST_ROOT=""

# Callback for list_paginated (glob "simple case" - suffix is one
# segment, no **): matches a bare name against $GLOB_REGEX, prints
# path-qualified (relative to $GLOB_PREFIX) on match - never a bare
# basename, since matches can come from different directories in the
# complex-case sibling below, and this should look the same either way.
glob_list_simple() {
	local type="$1" size="$2" mtime="$3" name="$4" full
	glob_name_matches "$name" || return 0
	full=$(join_path "$GLOB_PREFIX" "$name")
	if [[ "$SHOW_FULL_PATH" == "1" ]]; then
		print_path_only_line "$type" "$size" "$mtime" "$full"
	else
		print_listing_line "$type" "$size" "$mtime" "$full"
	fi
}

# Callback for remote_walk (glob "complex case"): matches a relpath
# against $GLOB_REGEX, prints path-qualified (relative to $root, which
# remote_walk always passes as the subtree root it was given) on match.
glob_list_complex() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5" full
	glob_name_matches "$relpath" || return 0
	full=$(join_path "$root" "$relpath")
	if [[ "$SHOW_FULL_PATH" == "1" ]]; then
		print_path_only_line "$type" "$size" "$mtime" "$full"
	else
		print_listing_line "$type" "$size" "$mtime" "$full"
	fi
}

# get-side counterparts: skip matched directories (no implicit
# recursion into them beyond what the pattern itself already expresses
# via **) and download every matched file to the complete matched
# remote path, recreated under $GLOB_DEST_ROOT - do_get_file's own
# mkdir -p-equivalent local-directory creation already handles the
# nested-destination case, so per-file resume applies exactly as it
# does for -r, no extra logic needed here.
glob_get_simple() {
	local type="$1" size="$2" mtime="$3" name="$4"
	glob_name_matches "$name" || return 0
	[[ "$type" == "F" ]] || return 0
	GET_MATCHED=$((GET_MATCHED + 1))
	local full_remote
	full_remote=$(join_path "$GLOB_PREFIX" "$name")
	do_get_file "$full_remote" "$GLOB_DEST_ROOT/$full_remote"
}

glob_get_complex() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5"
	glob_name_matches "$relpath" || return 0
	[[ "$type" == "F" ]] || return 0
	GET_MATCHED=$((GET_MATCHED + 1))
	local full_remote
	full_remote=$(join_path "$root" "$relpath")
	do_get_file "$full_remote" "$GLOB_DEST_ROOT/$full_remote"
}

# Callback for list_paginated (plain, non-glob `ls`): prints path-
# qualified relative to $LS_PLAIN_PATH and column-free (see
# print_path_only_line) when -1/SHOW_FULL_PATH is set, bare name in the
# normal columnar format otherwise.
LS_PLAIN_PATH=""
ls_plain_line() {
	local type="$1" size="$2" mtime="$3" name="$4" shown
	if [[ "$SHOW_FULL_PATH" == "1" ]]; then
		# "dir/" (or nothing, or ".") lists what is in the directory: each entry is shown
		# below it. Any other path is listed as the one entry itself - shown as it was given.
		if [[ -n "$LS_PLAIN_PATH" && "$LS_PLAIN_PATH" != "." && "$LS_PLAIN_PATH" != */ ]]; then
			shown=$LS_PLAIN_PATH
		else
			shown=$(join_path "$LS_PLAIN_PATH" "$name")
		fi
		print_path_only_line "$type" "$size" "$mtime" "$shown"
	else
		print_listing_line "$type" "$size" "$mtime" "$name"
	fi
}

# Sends one page request: <verb> "<path>" <PAGE_SIZE> ["<cursor>"], with
# the path - and the cursor, which is the last name of the previous page and
# so free-form text just like a path - quoted (see wire_quote). The shared
# send side of remote_walk (RECURSE) and list_paginated (LIST).
send_paged_request() {
	local verb="$1" path="$2" cursor="$3" qpath
	wire_quote "$path"
	qpath="$WQ"
	if [[ -n "$cursor" ]]; then
		wire_quote "$cursor"
		send '%s %s %s %s\n' "$verb" "$qpath" "$PAGE_SIZE" "$WQ"
	else
		send '%s %s %s\n' "$verb" "$qpath" "$PAGE_SIZE"
	fi
}

# Recursively walks $remote_root (a directory on the responder) via
# RECURSE, paginated (PAGE_SIZE entries per page, looping on "MORE
# <cursor>" until a plain "END" - the server does the actual recursion
# now, this just pages through a flat result stream). Invokes $callback
# once per entry found, as:
#   callback <type> <size> <mtime> <relpath> <remote_root>
# where <relpath> is always relative to $remote_root and always /-
# separated, regardless of the responder's own platform. Must fully
# drain each page (through END/MORE) before invoking any callback - the
# wire protocol is strictly request/response, and a callback that issues
# its own request (GET) must never race a still-in-flight page.
#
# The responder lists every name. One with a component that starts with a dot
# (a dot name, or anything below one - this tool's own staging files are named
# so) is dropped here, before any callback sees it, unless ls -a asked for them
# (LIST_ALL) or the caller passes 1 as the third argument: a glob keeps every name
# and lets the pattern decide (glob_name_matches). The cursor each page ends with
# is the responder's, taken as it is.
remote_walk() {
	local remote_root="$1" callback="$2" keep="${3:-$LIST_ALL}"
	local cursor="" line rest type size mtime relpath
	local -a ptype psize pmtime prel
	local at_end more_cursor i
	while true; do
		send_paged_request RECURSE "$remote_root" "$cursor"
		ptype=() psize=() pmtime=() prel=()
		at_end=0 more_cursor=""
		while true; do
			read_response line
			case "$line" in
				END) at_end=1; break ;;
				MORE\ *) more_cursor="${line#MORE }"; break ;;
				ERR\ *) server_die "${line#ERR }" "server: ${line#ERR } ($remote_root)" ;;
			esac
			type=${line%% *}; rest=${line#* }
			size=${rest%% *}; rest=${rest#* }
			mtime=${rest%% *}; relpath=${rest#* }
			if [[ "$keep" != "1" && "/$relpath" == */.* ]]; then
				continue
			fi
			ptype+=("$type"); psize+=("$size"); pmtime+=("$mtime"); prel+=("$relpath")
		done
		for ((i = 0; i < ${#prel[@]}; i++)); do
			"$callback" "${ptype[$i]}" "${psize[$i]}" "${pmtime[$i]}" "${prel[$i]}" "$remote_root"
		done
		[[ "$at_end" == "1" ]] && break
		cursor="$more_cursor"
	done
}

# Paginated single-level LIST - same pagination shape as remote_walk
# above, but one directory's immediate children only (name is already
# bare, no root/relpath to compute). Used by plain `ls` (no -r, no glob)
# and the glob "simple case" (a pattern whose suffix can only ever match
# one level deep, where a full RECURSE would walk an irrelevant subtree
# for nothing). Invokes $callback once per entry found, as:
#   callback <type> <size> <mtime> <name>
#
# Names that start with a dot are dropped here, as in remote_walk (unless
# LIST_ALL, or a third argument 1: a glob) - but only when what is listed is the
# inside of a directory ("", "." or "dir/"). Given any other path the one entry
# is the one asked for by name (`ls .hid`), and it is shown whatever it is called.
list_paginated() {
	local dir="$1" callback="$2" keep="${3:-$LIST_ALL}"
	local cursor="" line rest type size mtime name hide=0
	local -a ptype psize pmtime pname
	local at_end more_cursor i
	if [[ "$keep" != "1" && ( -z "$dir" || "$dir" == "." || "$dir" == */ ) ]]; then
		hide=1
	fi
	while true; do
		send_paged_request LIST "$dir" "$cursor"
		ptype=() psize=() pmtime=() pname=()
		at_end=0 more_cursor=""
		while true; do
			read_response line
			case "$line" in
				END) at_end=1; break ;;
				MORE\ *) more_cursor="${line#MORE }"; break ;;
				ERR\ *) server_die "${line#ERR }" "server: ${line#ERR } ($dir)" ;;
			esac
			type=${line%% *}; rest=${line#* }
			size=${rest%% *}; rest=${rest#* }
			mtime=${rest%% *}; name=${rest#* }
			if [[ "$hide" == "1" && "$name" == .* ]]; then
				continue
			fi
			ptype+=("$type"); psize+=("$size"); pmtime+=("$mtime"); pname+=("$name")
		done
		for ((i = 0; i < ${#pname[@]}; i++)); do
			"$callback" "${ptype[$i]}" "${psize[$i]}" "${pmtime[$i]}" "${pname[$i]}"
		done
		[[ "$at_end" == "1" ]] && break
		cursor="$more_cursor"
	done
}

# Creates $1 (and any missing parents) on the responder; exits if it can't.
remote_mkdir() {
	local path="$1" resp
	wire_quote "$path"
	send 'MKDIR %s\n' "$WQ"
	read_response resp
	case "$resp" in
		OK) ;;
		ERR\ *) server_die "${resp#ERR }" "server: ${resp#ERR } (mkdir $path)" ;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# Sends STAT for $1 and parses a successful reply into RS_* globals
# (RS_TYPE F|D|P, RS_SIZE, RS_MTIME, RS_ATIME, RS_BTIME, RS_FILES,
# RS_DIRS). Returns 0 on OK, 1 on an ERR reply (reason in RS_ERR) - the
# caller decides whether that's fatal. A timeout/unexpected reply exits,
# like every other request/response helper here. Read-only: STAT never
# creates, removes, or touches anything on the responder.
RS_TYPE="" RS_SIZE="" RS_MTIME="" RS_ATIME="" RS_BTIME="" RS_FILES="" RS_DIRS="" RS_ERR=""
remote_stat() {
	local path="$1" resp rest
	RS_ERR=""
	wire_quote "$path"
	send 'STAT %s\n' "$WQ"
	read_response resp
	case "$resp" in
		OK\ *)
			# OK <type> <size> <mtime> <atime> <birthtime> <file_count> <dir_count>
			rest="${resp#OK }"
			RS_TYPE="${rest%% *}"; rest="${rest#* }"
			RS_SIZE="${rest%% *}"; rest="${rest#* }"
			RS_MTIME="${rest%% *}"; rest="${rest#* }"
			RS_ATIME="${rest%% *}"; rest="${rest#* }"
			RS_BTIME="${rest%% *}"; rest="${rest#* }"
			RS_FILES="${rest%% *}"; rest="${rest#* }"
			RS_DIRS="$rest"
			return 0
			;;
		ERR\ *) RS_ERR="${resp#ERR }"; return 1 ;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# Whole-file HASH of $1 into RH_HASH. Returns 0 on OK, 1 on an ERR reply
# (reason in RS_ERR). Reads the reply with DATA_TIMEOUT, not the short
# control timeout - the responder has to read the whole file first
# (PROTOCOL.md's HASH section). Read-only. With $2, the size STAT just
# reported, it is sent in the explicit "0 <size>" range form, so the digest
# covers exactly that size even if the file grows before the HASH is served
# (what skipping and resuming need); without, in the bare whole-file form -
# the file as it is when the responder gets to it (what the hash command
# prints).
RH_HASH=""
remote_hash() {
	local path="$1" size="${2:-}" resp TIMEOUT="$DATA_TIMEOUT"
	RH_HASH=""
	wire_quote "$path"
	if [[ -n "$size" ]]; then
		send 'HASH %s 0 %s\n' "$WQ" "$size"
	else
		send 'HASH %s\n' "$WQ"
	fi
	read_response resp
	case "$resp" in
		OK\ *) RH_HASH="${resp#OK }"; return 0 ;;
		ERR\ *) RS_ERR="${resp#ERR }"; return 1 ;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# --- hash: a sha256sum list of remote files --------------------------------
# `hash [-r] <path-or-glob>` prints "<sha256>  <remote path>" for each file it
# is given - sha256sum's own format, so the output can be compared with a local
# copy (or fed to `sha256sum -c` there). Read-only: HASH requests, and
# STAT/LIST/RECURSE to find the files. A name that holds a backslash or a newline
# is written the way GNU sha256sum writes it - a leading "\", and "\\" / "\n" for
# the characters - so a line is always one line; lines end in a plain LF.
#
# One file asked for by name: a failure ends the run. Many files (a glob, -r on a
# directory): a file that cannot be hashed is reported as it happens and
# counted, the others are still hashed, and the run ends with the first
# failure's errno.
HASH_MULTI=0 HASH_FILES=0 HASH_FAILED=0 HASH_CODE=0
hash_line() {   # hash_line <hex digest> <remote path>
	local name="$2" pre=""
	if [[ "$name" == *\\* || "$name" == *$'\n'* ]]; then
		pre='\'
		name=${name//\\/\\\\}
		name=${name//$'\n'/\\n}
	fi
	printf '%s%s  %s\n' "$pre" "$1" "$name"
}

# While the responder reads a file to hash it - which takes a while for a big
# one, and says nothing meanwhile - "hashing <path>" shows on stderr: the
# meter's rules (only on a terminal, not under -q, wiped by progress_clear the
# moment the reply is in), the path as ASCII and cut to fit one line.
hash_note() {   # hash_note <remote path>
	(( QUIET )) && return 0
	is_tty_err || return 0
	local t="hashing $1"
	t=${t//[![:print:]]/?}
	(( ${#t} > 60 )) && t="${t:0:57}..."
	printf '\r%s' "$t" >&2
	PROG_LEN=${#t}
}

# One file ($1: its path as the responder knows it). Its line is printed the
# moment its hash is in, so what is done survives an abort.
hash_file() {   # hash_file <remote path>
	local path="$1" hint=""
	HASH_FILES=$((HASH_FILES + 1))
	hash_note "$path"
	if remote_hash "$path"; then
		progress_clear
		hash_line "$RH_HASH" "$path"
		return 0
	fi
	progress_clear
	if (( ! HASH_MULTI )); then
		[[ "${RS_ERR%% - *}" == "is a directory" ]] && hint=" - use -r to hash the files in it"
		server_die "$RS_ERR" "server: $RS_ERR ($path)$hint"
	fi
	server_errno "$RS_ERR"
	echo >&2 "server: $RS_ERR ($path)"
	HASH_FAILED=$((HASH_FAILED + 1))
	(( HASH_CODE )) || HASH_CODE=$SE_CODE
}

# Callbacks for list_paginated / remote_walk: every file the glob (or -r) reaches.
# (Directories are skipped: nothing to hash - a glob that should go deeper says
# so with **, as for get.)
glob_hash_simple() {
	local type="$1" size="$2" mtime="$3" name="$4"
	glob_name_matches "$name" || return 0
	[[ "$type" == "F" ]] || return 0
	hash_file "$(join_path "$GLOB_PREFIX" "$name")"
}
glob_hash_complex() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5"
	glob_name_matches "$relpath" || return 0
	[[ "$type" == "F" ]] || return 0
	hash_file "$(join_path "$root" "$relpath")"
}
hash_walk_file() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5"
	[[ "$type" == "F" ]] || return 0
	hash_file "$(join_path "$root" "$relpath")"
}

# What to do about an already-existing, *complete* destination T that a source S
# is about to be written to (PROTOCOL.md's "Existing target"). The result is
# ET_ACTION:
#   skip      T is identical to S - nothing to do
#   append    S is larger, not older (mtime, whole seconds), and T is exactly the
#             first |T| bytes of S (an empty T trivially is): only the tail is sent
#   refuse    anything else - the clobber guard; ET_REASON says which condition
#             failed (same size but different, S smaller, S older, first bytes differ)
#   restart   -f over what would be refused (or over an identical single file):
#             transfer from byte 0 into the staging file; T is replaced when done
# -f is permission, not a comparison: in a run of several files (force=2) an
# identical file is still skipped and an appendable one still appended - only a
# refusal turns into a restart, so an interrupted run carries on where it
# stopped; for one named file (force=1) an identical target is started over too.
# Timestamps are only ever compared here, between complete files - a partial
# is validated by content (prefix hash), never by mtime.
#
# Two steps, so that the hash - which costs a read of both files - is only
# computed when it can change the answer. et_begin takes sizes and mtimes; when
# the answer needs the first ET_LEN bytes of both sides compared it leaves
# ET_NEED=hash, the caller compares and calls et_finish with 1 (equal) or 0.
# $1 S size, $2 S mtime, $3 T size, $4 T mtime, $5 force: 0 none, 1 one named
# file, 2 a run of several.
ET_ACTION="" ET_NEED="" ET_LEN=0 ET_REASON="" ET_ON_EQUAL="" ET_FORCE=0
ET_TSIG="" ET_SMTIME=0
et_settle() {
	if [[ "$ET_ACTION" == "refuse" && "$ET_FORCE" != "0" ]]; then
		ET_ACTION="restart"
	fi
}
et_begin() {
	local ssz="$1" sm="$2" dsz="$3" dm="$4"
	ET_FORCE="${5:-0}" ET_ACTION="" ET_NEED="" ET_LEN=0 ET_REASON="" ET_ON_EQUAL=""
	if (( dsz == ssz )); then
		if [[ "$ET_FORCE" == "1" ]]; then
			ET_ACTION="restart"
		elif (( dsz == 0 )); then
			ET_ACTION="skip"
		else
			ET_NEED="hash" ET_LEN=$dsz ET_ON_EQUAL="skip" ET_REASON="same size, content differs"
		fi
	elif (( dsz > ssz )); then
		ET_ACTION="refuse" ET_REASON="source is smaller ($(human_size "$ssz") < $(human_size "$dsz"))"
	elif (( sm < dm )); then
		ET_ACTION="refuse" ET_REASON="source is older ($(human_date_s "$sm") < $(human_date_s "$dm"))"
	elif (( dsz == 0 )); then
		ET_ACTION="append"
	else
		ET_NEED="hash" ET_LEN=$dsz ET_ON_EQUAL="append" ET_REASON="the first $dsz bytes differ"
	fi
	et_settle
}
et_finish() {   # et_finish <1 if the first ET_LEN bytes of both sides are equal, else 0>
	if [[ "$1" == "1" ]]; then ET_ACTION="$ET_ON_EQUAL"; else ET_ACTION="refuse"; fi
	ET_NEED=""
	et_settle
}

# The refusal message: one line, the reason first, what to do last.
et_refusal() {   # et_refusal <destination>
	printf 'error: %s exists and differs; %s - use -f to overwrite' "$1" "$ET_REASON"
}

# ----------------------------------------------------------------------------
# The data phase, in chunks. A GET/PUT payload used to be ONE `timeout 300
# head -c <everything>`: DATA_TIMEOUT was a cap on the whole transfer, so a
# healthy-but-slow one (anything under file-size/300 s) was killed and had to
# be run again. Now the payload moves chunk by chunk, each under its own
# timeout - DATA_TIMEOUT is how long a chunk may take, i.e. how long the transfer
# may stand still - and the pace of the chunk just finished sizes the next one
# (next_chunk). The meter advances between chunks.
# ----------------------------------------------------------------------------

# Microseconds since the epoch, in NOW_US (bash 5's EPOCHREALTIME; GNU date
# before that).
NOW_US=0
if [[ -n "${EPOCHREALTIME:-}" ]]; then
	now_us() { local t=$EPOCHREALTIME; NOW_US=$((10#${t/[.,]/})); }
else
	now_us() { local t; t=$(date +%s%N) && NOW_US=$((t / 1000)); }
fi

# The size of the next chunk, in NEXT_C: what CHUNK_SECS seconds of data is at
# the pace the last chunk ran at, but at most four times that chunk (a start-up
# hiccup must not make the next one huge) and CHUNK_MAX, at least CHUNK_MIN, and
# no more than is left. $1 bytes the last chunk moved, $2 microseconds it took,
# $3 bytes left.
NEXT_C=0
next_chunk() {
	local moved=$1 us=$2 left=$3 c cap
	(( us < 1 )) && us=1
	c=$(( moved * 1000000 * CHUNK_SECS / us ))
	cap=$(( moved * 4 ))
	(( cap > CHUNK_MAX )) && cap=$CHUNK_MAX
	(( c > cap )) && c=$cap
	(( c < CHUNK_MIN )) && c=$CHUNK_MIN
	(( c > left )) && c=$left
	NEXT_C=$c
}

# `timeout --foreground` (GNU coreutils) keeps timeout in this shell's process
# group, so a Ctrl-C at the terminal reaches head as well; a timeout without that
# option (BusyBox's) is used as it is - a transfer then works, only Ctrl-C has to
# wait for the chunk that is running. Looked at once, before the first data phase.
TIMEOUT_CMD=()
timeout_prepare() {
	(( ${#TIMEOUT_CMD[@]} )) && return 0
	if timeout --foreground 1 true 2>/dev/null; then
		TIMEOUT_CMD=(timeout --foreground)
	else
		TIMEOUT_CMD=(timeout)
	fi
}

# The meter itself. progress_begin <bytes already there> <total> arms it - when
# it is allowed to draw at all (stderr a terminal, not -q) - and
# progress_update <bytes there now> draws, once the transfer has run for a second
# (a file that is done sooner never flashes a meter) and at most four times a
# second; both counts include a resume's offset, the rate is this attempt's:
#   " 41%  4.1MB of 10.0MB  1.2MB/s  eta 0:05"
# progress_end clears the line again, whichever way the data phase ended.
progress_begin() {
	PROG_ON=0 PROG_LEN=0
	(( QUIET )) && return 0
	(( $2 > 0 )) || return 0
	is_tty_err || return 0
	PROG_ON=1 PROG_BASE=$1 PROG_TOTAL=$2
	PROG_TOTAL_H=$(human_size "$2")
	now_us; PROG_T0=$NOW_US PROG_LAST=$NOW_US
}
progress_update() {
	(( PROG_ON )) || return 0
	local have=$1 us t secs rate pad=0
	now_us
	us=$((NOW_US - PROG_T0))
	(( us >= 1000000 && NOW_US - PROG_LAST >= 250000 )) || return 0
	PROG_LAST=$NOW_US
	printf -v t ' %3d%%  %s of %s' "$((have * 100 / PROG_TOTAL))" "$(human_size "$have")" "$PROG_TOTAL_H"
	if (( have > PROG_BASE )); then
		rate=$(( (have - PROG_BASE) * 1000000 / us ))
		t+="  $(human_size "$rate")/s"
		if (( rate > 0 )); then
			secs=$(( (PROG_TOTAL - have) / rate ))
			if (( secs >= 3600 )); then
				printf -v rate '%d:%02d:%02d' "$((secs / 3600))" "$((secs % 3600 / 60))" "$((secs % 60))"
			else
				printf -v rate '%d:%02d' "$((secs / 60))" "$((secs % 60))"
			fi
			t+="  eta $rate"
		fi
	fi
	(( PROG_LEN > ${#t} )) && pad=$((PROG_LEN - ${#t}))
	printf '\r%s%*s' "$t" "$pad" '' >&2
	PROG_LEN=${#t}
}
progress_end() {
	progress_clear
	PROG_ON=0
}

# Takes exactly $1 bytes from the connection (fd 3) and appends them to the file
# $2, which holds $3 bytes already (a resume's offset; 0 for a fresh one); with a
# fourth argument the bytes are read and thrown away instead (the file is
# /dev/null and not looked at). One `timeout head -c` per chunk. Returns 0 when
# all of it arrived - or the stream ended first, which head reports as success:
# the caller's own size check is what notices a short file - and otherwise the
# failing status of the chunk with what it printed in RD_ERR: 124 the timeout
# firing (a stall), anything else head failing to write the local file. A chunk
# that timed out ENDS the transfer: the killed head can lose what it had read
# but not yet written, so carrying on from there could not be trusted - the file
# is still an exact prefix of what was sent, and a run again resumes it (the
# resume handshake checks the overlap by hash). A Ctrl-C (INT_SEEN, or head's own
# status 130) ends it with 130 too; --foreground (timeout_prepare) keeps timeout in
# our own process group, so the Ctrl-C reaches head as well.
RD_ERR=""
recv_data() {
	local left=$1 file=$2 cur=$3 discard=${4:-} c rc t0 t1 got after
	timeout_prepare
	progress_begin "$cur" "$((cur + left))"
	IN_DATA=1
	c=$CHUNK_FIRST
	while (( left > 0 )); do
		if (( INT_SEEN )); then
			# a Ctrl-C that came between two chunks, or while the last one ended
			IN_DATA=0; progress_end
			return 130
		fi
		(( c > left )) && c=$left
		now_us; t0=$NOW_US
		RD_ERR=$( { "${TIMEOUT_CMD[@]}" "$DATA_TIMEOUT" head -c "$c" <&3 >> "$file"; } 2>&1 )
		rc=$?
		(( INT_SEEN )) && rc=130
		if (( rc != 0 )); then
			IN_DATA=0; progress_end
			return "$rc"
		fi
		now_us; t1=$NOW_US
		if [[ -n "$discard" ]] || (( c == left )); then
			# Nothing to find out: either the bytes are thrown away, or this was
			# the last chunk and the caller's own size check tells a short file.
			got=$c
		else
			after=$(stat --format='%s' -- "$file" 2>/dev/null) || after=$cur
			got=$((after - cur))
		fi
		(( got > 0 )) || break
		cur=$((cur + got))
		left=$((left - got))
		progress_update "$cur"
		(( got < c )) && break
		next_chunk "$got" "$((t1 - t0))" "$left"
		c=$NEXT_C
	done
	IN_DATA=0
	progress_end
	return 0
}

# Sends exactly $3 bytes of the file $1, from byte $2 on, to the connection (fd
# 4): one `tail | timeout head -c` per chunk. Returns 0 when it all went;
# otherwise the failing chunk's status (the pipeline's: head's), SD_ERR with
# what it printed, and SD_SENT = the bytes of the chunks that had completed -
# which is only what this side's writes finished, not what the responder
# received (a write that failed may have been partly delivered, and finished
# ones may not all have arrived yet). A status 0 with something printed is a
# failure too (tail could not read the file) unless all it says is "Broken
# pipe": tail being cut off by head just dies of SIGPIPE, silently - or, if
# SIGPIPE was ignored where we were started, with that message - and that is no
# failure. head dying of SIGPIPE itself, because gs-netcat is gone, is 141. The
# timeout wraps the side that writes to gs-netcat: the one that stalls. Each
# chunk is exactly its size (the file may be growing - a log, say - and bytes
# past the announced count would be read by the responder as its next requests).
SD_SENT=0 SD_ERR=""
send_data() {
	local file=$1 off=$2 left=$3 c rc t0 t1
	SD_SENT=0 SD_ERR=""
	timeout_prepare
	progress_begin "$off" "$((off + left))"
	IN_DATA=1
	c=$CHUNK_FIRST
	while (( left > 0 )); do
		if (( INT_SEEN )); then
			IN_DATA=0; progress_end
			return 130
		fi
		(( c > left )) && c=$left
		now_us; t0=$NOW_US
		SD_ERR=$( { tail -c "+$((off + SD_SENT + 1))" -- "$file" | "${TIMEOUT_CMD[@]}" "$DATA_TIMEOUT" head -c "$c" >&4; } 2>&1 )
		rc=$?
		if (( rc == 0 )) && [[ -n "$SD_ERR" && "$SD_ERR" != *"Broken pipe"* ]]; then
			rc=1
		fi
		(( INT_SEEN )) && rc=130
		# `head -c` of a file that was truncated under it says nothing and succeeds with
		# what was left: the chunk is only sent if the file still reaches its end.
		if (( rc == 0 )) && (( $(stat -L --format='%s' -- "$file" 2>/dev/null || echo 0) < off + SD_SENT + c )); then
			SD_ERR="$file became shorter while it was being sent"
			rc=1
		fi
		if (( rc != 0 )); then
			IN_DATA=0; progress_end
			return "$rc"
		fi
		now_us; t1=$NOW_US
		SD_SENT=$((SD_SENT + c))
		left=$((left - c))
		progress_update "$((off + SD_SENT))"
		next_chunk "$c" "$((t1 - t0))" "$left"
		c=$NEXT_C
	done
	IN_DATA=0
	progress_end
	return 0
}

# One stderr line saying how far a GET got when its data phase died
# (timeout, lost connection) - measured from the partial itself, so it's
# exact. $4 is the offset this attempt started from, $5 the full size.
report_get_interrupted() {
	local remote="$1" local_path="$2" partial="$3" start="$4" total="$5" now=0
	if [[ -f "$partial" ]]; then
		now=$(stat --format='%s' -- "$partial" 2>/dev/null) || now=0
	fi
	echo >&2 "get interrupted: $remote -> $local_path ($partial): $(human_size "$now") of $(human_size "$total") received ($(human_size "$((now - start))") this attempt); partial kept for a later resume"
}

# A GET's data phase failed: $1 is the exit status of `timeout <n> head ...`,
# $2 the text head printed, the rest are report_get_interrupted's arguments.
# 124 is the timeout firing (the connection stalled: net_code says EAGAIN - the
# responder had already answered, or there would be no data phase); 130 is
# head ended by SIGINT, a Ctrl-C (said by the summary alone, and the status is
# 130, as for any program ended that way); anything else is head failing to
# write the local staging file, and the OS's own words decide the status
# (ENOSPC for a full disk, EACCES, EROFS, EIO, ...) - a local problem that
# retrying the network won't cure. Either way the partial is kept and the
# summary says how far it got.
get_data_failed() {
	local rc="$1" errtext="$2" code
	shift 2
	if (( rc == 124 )); then
		ABANDONED=1
		net_code stalled "timed out (no data moved for ${DATA_TIMEOUT}s) while receiving data"
		echo >&2 "$NET_MSG"
		code=$NET_CODE
	elif (( rc == 130 )); then
		ABANDONED=1
		code=130
	else
		local_errno "$errtext"
		code=$LE_CODE
		if [[ -n "$errtext" ]]; then
			echo >&2 "could not write $3: ${errtext##*: }"
		else
			echo >&2 "receiving data failed (status $rc)"
		fi
	fi
	report_get_interrupted "$@"
	exit "$code"
}

# The payload of a file that cannot be stored here was being read and thrown away,
# so that the next request starts in sync, and that failed: a stall or a Ctrl-C.
# The stream is out of step now, so nothing more can be asked of this connection.
discard_failed() {
	local rc="$1"
	ABANDONED=1
	if (( rc == 130 )); then
		exit 130
	elif (( rc == 124 )); then
		net_code stalled "timed out (no data moved for ${DATA_TIMEOUT}s) while receiving data"
		echo >&2 "$NET_MSG"
		exit "$NET_CODE"
	fi
	die "$EIO" "receiving data failed (status $rc)"
}

# Copies the first $2 bytes of the complete target $1 into a new staging file $3
# (the start of an append: the staging file becomes T's bytes plus the tail, and
# replaces T only when it is complete). Nothing is copied unless the whole new
# file fits on the disk - an append that could not finish is refused up front,
# not discovered by a full disk halfway. A failed copy removes the scratch copy
# it made, so no half-made file is left to be taken for a partial. Returns 0, or
# exits.
stage_copy_of_target() {   # stage_copy_of_target <target> <bytes to copy> <staging file> <size of the finished file> <label>
	local target="$1" n="$2" staged="$3" total="$4" label="$5" dir errtext got
	parent_of "$staged"; dir=$PARENT
	if ! space_for "$dir" "$total"; then
		die "$ENOSPC" "error: not enough free space on $dir to stage $label ($(human_size "$total") needed, $(human_size "$((FREE_KB * 1024))") free) - nothing was copied"
	fi
	if ! create_exclusive "$staged"; then
		local_errno "$CE_ERR"
		die "$LE_CODE" "cannot create staging file $staged: ${CE_ERR##*: }"
	fi
	errtext=$( { head -c "$n" -- "$target" >> "$staged"; } 2>&1 ) || {
		rm -f -- "$staged"
		local_die "cannot copy $target to $staged" "$errtext"
	}
	got=$(stat --format='%s' -- "$staged" 2>/dev/null) || got=-1
	if [[ "$got" != "$n" ]]; then
		rm -f -- "$staged"
		die "$EAGAIN" "error: $target changed while it was being copied - run the same command again"
	fi
}

# May the finished staging file $2 replace the target $1 now? Called after a get's
# data phase, when the answer given at the start may be stale: the target can
# have been created or changed meanwhile. 0 = yes; 1 = hold the install back,
# HB_REASON says why. -f is permission; a target that is gone or is
# exactly the file the decision was made about (ET_TSIG: size and mtime) is
# fine; one that appeared where nothing was is never replaced unasked; one that
# changed is judged again, with the finished staging file as the source.
HB_REASON=""
get_may_install() {
	local target="$1" staged="$2" now ssz
	HB_REASON=""
	[[ -e "$target" || -L "$target" ]] || return 0
	(( FORCE )) && return 0
	now=$(stat --format='%s:%Y' -- "$target" 2>/dev/null) || return 0
	[[ -n "$ET_TSIG" && "$now" == "$ET_TSIG" ]] && return 0
	if [[ -z "$ET_TSIG" ]]; then
		HB_REASON="it appeared while the copy was being fetched"
		return 1
	fi
	ssz=$(stat --format='%s' -- "$staged" 2>/dev/null) || ssz=0
	et_begin "$ssz" "$ET_SMTIME" "${now%%:*}" "${now##*:}" 0
	if [[ "$ET_NEED" == "hash" ]]; then
		if [[ "$(prefix_hash "$staged" "$ET_LEN")" == "$(prefix_hash "$target" "$ET_LEN")" ]]; then et_finish 1; else et_finish 0; fi
	fi
	case "$ET_ACTION" in
		skip | append) return 0 ;;
	esac
	HB_REASON="it changed while the copy was being fetched ($ET_REASON)"
	return 1
}

# Shared single-file GET - used directly by the `get` command and, via
# recursive_get's get_one callback, by `get -r` too. $3 (internal) set
# means "the pre-check already ran" - the discard-and-retry recursion
# below must not announce/decide it all over again, and carries on with the
# decision it made (ET_ACTION and friends are globals for that reason). $4
# (internal) set means the decision was already taken a second time.
do_get_file() {
	local remote="$1" local_path="$2" prechecked="${3:-}" reclassified="${4:-}"
	local localdir partial offset claimed_hash resp n lsize lmtime got_now new_size="" need
	local errtext overwrite=0 appended=0 hold=0 force=0 have_target=0 oversized=0 TIMEOUT=$TIMEOUT

	# The final step is a mv, and mv into an existing directory moves the
	# file *inside* it - the transfer would report "got" with the data in the
	# wrong place. Naming a directory as the destination is a mistake to
	# report, not to guess at.
	if [[ -d "$local_path" ]]; then
		die "$EISDIR" "$local_path is a directory (name the file: get $remote $local_path/<name>)"
	fi
	parent_of "$local_path"; localdir=$PARENT
	if [[ "$localdir" != "." ]]; then
		if ! errtext=$(mkdir -p -- "$localdir" 2>&1); then
			local_errno "$errtext"
			if name_error_skippable "$LE_CODE"; then
				skip_name "$localdir" "$remote" "$LE_CODE" "${errtext##*: }"
				return
			fi
			die "$LE_CODE" "cannot create directory $localdir: ${errtext##*: }"
		fi
	fi
	partial=$(partial_path "$local_path")

	offset=""
	if is_safe_partial "$partial"; then
		offset=$(stat --format='%s' -- "$partial" 2>/dev/null) || offset=""
		if [[ "$offset" == "0" ]]; then
			# An attempt that was cut off before its first byte reached the disk (a
			# killed `head` loses what it still holds): nothing to resume, and the
			# new attempt creates the staging file itself - exclusively, so an empty
			# one left behind would refuse it, whatever -f says.
			rm -f -- "$partial"
			offset=""
		fi
	fi

	# -f is permission to replace what the rules would refuse: in a run of several
	# files it never throws away a file that is already complete (an identical one
	# is skipped, an appendable one appended - an interrupted run carries on where
	# it stopped); for one named file it starts over even an identical target.
	# Either way the new copy is staged first and replaces the target only when it
	# is complete, so the old file stays intact until then, and a partial already
	# in progress is still resumed (resume never looks at the target).
	[[ -f "$local_path" ]] && have_target=1
	if (( FORCE )); then
		if (( MULTI_RUN )); then force=2; else force=1; fi
	fi
	# A link to nothing in the way: there is nothing to compare the source with, and it is
	# not replaced unasked (with -f the finished file takes the link's place).
	if [[ -L "$local_path" && ! -e "$local_path" ]] && (( ! FORCE )); then
		refuse_file "error: $local_path exists and differs; it is a symbolic link whose target does not exist - use -f to overwrite"
		return
	fi

	if [[ -z "$prechecked" ]]; then
		ET_ACTION="" ET_TSIG="" ET_REASON=""
		# One read-only STAT, and only when something local already exists (a
		# fresh get into an empty spot costs no extra round trip). Any ERR or
		# non-file answer just falls through to the real GET below, which reports
		# the proper error itself.
		if [[ -n "$offset" ]] || (( have_target )); then
			if remote_stat "$remote" && [[ "$RS_TYPE" == "F" ]]; then
				new_size=$RS_SIZE
				# A staging file longer than the source cannot be resumed - but it is looked at
				# after the target: an identical target is complete whatever stands next to it
				# (put says the same), and in a run of several files it is the refusal of this
				# one file, not the end of the run.
				[[ -n "$offset" ]] && (( offset > RS_SIZE )) && oversized=1
				if (( have_target )); then
					lsize=$(stat -L --format='%s' -- "$local_path" 2>/dev/null) || local_die "cannot read $local_path" "$(stat -L --format='%s' -- "$local_path" 2>&1)"
					lmtime=$(stat -L --format='%Y' -- "$local_path" 2>/dev/null) || lmtime=0
					ET_TSIG="$lsize:$lmtime" ET_SMTIME=$RS_MTIME
					et_begin "$RS_SIZE" "$RS_MTIME" "$lsize" "$lmtime" "$force"
					if [[ "$ET_NEED" == "hash" ]]; then
						# the first ET_LEN bytes of both files; a HASH that fails is the
						# responder's error to report, not a verdict on the file
						remote_hash "$remote" "$ET_LEN" || server_die "$RS_ERR" "server: $RS_ERR"
						if [[ "$(prefix_hash "$local_path" "$ET_LEN")" == "$RH_HASH" ]]; then et_finish 1; else et_finish 0; fi
					fi
					case "$ET_ACTION" in
						skip)
							note "already complete: $remote -> $local_path ($(human_size "$lsize"), sha256 matches); not copied"
							return
							;;
						refuse)
							# A partial next to a target that is not related to the source: if
							# it is a valid prefix of the source (the target was changed behind
							# it, or a forced transfer was cut short) the transfer is finished
							# into the staging file and only the install is held back, for a
							# later -f; otherwise there is nothing to finish: refuse.
							if [[ -n "$offset" ]] && (( ! oversized )); then
								remote_hash "$remote" "$offset" || server_die "$RS_ERR" "server: $RS_ERR"
								[[ "$(prefix_hash "$partial" "$offset")" == "$RH_HASH" ]] && hold=1
							fi
							if (( ! hold )); then
								refuse_file "$(et_refusal "$local_path")"
								return
							fi
							echo >&2 "warning: $local_path exists and differs from $remote ($ET_REASON), but $partial already holds $(human_size "$offset") of $(human_size "$RS_SIZE") of it: the copy will be finished but not installed - use -f to install it"
							;;
					esac
				fi
				if (( oversized )); then
					if (( FORCE )); then
						note "discarding $partial ($(human_size "$offset"), larger than the remote's $(human_size "$RS_SIZE")) (-f); restarting from 0"
						rm -f -- "$partial"
						offset=""
					else
						refuse_file "error: $local_path ($partial) is $(human_size "$offset") but remote $remote is only $(human_size "$RS_SIZE") - refusing to resume (use -f to discard the partial and start over)"
						return
					fi
				fi
			fi
		fi
	else
		new_size=$RS_SIZE   # the retry below: the size from the first look at the source
		if [[ "$ET_ACTION" == "refuse" ]]; then
			# the retry below, after a partial turned out not to match: nothing valid is
			# left to finish, and the target still may not be replaced
			refuse_file "$(et_refusal "$local_path")"
			return
		fi
	fi
	[[ "$ET_ACTION" == "restart" ]] && overwrite=1

	# An append starts from a staged copy of the target: its bytes are the first
	# part of the source, so only the rest needs fetching. (A partial already
	# there wins: it resumes as always; an empty target has nothing to copy - the
	# whole file is fetched, and replaces it when complete.)
	if [[ "$ET_ACTION" == "append" && -z "$offset" ]] && (( have_target && ET_LEN > 0 )); then
		stage_copy_of_target "$local_path" "$ET_LEN" "$partial" "$RS_SIZE" "$local_path"
		offset=$ET_LEN
		appended=1
	fi

	# A file that is replaced is built beside the old one, so the new copy has to
	# fit while the old one still stands: asked before a byte is fetched (an append
	# has asked already, when it made its copy). What a staging file already holds
	# counts. A figure that cannot be had is not a reason to stop.
	if (( have_target && ! appended )) && [[ -n "$new_size" ]]; then
		need=$(( new_size - ${offset:-0} ))
		if (( need > 0 )) && ! space_for "$localdir" "$need"; then
			die "$ENOSPC" "error: not enough free space on $localdir to stage $local_path ($(human_size "$need") needed, $(human_size "$((FREE_KB * 1024))") free) - nothing was fetched"
		fi
	fi

	wire_quote "$remote"
	if [[ -n "$offset" ]]; then
		claimed_hash=$(prefix_hash "$partial" "$offset")
		send 'GET %s %s %s\n' "$WQ" "$offset" "$claimed_hash"
		# the responder reads (and hashes) the claimed prefix before it answers
		TIMEOUT=$DATA_TIMEOUT
	else
		send 'GET %s\n' "$WQ"
	fi

	read_response resp
	case "$resp" in
		OK\ *)
			n="${resp#OK }"
			if [[ -n "$offset" ]]; then
				(( overwrite )) && note "overwriting $local_path (-f)"
				if (( appended )); then
					note "appending $local_path ($partial) at $(human_size "$offset") of $(human_size "$((offset + n))")"
				else
					note "resuming $local_path ($partial) at $(human_size "$offset") of $(human_size "$((offset + n))")"
				fi
				recv_data "$n" "$partial" "$offset" ||
					get_data_failed "$?" "$RD_ERR" "$remote" "$local_path" "$partial" "$offset" "$((offset + n))"
			else
				if ! create_exclusive "$partial"; then
					local_errno "$CE_ERR"
					if name_error_skippable "$LE_CODE"; then
						# the data is already on its way: read and discard it so
						# the next request starts in sync
						recv_data "$n" /dev/null 0 discard || discard_failed "$?"
						skip_name "$remote" "$remote" "$LE_CODE" "${CE_ERR##*: }"
						return
					fi
					die "$LE_CODE" "cannot create staging file $partial: ${CE_ERR##*: }"
				fi
				(( overwrite )) && note "overwriting $local_path (-f)"
				note "starting $local_path ($partial) at $(human_size 0) of $(human_size "$n")"
				recv_data "$n" "$partial" 0 ||
					get_data_failed "$?" "$RD_ERR" "$remote" "$local_path" "$partial" 0 "$n"
			fi
			# head -c exits 0 on an early EOF, so a connection that simply
			# drops mid-transfer is indistinguishable from success by exit
			# status alone - without this check the short partial would be
			# renamed over the target and reported as "got". Only a staging
			# file holding exactly the announced total is ever completed.
			got_now=$(stat --format='%s' -- "$partial" 2>/dev/null) || got_now=0
			if [[ "$got_now" != "$((${offset:-0} + n))" ]]; then
				net_code lost "lost connection while receiving data (got fewer bytes than the $(human_size "$n") announced)"
				echo >&2 "$NET_MSG"
				report_get_interrupted "$remote" "$local_path" "$partial" "${offset:-0}" "$((${offset:-0} + n))"
				exit "$NET_CODE"
			fi
			# The copy is complete. It replaces the target only if the rules allow it:
			# held back for a target that is not related to the source (the warning
			# at the start said so), or one that changed or appeared meanwhile. The
			# finished copy stays; a later -f installs it.
			if (( hold )); then
				refuse_file "$local_path not replaced: it differs from $remote ($ET_REASON); the finished copy is kept as $partial - run the same command with -f to install it"
				return
			fi
			if ! get_may_install "$local_path" "$partial"; then
				refuse_file "$local_path not replaced: $HB_REASON; the finished copy is kept as $partial - run the same command with -f to install it"
				return
			fi
			# a file that replaces another takes its permission bits - here, not
			# earlier: a read-only copy could no longer be appended to
			if [[ -f "$local_path" && ! -L "$local_path" ]]; then
				chmod --reference="$local_path" -- "$partial" 2>/dev/null || true
			fi
			errtext=$(mv -f -- "$partial" "$local_path" 2>&1) ||
				local_die "cannot move $partial to $local_path" "$errtext"
			result_line "$remote" "$local_path"
			;;
		ERR\ *)
			if [[ -n "$offset" ]]; then
				# Only an answer about the partial itself (it is not a prefix of the
				# source, or longer than it) condemns it. A source that is busy, gone
				# for the moment or unreadable says nothing against what was already
				# received: that stays for the next run (our own scratch copy of an
				# existing file does not: it is made again each time).
				case "${resp#ERR }" in
					"resume mismatch" | "invalid offset") ;;
					*)
						if (( appended )); then
							rm -f -- "$partial"
							server_die "${resp#ERR }" "server: ${resp#ERR }"
						fi
						server_die "${resp#ERR }" "server: ${resp#ERR } (the partial $partial is kept for a later resume)"
						;;
				esac
				rm -f -- "$partial"
				if (( appended )); then
					# Our own staged copy of the target was refused: the source no
					# longer begins with the target's bytes (it changed since the
					# decision). Decide again - once; a second time is the
					# responder's error to report.
					[[ -z "$reclassified" ]] || server_die "${resp#ERR }" "server: ${resp#ERR }"
					note "$local_path no longer matches the start of $remote (${resp#ERR }); deciding again"
					do_get_file "$remote" "$local_path" "" 1
					return
				fi
				# Our own staging file no longer matches the source (it
				# changed underneath the partial): only the partial is
				# discarded - never the user's target - so no -f needed.
				if [[ "${resp#ERR }" == "resume mismatch" ]]; then
					note "partial ($partial) no longer matches $remote; restarting from 0"
				else
					note "resume rejected (${resp#ERR }); discarding partial ($partial) and retrying fresh"
				fi
				do_get_file "$remote" "$local_path" 1 "$reclassified"
				return
			fi
			server_die "${resp#ERR }" "server: ${resp#ERR }"
			;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# Sends PUT <remote> <size> and reads the responder's offer: PH_KIND is FRESH,
# RESUME (PH_OFFSET and PH_HASH: the bytes it holds, and their SHA-256) or ERR
# (PH_ERR). An offer is a question the responder now waits on: the caller answers
# it (RESTART or RESUME) or ends the session. The reply can take a while - the
# responder may hash or copy a file before it makes its offer - so it is waited
# for as long as a data transfer is.
PH_KIND="" PH_OFFSET="" PH_HASH="" PH_ERR=""
put_handshake() {   # put_handshake <remote> <size>
	local resp TIMEOUT="$DATA_TIMEOUT"
	PH_KIND="" PH_OFFSET="" PH_HASH="" PH_ERR=""
	wire_quote "$1"
	send 'PUT %s %s\n' "$WQ" "$2"
	read_response resp
	case "$resp" in
		FRESH) PH_KIND=FRESH ;;
		RESUME\ *)
			PH_OFFSET=${resp#RESUME }
			PH_HASH=${PH_OFFSET#* }
			PH_OFFSET=${PH_OFFSET%% *}
			[[ "$PH_OFFSET" =~ ^[0-9]+$ && "$PH_HASH" =~ ^[0-9a-f]{64}$ ]] || die "$EPROTO" "unexpected response: $resp"
			PH_KIND=RESUME
			;;
		ERR\ *) PH_KIND=ERR PH_ERR=${resp#ERR } ;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# An offer that cannot be answered safely: the run ends - the responder sees the
# connection close and keeps what it holds - and the user is told to run it again.
put_end_session() {   # put_end_session <what is wrong>
	die "$EAGAIN" "error: $1 - run the same command again"
}

# May the finished copy on the responder replace the existing remote file now?
# Called after a put's data phase ("OK staged"), when the answer given at the
# start may be stale: the file can have been created or changed meanwhile. 0 =
# yes; 1 = hold the install back, HB_REASON says why. -f is permission; a file
# that is gone, or is exactly the file the decision was made about (ET_TSIG: size
# and mtime), is fine; anything else is judged again like at the start - with
# whatever is there now. (A change in the one round trip between this check and
# the install cannot be seen; the responder takes no locks.)
put_may_commit() {   # put_may_commit <local path> <remote> <size> <local mtime>
	local lp="$1" remote="$2" size="$3" lmtime="$4" base="$ET_TSIG"
	HB_REASON=""
	(( FORCE )) && return 0
	if ! remote_stat "$remote"; then
		[[ "$RS_ERR" == "not found"* ]] && return 0
		HB_REASON="it could not be examined ($RS_ERR)"
		return 1
	fi
	case "$RS_TYPE" in
		F) ;;
		D) HB_REASON="it is a directory now"; return 1 ;;
		*) return 0 ;;   # only the finished copy is left: nothing to replace
	esac
	[[ -n "$base" && "$base" == "$RS_SIZE:$RS_MTIME" ]] && return 0
	if [[ -z "$base" ]]; then
		# it appeared where there was nothing: whatever it is, it is not replaced unasked
		# (get says the same; there is no baseline to say what it was judged against)
		HB_REASON="it appeared while the copy was being sent"
		return 1
	fi
	et_begin "$size" "$lmtime" "$RS_SIZE" "$RS_MTIME" 0
	if [[ "$ET_NEED" == "hash" ]]; then
		remote_hash "$remote" "$ET_LEN" || server_die "$RS_ERR" "server: $RS_ERR"
		if [[ "$(prefix_hash "$lp" "$ET_LEN")" == "$RH_HASH" ]]; then et_finish 1; else et_finish 0; fi
	fi
	case "$ET_ACTION" in
		skip | append) return 0 ;;
	esac
	HB_REASON="it changed while the copy was being sent ($ET_REASON)"
	return 1
}

# Asks the responder to install the finished copy over the existing remote file:
# the ordinary resume handshake at the full size, no bytes following. Its offer
# is checked first - the copy it holds has to be exactly the file that was sent:
# its hash must be the hash of the whole source. Returns when the install is OK;
# anything else ends the run.
put_commit() {   # put_commit <local path> <remote> <size>
	local lp="$1" remote="$2" size="$3" resp TIMEOUT="$DATA_TIMEOUT" rpartial
	rpartial=$(partial_path "$remote")
	put_handshake "$remote" "$size"
	# an offer of anything but the whole file means there is no finished copy (it is
	# gone, or it is something shorter now)
	case "$PH_KIND" in
		ERR) server_die "$PH_ERR" "server: $PH_ERR" ;;
		RESUME)
			if [[ "$PH_OFFSET" == "$size" ]]; then
				if [[ "$PH_HASH" == "$(prefix_hash "$lp" "$size")" ]]; then
					send 'RESUME %s\n' "$size"
					read_response resp
					case "$resp" in
						OK) return 0 ;;
						ERR\ *) server_die "${resp#ERR }" "server: ${resp#ERR }" ;;
						*) die "$EPROTO" "unexpected response: $resp" ;;
					esac
				fi
				put_end_session "the finished copy $rpartial on the responder is not the file that was sent"
			fi
			put_end_session "the responder holds no finished copy $rpartial"
			;;
		*) put_end_session "the responder holds no finished copy $rpartial" ;;
	esac
}

# Shared single-file PUT - used directly by the `put` command and, via
# recursive_put's loop body, by `put -r` too. PUT is a 4-step handshake
# because, unlike GET, the side with the partial (the responder) isn't
# the side that knows what to do about it (us) - so it has to offer first.
# An existing remote file is decided about here, before anything is sent, by
# the same rules as in get (see et_begin): identical - skipped; appendable - the
# responder offers the file's own bytes and only the rest is sent; anything else
# is refused, -f aside. The responder stages the new copy beside the old file
# and, once it is complete, tells us ("OK staged"); the install is a separate,
# explicit step (put_commit) that is only asked for when the rules still allow it.
do_put_file() {
	local local_path="$1" remote="$2"
	local size resp offer_offset resume_offset remaining hold_n=0
	local rpartial lmtime errtext rc code overwrite=0 hold=0 force=0 had_target=0 stat_hint TIMEOUT="$TIMEOUT"

	# -L: the bytes sent are the ones the path leads to (tail follows a link), so are the
	# size and date that are compared with the remote file's and announced in the PUT
	size=$(stat -L --format='%s' -- "$local_path" 2>&1) || local_die "cannot read $local_path" "$size"
	lmtime=$(stat -L --format='%Y' -- "$local_path" 2>/dev/null) || lmtime=0
	rpartial=$(partial_path "$remote")
	if (( FORCE )); then
		if (( MULTI_RUN )); then force=2; else force=1; fi
	fi
	ET_ACTION="" ET_TSIG="" ET_REASON=""

	# One read-only STAT up front (the only way to learn whether the
	# remote target is already complete, or what an interrupted earlier
	# attempt left behind). Any ERR or other answer just falls through to
	# the real PUT, which reports the proper error itself.
	if remote_stat "$remote"; then
		case "$RS_TYPE" in
			F)
				had_target=1
				ET_TSIG="$RS_SIZE:$RS_MTIME"
				et_begin "$size" "$lmtime" "$RS_SIZE" "$RS_MTIME" "$force"
				if [[ "$ET_NEED" == "hash" ]]; then
					# the first ET_LEN bytes of both files; a HASH that fails is the
					# responder's error to report, not a verdict on the file
					remote_hash "$remote" "$ET_LEN" || server_die "$RS_ERR" "server: $RS_ERR"
					if [[ "$(prefix_hash "$local_path" "$ET_LEN")" == "$RH_HASH" ]]; then et_finish 1; else et_finish 0; fi
				fi
				case "$ET_ACTION" in
					skip)
						note "already complete: $local_path -> $remote ($(human_size "$size"), sha256 matches); not copied"
						return
						;;
					refuse)
						# A staging file next to a target that is not related to the source:
						# if it is a valid prefix of the source (the target was changed behind
						# it, or a forced transfer was cut short) the transfer is finished into
						# the staging file and only the install is held back, for a later -f;
						# otherwise there is nothing to finish: refuse. The staging file is an
						# ordinary path to the responder's STAT and HASH.
						if remote_stat "$rpartial" && [[ "$RS_TYPE" == "F" ]] && (( RS_SIZE > 0 && RS_SIZE <= size )); then
							hold_n=$RS_SIZE
							if remote_hash "$rpartial" "$hold_n" && [[ "$RH_HASH" == "$(prefix_hash "$local_path" "$hold_n")" ]]; then hold=1; fi
						fi
						if (( ! hold )); then
							refuse_file "$(et_refusal "$remote")"
							return
						fi
						echo >&2 "warning: $remote exists and differs from $local_path ($ET_REASON), but $rpartial already holds $(human_size "$hold_n") of $(human_size "$size") of it: the copy will be finished but not installed - use -f to install it"
						if (( hold_n >= size )); then
							# it is finished already: nothing to send, and nothing to ask
							refuse_file "$remote not replaced: it differs from $local_path ($ET_REASON); the finished copy is kept as $rpartial - run the same command with -f to install it"
							return
						fi
						;;
				esac
				;;
			P)
				if (( RS_SIZE > size )); then
					if (( FORCE )); then
						note "discarding remote partial $rpartial ($(human_size "$RS_SIZE"), larger than $local_path's $(human_size "$size")) (-f); restarting from 0"
					else
						refuse_file "error: remote $remote ($rpartial) is $(human_size "$RS_SIZE") but $local_path is only $(human_size "$size") - refusing to resume (use -f to discard the partial and start over)"
						return
					fi
				fi
				;;
		esac
	fi
	[[ "$ET_ACTION" == "restart" ]] && overwrite=1
	# with the target in place `stat <remote>` shows the target, not the copy being made
	stat_hint="stat $remote $size"
	(( had_target )) && stat_hint="stat $rpartial"

	put_handshake "$remote" "$size"
	TIMEOUT=$DATA_TIMEOUT
	resume_offset=""
	case "$PH_KIND" in
		ERR) server_die "$PH_ERR" "server: $PH_ERR" ;;
		FRESH)
			(( hold )) && put_end_session "the responder no longer holds the partial $rpartial"
			;;
		RESUME)
			offer_offset=$PH_OFFSET
			if (( offer_offset <= size )) && [[ "$(prefix_hash "$local_path" "$offer_offset")" == "$PH_HASH" ]]; then
				# never RESUME at the full size here: that is the install
				(( hold && offer_offset >= size )) && put_end_session "the partial $rpartial on the responder changed"
				resume_offset="$offer_offset"
			elif (( hold )); then
				put_end_session "the partial $rpartial on the responder changed"
			else
				# Only the responder's own staging file is discarded
				# (it answers RESTART below) - never the target.
				note "partial ($rpartial) no longer matches $local_path; restarting from 0"
			fi
			;;
	esac

	(( overwrite )) && note "overwriting $remote (-f)"
	if [[ -n "$resume_offset" ]]; then
		send 'RESUME %s\n' "$resume_offset"
		if [[ "$ET_ACTION" == "append" && "$resume_offset" == "$ET_LEN" ]]; then
			note "appending $remote ($rpartial) at $(human_size "$resume_offset") of $(human_size "$size")"
		else
			note "resuming $remote ($rpartial) at $(human_size "$resume_offset") of $(human_size "$size")"
		fi
	else
		send 'RESTART\n'
		resume_offset=0
		note "starting $remote ($rpartial) at $(human_size 0) of $(human_size "$size")"
	fi
	remaining=$((size - resume_offset))

	if [ "$remaining" -gt 0 ]; then
		# Exactly $remaining bytes, no more, chunk by chunk (send_data says how and
		# why); the status is the failing chunk's.
		send_data "$local_path" "$resume_offset" "$remaining"
		rc=$?
		errtext=$SD_ERR
		if (( rc != 0 )); then
			# Which kind of failure decides the status: the timeout firing
			# (124) or a write to a connection that's gone (SIGPIPE,
			# "Broken pipe", or nothing printed at all) is an interrupted
			# session - the responder had answered (we are sending because it
			# offered FRESH/RESUME), so net_code says EAGAIN; 130 is a Ctrl-C
			# (the summary below says it all; the status is 130); anything else
			# is tail failing to read the local file, and the OS's words decide.
			if (( rc == 124 )); then
				ABANDONED=1
				net_code stalled "timed out (no data moved for ${DATA_TIMEOUT}s) while sending data"
				code=$NET_CODE
				echo >&2 "$NET_MSG"
			elif (( rc == 130 )); then
				ABANDONED=1
				code=130
			elif (( rc == 141 )) || [[ -z "$errtext" || "$errtext" == *"Broken pipe"* ]]; then
				# The responder may have hung up on purpose: when its own
				# filesystem refuses a write mid-upload it says why and ends the
				# session, and that reply is already waiting to be read. Look for
				# it before deciding the connection merely dropped.
				if IFS= read -t 2 -r resp <&3 && [[ "$resp" == "ERR "* ]]; then
					echo >&2 "server: ${resp#ERR }"
					echo >&2 "put interrupted: $local_path -> $remote ($rpartial): the responder ended the transfer - how much it kept is unknown here; check with: $stat_hint"
					server_die "${resp#ERR }" "put failed: $local_path -> $remote ($rpartial): the server reported the error above"
				fi
				net_code lost "lost connection while sending data"
				code=$NET_CODE
				echo >&2 "$NET_MSG"
			else
				# The responder is waiting for payload bytes that will not come: a QUIT
				# written now would be taken for the next five of them.
				ABANDONED=1
				local_errno "$errtext"
				code=$LE_CODE
				echo >&2 "could not read $local_path: ${errtext##*: }"
			fi
			# This is only what the writes that *completed* here add up to, not what
			# the responder kept: a write that failed may have been partly delivered
			# (so the responder can hold more), and completed writes may not all
			# have arrived yet (so it can hold less) - the hint's `stat`, over
			# a fresh connection, has the authoritative number.
			echo >&2 "put interrupted: $local_path -> $remote ($rpartial): $(human_size "$SD_SENT") of writes completed this attempt (from $(human_size "$resume_offset") of $(human_size "$size")); the responder's own count may differ - check with: $stat_hint"
			exit "$code"
		fi
	fi

	read_response resp
	case "$resp" in
		OK)
			# Installed. In hold-back mode that is not what was asked for: the
			# responder replaced an existing file without being told to - an older
			# release, which installs when a data phase ends.
			if (( hold )); then
				die "$EPROTO" "error: the responder replaced $remote although the copy was only to be staged - it is an older gs-transfer release; use the same release on both sides"
			fi
			result_line "$local_path" "$remote"
			;;
		"OK staged")
			# The copy is complete on the responder and the old file is untouched.
			# It replaces it only if the rules allow it: held back for a file that is
			# not related to the source (the warning at the start said so), or one
			# that changed or appeared meanwhile. The finished copy stays; a later
			# -f installs it.
			if (( hold )); then
				refuse_file "$remote not replaced: it differs from $local_path ($ET_REASON); the finished copy is kept as $rpartial - run the same command with -f to install it"
				return
			fi
			if ! put_may_commit "$local_path" "$remote" "$size" "$lmtime"; then
				refuse_file "$remote not replaced: $HB_REASON; the finished copy is kept as $rpartial - run the same command with -f to install it"
				return
			fi
			put_commit "$local_path" "$remote" "$size"
			result_line "$local_path" "$remote"
			;;
		ERR\ *)
			echo >&2 "server: ${resp#ERR }"
			# the remote file was changed after it was offered: nothing was kept
			[[ "${resp#ERR }" == "offset mismatch" ]] && die "$EAGAIN" "put failed: $local_path -> $remote: $remote changed while the transfer was starting - run the same command again"
			server_die "${resp#ERR }" "put failed: $local_path -> $remote ($rpartial): all $(human_size "$remaining") of this attempt were sent ($(human_size "$resume_offset") to $(human_size "$size")) before the server reported the error above"
			;;
		*) die "$EPROTO" "unexpected response: $resp" ;;
	esac
}

# Uploads $local_root (a directory, no trailing slash) to $remote_dest
# (already run through effective_dest), preserving the local tree
# structure. Every directory - including empty ones - gets an explicit
# MKDIR; files go through do_put_file. find's default pre-order
# traversal guarantees a directory's MKDIR always lands before its
# children.
recursive_put() {
	local local_root="$1" remote_dest="$2"
	MULTI_RUN=1
	remote_mkdir "$remote_dest"
	local entry rel remote_path
	# find reads a leading "-" as the start of its expression, so a root
	# like "-photos" gets an explicit "./" (used for $rel below as well).
	[[ "$local_root" == -* ]] && local_root="./$local_root"
	# NUL-separated, because a name may hold a newline (read would cut it in two, and
	# neither half is a file). -H follows the root itself if it is a link to a directory
	# (as cp -r and rsync do for the operand) and nothing below it.
	while IFS= read -r -d '' entry; do
		rel="${entry#"$local_root"/}"
		join_path "$remote_dest" "$rel" remote_path
		if [[ -L "$entry" ]]; then
			# the protocol has no links (the responder does not serve them either): say
			# so, rather than leave it out unseen
			echo >&2 "warning: $entry is a symbolic link; skipped"
		elif [[ -d "$entry" ]]; then
			remote_mkdir "$remote_path"
		elif [[ -f "$entry" ]]; then
			do_put_file "$entry" "$remote_path"
		fi
	done < <(find -H "$local_root" -mindepth 1 -print0)
}

# Set by recursive_get just before it calls remote_walk; read by get_one
# below. A plain global (not a function-local) is the simplest way to
# hand this one extra piece of context to a callback whose signature is
# fixed by remote_walk - this script only ever runs one transfer per
# invocation, so there's no reentrancy concern.
LOCAL_DEST=""

recursive_get() {
	local remote_root="$1"
	LOCAL_DEST="$2"
	local mkerr
	mkerr=$(mkdir -p -- "$LOCAL_DEST" 2>&1) || local_die "cannot create directory $LOCAL_DEST" "$mkerr"
	MULTI_GET=1 MULTI_RUN=1
	remote_walk "$remote_root" get_one
}

get_one() {
	local type="$1" size="$2" mtime="$3" relpath="$4" root="$5"
	local full_remote full_local mkerr
	full_remote=$(join_path "$root" "$relpath")
	full_local="$LOCAL_DEST/$relpath"
	if [[ "$type" == "D" ]]; then
		if ! mkerr=$(mkdir -p -- "$full_local" 2>&1); then
			local_errno "$mkerr"
			if name_error_skippable "$LE_CODE"; then
				skip_name "$full_local" "$full_remote" "$LE_CODE" "${mkerr##*: }"
				return
			fi
			die "$LE_CODE" "cannot create directory $full_local: ${mkerr##*: }"
		fi
		return
	fi
	do_get_file "$full_remote" "$full_local"
}

case "$cmd" in
	ls)
		path="${1:-}"
		if is_glob "$path"; then
			glob_split "$path"
			GLOB_REGEX="$(glob_to_regex "$GLOB_SUFFIX")"
			if glob_is_complex "$GLOB_SUFFIX"; then
				remote_walk "$GLOB_PREFIX" glob_list_complex 1
			else
				list_paginated "$GLOB_LIST_DIR" glob_list_simple 1
			fi
		elif [[ "$RECURSIVE" == "1" ]]; then
			path_clean="$(glob_unescape "$path")"
			path_clean="${path_clean%/}"
			[[ -n "$path_clean" ]] || path_clean="."
			remote_walk "$path_clean" print_recursive_listing_line
		else
			path="$(glob_unescape "$path")"
			LS_PLAIN_PATH="$path"
			list_paginated "$path" ls_plain_line
		fi
		;;
	get)
		remote_raw="${1:-}"
		dest_root="${2:-}"
		if is_glob "$remote_raw"; then
			glob_split "$remote_raw"
			GLOB_REGEX="$(glob_to_regex "$GLOB_SUFFIX")"
			GLOB_DEST_ROOT="${dest_root:-.}"
			MULTI_GET=1 MULTI_RUN=1 GET_MATCHED=0
			if glob_is_complex "$GLOB_SUFFIX"; then
				remote_walk "$GLOB_PREFIX" glob_get_complex 1
			else
				list_paginated "$GLOB_LIST_DIR" glob_get_simple 1
			fi
			# a pattern that reaches no file is a failure, not a quiet success (as for hash)
			(( GET_MATCHED > 0 )) || die "$ENOENT" "no files match $remote_raw"
		elif [[ "$RECURSIVE" == "1" ]]; then
			remote_raw="$(glob_unescape "$remote_raw")"
			local_dest=$(effective_dest "$remote_raw" "$dest_root")
			remote_clean="${remote_raw%/}"
			[[ -n "$remote_clean" ]] || remote_clean="."
			recursive_get "$remote_clean" "$local_dest"
		else
			remote_raw="$(glob_unescape "$remote_raw")"
			local_path="${dest_root:-$(basename -- "$remote_raw")}"
			do_get_file "$remote_raw" "$local_path"
		fi
		;;
	put)
		local_raw="${1:-}"
		dest_root="${2:-}"
		if [[ "$RECURSIVE" == "1" ]] && [[ -d "$local_raw" ]]; then
			remote_dest=$(effective_dest "$local_raw" "$dest_root")
			local_clean="${local_raw%/}"
			[[ -n "$local_clean" ]] || local_clean="/"
			recursive_put "$local_clean" "$remote_dest"
		else
			remote="${dest_root:-$(basename -- "$local_raw")}"
			do_put_file "$local_raw" "$remote"
		fi
		;;
	hash)
		hash_raw="$1"
		HASH_MULTI=1
		if is_glob "$hash_raw"; then
			# -r changes nothing for a glob (as for get): ** is how it goes deeper
			glob_split "$hash_raw"
			GLOB_REGEX="$(glob_to_regex "$GLOB_SUFFIX")"
			if glob_is_complex "$GLOB_SUFFIX"; then
				remote_walk "$GLOB_PREFIX" glob_hash_complex 1
			else
				list_paginated "$GLOB_LIST_DIR" glob_hash_simple 1
			fi
			(( HASH_FILES > 0 )) || die "$ENOENT" "no files match $hash_raw"
		else
			hash_path="$(glob_unescape "$hash_raw")"
			if [[ "$RECURSIVE" != "1" ]]; then
				HASH_MULTI=0
				hash_file "$hash_path"
			else
				remote_stat "$hash_path" || server_die "$RS_ERR" "server: $RS_ERR ($hash_path)"
				case "$RS_TYPE" in
					D)
						hash_root="${hash_path%/}"
						[[ -n "$hash_root" ]] || hash_root="."
						remote_walk "$hash_root" hash_walk_file
						;;
					F)
						HASH_MULTI=0
						hash_file "$hash_path"
						;;
					*) server_die "not found" "server: not found ($hash_path)" ;;
				esac
			fi
		fi
		if (( HASH_FAILED > 0 )); then
			echo >&2 "$HASH_FAILED file(s) could not be hashed"
			exit "$HASH_CODE"
		fi
		;;
	pwd)
		send 'PWD\n'
		read_response resp
		case "$resp" in
			OK\ *) echo "${resp#OK }" ;;
			ERR\ *) server_die "${resp#ERR }" "server: ${resp#ERR }" ;;
			*) die "$EPROTO" "unexpected response: $resp" ;;
		esac
		;;
	mkdir)
		# No -p flag: the responder's own do_mkdir already runs
		# `mkdir -p` unconditionally (see its own comment), so every
		# MKDIR on the wire always creates the whole tree.
		remote_path="$1"
		remote_mkdir "$remote_path"
		echo "mkdir $remote_path"
		;;
	stat)
		remote_path="${1:-.}"
		stat_expected="${2:-}"
		[[ -z "$stat_expected" ]] || stat_expected=$((10#$stat_expected))   # decimal, whatever the leading zeros
		remote_stat "$remote_path" || server_die "$RS_ERR" "server: $RS_ERR"
		# "path:" shows the responder's real absolute filesystem path,
		# not just whatever (possibly relative, possibly bare) argument
		# the user typed - resolved via a second request, PWD, same wire
		# verb the `pwd` subcommand already uses, joined with the now-
		# known-valid remote path. "." (or a path that trims down to it)
		# means the root itself, no "/." suffix.
		send 'PWD\n'
		read_response pwd_resp
		case "$pwd_resp" in
			OK\ *) pwd_root="${pwd_resp#OK }" ;;
			*) pwd_root="" ;;
		esac
		remote_clean="${remote_path%/}"
		if [[ -z "$pwd_root" ]]; then
			abs_path="$remote_path"
		elif [[ -z "$remote_clean" || "$remote_clean" == "." ]]; then
			abs_path="$pwd_root"
		else
			abs_path="$pwd_root/$remote_clean"
		fi
		printf 'path:       %s\n' "$abs_path"
		case "$RS_TYPE" in
			D) printf 'type:       directory\n' ;;
			P)
				# Target not present, but an interrupted PUT left a partial
				# behind (read-only report - see do_stat). <size> is the
				# partial's bytes so far; the expected total is only known
				# to the user, so "remaining" is computed here, not asked
				# of the responder.
				printf 'type:       partial\n'
				pstage=$(partial_path "$remote_clean")
				if [[ -z "$stat_expected" ]]; then
					printf 'partial:    (%s) %s received\n' "$pstage" "$(human_size "$RS_SIZE")"
				elif (( stat_expected >= RS_SIZE )); then
					printf 'partial:    (%s) %s of %s (%s remaining)\n' "$pstage" "$(human_size "$RS_SIZE")" "$(human_size "$stat_expected")" "$(human_size "$((stat_expected - RS_SIZE))")"
				else
					printf 'partial:    (%s) %s received, larger than the expected %s\n' "$pstage" "$(human_size "$RS_SIZE")" "$(human_size "$stat_expected")"
				fi
				;;
			*)
				printf 'type:       file\n'
				printf 'size:       %s (%s)\n' "$RS_SIZE" "$(human_size "$RS_SIZE")"
				;;
		esac
		printf 'mtime:      %s\n' "$(human_date "$RS_MTIME")"
		printf 'atime:      %s\n' "$(human_date "$RS_ATIME")"
		if [[ "$RS_BTIME" == "0" ]]; then
			printf 'birthtime:  unknown\n'
		else
			printf 'birthtime:  %s\n' "$(human_date "$RS_BTIME")"
		fi
		if [[ "$RS_TYPE" == "D" ]]; then
			printf 'files:      %s\n' "$RS_FILES"
			printf 'dirs:       %s\n' "$RS_DIRS"
		fi
		;;
	*)
		# Unreachable: the command was validated before gs-netcat started.
		die "$ENOSYS" "internal error: unhandled command '$cmd'"
		;;
esac

# A glob/-r run that had to leave files out: the rest were copied, but the run
# did not do everything it was asked to, so it says so and exits with the
# status of the first file that failed. Names the local filesystem can't hold
# (get) and files that exist and may not be replaced (get and put) each get a line.
if (( REFUSED > 0 )); then
	echo >&2 "$REFUSED file(s) not copied: they exist and differ from the source (see above) - use -f to overwrite them"
fi
if (( SKIPPED > 0 )); then
	echo >&2 "$SKIPPED name(s) skipped because this filesystem can't hold them - fetch each under a name of your own: get <remote> <local>"
fi
if (( REFUSED > 0 || SKIPPED > 0 )); then
	exit "$RUN_CODE"
fi
