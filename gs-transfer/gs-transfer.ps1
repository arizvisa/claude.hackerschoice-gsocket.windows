# gs-transfer (Windows) - single-deployable client+server. See
# ../PROTOCOL.md for the wire format.
#
# -Listen (alias -l, matching gs-netcat's own -l and the POSIX script's
# flag) selects server (responder) mode. Without it, this runs the client.
# The client side is new here - ../posix/gs-transfer.sh already had one,
# ported from its bash implementation to work against the same wire
# protocol.
#
# Usage:
#   gs-transfer.ps1 -Listen [-Secret <secret>] [-SecretFile <file>] [-Tor]
#       Server mode. Launches gs-netcat.exe itself (-l, plus whatever
#       secret/proxy flags were given) with -e pointing back at this same
#       script - no gs-netcat.exe command line to construct by hand. Can
#       also still be driven manually, exactly as before:
#         gs-netcat.exe -s <secret> -l -e "powershell.exe -NoProfile -ExecutionPolicy Bypass -File gs-transfer.ps1"
#
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] ls [-Recursive] [-FullPath] [-All] [path]
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] get [-Recursive] [-Force] <remote-path> [local-path]
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] put [-Recursive] [-Force] <local-path> [remote-path]
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] pwd
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] mkdir <remote-path>
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] stat [path] [expected-bytes]
#   gs-transfer.ps1 [-Secret <secret>] [-SecretFile <file>] [-Tor] [-Timeout <seconds>] [-Quiet] hash [-Recursive] <path-or-glob>
#       Client mode (default, no -Listen). pwd reports the responder's
#       own starting directory - what "." means on the wire. mkdir
#       always creates the whole tree (mkdir -p semantics) - Do-Mkdir on
#       the responder side already works that way unconditionally (see
#       its own comment), so there's no flag needed to ask for it. stat
#       prints type/size/mtime/atime/birthtime, plus immediate file/dir
#       counts for a directory - no LIST/RECURSE pagination involved. If
#       the target doesn't exist but an interrupted put left a partial,
#       stat reports that instead (the type is "partial" - file,
#       directory or partial - with the staging file's name in
#       parentheses); give it the file's expected total size and it also
#       says how much is remaining. stat is read-only.
#
#       hash prints "<sha256>  <remote path>" - sha256sum's own format, one
#       LF-ended line per file - for each file it is given, so the digests
#       can be compared with a local copy's (sha256sum -c, or Get-FileHash
#       by eye). The operand is a file, a glob (* ? ** [...] {...}: every
#       file it matches) or, with -Recursive, a directory (every file under
#       it); one operand only. hash is read-only. A glob that matches no file
#       is ENOENT; a file that cannot be hashed is reported and counted while
#       the others are still hashed, and the status is the first failure's
#       errno (../PROTOCOL.md, "HASH"). While the responder reads a big file
#       nothing arrives, so on a terminal "hashing <path>" shows on stderr
#       (not under -Quiet).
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
#                 unless -Force is given.
# -Force is permission to start over: a refused destination is sent again from
# byte 0 (replaced only once complete); one that can be appended to is still
# appended to, and a valid partial is still resumed. For a single named file
# -Force also re-sends an identical one; in a -Recursive or glob run it changes
# nothing for a file that is complete (skipped) or appendable - only refused
# files restart - so an interrupted `put -Recursive -Force` carries on where it
# stopped. A partial larger than the complete source can't be a prefix of it:
# that is an error without -Force, and -Force discards it. A valid partial next
# to a destination that may not be replaced (an interrupted -Force, say) is
# warned about, finished, and not installed - EEXIST, the finished copy stays,
# and a later -Force installs it with no data sent. In a -Recursive or glob run
# a refused file is reported, the run goes on, and it ends with a count and
# EEXIST.
#
# Symbolic links are not served: a responder never lists, reads or writes through
# one (../PROTOCOL.md, "Symbolic links"). A link named on the command line is
# followed; links inside a `put -Recursive` tree are skipped with a warning; a
# `get` onto a local link replaces the link itself with the finished file (a link
# to nothing is refused without -Force). A glob that matches no file is ENOENT,
# for get as for hash.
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
# and every error. -Quiet (-q) silences those notes and nothing else: errors,
# refusals, the interrupted-transfer summaries and all of stdout stay.
#
# Every parameter also has a single-letter alias matching the POSIX
# script's option letter (-l/-s/-k/-T/-r/-1/-a/-f/-q... i.e. -FullPath, -All, -Force, -Quiet), so the two
# are driven identically where PowerShell's own parameter-binding allows
# it. -Timeout
# has no such alias: PowerShell resolves parameter aliases
# case-insensitively, so a "t" alias on -Timeout would collide with -Tor's
# "T" (both normalize to the same key) and PowerShell throws an ambiguous-
# parameter error on every invocation, not just ones that actually use
# either flag - bash tells -t/-T apart by case, PowerShell's
# binder can't. Use -Timeout spelled out.
#
# get/put take independent local and remote paths (sftp/scp-style) - the
# local path is whatever this machine's file is actually at, the remote
# path is what gets sent on the wire (subject to ../PROTOCOL.md's "Path
# rules"). Each defaults to the other's basename if omitted.
#
# -Recursive recurses into directories for ls/get/put, rsync -r style -
# the source path's trailing slash controls whether its own basename
# becomes an extra destination directory level - see
# ../posix/gs-transfer.sh's header comment for the worked examples
# (identical semantics here).
#
# ls leaves out the names that start with a dot (and, under -Recursive,
# everything below a directory named so) - what a shell's own `ls` does, and
# what keeps this tool's own .<name>.partial staging files out of a listing.
# That rule is this client's own: the responder lists every name, and
# Invoke-PaginatedRequest drops the dot ones, so the wire has no word for it.
# ls -All (-a) keeps them (`ls -a`, `ls -a -r`); "." and ".." are never listed.
# A glob follows the shell's rule instead (Test-GlobName): * ? [...] and **
# never match a leading dot, a pattern component that starts with a dot does -
# `ls '.*'` finds the dot names, `ls '*'` does not - and ls -a, which a glob
# takes like dotglob, lets every wildcard match them. get and hash take the same
# globs with no -All. Only ls takes it: get -Recursive and hash -Recursive still
# leave dot-names out (a staging file is not something to download), and every
# other command refuses it.
#
# Where an option may stand: anywhere. PowerShell's own parameter binder
# resolves named/aliased tokens wherever they appear and fills Command/Arg1/Arg2
# positionally from whatever is left, so `get -r remote local`, `get remote local
# -Recursive` and `-Secret blah get things -Force` bind alike - the POSIX script
# reads its command line the same way (one pass, options anywhere up to a "--";
# see its header), which is why the examples above show the options after the
# subcommand and the connection options before it. A lone "--" ends the
# parameters at a prompt and under -Command: the binder consumes it, and every
# word after it is an operand, a dash or not - `get things -- -f` saves things
# into a local file called -f. That is the binder's own doing, not this script's
# (PowerShell's "--%" is for native executables only). Three limits, all measured
# on Windows PowerShell 5.1:
#  - powershell -File passes "--" to the binder as a parameter named '' and fails
#    before any of this script runs ("... the parameter name '' is ambiguous",
#    status 1): nothing here can intercept it. Under -File a name that starts with
#    a dash is written .\-name locally; on the remote side ./-name - a bare "."
#    path component is legal (../PROTOCOL.md, "Path rules").
#  - Single-letter options do not bundle (-rf is one unknown word, not -r -f), and
#    -Timeout has no -t alias (see above).
#  - A word with a leading dash that names no parameter is not refused: it lands
#    in $ExtraArgs, counts as an operand and is otherwise ignored - where the
#    POSIX script says "unknown option".
#
# get/put resume automatically whenever an interrupted attempt left a
# usable partial behind - no flag needed. See ../PROTOCOL.md's
# "Partial-file safety" for the full mechanism.
#
# Either way, once gs-netcat.exe's -e actually execs this script (server
# worker mode), or once this script spawns gs-netcat.exe itself (client
# mode), the raw Streams are used throughout - never Console.In/Out,
# StreamReader/StreamWriter's text wrappers, or Write-Host for protocol
# I/O - so binary payloads can't be corrupted by any TextReader's own
# buffering/newline translation. Same reason the POSIX script uses
# `head -c`/`tail -c` instead of `read` for payload bytes.
#
# Exit status (client mode; same table as gs-transfer.sh, and
# ../PROTOCOL.md's "Exit status" has the detail). 0 is success, including a
# transfer skipped as already complete. Every failure exits with the errno.h
# value that names it, so a status reads the way a C program's would (the
# first column is what failed):
#     EINVAL        22  bad option/operand/number; responder: invalid path
#     ENOENT         2  nothing there: local source, remote path, or gs-netcat.exe
#     EISDIR        21  a directory where a file is needed
#     ENOTDIR       20  a file where a directory is needed
#     EACCES        13  permission denied - a local file, or on the responder
#                       (gs-netcat.exe won't start)
#     ENOEXEC        8  gs-netcat.exe isn't a program this system can run
#     ENOSPC        28  disk full, here or on the responder (EROFS 30:
#                       read-only filesystem)
#     ENAMETOOLONG  38  name too long for the filesystem that has to hold it
#     EILSEQ        42  a name that filesystem refuses (not valid in its encoding)
#     EEXIST        17  refused to overwrite: the destination exists and differs
#                       in a way that is not an append, its finished copy was
#                       held back, or a partial is oversized (-Force overrides)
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
# A responder's ERR <reason> becomes the errno that says the same thing
# (Get-ServerErrno), and a failed local file operation the errno for the
# exception .NET raised (Get-LocalErrno) - not one catch-all. A connection that
# fails is told apart by whether the responder had ever answered (EAGAIN if it
# had) and, if not, by gs-netcat's own exit status (Get-NetFailure). The numbers are
# the Windows UCRT errno.h's (checked against the header; this script's
# native platform), fixed so gs-transfer.sh reports the same number
# everywhere. EPERM (1) is never used on purpose: it is what PowerShell exits
# with on an unhandled error. -Help prints the usage to stdout and exits 0.
# Listener mode (-Listen) just runs gs-netcat.exe, so its status is
# gs-netcat.exe's.
#
# Names are byte strings: UTF-8 by convention, but any bytes except NUL are
# carried unchanged, well-formed or not (../PROTOCOL.md's "Names are bytes").
# ConvertFrom-WireBytes / ConvertTo-WireBytes below are the lossless mapping
# between those bytes and .NET's UTF-16 strings.
param(
	[Alias("l")][switch]$Listen,
	[Alias("s")][string]$Secret,
	[Alias("k")][string]$SecretFile,
	[Alias("T")][switch]$Tor,
	[int]$Timeout = 30,
	[Alias("r")][switch]$Recursive,
	[Alias("1")][switch]$FullPath,
	[Alias("a")][switch]$All,
	[Alias("f")][switch]$Force,
	[Alias("q")][switch]$Quiet,
	[Parameter(Position = 0)][string]$Command,
	[Parameter(Position = 1)][string]$Arg1,
	[Parameter(Position = 2)][string]$Arg2,
	[Parameter(ValueFromRemainingArguments = $true)][string[]]$ExtraArgs,
	[Alias("h", "?")][switch]$Help
)

# ----------------------------------------------------------------------------
# Names are bytes. A name on the wire (and in a POSIX filesystem) is a byte
# string: UTF-8 by convention, but a POSIX filesystem will happily hold bytes
# that aren't valid UTF-8 (Latin-1 names, truncated sequences), and a name
# must come back out exactly as it went in or it can never be requested again.
# .NET strings are UTF-16, and Encoding.UTF8 replaces every invalid byte with
# U+FFFD - lossy. These two functions are a lossless mapping instead (the idea
# behind Python's "surrogateescape"):
#   * well-formed UTF-8            <->  the characters it spells (astral ones
#                                       as a surrogate pair)
#   * a byte that is not part of a
#     well-formed sequence         <->  the lone low surrogate U+DC00+byte
#                                       (U+DC80..U+DCFF)
#   * a lone surrogate outside that range (NTFS allows them in names)
#                                  <->  its 3-byte WTF-8 form
# NTFS stores lone surrogates in names verbatim (checked), so a name that came
# in as stray bytes can be created locally and sent back out as the same bytes.
# Both are defined first because Write-Out/Write-Err below use them, and
# PowerShell defines a function only when its statement runs.
# ----------------------------------------------------------------------------
$script:StrictUtf8 = New-Object System.Text.UTF8Encoding($false, $true)

# bytes -> string. The fast path (well-formed UTF-8, which is nearly every
# line, and all ASCII) is one strict .NET decode; only a line that throws goes
# through the byte-by-byte walk.
function ConvertFrom-WireBytes([byte[]]$b) {
	if ($null -eq $b -or $b.Length -eq 0) { return "" }
	try { return $script:StrictUtf8.GetString($b) } catch [System.Text.DecoderFallbackException] { }
	$sb = New-Object System.Text.StringBuilder
	$loneHighs = New-Object System.Collections.Generic.List[object]   # (position in $sb, the 3 source bytes)
	$i = 0
	$n = $b.Length
	while ($i -lt $n) {
		$c = [int]$b[$i]
		if ($c -lt 0x80) { [void]$sb.Append([char]$c); $i++; continue }
		$len = 0
		$cp = 0
		if ($c -ge 0xC2 -and $c -le 0xDF) { $len = 2; $cp = $c -band 0x1F }
		elseif ($c -ge 0xE0 -and $c -le 0xEF) { $len = 3; $cp = $c -band 0x0F }
		elseif ($c -ge 0xF0 -and $c -le 0xF4) { $len = 4; $cp = $c -band 0x07 }
		$ok = $false
		if ($len -gt 0 -and ($i + $len) -le $n) {
			$ok = $true
			for ($k = 1; $k -lt $len; $k++) {
				$cc = [int]$b[$i + $k]
				if (($cc -band 0xC0) -ne 0x80) { $ok = $false; break }
				$cp = ($cp -shl 6) -bor ($cc -band 0x3F)
			}
			if ($ok) {
				# overlong forms and out-of-range values are not well-formed
				if ($len -eq 3 -and $cp -lt 0x800) { $ok = $false }
				elseif ($len -eq 4 -and ($cp -lt 0x10000 -or $cp -gt 0x10FFFF)) { $ok = $false }
				elseif ($len -eq 3 -and $cp -ge 0xD800 -and $cp -le 0xDFFF) {
					# An encoded surrogate: not UTF-8, but how a lone surrogate from
					# an NTFS name travels (WTF-8). Kept as that surrogate - unless
					# it would land in the escape range, where it has to stay three
					# stray bytes so those bytes round-trip exactly.
					if ($cp -ge 0xDC80 -and $cp -le 0xDCFF) { $ok = $false }
					else {
						if ($cp -le 0xDBFF) { $loneHighs.Add(@($sb.Length, $b[$i], $b[$i + 1], $b[$i + 2])) }
						[void]$sb.Append([char]$cp); $i += 3; continue
					}
				}
			}
		}
		if ($ok) {
			if ($cp -ge 0x10000) { [void]$sb.Append([char]::ConvertFromUtf32($cp)) } else { [void]$sb.Append([char]$cp) }
			$i += $len
		} else {
			[void]$sb.Append([char](0xDC00 + $c))
			$i++
		}
	}
	# A lone high surrogate that ended up directly before a low one has
	# become a *valid pair* - a different character, which would encode back
	# to four bytes that were never there. Such a high stays three stray
	# bytes instead. Last to first, so an earlier high sees the final text.
	for ($k = $loneHighs.Count - 1; $k -ge 0; $k--) {
		$h = $loneHighs[$k]
		$pos = [int]$h[0]
		if (($pos + 1) -lt $sb.Length -and [int]$sb[$pos + 1] -ge 0xDC00 -and [int]$sb[$pos + 1] -le 0xDFFF) {
			[void]$sb.Remove($pos, 1)
			[void]$sb.Insert($pos, ([string][char](0xDC00 + [int]$h[1]) + [char](0xDC00 + [int]$h[2]) + [char](0xDC00 + [int]$h[3])))
		}
	}
	return $sb.ToString()
}

# string -> bytes, the exact inverse for anything ConvertFrom-WireBytes made.
# No surrogate in the string (ASCII and BMP text: nearly every line) -> plain
# UTF-8; otherwise walk it, a run at a time.
function ConvertTo-WireBytes([string]$s) {
	if ([string]::IsNullOrEmpty($s)) { return , [byte[]]@() }
	if ($s -notmatch '[\uD800-\uDFFF]') { return , [System.Text.Encoding]::UTF8.GetBytes($s) }
	$ms = New-Object System.IO.MemoryStream
	$i = 0
	$n = $s.Length
	while ($i -lt $n) {
		$start = $i
		while ($i -lt $n -and ([int]$s[$i] -lt 0xD800 -or [int]$s[$i] -gt 0xDFFF)) { $i++ }
		if ($i -gt $start) {
			$run = [System.Text.Encoding]::UTF8.GetBytes($s.Substring($start, $i - $start))
			$ms.Write($run, 0, $run.Length)
		}
		if ($i -ge $n) { break }
		$c = [int]$s[$i]
		if ($c -le 0xDBFF -and ($i + 1) -lt $n -and [int]$s[$i + 1] -ge 0xDC00 -and [int]$s[$i + 1] -le 0xDFFF) {
			# a real surrogate pair: one astral character, 4 bytes
			$cp = [char]::ConvertToUtf32($s[$i], $s[$i + 1])
			$ms.WriteByte([byte](0xF0 -bor ($cp -shr 18)))
			$ms.WriteByte([byte](0x80 -bor (($cp -shr 12) -band 0x3F)))
			$ms.WriteByte([byte](0x80 -bor (($cp -shr 6) -band 0x3F)))
			$ms.WriteByte([byte](0x80 -bor ($cp -band 0x3F)))
			$i += 2
		} elseif ($c -ge 0xDC80 -and $c -le 0xDCFF) {
			$ms.WriteByte([byte]($c - 0xDC00))
			$i++
		} else {
			# any other lone surrogate: WTF-8, so it can come back as itself
			$ms.WriteByte([byte](0xE0 -bor ($c -shr 12)))
			$ms.WriteByte([byte](0x80 -bor (($c -shr 6) -band 0x3F)))
			$ms.WriteByte([byte](0x80 -bor ($c -band 0x3F)))
			$i++
		}
	}
	return , $ms.ToArray()
}

# Plain stdout/stderr writes for launcher and client mode's own
# human-readable status output - deliberately not Write-Host/Write-Error.
# Write-Host writes to the Information stream (6), which a bare `>`
# (stream 1) never captures - piping/redirecting this script's stdout
# silently drops everything printed via Write-Host even though it still
# shows up live on screen. Write-Error does get captured by `2>`, but
# wraps every message in PowerShell's own multi-line ErrorRecord format
# instead of the clean single-line text a native tool's stderr would
# produce. These two write straight to the real OS-level stdout/stderr
# streams instead. Defined this early (before Show-Usage, which uses
# them) deliberately - PowerShell only defines a function once that
# `function` statement itself has executed, not hoisted to the top of
# the script, and Show-Usage can be called as early as the -Help check
# right after the param block below.
#
# Both write *bytes* to the raw stream (through ConvertTo-WireBytes), not
# text through [Console]::Out/Error: those encode with the console code page,
# so a name containing stray bytes (see above) could never come out as the
# bytes it really is - which is exactly what `ls -1 > list.txt` is for.
# Lines end in the platform's newline, as WriteLine did - except with Write-Out's
# -Lf, a plain LF: the hash lines are a file format (sha256sum's), and a CR would
# end up inside the last name.
$script:RawOut = $null
$script:RawErr = $null
function Write-Out([string]$text, [switch]$Lf) {
	if ($null -eq $script:RawOut) { $script:RawOut = [Console]::OpenStandardOutput() }
	$b = ConvertTo-WireBytes ($text + $(if ($Lf) { "`n" } else { [Environment]::NewLine }))
	$script:RawOut.Write($b, 0, $b.Length)
	$script:RawOut.Flush()
}
# The responder (worker mode) logs names and verbs the peer chose: no control character of
# theirs may reach the operator's terminal, so each one is shown as "?" (gs-transfer.sh's log()).
$script:SanitizeLog = $false
function Write-Err([string]$text) {
	if ($null -eq $script:RawErr) { $script:RawErr = [Console]::OpenStandardError() }
	if ($script:SanitizeLog) { $text = [regex]::Replace($text, '[\x00-\x1f\x7f]', '?') }
	$b = ConvertTo-WireBytes ($text + [Environment]::NewLine)
	$script:RawErr.Write($b, 0, $b.Length)
	$script:RawErr.Flush()
}

# What goes where. stdout carries results only, so it can be redirected to a
# file or piped on: one line per file a get/put actually transferred, written
# the way cp -v and mv -v write it, 'source' -> 'destination' (Write-ResultLine
# below). Everything else - the starting/resuming notices, skips,
# announcements, errors - goes to stderr. -Quiet (-q) silences the notices
# (Write-Note); errors, the interrupted-transfer summaries and every stdout
# result are never silenced.
function Write-Note([string]$text) {
	if (-not $Quiet) { Write-Err $text }
}

# The progress meter (Start-Progress .. Stop-Progress, drawn by Update-Progress
# from the data phase's read/write loops): ONE line on stderr, rewritten in
# place with a carriage return, only when stderr is a terminal and not under
# -Quiet - so nothing but a person ever sees it, and stdout never does.
# Clear-Progress blanks it; it runs before anything else is written (the
# data-phase helpers stop the meter on every way out, and the dispatch's
# `finally` does too, so a Ctrl-C leaves a clean line).
$script:ProgOn = $false
$script:ProgLen = 0
$script:ProgSw = $null
$script:ProgLastMs = 0L
$script:ProgBase = 0L
$script:ProgTotal = 0L
$script:ProgTotalH = ""
function Test-ErrTty { return (-not [Console]::IsErrorRedirected) }
function Write-ErrRaw([string]$text) {
	if ($null -eq $script:RawErr) { $script:RawErr = [Console]::OpenStandardError() }
	$b = ConvertTo-WireBytes $text
	$script:RawErr.Write($b, 0, $b.Length)
	$script:RawErr.Flush()
}
function Clear-Progress {
	if ($script:ProgLen -gt 0) { Write-ErrRaw ("`r" + (' ' * $script:ProgLen) + "`r") }
	$script:ProgLen = 0
}
function Stop-Progress {
	Clear-Progress
	$script:ProgOn = $false
}
# $base bytes are already there (a resume's offset) out of $total.
function Start-Progress([int64]$base, [int64]$total) {
	$script:ProgOn = $false
	$script:ProgLen = 0
	if ($Quiet -or $total -le 0) { return }
	if (-not (Test-ErrTty)) { return }
	$script:ProgOn = $true
	$script:ProgBase = $base
	$script:ProgTotal = $total
	$script:ProgTotalH = Format-HumanSize $total
	$script:ProgSw = [System.Diagnostics.Stopwatch]::StartNew()
	$script:ProgLastMs = 0L
}
# $have bytes are there now. Draws once the transfer has run for a second (a
# file that is done sooner never flashes a meter) and at most four times a
# second; both counts include a resume's offset, the rate is this attempt's:
#   " 41%  4.1MB of 10.0MB  1.2MB/s  eta 0:05"
function Update-Progress([int64]$have) {
	if (-not $script:ProgOn) { return }
	$ms = $script:ProgSw.ElapsedMilliseconds
	if ($ms -lt 1000 -or ($ms - $script:ProgLastMs) -lt 250) { return }
	$script:ProgLastMs = $ms
	$t = ' {0,3}%  {1} of {2}' -f ([int64][Math]::Floor($have * 100.0 / $script:ProgTotal)), (Format-HumanSize $have), $script:ProgTotalH
	if ($have -gt $script:ProgBase) {
		$rate = [int64][Math]::Floor(($have - $script:ProgBase) * 1000.0 / $ms)
		$t += "  $(Format-HumanSize $rate)/s"
		if ($rate -gt 0) {
			$secs = [int64][Math]::Floor(($script:ProgTotal - $have) / [double]$rate)
			if ($secs -ge 3600) {
				$eta = '{0}:{1:00}:{2:00}' -f [int64][Math]::Floor($secs / 3600), [int64][Math]::Floor(($secs % 3600) / 60), ($secs % 60)
			} else {
				$eta = '{0}:{1:00}' -f [int64][Math]::Floor($secs / 60), ($secs % 60)
			}
			$t += "  eta $eta"
		}
	}
	$pad = ''
	if ($script:ProgLen -gt $t.Length) { $pad = ' ' * ($script:ProgLen - $t.Length) }
	Write-ErrRaw ("`r" + $t + $pad)
	$script:ProgLen = $t.Length
}

# A name as GNU cp -v / mv -v / ls print it (display only, never sent
# anywhere): in single quotes; a name with a ' and none of " $ ` \ in double
# quotes instead; otherwise single quotes with each ' written '\''. A control
# character, or a byte that isn't part of well-formed UTF-8 (here: a stray-byte
# or lone-surrogate character, see above), is written as the escapes the name
# really holds - $'\t', $'\377' - and consecutive ones share one $'...' run.
# Valid UTF-8 (every other character, an astral one as its surrogate pair)
# stays as it is.
$script:QuoteSpecialRe = '[\x00-\x1f\x7f]|(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]|[\uD800-\uDBFF](?![\uDC00-\uDFFF])'
function Format-QuotedName([string]$s) {
	if ($s -notmatch $script:QuoteSpecialRe) {
		if ($s.IndexOf([char]39) -lt 0) { return "'" + $s + "'" }
		if ($s.IndexOfAny([char[]]@('"', '$', '`', '\')) -lt 0) { return '"' + $s + '"' }
		return "'" + $s.Replace("'", "'\''") + "'"
	}
	# The walk starts inside a '...' run, as GNU's does - so a name that begins with
	# a control character comes out as ''$'\t'...
	$sb = New-Object System.Text.StringBuilder
	[void]$sb.Append("'")
	$open = $true     # inside a '...' run
	$eopen = $false   # inside a $'...' run
	$n = $s.Length
	for ($i = 0; $i -lt $n; $i++) {
		$v = [int]$s[$i]
		$esc = $null
		$raw = $null
		if ($v -lt 0x20 -or $v -eq 0x7F) {
			switch ($v) {
				7 { $esc = '\a' }
				8 { $esc = '\b' }
				9 { $esc = '\t' }
				10 { $esc = '\n' }
				11 { $esc = '\v' }
				12 { $esc = '\f' }
				13 { $esc = '\r' }
				default { $esc = '\' + [Convert]::ToString($v, 8).PadLeft(3, '0') }
			}
		} elseif ($v -ge 0xD800 -and $v -le 0xDBFF -and ($i + 1) -lt $n -and [int]$s[$i + 1] -ge 0xDC00 -and [int]$s[$i + 1] -le 0xDFFF) {
			$raw = $s.Substring($i, 2)
			$i++
		} elseif ($v -ge 0xD800 -and $v -le 0xDFFF) {
			$esc = ''
			foreach ($by in (ConvertTo-WireBytes ([string]$s[$i]))) { $esc += '\' + [Convert]::ToString([int]$by, 8).PadLeft(3, '0') }
		} else {
			$raw = [string]$s[$i]
		}
		if ($null -ne $esc) {
			if ($open) { [void]$sb.Append("'"); $open = $false }
			if (-not $eopen) { [void]$sb.Append('$').Append("'"); $eopen = $true }
			[void]$sb.Append($esc)
		} else {
			if ($eopen) { [void]$sb.Append("'"); $eopen = $false }
			if ($raw -eq "'") {
				# inside a '...' run the quote is '\'' (close, escaped quote, reopen);
				# outside one it is \' followed by the reopening quote - as GNU writes it
				if ($open) { [void]$sb.Append("'\''") } else { [void]$sb.Append("\''"); $open = $true }
			} else {
				if (-not $open) { [void]$sb.Append("'"); $open = $true }
				[void]$sb.Append($raw)
			}
		}
	}
	if ($open -or $eopen) { [void]$sb.Append("'") }
	return $sb.ToString()
}

# One result line, the way cp -v writes it: 'source' -> 'destination'.
function Write-ResultLine([string]$from, [string]$to) {
	Write-Out ((Format-QuotedName $from) + " -> " + (Format-QuotedName $to))
}

# Exit statuses - errno.h's names and (UCRT) values, the table in the header
# comment. Everything the client exits with goes through these, so
# renumbering is one block. gs-transfer has no failure errno.h can't describe,
# so there is no private numbering.
$ENOENT = 2; $EIO = 5; $ENOEXEC = 8; $EAGAIN = 11; $EACCES = 13; $EBUSY = 16; $EEXIST = 17; $ENOTDIR = 20; $EISDIR = 21
$EINVAL = 22; $ENOSPC = 28; $EROFS = 30; $ERANGE = 34; $ENAMETOOLONG = 38; $ENOSYS = 40; $EILSEQ = 42
$ECONNREFUSED = 107; $ECONNRESET = 108; $ENETUNREACH = 118; $EPROTO = 134; $ETIMEDOUT = 138

# Prints the message (if any) to stderr and exits with the given status. A status
# line that is on screen (the progress meter, the hash note) is wiped first, so
# the message starts on a clean line.
function Fail([int]$code, [string]$text) {
	Clear-Progress
	if ($text) { Write-Err $text }
	exit $code
}

# The errno.h value for a responder's ERR <reason>, so the exit status says
# what the responder said: not found -> ENOENT, invalid path -> EINVAL, is a
# directory -> EISDIR, and so on. The responder reports what *its* filesystem
# said in the same words (Get-ErrnoReason below), so a full disk over there is
# ENOSPC here, not a lost connection. A reason this client doesn't know (a
# newer responder, or "i/o error", which doesn't say more) is EIO.
function Get-ServerErrno([string]$reason) {
	# A reason may carry a hint after " - " ("is a directory - use recursive
	# get (-r) instead"); the reason proper is what comes before it.
	$reason = ($reason -split ' - ', 2)[0]
	switch -CaseSensitive ($reason) {
		"not found" { return $ENOENT }
		"invalid path" { return $EINVAL }
		"is a directory" { return $EISDIR }
		"not a directory" { return $ENOTDIR }
		"permission denied" { return $EACCES }
		"file exists" { return $EEXIST }
		"no space left on device" { return $ENOSPC }
		"read-only file system" { return $EROFS }
		"file name too long" { return $ENAMETOOLONG }
		"illegal byte sequence" { return $EILSEQ }
		"resource busy" { return $EBUSY }
		"invalid range" { return $ERANGE }
		"invalid offset" { return $ERANGE }
		"staging blocked" { return $EBUSY }
		"incomplete" { return $EAGAIN }       # the data stream ended early: the transfer was interrupted
		"unknown command" { return $ENOSYS }
		"invalid request" { return $EPROTO }
		"unexpected reply" { return $EPROTO }
		"offset mismatch" { return $EPROTO }
		"resume mismatch" { return $EPROTO }
		default { return $EIO }
	}
}

# Fail with the errno for responder reason $reason.
function Fail-Server([string]$reason, [string]$text) {
	$code = Get-ServerErrno $reason
	if ($code -eq $EAGAIN) { $text = "$text - run the same command again" }
	Fail $code $text
}

# --- When the connection to the responder fails ------------------------------
#
# What the status says depends on whether the responder had ever answered:
#
#  - It had ($script:Connected, set by Read-LineTimeout): the session was working
#    and got interrupted - a reset, or a stall. That is EAGAIN: nothing is wrong
#    with the request, run the same command again (a transfer keeps its partial
#    and resumes; one that had finished is skipped). The message still says what
#    actually happened.
#  - It never had: nothing shows the other end is there at all. A stall is
#    ETIMEDOUT. A connection that ended is what gs-netcat's own exit status says
#    it was (tools/common.h): 61 no server is listening for this secret
#    (ECONNREFUSED - a mistyped secret looks exactly like this), 203 a TCP error
#    reaching the gsocket network (ENETUNREACH), 202 its own alarm fired
#    (ETIMEDOUT); anything else (0, 255, a kill) says no more than "it ended"
#    (ECONNRESET).
$script:Connected = $false
$script:NcProc = $null     # the gs-netcat.exe process, set where it is started

# gs-netcat's exit status once it has ended (it is given a moment to), or $null
# if it is still running after that or there is no process to ask.
function Get-NetcatStatus {
	if ($null -eq $script:NcProc) { return $null }
	try {
		if (-not $script:NcProc.WaitForExit(2000)) { return $null }
		return [int]$script:NcProc.ExitCode
	} catch { return $null }
}

# What to exit with, and what to say, for a connection that failed: $kind is
# "stalled" (nothing arrived in time) or "lost" (the connection ended), $msg
# what we were doing. Returns @{ Code; Msg }.
function Get-NetFailure([string]$kind, [string]$msg) {
	$status = $null
	if ($kind -eq "lost") {
		$status = Get-NetcatStatus
		if ($null -ne $status -and $status -ne 0) { $msg = "$msg (gs-netcat exited $status)" }
	}
	if ($script:Connected) {
		return [PSCustomObject]@{ Code = $EAGAIN; Msg = "$msg - run the same command again" }
	}
	if ($kind -eq "stalled") { return [PSCustomObject]@{ Code = $ETIMEDOUT; Msg = $msg } }
	switch ($status) {
		61 { return [PSCustomObject]@{ Code = $ECONNREFUSED; Msg = "no server is listening for this secret (gs-netcat exited 61)" } }
		203 { return [PSCustomObject]@{ Code = $ENETUNREACH; Msg = "cannot reach the gsocket network (gs-netcat exited 203)" } }
		202 { return [PSCustomObject]@{ Code = $ETIMEDOUT; Msg = "gs-netcat gave up waiting for the connection (its alarm fired: exit 202)" } }
	}
	return [PSCustomObject]@{ Code = $ECONNRESET; Msg = $msg }
}
function Fail-Net([string]$kind, [string]$msg) {
	$f = Get-NetFailure $kind $msg
	Fail $f.Code $f.Msg
}

# Fail for a read that came back empty: it stalled if the responder didn't
# answer within $sec seconds, otherwise the connection ended first.
# Read-LineTimeout records which in $script:ReadTimedOut.
$script:ReadTimedOut = $false
function Fail-NoReply([int]$sec) {
	if ($script:ReadTimedOut) { Fail-Net "stalled" "timed out (${sec}s) waiting for a response" }
	Fail-Net "lost" "lost connection waiting for a response"
}

# The errno.h value for a failed local file operation, from the exception
# .NET raised and the Win32 error underneath it - so a full disk exits ENOSPC,
# a missing parent ENOENT, a name Windows refuses EINVAL, a path over the
# limit ENAMETOOLONG - rather than one "local error".
function Get-LocalErrno($ex) {
	# PowerShell wraps the real exception (MethodInvocationException, ...)
	while ($null -ne $ex.InnerException -and $ex.GetType().Namespace -eq "System.Management.Automation") { $ex = $ex.InnerException }
	if ($ex -is [System.UnauthorizedAccessException]) { return $EACCES }
	if ($ex -is [System.IO.PathTooLongException]) { return $ENAMETOOLONG }
	if ($ex -is [System.IO.DirectoryNotFoundException]) { return $ENOENT }
	if ($ex -is [System.IO.FileNotFoundException]) { return $ENOENT }
	if ($ex -is [System.NotSupportedException] -or $ex -is [System.ArgumentException]) { return $EINVAL }
	if ($ex -is [System.IO.IOException]) {
		switch ($ex.HResult -band 0xFFFF) {
			2 { return $ENOENT }          # ERROR_FILE_NOT_FOUND
			3 { return $ENOENT }          # ERROR_PATH_NOT_FOUND
			5 { return $EACCES }          # ERROR_ACCESS_DENIED
			19 { return $EROFS }          # ERROR_WRITE_PROTECT
			32 { return $EBUSY }          # ERROR_SHARING_VIOLATION
			33 { return $EBUSY }          # ERROR_LOCK_VIOLATION
			39 { return $ENOSPC }         # ERROR_HANDLE_DISK_FULL
			80 { return $EEXIST }         # ERROR_FILE_EXISTS
			112 { return $ENOSPC }        # ERROR_DISK_FULL
			123 { return $EINVAL }        # ERROR_INVALID_NAME
			183 { return $EEXIST }        # ERROR_ALREADY_EXISTS
			206 { return $ENAMETOOLONG }  # ERROR_FILENAME_EXCED_RANGE
			267 { return $ENOTDIR }       # ERROR_DIRECTORY
		}
	}
	return $EIO
}

# Fail with the errno for local exception $ex, message "$what: <its text>".
function Fail-Local([string]$what, $ex) {
	Fail (Get-LocalErrno $ex) ("${what}: " + $ex.Message)
}

# Would Windows store a file called $name (one path component) under exactly
# that name? Asked of Windows itself - there is no list of ours in here:
# [IO.Path]::GetFullPath is the platform's own name logic, and it either refuses
# the name (it throws: illegal characters, a colon, too long) or hands back the
# path it would really use. A name Windows takes as it is comes back unchanged;
# one it would *rewrite* comes back different - a trailing dot or space is
# dropped ("a." would land on "a", two remote names on one file, nothing refused
# at all), and CON, NUL, COM1... name a device, not a file. Those are the
# names this exists for: the others Windows refuses on its own, whenever the
# file is created, but a name it quietly turns into something else would put
# the data in the wrong file with no error anywhere. (Stray bytes - lone
# surrogates - are not a problem: it takes them as they are.)
#
# Returns $null if the name is fine, else @{ Why; Code }: a phrase that
# completes "it ...", and the errno (what the platform's own exception maps to,
# EINVAL for a rewrite). Only the name is judged, against a short fixed
# directory (the system drive's root), so the answer does not depend on where
# the file will land - how long the whole path may be is the filesystem's call
# when it is created.
$script:ProbeRoot = [System.IO.Path]::GetPathRoot([Environment]::SystemDirectory)
function Get-NameRefusal([string]$name) {
	if ($name -eq "" -or $name -eq ".") { return $null }
	$probe = $script:ProbeRoot + $name
	try {
		$full = [System.IO.Path]::GetFullPath($probe)
	} catch {
		$ex = $_.Exception
		while ($null -ne $ex.InnerException -and $ex.GetType().Namespace -eq "System.Management.Automation") { $ex = $ex.InnerException }
		$msg = (($ex.Message -split "`n")[0]).Trim()
		if ($msg.Length -gt 120) { $msg = $msg.Substring(0, 117) + "..." }
		return [PSCustomObject]@{ Why = "is refused by Windows ($msg)"; Code = (Get-LocalErrno $ex) }
	}
	if ($full -ceq $probe) { return $null }
	if ($name.Contains("~")) {
		# GetFullPath also swaps an 8.3 alias that happens to exist in the probe directory
		# (PROGRA~1 -> Program Files) for the long name it stands for. That says nothing about
		# *this* name, which a directory of its own may well hold under exactly that spelling
		# (old archives are full of REPORT~1.DOC): ask again with the "~" replaced, and call it
		# a rewrite only if the name changes with no alias in the way.
		$alt = $script:ProbeRoot + $name.Replace("~", "_")
		try { if ([System.IO.Path]::GetFullPath($alt) -ceq $alt) { return $null } } catch { }
	}
	if ($full.StartsWith('\\.\')) {
		return [PSCustomObject]@{ Why = "is a device name to Windows (it would open '$full', not a file)"; Code = $EINVAL }
	}
	if ($full.Length -le $script:ProbeRoot.Length) {
		return [PSCustomObject]@{ Why = "is not a file name to Windows (it resolves to the directory itself)"; Code = $EINVAL }
	}
	if ($full.StartsWith($script:ProbeRoot)) { $full = $full.Substring($script:ProbeRoot.Length) }
	return [PSCustomObject]@{ Why = "would not be stored under that name (Windows turns it into '$full')"; Code = $EINVAL }
}

# The deterministic staging name of a target called $name: ".NAME.partial" - but
# that is 9 bytes longer than NAME, so a name close to a filesystem's limit
# would be refused *because of the staging file* although the filesystem holds
# the name itself, which is not a refusal that is the filesystem's to make. A
# name longer than 128 bytes therefore gets a shorter, still deterministic
# staging name: ".<its first 100 bytes>~<16 hex of its SHA-256>.partial" (at
# most 126 bytes, so never longer than the name it stands for). The cut is moved
# back to a character boundary so a well-formed name does not get a stray byte;
# the hash covers the whole name, so two long names that share a start still
# stage separately. Computed on the name's wire bytes, exactly as gs-transfer.sh
# does (staging_leaf there): the client needs the *responder's* staging name in
# advance (`stat`, the resume notices), whichever of the two scripts that is.
$script:StagingPlainMax = 128
$script:StagingPrefix = 100
function Get-StagingLeaf([string]$name) {
	$b = ConvertTo-WireBytes $name
	if ($b.Length -le $script:StagingPlainMax) { return ".$name.partial" }
	$cut = $script:StagingPrefix
	while ($cut -gt 0 -and $b[$cut] -ge 0x80 -and $b[$cut] -le 0xBF) { $cut-- }   # a UTF-8 continuation byte: don't cut inside a character
	$prefix = ""
	if ($cut -gt 0) {
		$head = New-Object byte[] $cut
		[Array]::Copy($b, 0, $head, 0, $cut)
		$prefix = ConvertFrom-WireBytes $head
	}
	$sha = [System.Security.Cryptography.SHA256]::Create()
	$hash = [BitConverter]::ToString($sha.ComputeHash($b)).Replace("-", "").ToLower().Substring(0, 16)
	return ".$prefix~$hash.partial"
}

# The errno.h value for a gs-netcat.exe that couldn't be started - what
# exec(2) would have said: ENOEXEC for a file that isn't a program this
# system can run (a bad format), EACCES when it was refused, ENOENT when it
# isn't there after all.
function Get-ExecErrno($ex) {
	while ($null -ne $ex.InnerException -and $ex.GetType().Namespace -eq "System.Management.Automation") { $ex = $ex.InnerException }
	if ($ex -is [System.ComponentModel.Win32Exception]) {
		switch ($ex.NativeErrorCode) {
			2 { return $ENOENT }
			3 { return $ENOENT }
			5 { return $EACCES }
		}
	}
	if ($ex -is [System.UnauthorizedAccessException]) { return $EACCES }
	return $ENOEXEC
}

# Single source of truth for usage text - mirrors ../posix/gs-transfer.sh's
# own usage() (same two lines, same content, just PowerShell's parameter
# names in place of the single-letter options) - called whenever the command verb is
# missing or unrecognized, and for an explicit -Help, instead of each call
# site keeping its own (previously out-of-sync) copy. Goes to stderr (after
# the reason, if one is given) unless -Stdout: an explicit -Help is a
# successful request for the text, not an error.
function Show-Usage([string]$reason = "", [switch]$Stdout) {
	$emit = if ($Stdout) { ${function:Write-Out} } else { ${function:Write-Err} }
	if ($reason) { & $emit "${PSCommandPath}: $reason" }
	& $emit "Usage: $PSCommandPath -Listen [-Secret <secret>|-SecretFile <file>] [-Tor]"
	& $emit "       $PSCommandPath [-Secret <secret>|-SecretFile <file>] [-Tor] [-Timeout <sec>] [-Quiet] ls [-Recursive] [-FullPath] [-All] [path] | get [-Recursive] [-Force] <remote-path> [local-path] | put [-Recursive] [-Force] <local-path> [remote-path] | hash [-Recursive] <path-or-glob> | pwd | mkdir <remote-path> | stat [path] [expected-bytes]"
}

# A usage error: the reason and the usage text on stderr, then EINVAL.
# "~" / "~/x" / "~\x" on the local side: the home directory the provider cmdlets mean by it
# (nothing else is expanded: "~x" is a name).
function Expand-LocalTilde([string]$p, [string]$home_) {
	if ($p -ceq "~") { return $home_ }
	if ($p.StartsWith("~/", [StringComparison]::Ordinal) -or $p.StartsWith("~\", [StringComparison]::Ordinal)) {
		return $home_.TrimEnd('\', '/') + "\" + $p.Substring(2)
	}
	return $p
}

function Exit-Usage([string]$reason) {
	Show-Usage $reason
	exit $EINVAL
}

$DataTimeout = 300
# Not exposed as a flag, same reasoning as $DataTimeout above: rarely the
# right thing to tune per-invocation. Used as <maxcount> for every
# LIST/RECURSE call this client makes - large enough that a typical
# directory completes in one round trip, small enough to bound
# worst-case response size for a pathological one.
$PageSize = 1000

if ($Help) {
	Show-Usage -Stdout
	exit 0
}

# Worker if EITHER signal says so - see gs-transfer-server.sh's original
# header comment for the full rationale (short version: the old, manual
# invocation style must keep working, and it never sets
# $env:GSTRANSFER_WORKER - gs-netcat.exe's -e passes no arguments of its
# own either - so that marker alone can't tell "exec'd by gs-netcat's own
# -e" apart from "launched fresh by a human". stdin's own nature is the
# fallback signal. The raw Win32 GetFileType is used over .NET's
# Console.IsInputRedirected because it correctly tells a real pipe
# (gs-netcat's own -e wiring, or client mode's own subprocess pipes) apart
# from a /dev/null-redirected background launch, which
# IsInputRedirected can't.
# A type loaded via Add-Type lives for the rest of this PowerShell
# process - it can never be redefined or unloaded, so re-running this
# script in the same session (a normal workflow, not a one-off) would
# otherwise hit "type already exists" on every run after the first. The
# guard below makes re-running safe; it doesn't retroactively fix a type
# that was already loaded by an older copy of this script earlier in the
# same session (that copy's definition is what's stuck until the session
# restarts) - only new sessions get the current one.
if (-not ([System.Management.Automation.PSTypeName]"GSTransferWin32").Type) {
	Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class GSTransferWin32 {
	[DllImport("kernel32.dll", SetLastError = true)]
	public static extern uint GetFileType(IntPtr hFile);
	[DllImport("kernel32.dll", SetLastError = true)]
	public static extern IntPtr GetStdHandle(int nStdHandle);
	[DllImport("kernel32.dll", SetLastError = true)]
	public static extern IntPtr GetConsoleWindow();
}
"@
}
# The free space of a volume (what this user can still write: quotas count),
# for a directory path - also a mount point or a UNC share, where
# [IO.DriveInfo] reports the parent volume or throws. A type of its own: a
# console that already loaded an older copy of this script keeps THAT type's
# definition for good (see above), so a method added to it would never exist
# there.
if (-not ([System.Management.Automation.PSTypeName]"GSTransferDisk").Type) {
	Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public class GSTransferDisk {
	[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
	public static extern bool GetDiskFreeSpaceEx(string lpDirectoryName, out ulong lpFreeBytesAvailable, out ulong lpTotalNumberOfBytes, out ulong lpTotalNumberOfFreeBytes);
}
"@
}
$FILE_TYPE_PIPE = 3
$STD_INPUT_HANDLE = -10
$stdinIsPipe = ([GSTransferWin32]::GetFileType([GSTransferWin32]::GetStdHandle($STD_INPUT_HANDLE)) -eq $FILE_TYPE_PIPE)
# GetFileType alone isn't enough: a ConPTY-backed terminal (Windows
# Terminal, VS Code's integrated terminal, anything that isn't classic
# conhost) also hands its child a pipe as stdin, so a live interactive
# session reads as FILE_TYPE_PIPE too, indistinguishable from gs-netcat's
# own -e child by that signal alone. A real -e child has no console
# window at all; an interactive ConPTY session still does, even though
# its stdio handles are pipes under the hood - so both must hold before
# this is treated as the worker, not stdin-is-a-pipe by itself.
$hasNoConsole = ([GSTransferWin32]::GetConsoleWindow() -eq [IntPtr]::Zero)

# ============================================================================
# Shared local-filesystem helpers - used by both the server's PUT handler
# and the client's get/put handlers below (partial-file staging/resume
# safety is identical on both sides of the wire).
# ============================================================================

# Deterministic staging path for a GET/PUT target - known in advance,
# never scanned for. Safety against a planted symlink at this exact,
# guessable path comes from New-ExclusiveFile's atomicity and
# Test-SafePartial's vetting below, not from making the name
# unpredictable (see ../PROTOCOL.md's "Partial-file safety").
function Get-PartialPath([string]$target) {
	$dir = Split-Path -Parent $target
	$leaf = Get-StagingLeaf (Split-Path -Leaf $target)
	if ([string]::IsNullOrEmpty($dir)) {
		return $leaf
	}
	return (Join-Path $dir $leaf)
}

# A partial is only trustworthy if it's a plain file - never a reparse
# point (symlink/junction), even one pointing at a legitimate file (it
# could be swapped out from under us, or planted by another party on a
# shared directory).
function Test-SafePartial([string]$p) {
	$item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if ($null -eq $item) { return $false }
	if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { return $false }
	return -not $item.PSIsContainer
}

# True only if nothing exists at $p, or what's there is a plain file we
# can safely remove ourselves. Never touches a reparse point or
# anything else - that might not be ours to remove.
function Reset-Partial([string]$p) {
	if (Test-Path -LiteralPath $p) {
		if (-not (Test-SafePartial $p)) { return $false }
		Remove-Item -LiteralPath $p -Force
	}
	return $true
}

# A symbolic link or a junction - not any other kind of reparse point (a OneDrive
# placeholder, a deduplicated file: to everything that reads them these are
# ordinary files). $item comes from Get-Item / Get-ChildItem, which is where the
# LinkType property is added.
function Test-IsLink($item) {
	if (-not ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) { return $false }
	return ($item.LinkType -eq "SymbolicLink") -or ($item.LinkType -eq "Junction")
}

# True if any component of the relative path $p (components joined by "/"), the last
# one included, is a link. Links are not part of what is served (PROTOCOL.md,
# "Symbolic links"): they can point anywhere, so a request that went through one
# could read, list or write outside the starting directory, and the protocol can
# neither create a link nor describe one - such a path does not exist.
function Test-PathHasLink([string]$p) {
	$acc = ""
	foreach ($seg in $p.Split('/')) {
		$acc = if ($acc -eq "") { $seg } else { "$acc/$seg" }
		try { $attr = [System.IO.File]::GetAttributes($acc) } catch { return $false }   # nothing there: nothing further down is a link
		if ($attr -band [System.IO.FileAttributes]::ReparsePoint) {
			$item = Get-Item -LiteralPath $acc -Force -ErrorAction SilentlyContinue
			if ($null -ne $item -and (Test-IsLink $item)) { return $true }
		}
	}
	return $false
}

# What lies under the directory $root: objects with .Rel (relative to $root, joined
# by "/"), .Item (the FileSystemInfo from Get-ChildItem) and .Link (a symbolic link
# or junction, which is reported but never entered). A directory comes before what is
# in it. -Force, because a file with the Hidden or System attribute is a file like
# any other - and so is one whose name begins with a dot.
function Get-TreeItems([string]$root) {
	$result = New-Object System.Collections.Generic.List[object]
	$pending = New-Object System.Collections.Generic.Stack[object]
	$pending.Push([PSCustomObject]@{ Dir = $root; Prefix = "" })
	while ($pending.Count -gt 0) {
		$cur = $pending.Pop()
		foreach ($e in @(Get-ChildItem -LiteralPath $cur.Dir -Force)) {
			$rel = if ($cur.Prefix -eq "") { $e.Name } else { $cur.Prefix + "/" + $e.Name }
			$isLink = Test-IsLink $e
			$result.Add([PSCustomObject]@{ Rel = $rel; Item = $e; Link = $isLink })
			if ($e.PSIsContainer -and -not $isLink) { $pending.Push([PSCustomObject]@{ Dir = $e.FullName; Prefix = $rel }) }
		}
	}
	return $result
}

# The length of the file a path leads to: through a symbolic link, as reading it does
# (Get-Item reports the link's own size - 0 - and the upload would be empty).
function Get-FollowedLength([string]$p) {
	$fs = Open-SharedRead $p
	try { return $fs.Length } finally { $fs.Close() }
}

# A symbolic link to a file that is not there: Test-Path calls it a file, and opening it
# fails - there is nothing to compare with, and nothing to read.
function Test-DanglingLink([string]$p) {
	$item = Get-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
	if ($null -eq $item -or $item.PSIsContainer -or -not (Test-IsLink $item)) { return $false }
	try {
		$fs = Open-SharedRead $p
		$fs.Close()
		return $false
	} catch {
		$ex = $_.Exception
		while ($null -ne $ex.InnerException) { $ex = $ex.InnerException }
		return ($ex -is [System.IO.FileNotFoundException] -or $ex -is [System.IO.DirectoryNotFoundException])
	}
}

# Atomically creates $p only if nothing exists there yet - never
# follows or overwrites a pre-existing path of any kind, reparse point
# included. Returns the open stream (ready to write) on success, $null
# on failure - the caller must close it.
$script:LocalEx = $null
function New-ExclusiveFile([string]$p) {
	try {
		return [System.IO.File]::Open($p, [System.IO.FileMode]::CreateNew)
	} catch {
		# Why it couldn't be created, for Get-LocalErrno (a name Windows
		# refuses, a path that is too long, something already there, ...).
		$script:LocalEx = $_.Exception
		return $null
	}
}

# Hash of just the first $n bytes of $p - bounded by how much has
# actually been transferred so far, never the whole file, so resume
# validation never costs more than the resume itself already did.
function Get-PrefixHash([string]$p, [int64]$n) {
	return Get-RangeHash $p 0 $n
}

# Hash of $length bytes of $p starting at byte offset $offset - the
# general form of Get-PrefixHash (offset 0 simply is a prefix hash). Used
# directly by HASH's optional range; the caller has already validated
# that the range fits inside the file.
function Get-RangeHash([string]$p, [int64]$offset, [int64]$length) {
	$sha = [System.Security.Cryptography.SHA256]::Create()
	$fs = Open-SharedRead $p
	try {
		if ($offset -gt 0) { [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin) }
		$buf = New-Object byte[] 65536
		$remaining = $length
		while ($remaining -gt 0) {
			# (not [Math]::Min: with an Int32 and an Int64 it binds Min(Int32, Int32),
			# which throws as soon as the count reaches 2 GiB)
			$toRead = if ($remaining -lt $buf.Length) { [int]$remaining } else { $buf.Length }
			$read = $fs.Read($buf, 0, $toRead)
			if ($read -le 0) { break }
			[void]$sha.TransformBlock($buf, 0, $read, $buf, 0)
			$remaining -= $read
		}
		[void]$sha.TransformFinalBlock([byte[]]::new(0), 0, 0)
		return [BitConverter]::ToString($sha.Hash).Replace("-", "").ToLower()
	} finally {
		$fs.Close()
	}
}

# Opens a data file for reading the way a polite reader does: sharing it with
# writers AND deleters. [IO.File]::OpenRead shares only with other readers, so it
# is refused (a sharing violation) for any file another program has open for
# writing - exactly a log that is still being appended to, the file an append
# is for. Reading a file that grows is fine here: every caller reads a byte
# count it already knows.
function Open-SharedRead([string]$p) {
	return [System.IO.File]::Open($p, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
}

# Bytes this user can still write on the volume that holds directory $dir, or
# -1 when that cannot be told (the callers then go on: a disk that cannot be
# measured is no reason to refuse).
function Get-FreeBytes([string]$dir) {
	try {
		if ([string]::IsNullOrEmpty($dir)) { $dir = "." }
		$full = [System.IO.Path]::GetFullPath($dir)
		[uint64]$avail = 0; [uint64]$total = 0; [uint64]$free = 0
		if ([GSTransferDisk]::GetDiskFreeSpaceEx($full, [ref]$avail, [ref]$total, [ref]$free)) { return [int64]$avail }
	} catch { }
	return [int64]-1
}

# True when $bytes more fit on the volume of directory $dir - or when that
# cannot be told. $script:FreeBytes keeps the figure for the message.
$script:FreeBytes = [int64]-1
function Test-SpaceFor([string]$dir, [int64]$bytes) {
	$script:FreeBytes = Get-FreeBytes $dir
	if ($script:FreeBytes -lt 0) { return $true }
	return ($script:FreeBytes -ge $bytes)
}

# Puts the finished staging file $staged in place as $target. An existing target
# is replaced with [IO.File]::Replace - ReplaceFile, one step: if it fails the
# target is exactly as it was. (Move-Item -Force is not that: measured on Windows
# PowerShell 5.1 with the staging file held open, it deleted the target first and
# THEN failed to move - target gone.) A target that is not there is not
# replaced at all: File.Move refuses to overwrite, so a file that appeared
# meanwhile is never clobbered. A read-only target is what Move-Item -Force used to
# replace too: the attribute is cleared for the replace and put back if that
# fails. Where the filesystem has no ReplaceFile (not NTFS) the old Move-Item is the
# fallback - not atomic there. A target that is a symbolic link is replaced as a link:
# ReplaceFile works on the file the link leads to (and not at all on some links), but the
# finished file is meant to take the link's place - the link is deleted (which never
# touches what it points to) and the file moved in. Throws what the OS said.
function Install-StagedFile([string]$staged, [string]$target) {
	if (-not ([System.IO.File]::Exists($target) -or [System.IO.Directory]::Exists($target))) {
		[System.IO.File]::Move($staged, $target)
		return
	}
	$tItem = Get-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue
	if ($null -ne $tItem -and -not $tItem.PSIsContainer -and (Test-IsLink $tItem)) {
		[System.IO.File]::Delete($target)
		[System.IO.File]::Move($staged, $target)
		return
	}
	try {
		[System.IO.File]::Replace($staged, $target, [NullString]::Value)
		return
	} catch {
		$ex = $_.Exception
		while ($null -ne $ex.InnerException) { $ex = $ex.InnerException }
		$win32 = $ex.HResult -band 0xFFFF
		$readOnly = $false
		try { $readOnly = [bool]((Get-Item -LiteralPath $target -Force).Attributes -band [System.IO.FileAttributes]::ReadOnly) } catch { }
		if ($ex -is [System.UnauthorizedAccessException] -and $readOnly) {
			$item = Get-Item -LiteralPath $target -Force
			$item.Attributes = $item.Attributes -bxor [System.IO.FileAttributes]::ReadOnly   # known to be set: this clears it
			try {
				[System.IO.File]::Replace($staged, $target, [NullString]::Value)
				return
			} catch {
				try { $item.Attributes = $item.Attributes -bor [System.IO.FileAttributes]::ReadOnly } catch { }
				throw
			}
		}
		if ($ex -is [System.PlatformNotSupportedException] -or $win32 -eq 1 -or $win32 -eq 50) {
			Move-Item -LiteralPath $staged -Destination $target -Force -ErrorAction Stop
			return
		}
		throw
	}
}

# Byte-oriented line/stream I/O, parameterized over an explicit stream
# instead of closing over a fixed global - shared between server worker
# mode (stdin/stdout of the tunnel) and client mode (the gs-netcat.exe
# subprocess's piped stdin/stdout).
#
# Control lines carry names, so they go through ConvertTo-WireBytes /
# ConvertFrom-WireBytes (see the top of this file): UTF-8, but lossless for
# bytes that aren't well-formed - the POSIX script just passes the bytes its
# filesystem gives it, and a name must come back exactly as it went out.
# (This used to be ASCII, which turned every non-ASCII character in a path
# into "?" in both directions; plain Encoding.UTF8 would still turn every
# *invalid* byte into U+FFFD.)
function Write-Line([System.IO.Stream]$stream, [string]$text) {
	$bytes = ConvertTo-WireBytes ($text + "`n")
	# A peer that has gone away makes the write throw (a broken pipe) - the
	# PowerShell version of bash's SIGPIPE, which would end the script with an
	# unhandled error instead of one of our statuses. Every request is followed
	# by a read, and that is what finds the connection gone and classifies it
	# (Fail-NoReply); a responder whose client has left finds end-of-input.
	try {
		$stream.Write($bytes, 0, $bytes.Length)
		$stream.Flush()
	} catch { }
}

# One line from the peer, without its LF. A line of more than $max bytes (when $max > 0)
# is read to its end, so the next one starts where it should, but not kept: the result is
# "" and $script:LineTooLong is set.
$script:LineTooLong = $false
function Read-Line([System.IO.Stream]$stream, [int]$max = 0) {
	$bytes = New-Object System.Collections.Generic.List[byte]
	$script:LineTooLong = $false
	while ($true) {
		$b = $stream.ReadByte()
		# End of input in the middle of a line is not a line: the peer went away
		# part-way through it (bash's `read` does not hand one over either).
		if ($b -eq -1) { return $null }
		if ($b -eq 10) { break }  # LF
		if ($script:LineTooLong) { continue }
		if ($max -gt 0 -and $bytes.Count -ge $max) {
			$script:LineTooLong = $true
			$bytes.Clear()
			continue
		}
		$bytes.Add([byte]$b)
	}
	if ($script:LineTooLong) { return "" }
	return ConvertFrom-WireBytes $bytes.ToArray()
}

$script:CopiedBytes = 0L
function Copy-ExactBytes([System.IO.Stream]$src, [System.IO.Stream]$dst, [int64]$count) {
	$bufSize = 65536
	$buf = New-Object byte[] $bufSize
	$remaining = $count
	while ($remaining -gt 0) {
		$toRead = if ($remaining -lt $bufSize) { [int]$remaining } else { $bufSize }   # not [Math]::Min: it binds (Int32, Int32) and throws from 2 GiB on
		$n = $src.Read($buf, 0, $toRead)
		if ($n -le 0) { break }
		$dst.Write($buf, 0, $n)
		$remaining -= $n
	}
	$dst.Flush()
	# how many bytes there were (a source that ends early is not an error here: a
	# caller that promised $count of them checks - see Do-Get)
	$script:CopiedBytes = $count - $remaining
}

if (($env:GSTRANSFER_WORKER -ne "1") -and (-not ($stdinIsPipe -and $hasNoConsole))) {
	# ========================================================================
	# Outer mode: either launcher (server, if -Listen) or client. -Listen
	# is the discriminator - everything else about the flags is shared.
	# ========================================================================
	if ($Listen) {
		# --- Server (launcher) mode: become gs-netcat.exe -l, which will
		# later exec a fresh copy of this same script (in worker mode, via
		# -e) for each connection it accepts. ---
		$scriptDir = Split-Path -Parent $PSCommandPath
		$netcatExe = Join-Path $scriptDir "gs-netcat.exe"
		if (-not (Test-Path -LiteralPath $netcatExe -PathType Leaf)) {
			$found = Get-Command "gs-netcat.exe" -ErrorAction SilentlyContinue
			if ($null -eq $found) {
				Fail $ENOENT "gs-netcat.exe not found. Check PATH=?"
			}
			$netcatExe = $found.Source
		}

		$gsncArgs = @("-l")
		if ($Secret) { $gsncArgs += @("-s", $Secret) }
		if ($SecretFile) { $gsncArgs += @("-k", $SecretFile) }
		if ($Tor) { $gsncArgs += "-T" }

		# -e's value is passed verbatim as the raw CreateProcess command
		# line - no extra shell layer - so it has to already be a
		# correctly-quoted Win32 command line, not just a bare path.
		$innerCmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
		$gsncArgs += @("-e", $innerCmd)

		# Scoped to this one listener run: running ./gs-transfer.ps1 directly
		# in an interactive console executes in that SAME PowerShell process
		# (no new process the way bash forking a script would), so setting
		# $env:GSTRANSFER_WORKER here otherwise permanently mutates the
		# calling session's real environment block - every later invocation
		# in that same window would see it still "=1", skip this whole
		# outer-mode block unconditionally (never even checking -Listen),
		# and fall straight into the worker read-loop on the user's actual
		# keyboard. The cleanup has to be in a finally, not just the next
		# statement after `&` - Ctrl+C while the listener is running raises
		# a pipeline-stop that unwinds straight out of the script, skipping
		# any cleanup that isn't guaranteed to run during that unwind; a
		# finally block is - that's the one thing Ctrl+C can't skip.
		$ncExitCode = 0
		$env:GSTRANSFER_WORKER = "1"
		try {
			& $netcatExe @gsncArgs
			$ncExitCode = $LASTEXITCODE
		} catch {
			# Found but couldn't be started (not a valid executable, access
			# denied): the errno exec(2) would have given.
			Write-Err "cannot execute ${netcatExe}: $($_.Exception.Message)"
			$ncExitCode = Get-ExecErrno $_.Exception
		} finally {
			Remove-Item Env:\GSTRANSFER_WORKER -ErrorAction SilentlyContinue
		}
		exit $ncExitCode
	}

	# ========================================================================
	# Client mode (default, no -Listen).
	# ========================================================================
	if (-not $Command) {
		Exit-Usage "no command given"
	}
	# Like bash's -t: a whole number of seconds above zero. (Task.Wait takes
	# milliseconds as an int, so about 24 days is the most it can mean.)
	if ($Timeout -lt 1 -or $Timeout -gt 2147483) {
		Exit-Usage "-Timeout needs a whole number of seconds from 1 to 2147483, not '$Timeout'"
	}

	# Usage errors and unusable local operands are settled here, before
	# gs-netcat.exe is started: a typo shouldn't cost a connection attempt
	# (nor the wait in Quit-Client for gs-netcat to wind down). Nothing below
	# needs to check these again.
	# How many operands there are (a bare -1 given to ls at a prompt is a number to PowerShell,
	# so it arrives as an operand: it is the option, not one).
	$operandCount = @($PSBoundParameters.Keys | Where-Object { $_ -ceq "Arg1" -or $_ -ceq "Arg2" }).Count
	if ($null -ne $ExtraArgs) { $operandCount += @($ExtraArgs).Count }
	if ($Command -ieq "ls" -and ($Arg1 -ceq "-1" -or $Arg2 -ceq "-1")) { $operandCount-- }
	# "~" or "~/..." names the home directory for a PowerShell user, and the provider cmdlets
	# below take it so while the .NET calls that open the files do not: say it once, here, for the
	# local operands (put's source, get's destination). The remote side's "~" is an ordinary name.
	$localHome = (Get-PSProvider -PSProvider FileSystem).Home
	if (-not [string]::IsNullOrEmpty($localHome)) {
		if ($Command -ieq "put" -and -not [string]::IsNullOrEmpty($Arg1)) { $Arg1 = Expand-LocalTilde $Arg1 $localHome }
		if ($Command -ieq "get" -and -not [string]::IsNullOrEmpty($Arg2)) { $Arg2 = Expand-LocalTilde $Arg2 $localHome }
	}
	if ($All -and $Command -ine "ls") { Exit-Usage "-All (-a) lists the names that start with a dot: it is for ls only" }
	switch ($Command) {
		"ls" {
			if ($operandCount -gt 1) { Exit-Usage "ls takes one path or glob, not $operandCount (a glob lists many files)" }
		}
		"pwd" {
			if ($operandCount -gt 0) { Exit-Usage "pwd takes no arguments, not $operandCount" }
		}
		"get" {
			if ([string]::IsNullOrEmpty($Arg1)) { Exit-Usage "get requires a remote path" }
			if ($operandCount -gt 2) { Exit-Usage "get takes a remote path and an optional local path, not $operandCount arguments (a glob gets many files)" }
		}
		"put" {
			if ([string]::IsNullOrEmpty($Arg1)) { Exit-Usage "put requires a local path" }
			if ($operandCount -gt 2) { Exit-Usage "put takes a local path and an optional remote path, not $operandCount arguments" }
			if (-not (Test-Path -LiteralPath $Arg1)) { Fail $ENOENT "no such file or directory: $Arg1" }
			# -Recursive on a directory recurses; anything else has to be a plain file.
			if (-not ($Recursive -and (Test-Path -LiteralPath $Arg1 -PathType Container)) -and
					-not (Test-Path -LiteralPath $Arg1 -PathType Leaf)) {
				if (Test-Path -LiteralPath $Arg1 -PathType Container) { Fail $EISDIR "$Arg1 is a directory (use put -Recursive to send a directory)" }
				Fail $EINVAL "not a regular file: $Arg1"
			}
		}
		"mkdir" {
			if ([string]::IsNullOrEmpty($Arg1)) { Exit-Usage "mkdir requires a remote path" }
			if ($operandCount -ne 1) { Exit-Usage "mkdir takes one remote path, not $operandCount" }
		}
		"hash" {
			if ([string]::IsNullOrEmpty($Arg1)) { Exit-Usage "hash requires a remote path or glob" }
			if ($operandCount -ne 1) { Exit-Usage "hash takes one path or glob, not $operandCount (a glob hashes many files)" }
		}
		"stat" {
			if ($operandCount -gt 2) { Exit-Usage "stat takes a path and an optional expected size, not $operandCount arguments" }
			if ($Arg2 -and $Arg2 -cnotmatch '^[0-9]{1,18}$') { Exit-Usage "stat's expected size must be a whole number of bytes (at most 18 digits), not '$Arg2'" }
		}
		default { Exit-Usage "unknown command: $Command" }
	}

	$scriptDir = Split-Path -Parent $PSCommandPath
	$netcatExe = Join-Path $scriptDir "gs-netcat.exe"
	if (-not (Test-Path -LiteralPath $netcatExe -PathType Leaf)) {
		$found = Get-Command "gs-netcat.exe" -ErrorAction SilentlyContinue
		if ($null -eq $found) {
			Fail $ENOENT "gs-netcat.exe not found. Check PATH=?"
		}
		$netcatExe = $found.Source
	}

	$gsncArgs = @()
	if ($Secret) { $gsncArgs += @("-s", $Secret) }
	if ($SecretFile) { $gsncArgs += @("-k", $SecretFile) }
	if ($Tor) { $gsncArgs += "-T" }

	$psi = New-Object System.Diagnostics.ProcessStartInfo
	$psi.FileName = $netcatExe
	# Built as a single pre-quoted command-line string, not .ArgumentList -
	# that property is absent on older Windows PowerShell/.NET Framework
	# combinations (returns $null instead of throwing, which is why a
	# missing one surfaces as "cannot call a method on a null-valued
	# expression" rather than a clearer "property not found").
	$psi.Arguments = ($gsncArgs | ForEach-Object {
		$escaped = $_ -replace '"', '\"'
		if ($escaped -eq "" -or $escaped -match '\s') { '"' + $escaped + '"' } else { $escaped }
	}) -join " "
	$psi.RedirectStandardInput = $true
	$psi.RedirectStandardOutput = $true
	$psi.UseShellExecute = $false
	try {
		$gsncProc = [System.Diagnostics.Process]::Start($psi)
	} catch {
		Fail (Get-ExecErrno $_.Exception) "cannot execute ${netcatExe}: $($_.Exception.Message)"
	}
	$script:NcProc = $gsncProc   # Get-NetFailure asks it how it ended

	# .BaseStream on both - raw bytes, same rationale as the module header
	# comment (never the StreamReader/StreamWriter text wrappers).
	$clientIn = $gsncProc.StandardOutput.BaseStream
	$clientOut = $gsncProc.StandardInput.BaseStream

	function Quit-Client {
		# A data timeout declares the connection dead: the peer has stopped reading,
		# gs-netcat's input can be full, and then even a 5-byte write would not
		# return (a write has no timeout of its own). Nobody could read a QUIT, so
		# there is none - gs-netcat is simply ended.
		if ($script:DataTimedOut -or $script:NoQuit) {
			try { $gsncProc.Kill() } catch { }
			return
		}
		try {
			Write-Line $clientOut "QUIT"
		} catch { }
		if (-not $gsncProc.WaitForExit(3000)) {
			# Kill this exact process - never by image name (a shared-
			# machine "taskkill by name" mistake took down unrelated
			# processes earlier in this project; this only ever targets
			# the specific process this script itself just spawned).
			try { $gsncProc.Kill() } catch { }
		}
	}

	# Why a name that came from the responder can't become a local file name
	# as it stands - $null if it can. A backslash is Windows' own separator
	# (the name would not be one name at all, and "..\x" would walk out of the
	# destination); everything else is put to Windows itself (Get-NameRefusal):
	# no list of ours decides what this filesystem may hold.
	function Get-LocalNameRefusal([string]$name) {
		if ($name.Contains('\')) {
			return [PSCustomObject]@{ Why = "contains '\', which is Windows' path separator, so it is not one name here"; Code = $EINVAL }
		}
		return Get-NameRefusal $name
	}

	# A name that came from the responder is about to become a local file
	# name: if Windows would not store it as it stands, say so and say how to
	# get the file anyway, instead of letting it be refused obscurely or - for
	# a trailing dot or space - quietly stored under a different name.
	function Assert-StorableName([string]$name, [string]$remote) {
		$r = Get-LocalNameRefusal $name
		if ($null -ne $r) {
			Fail $r.Code "cannot store '$name' (from $remote) on this filesystem: it $($r.Why) - name it yourself: get <remote> <local>"
		}
	}

	# The destination the user named is put to Windows the same way (its last component: a
	# device name such as nul or con.txt would discard the data or fail after the whole
	# download, a trailing dot or space would be stored under another name).
	function Assert-StorableDestination([string]$dest) {
		$leaf = $dest.TrimEnd('\', '/')
		$leaf = $leaf.Substring($leaf.LastIndexOfAny([char[]]@('\', '/')) + 1)
		$r = Get-NameRefusal $leaf
		if ($null -ne $r) {
			Fail $r.Code "cannot store '$dest' on this filesystem: its name '$leaf' $($r.Why)"
		}
	}

	# While several files are being fetched (a glob, -Recursive) a name the
	# local filesystem can't hold is a fact about that one file, not about the
	# transfer: it is skipped and counted, the run goes on, and it ends with
	# the first refusal's errno. Anything else (a full disk, permissions)
	# stays fatal, and so does every failure of a single-file get, which is
	# what Assert-StorableName is for.
	$script:MultiGet = $false
	$script:SkippedCount = 0
	$script:SkippedSeen = @{}
	$script:RunCode = 0
	function Add-SkippedName([string]$key, [string]$remote, [string]$what, [int]$code) {
		if ($script:SkippedSeen.ContainsKey($key)) { return }   # one report per refused name, however many files hang off it
		$script:SkippedSeen[$key] = $true
		Write-Err "skipping ${remote}: this filesystem can't hold the name $what"
		$script:SkippedCount++
		if ($script:RunCode -eq 0) { $script:RunCode = $code }
	}

	# A file the existing-target rules do not allow to be replaced (it exists and
	# differs, or its finished copy is held back). One named file ends the run with
	# EEXIST. In a run of several (get -Recursive, a glob, put -Recursive:
	# $script:MultiRun) it is a fact about that one file: it is reported, counted,
	# and the run goes on; the run ends with a summary and the status of the first
	# file that failed ($script:RunCode), so what was refused is never lost among
	# the files that were copied.
	$script:MultiRun = $false
	$script:RefusedCount = 0
	function Stop-OrCountRefusal([string]$message) {
		if ($script:MultiRun) {
			Write-Err $message
			$script:RefusedCount++
			if ($script:RunCode -eq 0) { $script:RunCode = $EEXIST }
			return
		}
		Fail $EEXIST $message
	}
	# True if every component of remote-relative $relPath can be stored;
	# otherwise records the refusal and returns $false (the caller skips).
	function Test-StorableOrSkip([string]$relPath, [string]$remote) {
		$soFar = ""
		foreach ($seg in $relPath.Split("/")) {
			$soFar = if ($soFar) { "$soFar/$seg" } else { $seg }
			$r = Get-LocalNameRefusal $seg
			if ($null -ne $r) {
				Add-SkippedName $soFar $remote "'$seg': it $($r.Why)" $r.Code
				return $false
			}
		}
		return $true
	}

	# Creates $path (and any missing parents) as a local directory, or exits
	# with the errno for why not. [IO.Directory]::CreateDirectory rather than
	# New-Item -Path, which would read [ ] * ? in a name as wildcards. If
	# $remote is given (the directory is for that remote file) and a
	# multi-file get is running, a *name* the filesystem refuses (too long,
	# invalid) skips that file instead - returns $false, having recorded it.
	function New-LocalDirectory([string]$path, [string]$remote = "") {
		try {
			[void][System.IO.Directory]::CreateDirectory($path)
		} catch {
			$code = Get-LocalErrno $_.Exception
			# .NET says "already exists" both when $path itself is a file (what
			# mkdir calls "File exists") and when an *ancestor* is (what mkdir
			# calls "Not a directory"); tell them apart the way the OS would, so
			# both clients report the same errno for the same situation.
			if ($code -eq $EEXIST -and -not (Test-Path -LiteralPath $path -PathType Leaf)) { $code = $ENOTDIR }
			if ($script:MultiGet -and $remote -and ($code -eq $EINVAL -or $code -eq $ENAMETOOLONG -or $code -eq $EILSEQ)) {
				Add-SkippedName $path $remote "(cannot create $path): $($_.Exception.Message)" $code
				return $false
			}
			Fail $code "cannot create directory ${path}: $($_.Exception.Message)"
		}
		return $true
	}

	# Bytes -> "118KB"/"3.4MB" style (IEC units).
	function Format-HumanSize([int64]$n) {
		$units = @("B", "KB", "MB", "GB", "TB")
		$val = [double]$n
		$i = 0
		while ($val -ge 1024 -and $i -lt $units.Length - 1) { $val /= 1024; $i++ }
		if ($i -eq 0) { return "$n B" }
		return ("{0:N1}{1}" -f $val, $units[$i])
	}

	# Unix epoch -> "2026-11-02 14:30" style, local time.
	function Format-HumanDate([int64]$epoch) {
		return [DateTimeOffset]::FromUnixTimeSeconds($epoch).ToLocalTime().ToString("yyyy-MM-dd HH:mm")
	}

	# Reads one control line bounded by $Timeout seconds - the ReadAsync +
	# Task.Wait(ms) pattern is the .NET equivalent of bash's `read -t`:
	# each byte-read is given its own bounded wait, so a responder that
	# never answers (crash, protocol mismatch, dead connection) can't leave
	# this blocked forever. Returns $null on timeout/EOF, and says which in
	# $script:ReadTimedOut (a stall versus the connection ending, to
	# Fail-NoReply). A line read at all means the responder has answered us:
	# $script:Connected, which decides what a later failure is called.
	function Read-LineTimeout([System.IO.Stream]$stream, [int]$timeoutSec) {
		$bytes = New-Object System.Collections.Generic.List[byte]
		$buf = New-Object byte[] 1
		$script:ReadTimedOut = $false
		while ($true) {
			# Wait() rethrows if the read itself faulted (the pipe broke): the
			# connection ended, the same outcome as end-of-file.
			try {
				$task = $stream.ReadAsync($buf, 0, 1)
				if (-not $task.Wait($timeoutSec * 1000)) { $script:ReadTimedOut = $true; return $null }
				$n = $task.Result
			} catch {
				return $null
			}
			# End of input in the middle of a line is not a reply: a connection that
			# dropped part-way through "OK 1234567890" must not be read as "OK 12".
			if ($n -eq 0) { return $null }
			if ($buf[0] -eq 10) { break }
			$bytes.Add($buf[0])
		}
		$script:Connected = $true
		return ConvertFrom-WireBytes $bytes.ToArray()
	}

	# Set by the two data-phase helpers below: did the last one fail because
	# the connection stalled (ETIMEDOUT) rather than ended (ECONNRESET)?
	$script:DataTimedOut = $false

	# Receive-direction counterpart of Copy-ExactBytes, bounded by
	# $timeoutSec per read instead of running unbounded: the timeout is how
	# long the connection may stand still, not how long the transfer may take
	# (the POSIX client gets the same from timing each chunk of its data phase).
	# Returns $false (instead of throwing) on timeout/short-read so
	# callers can leave a partial in place for a later resume.
	# $meterBase, when given (>= 0), draws the progress meter, counting from
	# that many bytes already there (a resume's offset); left out, nothing is
	# drawn (the discarding read). The meter is stopped however this ends.
	function Copy-ExactBytesTimeout([System.IO.Stream]$src, [System.IO.Stream]$dst, [int64]$count, [int]$timeoutSec, [int64]$meterBase = -1) {
		$bufSize = 65536
		$buf = New-Object byte[] $bufSize
		$remaining = $count
		$script:DataTimedOut = $false
		if ($meterBase -ge 0) { Start-Progress $meterBase ($meterBase + $count) }
		try {
			while ($remaining -gt 0) {
				$toRead = if ($remaining -lt $bufSize) { [int]$remaining } else { $bufSize }   # not [Math]::Min: it binds (Int32, Int32) and throws from 2 GiB on
				# Wait() rethrows if the read faulted (the connection died) - the
				# same "no more data coming" outcome as a stall. The write below is
				# deliberately NOT guarded: a failure there is the local file, and
				# the caller tells that apart from a network failure.
				try {
					$task = $src.ReadAsync($buf, 0, $toRead)
					if (-not $task.Wait($timeoutSec * 1000)) { $script:DataTimedOut = $true; return $false }
					$n = $task.Result
				} catch {
					return $false
				}
				if ($n -le 0) { return $false }
				$dst.Write($buf, 0, $n)
				$remaining -= $n
				if ($script:ProgOn) { Update-Progress ($meterBase + $count - $remaining) }
			}
			$dst.Flush()
			return $true
		} finally {
			Stop-Progress
		}
	}

	# Send-direction counterpart - the same bound per write, in case the far
	# end stops draining mid-transfer: DATA_TIMEOUT is how long the
	# connection may stand still, not how long the transfer may take.
	# $script:SentBytes is left holding how many bytes' worth of writes
	# *completed* when this returns (the caller resets it first). On a
	# failure that is only a rough figure for what the far end actually
	# kept - a failed write can be partly delivered, and completed ones
	# may not all have arrived - which is why the interrupted-transfer
	# summary points at `stat <remote> <size>` for the real number.
	# $meterBase, when given (>= 0), draws the progress meter, counting from
	# that many bytes already there (a resume's offset); the meter is stopped
	# however this ends.
	function Send-ExactBytesTimeout([System.IO.Stream]$src, [System.IO.Stream]$dst, [int64]$count, [int]$timeoutSec, [int64]$meterBase = -1) {
		$bufSize = 65536
		$buf = New-Object byte[] $bufSize
		$remaining = $count
		$script:DataTimedOut = $false
		$script:SourceShort = $false
		if ($meterBase -ge 0) { Start-Progress $meterBase ($meterBase + $count) }
		try {
			while ($remaining -gt 0) {
				$toRead = if ($remaining -lt $bufSize) { [int]$remaining } else { $bufSize }   # not [Math]::Min: it binds (Int32, Int32) and throws from 2 GiB on
				$n = $src.Read($buf, 0, $toRead)
				if ($n -le 0) { break }
				# Wait() rethrows if the write faulted (a broken pipe, i.e. the
				# connection died) - same "couldn't send" outcome as a timeout,
				# not an unhandled error, so the caller's interrupted-transfer
				# summary still runs.
				try {
					$task = $dst.WriteAsync($buf, 0, $n)
					if (-not $task.Wait($timeoutSec * 1000)) { $script:DataTimedOut = $true; return $false }
				} catch {
					return $false
				}
				$script:SentBytes += $n
				$remaining -= $n
				if ($script:ProgOn) { Update-Progress ($meterBase + $count - $remaining) }
			}
			$dst.Flush()
			# A source that ends before the announced count (a file truncated under the
			# transfer) is a failure, not a complete send: the far end would wait for the
			# rest until the data timeout.
			if ($remaining -gt 0) { $script:SourceShort = $true; return $false }
			return $true
		} finally {
			Stop-Progress
		}
	}

	# Joins a wire-format remote path, collapsing a "." (or empty) base
	# so the result doesn't carry an ugly "./" prefix. A base that ends in "/"
	# ("sub/" - ls dir/ means the directory's contents) doesn't get the slash
	# doubled: the responder refuses an empty path component, so a printed
	# "sub//x" could never be asked for again.
	function Join-RemotePath([string]$base, [string]$name) {
		$base = $base.TrimEnd('/')
		if ([string]::IsNullOrEmpty($base) -or $base -eq ".") { return $name }
		return "$base/$name"
	}

	# Last component of a wire-format (forward-slash) remote path. Not
	# Split-Path: it reads a leading single-letter "x:" as a drive ("c:log"
	# has the leaf "log"), and a remote name may well contain a colon - the
	# name would then lose its front *before* anything could check it.
	function Get-RemoteLeaf([string]$path) {
		$p = $path.TrimEnd('/')
		return $p.Substring($p.LastIndexOf('/') + 1)
	}

	# rsync -r trailing-slash semantics: if $src ends with / or \, its own
	# contents land directly in $destRoot; otherwise $src's basename is
	# appended as an extra destination directory level. -RemoteOutput
	# picks forward-slash joining (wire-format remote paths, used by
	# `put -r`, whose source is a local path) vs native Join-Path (local
	# filesystem paths, used by `get -r`, whose source is a remote one).
	function Get-EffectiveDest([string]$src, [string]$destRoot, [switch]$RemoteOutput) {
		if ([string]::IsNullOrEmpty($destRoot)) {
			$destRoot = "."
		} elseif ($RemoteOutput) {
			$destRoot = $destRoot.TrimEnd('/')
		} else {
			$destRoot = $destRoot.TrimEnd('\', '/')
		}
		if ($src.EndsWith("/") -or $src.EndsWith("\")) { return $destRoot }
		$base = if ($RemoteOutput) { Split-Path -Leaf ($src.TrimEnd('/', '\')) } else { Get-RemoteLeaf $src }
		if ($destRoot -eq ".") { return $base }
		if ($RemoteOutput) { return "$destRoot/$base" }
		return (Join-Path $destRoot $base)
	}

	function Write-ListingLine([string]$type, [int64]$size, [int64]$mtime, [string]$name) {
		$dateStr = Format-HumanDate $mtime
		if ($type -eq "D") {
			Write-Out ("{0,-10}  {1,-16}  {2}/" -f "-", $dateStr, "$name")
		} else {
			Write-Out ("{0,-10}  {1,-16}  {2}" -f (Format-HumanSize $size), $dateStr, "$name")
		}
	}

	# -FullPath's "no columns, just the path" renderer - the point is a
	# clean, one-path-per-line list that's safe to capture/redirect and
	# reuse later, matching real bash `ls -1`'s own bare-name-per-line
	# output (just using the full server-relative path instead of a bare
	# name, since gs-transfer's glob/recursive listings can span multiple
	# directories where a bare name alone would be ambiguous). Applies
	# uniformly to every listing path - plain, glob, and recursive - not
	# just the plain case.
	function Write-PathOnlyLine([string]$type, [int64]$size, [int64]$mtime, [string]$name) {
		Write-Out $name
	}

	# True if $path contains a glob metacharacter (* or ?) anywhere - the
	# trigger for glob matching in ls/get. Accepted tradeoff, same one
	# every shell glob already makes: a real remote filename literally
	# containing * or ? can no longer be fetched by exact name.
	# True if $path contains an *unescaped* glob metacharacter (*, ?,
	# [, or {) anywhere - the trigger for glob matching in ls/get. A
	# backslash escapes the very next character unconditionally (bash's
	# own rule, not just before a special char), so an escaped "\*" etc.
	# never counts. Deliberately conservative about [ and {: even a
	# malformed one (no matching close, or otherwise unparseable) still
	# triggers "treat as glob" here - ConvertTo-GlobRegexBody below
	# degrades a malformed one back to a literal character anyway, so
	# at worst this costs an unnecessary LIST/RECURSE round trip for
	# what turns out to be an exact match, never an incorrect result.
	function Test-IsGlob([string]$path) {
		$i = 0; $n = $path.Length
		while ($i -lt $n) {
			$c = $path.Substring($i, 1)
			if ($c -eq '\' -and ($i + 1) -lt $n) { $i += 2; continue }
			if ($c -in @('*', '?', '[', '{')) { return $true }
			$i++
		}
		return $false
	}

	# Strips backslash-escapes from a path that Test-IsGlob already said
	# isn't a glob at all - a user may still type e.g. "weird\*file" to
	# be unambiguous about a literal special character even when the
	# path as a whole has no real wildcard elsewhere, and that escaping
	# backslash must never reach the wire: it belongs to the pattern
	# language, not to the name (a name that really contains a backslash
	# is written "\\" here, and goes out as one backslash), so every
	# non-glob path ls/get actually sends - plain or -Recursive - runs
	# through this first.
	function Remove-GlobEscapes([string]$path) {
		$out = ""
		$i = 0; $n = $path.Length
		while ($i -lt $n) {
			$c = $path.Substring($i, 1)
			if ($c -eq '\' -and ($i + 1) -lt $n) {
				$out += $path.Substring($i + 1, 1)
				$i += 2
				continue
			}
			$out += $c
			$i++
		}
		return $out
	}

	# Splits $pattern into .Prefix (literal segments before the first
	# wildcard segment, "." if none) and .Suffix (that segment through
	# the end) - see docs/gs-transfer-client-plan.md (kept local, not
	# part of this repo) for the full design. Only ever called after
	# Test-IsGlob confirms a wildcard exists somewhere. Per-segment
	# wildcard test reuses Test-IsGlob directly, so escaping stays
	# consistent between "where does the literal prefix end" and "is
	# this a glob at all".
	# .Prefix is a path as the responder knows it - the pattern's own backslash
	# escapes are removed ("br\{1\}/*" -> "br{1}"), they are not part of any name.
	# .ListDir is how to LIST what is inside it: "sub/", because a bare "sub" lists
	# the entry for the directory itself (PROTOCOL.md's LIST); "." when there is no
	# prefix.
	function Split-GlobPattern([string]$pattern) {
		$segs = $pattern.Split('/')
		$i = 0
		$prefixParts = @()
		while ($i -lt $segs.Length) {
			if (Test-IsGlob $segs[$i]) { break }
			$prefixParts += (Remove-GlobEscapes $segs[$i])
			$i++
		}
		$prefix = if ($prefixParts.Length -eq 0) { "." } else { $prefixParts -join '/' }
		$listDir = if ($prefixParts.Length -eq 0) { "." } else { "$prefix/" }
		$suffix = ($segs[$i..($segs.Length - 1)]) -join '/'
		return [PSCustomObject]@{ Prefix = $prefix; ListDir = $listDir; Suffix = $suffix }
	}

	# Splits $s on unescaped "," into a list of alternative substrings -
	# an escaped comma (\,) stays part of its own alternative untouched,
	# so the recursive ConvertTo-GlobRegexBody call on that alternative
	# is what actually interprets the escape.
	function Split-GlobCommas([string]$s) {
		$alts = New-Object System.Collections.Generic.List[string]
		$i = 0; $n = $s.Length; $cur = ""
		while ($i -lt $n) {
			$c = $s.Substring($i, 1)
			if ($c -eq '\' -and ($i + 1) -lt $n) { $cur += $s.Substring($i, 2); $i += 2; continue }
			if ($c -eq ',') { $alts.Add($cur); $cur = ""; $i++; continue }
			$cur += $c; $i++
		}
		$alts.Add($cur)
		return $alts
	}

	# Parses $inner as a brace sequence expression ("x..y" or
	# "x..y..incr") into a list of literal terms, or $null if it isn't
	# one - bash's own rule: x and y must be the same type (both integer
	# or both a single letter); if either has a leading zero, every
	# generated term is zero-padded to match the widest of the two; the
	# default increment is 1 (direction inferred from x <= y), an
	# explicit increment's magnitude is used with the inferred direction
	# (not replicating bash's exact behavior for a *given* increment
	# whose sign already contradicts the x/y direction - vanishingly
	# rare, not worth chasing).
	function Get-GlobBraceSequenceTerms([string]$inner) {
		$m = [regex]::Match($inner, '^(-?[0-9]+|[A-Za-z])\.\.(-?[0-9]+|[A-Za-z])(\.\.(-?[0-9]+))?$')
		if (-not $m.Success) { return $null }
		$x = $m.Groups[1].Value
		$y = $m.Groups[2].Value
		$incrRaw = $m.Groups[4].Value
		$terms = New-Object System.Collections.Generic.List[string]
		if ($x -match '^-?[0-9]+$') {
			if ($y -notmatch '^-?[0-9]+$') { return $null }
			$xa = $x.TrimStart('-')
			$ya = $y.TrimStart('-')
			$width = 0
			if (($xa.StartsWith("0") -and $xa.Length -gt 1) -or ($ya.StartsWith("0") -and $ya.Length -gt 1)) {
				$width = [Math]::Max($xa.Length, $ya.Length)
			}
			$xNum = [int64]$xa; if ($x.StartsWith("-")) { $xNum = -$xNum }
			$yNum = [int64]$ya; if ($y.StartsWith("-")) { $yNum = -$yNum }
			$incr = 1
			if ($incrRaw) { $incr = [int64]($incrRaw.TrimStart('-')) }
			if ($incr -eq 0) { $incr = 1 }
			$step = if ($xNum -le $yNum) { $incr } else { -$incr }
			$i = $xNum
			while ($true) {
				if ($step -gt 0 -and $i -gt $yNum) { break }
				if ($step -lt 0 -and $i -lt $yNum) { break }
				$neg = $i -lt 0
				$term = [Math]::Abs($i).ToString()
				while ($width -gt 0 -and $term.Length -lt $width) { $term = "0$term" }
				if ($neg) { $term = "-$term" }
				$terms.Add($term)
				$i += $step
			}
		} else {
			if ($x -notmatch '^[A-Za-z]$' -or $y -notmatch '^[A-Za-z]$') { return $null }
			$xo = [int][char]$x
			$yo = [int][char]$y
			$stepc = 1
			if ($incrRaw) { $stepc = [int]($incrRaw.TrimStart('-')) }
			if ($stepc -eq 0) { $stepc = 1 }
			$step = if ($xo -le $yo) { $stepc } else { -$stepc }
			$co = $xo
			while ($true) {
				if ($step -gt 0 -and $co -gt $yo) { break }
				if ($step -lt 0 -and $co -lt $yo) { break }
				$terms.Add([char]$co)
				$co += $step
			}
		}
		return $terms
	}

	# Translates $pattern (a glob suffix - see Split-GlobPattern) into a
	# .NET regex body (no anchors - ConvertTo-GlobRegex below adds
	# ^...$ at the top level; recursive calls for brace alternatives
	# call this directly to get just the body). * -> [^/]*, ? -> [^/],
	# **/ -> zero-or-more whole segments ((.*/)?) - makes **/*.txt
	# match both readme.txt (root) and a/b/readme.txt (any depth) -
	# bare ** (no following /) -> .*, everything else escaped via
	# [regex]::Escape. Known, accepted asymmetry: a *trailing* bare **
	# with nothing after it (photos/**) falls through to the generic .*
	# branch rather than getting the same "optional" treatment - not
	# worth special-casing for a pattern shape nobody asked for.
	#
	# \X escapes the very next character unconditionally, not just
	# before a special one - the escaping backslash is discarded, same
	# rule bash itself uses.
	#
	# [...] bracket expressions translate almost verbatim - .NET regex
	# already supports the same plain set/range/negation syntax bash's
	# own bracket expressions use. Only normalization needed: bash
	# accepts *either* "!" or "^" for negation, .NET only recognizes
	# "^". A "]" immediately after "[" or after a leading "!"/"^" is a
	# literal member of the set, not the closing bracket (bash's own
	# rule). No matching "]" at all -> malformed, falls through to a
	# literal "\[" (matches bash's "incorrectly formed... left
	# unchanged" philosophy). No POSIX named-class ([:alpha:] etc.)
	# support - a literal "[:" sequence just becomes ordinary
	# bracket-set characters in the output, a known, accepted quirk
	# rather than an error.
	#
	# {...} brace expansion - one, non-nested, same-segment group per
	# pattern (no "/" inside an alternative - that would need a
	# different prefix/suffix per alternative, which is exactly the
	# rearchitecture this design deliberately avoids). No matching "}",
	# or a "/" inside -> malformed, same literal "\{" fallback as a bad
	# bracket. Comma-list alternatives (Split-GlobCommas) and sequence
	# expressions (Get-GlobBraceSequenceTerms) are the two recognized
	# forms - neither -> malformed, same fallback. Each alternative/term
	# is recursively run back through this same function (so
	# "*.{txt,log}" or "img{1,[2-4]}.png" work - an alternative can
	# itself contain "*"/"?"/"[...]", just not another "{...}" or a
	# "/"), joined with "|". .NET regex actually tolerates an empty
	# alternative inside a group ("(|txt)"), but POSIX ERE (bash's own
	# [[ =~ ]] engine) does not - to keep both clients' behavior
	# identical rather than quietly diverging, an empty alternative
	# (e.g. "{,txt}") is handled the same way on both sides: it makes
	# the whole group optional over the remaining ones ("(txt)?"); if
	# every alternative was empty, the group contributes nothing at all.
	# A glob's "?" and "[!...]" mean one *character*, and in a .NET regex a
	# "." or a [^x] is one UTF-16 code unit - so on an emoji (a surrogate
	# pair) "?" would match half of it and "caf?" would then fail. GlobChar is
	# any one character but "/": a surrogate pair, or any single unit (which
	# includes the lone surrogates ConvertFrom-WireBytes uses for stray bytes,
	# so one stray byte is one character).
	# A leading dot: a dot that starts a name (or a path component) is matched only by a dot
	# written at the start of the pattern's component, as in a shell - * ? [...] and ** do
	# not match it, so "*.txt" does not match ".txt" while ".*" and ".*.txt" do. Test-GlobName
	# swaps such a dot in the name for a NUL while the name is matched (unless ls -All asked
	# for dotglob); no wildcard below matches a NUL (the [^...\x00] classes, GlobChar), and
	# "$start" - true for a whole pattern, after a "/", and for the alternatives of a brace
	# group that begins a component - lets a literal dot there match it too ("[.\x00]";
	# elsewhere a literal dot is "\.").
	$script:SurrogatePair = '[\uD800-\uDBFF][\uDC00-\uDFFF]'
	# The single-unit alternative must never take one half of a pair (or the
	# regex could match "??" against one emoji, half each): not at the start of
	# a pair, and not a low surrogate that follows a high one.
	$script:NotHalfAPair = '(?![\uD800-\uDBFF][\uDC00-\uDFFF])(?!(?<=[\uD800-\uDBFF])[\uDC00-\uDFFF])'
	$script:GlobChar = "(?:$script:SurrogatePair|$script:NotHalfAPair[^/\x00])"

	# The regex for the inside of one glob bracket expression ($inner: what
	# sits between "[" and "]"), one whole character wide - or $null for a form
	# it can't express, which the caller then treats as a literal "[" like any
	# other malformed bracket. A plain set or range works as .NET already has
	# it ("!" for negation becomes "^"); what needs help is a set with an
	# astral member (two code units, which a [...] class would take as two
	# members): listed outright in a positive set it becomes an alternation,
	# but negating such a set, or a range ending in one, isn't supported -
	# the same limits as the POSIX script has for non-ASCII members.
	function ConvertTo-GlobBracket([string]$inner) {
		$neg = $false
		if ($inner.StartsWith("!") -or $inner.StartsWith("^")) { $neg = $true; $inner = $inner.Substring(1) }
		$astral = @([regex]::Matches($inner, $script:SurrogatePair) | ForEach-Object { $_.Value })
		if ($astral.Count -eq 0) {
			if ($neg) { return "(?:$script:SurrogatePair|$script:NotHalfAPair[^$inner/\x00])" }
			return "[$inner]"
		}
		if ($neg) { return $null }
		$rest = [regex]::Replace($inner, $script:SurrogatePair, "")
		if ($rest.Length -gt 2 -and $rest.Substring(1, $rest.Length - 2).Contains("-")) { return $null }
		if ($rest.StartsWith("-") -or $rest.EndsWith("-")) { if ($rest.Length -gt 1) { return $null } }
		$parts = New-Object System.Collections.Generic.List[string]
		if ($rest.Length -gt 0) { $parts.Add("[$rest]") }
		foreach ($a in $astral) { $parts.Add([regex]::Escape($a)) }
		return "(?:" + ($parts -join "|") + ")"
	}

	function ConvertTo-GlobRegexBody([string]$pattern, [bool]$start = $true) {
		$out = ""
		$i = 0
		$n = $pattern.Length
		while ($i -lt $n) {
			$c = $pattern.Substring($i, 1)
			if ($c -eq '\' -and ($i + 1) -lt $n) {
				$nc = $pattern.Substring($i + 1, 1)
				if ($nc -eq '.' -and $start) { $out += "[.\x00]" } else { $out += [regex]::Escape($nc) }
				$start = ($nc -eq '/')
				$i += 2
				continue
			}
			if ($c -eq '*' -and $pattern.Substring($i, [Math]::Min(2, $n - $i)) -eq '**') {
				if ($i + 2 -lt $n -and $pattern.Substring($i + 2, 1) -eq '/') {
					$out += "([^\x00]*/)?"
					$start = $true
					$i += 3
				} else {
					$out += "[^\x00]*"
					$start = $false
					$i += 2
				}
				continue
			}
			if ($c -eq '*') { $out += "[^/\x00]*"; $start = $false; $i++; continue }
			if ($c -eq '?') { $out += $script:GlobChar; $start = $false; $i++; continue }
			if ($c -eq '[') {
				$start = $false
				$j = $i + 1; $close = -1
				if ($j -lt $n -and ($pattern.Substring($j, 1) -eq '!' -or $pattern.Substring($j, 1) -eq '^')) { $j++ }
				if ($j -lt $n -and $pattern.Substring($j, 1) -eq ']') { $j++ }
				while ($j -lt $n) {
					if ($pattern.Substring($j, 1) -eq ']') { $close = $j; break }
					$j++
				}
				if ($close -lt 0) { $out += "\["; $i++; continue }
				$inner = $pattern.Substring($i + 1, $close - $i - 1)
				$bracket = ConvertTo-GlobBracket $inner
				if ($null -eq $bracket) { $out += "\["; $i++; continue }
				$out += $bracket
				$i = $close + 1
				continue
			}
			if ($c -eq '{') {
				$groupStart = $start
				$start = $false
				$j = $i + 1; $close = -1
				while ($j -lt $n) {
					$cj = $pattern.Substring($j, 1)
					if ($cj -eq '\' -and ($j + 1) -lt $n) { $j += 2; continue }
					if ($cj -eq '}') { $close = $j; break }
					$j++
				}
				$inner = ""; $hasSlash = $false
				if ($close -ge 0) {
					$inner = $pattern.Substring($i + 1, $close - $i - 1)
					$hasSlash = $inner.Contains('/')
				}
				if ($close -lt 0 -or $hasSlash) { $out += "\{"; $i++; continue }
				$subRegexes = New-Object System.Collections.Generic.List[string]
				$matched = $false
				if ($inner.Contains(',')) {
					$alts = Split-GlobCommas $inner
					foreach ($alt in $alts) { $subRegexes.Add((ConvertTo-GlobRegexBody $alt $groupStart)) }
					$matched = $true
				} else {
					$terms = Get-GlobBraceSequenceTerms $inner
					if ($null -ne $terms) {
						foreach ($term in $terms) { $subRegexes.Add((ConvertTo-GlobRegexBody $term $groupStart)) }
						$matched = $true
					}
				}
				if (-not $matched) { $out += "\{"; $i++; continue }
				$nonempty = New-Object System.Collections.Generic.List[string]
				$hasEmpty = $false
				foreach ($sr in $subRegexes) {
					if ([string]::IsNullOrEmpty($sr)) { $hasEmpty = $true } else { $nonempty.Add($sr) }
				}
				if ($nonempty.Count -gt 0) {
					$joined = [string]::Join("|", $nonempty)
					if ($hasEmpty) { $out += "($joined)?" } else { $out += "($joined)" }
				}
				if ($hasEmpty) { $start = $groupStart }
				$i = $close + 1
				continue
			}
			if ($c -eq '.' -and $start) { $out += "[.\x00]" } else { $out += [regex]::Escape($c) }
			$start = ($c -eq '/')
			$i++
		}
		return $out
	}

	# The whole-name regex for a glob suffix. Callers match it with -cmatch /
	# -cnotmatch: a glob is case-sensitive, as bash's is (and gs-transfer.sh's),
	# and PowerShell's -match is not - "FILE_*" must not find file_1.txt.
	function ConvertTo-GlobRegex([string]$suffix) {
		return "^" + (ConvertTo-GlobRegexBody $suffix) + '$'
	}

	# Does the name (a bare name for a LIST, a relative path for a RECURSE) match the glob
	# regex? Unless ls -All asked for dotglob, a dot that starts the name or a path component
	# is a NUL while it is matched (see ConvertTo-GlobRegexBody): only a dot written at the
	# start of the pattern's component matches it, a wildcard does not.
	function Test-GlobName([string]$name, [string]$regex) {
		if (-not $All -and ($name.StartsWith(".", [StringComparison]::Ordinal) -or $name.Contains("/."))) {
			$name = [regex]::Replace($name, '(^|/)\.', ('$1' + [string][char]0))
		}
		return ($name -cmatch $regex)
	}

	# True if $suffix (a glob suffix) needs a full recursive walk
	# (RECURSE) rather than a single-level LIST - either it spans
	# multiple segments, or it contains an unescaped "**" anywhere (a
	# bare "**" is itself one segment but still needs the full walk,
	# since it can match any depth). Escape-aware like Test-IsGlob
	# above, so a literal "\*\*" (an actual two-asterisk filename)
	# doesn't get misread as the trigger.
	function Test-GlobIsComplex([string]$suffix) {
		$i = 0; $n = $suffix.Length
		while ($i -lt $n) {
			$c = $suffix.Substring($i, 1)
			if ($c -eq '\' -and ($i + 1) -lt $n) { $i += 2; continue }
			if ($c -eq '/') { return $true }
			if ($c -eq '*' -and $suffix.Substring($i, [Math]::Min(2, $n - $i)) -eq '**') { return $true }
			$i++
		}
		return $false
	}

	# Quotes one request argument for the wire (see PROTOCOL.md's "Quoted
	# arguments"): wrapped in double quotes, with a backslash and a double
	# quote backslash-escaped and a newline/carriage return written as \n /
	# \r. That is what keeps a path from ever being mistaken for the
	# numeric/hash fields after it ("Chapter 1 Notes" vs <maxcount>), and
	# from smuggling a second request line in through an embedded newline.
	# The backslash has to be doubled first, before the others add more.
	function Format-WireArg([string]$s) {
		return '"' + $s.Replace('\', '\\').Replace('"', '\"').Replace("`n", '\n').Replace("`r", '\r') + '"'
	}

	# Shared by Invoke-RemoteWalk (RECURSE) and Invoke-PaginatedList
	# (LIST): sends "<verb> "<path>" <pageSize> ["<cursor>"]" repeatedly,
	# fully draining each page (through END/MORE) before invoking
	# $Callback once per entry - the wire protocol is strictly
	# request/response, and a callback that issues its own request (GET)
	# must never race a still-in-flight page. $Callback receives ($Ctx,
	# type, size, mtime, name) where name is whatever the responder returned
	# verbatim - a bare basename for LIST, a full relpath for RECURSE;
	# Invoke-RemoteWalk below is responsible for translating that into
	# its own callback's richer signature.
	#
	# $Ctx is whatever the callback needs from the caller (a hashtable), handed
	# over as its first argument. A callback is a plain scriptblock, NOT a
	# .GetNewClosure() one: a closure runs in a module of its own, which cannot
	# see this script's functions unless the script runs in the global scope
	# (powershell -File). Run from a prompt (& .\gs-transfer.ps1 ... ls) every
	# closure that called Write-ListingLine or Join-RemotePath failed with "The
	# term ... is not recognized". A plain scriptblock is looked up through the
	# caller's scope chain, which reaches the script's scope either way - and
	# with nothing left to capture from the caller's variables (everything is in
	# $Ctx), nothing in between can shadow what it reads.
	function Invoke-PaginatedRequest([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$verb, [string]$path, [int]$pageSize, [int]$timeoutSec, [scriptblock]$Callback, $Ctx, [bool]$KeepDots = $false) {
		$cursor = $null
		# The responder lists every name. Left out here, unless -All (ls -a) or $KeepDots (a
		# glob: the pattern decides, Test-GlobName): for a RECURSE
		# a name with a component that starts with a dot (a dot name, or anything below
		# one - this tool's own staging files are named so); for a LIST a name that starts
		# with one, and only when what is listed is the inside of a directory ("", "." or
		# "dir/"): given any other path the one entry is the one asked for by name
		# (`ls .hid`), and it is shown whatever it is called. The cursor each page ends
		# with is the responder's, taken as it is.
		$hideDots = ""
		if (-not ($All -or $KeepDots)) {
			if ($verb -ceq "RECURSE") { $hideDots = "anywhere" }
			elseif ($path -eq "" -or $path -ceq "." -or $path.EndsWith("/", [StringComparison]::Ordinal)) { $hideDots = "first" }
		}
		while ($true) {
			# The cursor is the last name of the previous page - free-form
			# text exactly like a path, so it is quoted the same way.
			if ($cursor) {
				Write-Line $outStream "$verb $(Format-WireArg $path) $pageSize $(Format-WireArg $cursor)"
			} else {
				Write-Line $outStream "$verb $(Format-WireArg $path) $pageSize"
			}
			$entries = @()
			$atEnd = $false
			$moreCursor = $null
			while ($true) {
				$line = Read-LineTimeout $inStream $timeoutSec
				if ($null -eq $line) { Fail-NoReply $timeoutSec }
				if ($line -eq "END") { $atEnd = $true; break }
				if ($line.StartsWith("MORE ")) { $moreCursor = $line.Substring(5); break }
				if ($line.StartsWith("ERR ")) { Fail-Server ($line.Substring(4)) "server: $($line.Substring(4)) ($path)" }
				$parts = $line.Split(" ", 4)
				if ($hideDots -ne "" -and ($parts[3].StartsWith(".", [StringComparison]::Ordinal) -or ($hideDots -ceq "anywhere" -and $parts[3].Contains("/.")))) { continue }
				$entries += [PSCustomObject]@{ Type = $parts[0]; Size = [int64]$parts[1]; Mtime = [int64]$parts[2]; Name = $parts[3] }
			}
			foreach ($e in $entries) {
				& $Callback $Ctx $e.Type $e.Size $e.Mtime $e.Name
			}
			if ($atEnd) { break }
			$cursor = $moreCursor
		}
	}

	# Recursively walks $remoteRoot (a directory on the responder) via
	# RECURSE, paginated ($PageSize entries per page - the server does
	# the actual recursion now, this just pages through a flat result
	# stream via Invoke-PaginatedRequest above). Invokes $Callback once
	# per entry found, as:
	#   & $Callback $Ctx <type> <size> <mtime> <relpath> <remoteRoot>
	# where <relpath> is always relative to $remoteRoot and always /-
	# separated, regardless of the responder's own platform.
	function Invoke-RemoteWalk([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$remoteRoot, [int]$timeoutSec, [scriptblock]$Callback, $Ctx, [bool]$KeepDots = $false) {
		# The page callback below gets the caller's callback, the caller's
		# context and the root through its own context - no closure (see
		# Invoke-PaginatedRequest).
		$walk = @{ Callback = $Callback; Ctx = $Ctx; Root = $remoteRoot }
		$inner = {
			param($walk, $type, $size, $mtime, $relpath)
			& $walk.Callback $walk.Ctx $type $size $mtime $relpath $walk.Root
		}
		Invoke-PaginatedRequest $inStream $outStream "RECURSE" $remoteRoot $PageSize $timeoutSec $inner $walk $KeepDots
	}

	# Paginated single-level LIST - one directory's immediate children
	# only (name is already bare, no root/relpath to compute). Used by
	# plain `ls` (no -Recursive, no glob) and the glob "simple case" (a
	# pattern whose suffix can only ever match one level deep, where a
	# full RECURSE would walk an irrelevant subtree for nothing).
	# Invokes $Callback once per entry found, as:
	#   & $Callback $Ctx <type> <size> <mtime> <name>
	function Invoke-PaginatedList([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$dir, [int]$timeoutSec, [scriptblock]$Callback, $Ctx, [bool]$KeepDots = $false) {
		Invoke-PaginatedRequest $inStream $outStream "LIST" $dir $PageSize $timeoutSec $Callback $Ctx $KeepDots
	}

	function Send-RemoteMkdir([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$path, [int]$timeoutSec) {
		Write-Line $outStream "MKDIR $(Format-WireArg $path)"
		$resp = Read-LineTimeout $inStream $timeoutSec
		if ($null -eq $resp) { Fail-NoReply $timeoutSec }
		if ($resp -eq "OK") { return }
		if ($resp.StartsWith("ERR ")) { Fail-Server ($resp.Substring(4)) "server: $($resp.Substring(4)) (mkdir $path)" }
		Fail $EPROTO "unexpected response: $resp"
	}

	# Same as Format-HumanDate, to the second - for the newer/older
	# comparison messages, where a minute-resolution date can show two
	# different mtimes as equal.
	function Format-HumanDateS([int64]$epoch) {
		return [DateTimeOffset]::FromUnixTimeSeconds($epoch).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss")
	}

	# Epoch-seconds mtime of a local file - the same unit/convention STAT
	# reports for the remote side, so the two compare directly.
	function Get-LocalMtime([string]$path) {
		# (-Force on every Get-Item / Get-ChildItem of a data file in this script: without it a
		# file with the Hidden attribute comes back as nothing - an empty file, 0 bytes)
		return [DateTimeOffset]::new((Get-Item -LiteralPath $path -Force).LastWriteTimeUtc, [TimeSpan]::Zero).ToUnixTimeSeconds()
	}

	# Wire-format (forward-slash) staging name of a *remote* target:
	# Get-PartialPath builds it with Join-Path, which would use a
	# backslash on Windows - correct for a local path, wrong to display
	# (or compare) as a remote one.
	function Get-RemotePartialName([string]$remote) {
		# plain string work, same rule as the responder (dirname + the staging
		# leaf): Split-Path would misread a name starting with "x:" as a drive
		$i = $remote.LastIndexOf('/')
		return $remote.Substring(0, $i + 1) + (Get-StagingLeaf $remote.Substring($i + 1))
	}

	# Sends STAT for $path and returns the parsed reply as an object (Type
	# F|D|P, Size, MTime, ATime, BTime, Files, Dirs), or $null on an ERR
	# reply (reason in $script:RemoteErr) - the caller decides whether
	# that's fatal. A timeout/unexpected reply exits, like every other
	# request/response helper here. Read-only: STAT never creates,
	# removes, or touches anything on the responder.
	$script:RemoteErr = ""
	function Get-RemoteStat([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$path, [int]$timeoutSec) {
		$script:RemoteErr = ""
		Write-Line $outStream "STAT $(Format-WireArg $path)"
		$resp = Read-LineTimeout $inStream $timeoutSec
		if ($null -eq $resp) { Fail-NoReply $timeoutSec }
		if ($resp.StartsWith("OK ")) {
			# OK <type> <size> <mtime> <atime> <birthtime> <file_count> <dir_count>
			$f = $resp.Substring(3).Split(" ")
			return [PSCustomObject]@{
				Type = $f[0]; Size = [int64]$f[1]; MTime = [int64]$f[2]
				ATime = [int64]$f[3]; BTime = [int64]$f[4]; Files = $f[5]; Dirs = $f[6]
			}
		}
		if ($resp.StartsWith("ERR ")) { $script:RemoteErr = $resp.Substring(4); return $null }
		Fail $EPROTO "unexpected response: $resp"
	}

	# Whole-file HASH of $path (lowercase hex), or $null on an ERR reply (reason in
	# $script:RemoteErr). Reads the reply with the data timeout, not the short
	# control timeout - the responder has to read the whole file first
	# (PROTOCOL.md's HASH section). Read-only. With $size (>= 0, the size STAT just
	# reported) it is sent in the explicit "0 <size>" range form, so the digest
	# covers exactly that size even if the file grows before the HASH is served
	# (what skipping and resuming need); with -1, in the bare whole-file form - the
	# file as it is when the responder gets to it (what the hash command prints).
	function Get-RemoteHash([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$path, [int64]$size, [int]$dataTimeoutSec) {
		$script:RemoteErr = ""
		if ($size -ge 0) { Write-Line $outStream "HASH $(Format-WireArg $path) 0 $size" } else { Write-Line $outStream "HASH $(Format-WireArg $path)" }
		$resp = Read-LineTimeout $inStream $dataTimeoutSec
		if ($null -eq $resp) { Fail-NoReply $dataTimeoutSec }
		if ($resp.StartsWith("OK ")) { return $resp.Substring(3) }
		if ($resp.StartsWith("ERR ")) { $script:RemoteErr = $resp.Substring(4); return $null }
		Fail $EPROTO "unexpected response: $resp"
	}

	# --- hash: a sha256sum list of remote files --------------------------------
	# `hash [-Recursive] <path-or-glob>` prints "<sha256>  <remote path>" for each file
	# it is given - sha256sum's own format, so the output can be compared with a local
	# copy (or fed to `sha256sum -c` there). Read-only: HASH requests, and
	# STAT/LIST/RECURSE to find the files. A name that holds a backslash or a newline
	# is written the way GNU sha256sum writes it - a leading "\", and "\\" / "\n" for
	# the characters - so a line is always one line; lines end in a plain LF.
	#
	# One file asked for by name: a failure ends the run. Many files (a glob, -Recursive
	# on a directory): a file that cannot be hashed is reported as it happens and
	# counted, the others are still hashed, and the run ends with the first failure's
	# errno. The counters live in the $ctx hashtable (Multi, Files, Failed, Code).
	function Format-HashLine([string]$hex, [string]$name) {
		if ($name.Contains('\') -or $name.Contains("`n")) {
			return '\' + $hex + '  ' + $name.Replace('\', '\\').Replace("`n", '\n')
		}
		return $hex + '  ' + $name
	}

	# While the responder reads a file to hash it - which takes a while for a big one,
	# and says nothing meanwhile - "hashing <path>" shows on stderr: the meter's rules
	# (only on a terminal, not under -Quiet, wiped by Clear-Progress the moment the
	# reply is in), the path as ASCII and cut to fit one line.
	function Show-HashStatus([string]$path) {
		if ($Quiet) { return }
		if (-not (Test-ErrTty)) { return }
		$t = [regex]::Replace("hashing $path", '[^\x20-\x7E]', '?')
		if ($t.Length -gt 60) { $t = $t.Substring(0, 57) + "..." }
		Write-ErrRaw ("`r" + $t)
		$script:ProgLen = $t.Length
	}

	# One file ($path: as the responder knows it). Its line is written the moment its
	# hash is in, so what is done survives an abort.
	function Invoke-HashFile($ctx, [string]$path) {
		$ctx.Files++
		Show-HashStatus $path
		$hex = Get-RemoteHash $ctx.In $ctx.Out $path ([int64]-1) $ctx.DataTimeout
		Clear-Progress
		if ($null -ne $hex) {
			Write-Out (Format-HashLine $hex $path) -Lf
			return
		}
		$why = $script:RemoteErr
		if (-not $ctx.Multi) {
			$hint = ""
			if ((($why -split ' - ', 2)[0]) -ceq "is a directory") { $hint = " - use -Recursive to hash the files in it" }
			Fail-Server $why "server: $why ($path)$hint"
		}
		Write-Err "server: $why ($path)"
		$ctx.Failed++
		if ($ctx.Code -eq 0) { $ctx.Code = Get-ServerErrno $why }
	}

	# What to do about an already-existing, *complete* destination T that a source
	# S is about to be written to (PROTOCOL.md's "Existing target"). The result is
	# $script:ET.Action:
	#   skip      T is identical to S - nothing to do
	#   append    S is larger, not older (mtime, whole seconds), and T is exactly
	#             the first |T| bytes of S (an empty T trivially is): only the tail
	#             is sent
	#   refuse    anything else - the clobber guard; .Reason says which condition
	#             failed (same size but different, S smaller, S older, first bytes
	#             differ)
	#   restart   -Force over what would be refused (or over an identical single
	#             file): transfer from byte 0 into the staging file; T is replaced
	#             when it is done
	# -Force is permission, not a comparison: in a run of several files ($force 2)
	# an identical file is still skipped and an appendable one still appended -
	# only a refusal turns into a restart, so an interrupted run carries on where
	# it stopped; for one named file ($force 1) an identical target is started over
	# too. Timestamps are only ever compared here, between complete files - a
	# partial is validated by content (prefix hash), never by mtime.
	#
	# Two steps, so the hash - which costs a read of both files - is only computed
	# when it can change the answer. Start-ExistingTarget takes sizes and mtimes;
	# when the answer needs the first .Len bytes of both sides compared it leaves
	# .Need = "hash", and the caller compares and calls Complete-ExistingTarget.
	# .TSig (T's size:mtime when the decision was made), .SMTime and .SSize are the
	# caller's notes for the late check and a retry.
	$script:ET = @{ Action = ""; Need = ""; Len = [int64]0; Reason = ""; OnEqual = ""; Force = 0; TSig = ""; SMTime = [int64]0; SSize = [int64]0 }
	function Set-ExistingTargetForce {
		if ($script:ET.Action -eq "refuse" -and $script:ET.Force -ne 0) { $script:ET.Action = "restart" }
	}
	function Start-ExistingTarget([int64]$ssz, [int64]$sm, [int64]$dsz, [int64]$dm, [int]$force) {
		$et = $script:ET
		$et.Force = $force; $et.Action = ""; $et.Need = ""; $et.Len = [int64]0; $et.Reason = ""; $et.OnEqual = ""
		if ($dsz -eq $ssz) {
			if ($force -eq 1) {
				$et.Action = "restart"
			} elseif ($dsz -eq 0) {
				$et.Action = "skip"
			} else {
				$et.Need = "hash"; $et.Len = $dsz; $et.OnEqual = "skip"; $et.Reason = "same size, content differs"
			}
		} elseif ($dsz -gt $ssz) {
			$et.Action = "refuse"; $et.Reason = "source is smaller ($(Format-HumanSize $ssz) < $(Format-HumanSize $dsz))"
		} elseif ($sm -lt $dm) {
			$et.Action = "refuse"; $et.Reason = "source is older ($(Format-HumanDateS $sm) < $(Format-HumanDateS $dm))"
		} elseif ($dsz -eq 0) {
			$et.Action = "append"
		} else {
			$et.Need = "hash"; $et.Len = $dsz; $et.OnEqual = "append"; $et.Reason = "the first $dsz bytes differ"
		}
		Set-ExistingTargetForce
	}
	function Complete-ExistingTarget([bool]$equal) {
		if ($equal) { $script:ET.Action = $script:ET.OnEqual } else { $script:ET.Action = "refuse" }
		$script:ET.Need = ""
		Set-ExistingTargetForce
	}
	# The refusal message: one line, the reason first, what to do last.
	function Get-RefusalText([string]$dest) {
		return "error: $dest exists and differs; $($script:ET.Reason) - use -f to overwrite"
	}

	# Copies the first $n bytes of the complete target $target into a new staging
	# file $staged (the start of an append: the staging file becomes T's bytes plus
	# the tail, and replaces T only when it is complete). Nothing is copied unless
	# the whole new file ($total bytes) fits on the disk - an append that could not
	# finish is refused up front, not discovered by a full disk halfway. A failed
	# copy removes the scratch copy it made, so no half-made file is left to be
	# taken for a partial. Exits on failure.
	function Copy-TargetToStaging([string]$target, [int64]$n, [string]$staged, [int64]$total, [string]$label) {
		$dir = Split-Path -Parent $staged
		if (-not (Test-SpaceFor $dir $total)) {
			Fail $ENOSPC "error: not enough free space on $(if ($dir) { $dir } else { '.' }) to stage $label ($(Format-HumanSize $total) needed, $(Format-HumanSize $script:FreeBytes) free) - nothing was copied"
		}
		$out = New-ExclusiveFile $staged
		if ($null -eq $out) { Fail-Local "cannot create staging file $staged" $script:LocalEx }
		$ok = $false
		$failure = $null
		try {
			$in = Open-SharedRead $target
			try {
				$buf = New-Object byte[] 65536
				$left = $n
				while ($left -gt 0) {
					$read = $in.Read($buf, 0, $(if ($left -lt $buf.Length) { [int]$left } else { $buf.Length }))   # not [Math]::Min: it binds (Int32, Int32) and throws from 2 GiB on
					if ($read -le 0) { break }
					$out.Write($buf, 0, $read)
					$left -= $read
				}
				$ok = ($left -eq 0)
			} finally { $in.Close() }
		} catch {
			$failure = $_.Exception
		} finally { $out.Close() }
		if (-not $ok) {
			try { [System.IO.File]::Delete($staged) } catch { }
			if ($null -ne $failure) { Fail-Local "cannot copy $target to $staged" $failure }
			Fail $EAGAIN "error: $target changed while it was being copied - run the same command again"
		}
	}

	# May the finished staging file $staged replace the target $target now? Called
	# after a get's data phase, when the answer given at the start may be stale:
	# the target can have been created or changed meanwhile. $true = yes; $false
	# = hold the install back, $script:HbReason says why. -Force is
	# permission; a target that is gone or is exactly the file the decision was
	# made about (.TSig: size and mtime) is fine; one that appeared where nothing
	# was is never replaced unasked; one that changed is judged again, with the
	# finished staging file as the source.
	$script:HbReason = ""
	function Test-MayInstall([string]$target, [string]$staged) {
		$script:HbReason = ""
		if (-not ([System.IO.File]::Exists($target) -or [System.IO.Directory]::Exists($target))) { return $true }
		if ($Force) { return $true }
		try {
			$now = "$(Get-FollowedLength $target):$(Get-LocalMtime $target)"
		} catch { return $true }
		if ($script:ET.TSig -ne "" -and $now -eq $script:ET.TSig) { return $true }
		if ($script:ET.TSig -eq "") {
			$script:HbReason = "it appeared while the copy was being fetched"
			return $false
		}
		$parts = $now.Split(":")
		Start-ExistingTarget (Get-Item -LiteralPath $staged -Force).Length $script:ET.SMTime ([int64]$parts[0]) ([int64]$parts[1]) 0
		if ($script:ET.Need -eq "hash") {
			Complete-ExistingTarget ((Get-PrefixHash $staged $script:ET.Len) -eq (Get-PrefixHash $target $script:ET.Len))
		}
		if ($script:ET.Action -eq "skip" -or $script:ET.Action -eq "append") { return $true }
		$script:HbReason = "it changed while the copy was being fetched ($($script:ET.Reason))"
		return $false
	}

	# One stderr line saying how far a GET got when its data phase died
	# (timeout, lost connection) - measured from the partial itself, so
	# it's exact. $start is the offset this attempt started from, $total
	# the full size.
	function Write-GetInterrupted([string]$remote, [string]$localPath, [string]$partial, [int64]$start, [int64]$total) {
		$now = 0L
		if (Test-Path -LiteralPath $partial) { $now = (Get-Item -LiteralPath $partial -Force).Length }
		Write-Err "get interrupted: $remote -> $localPath ($partial): $(Format-HumanSize $now) of $(Format-HumanSize $total) received ($(Format-HumanSize ($now - $start)) this attempt); partial kept for a later resume"
	}

	# Shared single-file GET - used directly by the `get` command and, via
	# Receive-DirectoryRecursive's callback, by `get -Recursive` too, so
	# resume behaves identically either way. See ../PROTOCOL.md's
	# "Partial-file safety". $prechecked (internal) means the pre-check
	# already ran - the discard-and-retry recursion below must not
	# announce/decide it all over again, and carries on with the decision it made
	# ($script:ET is script-wide for that reason). $reclassified (internal) means
	# the decision was already taken a second time.
	function Receive-File([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$remote, [string]$localPath, [int]$timeoutSec, [int]$dataTimeoutSec, [bool]$prechecked = $false, [bool]$reclassified = $false) {
		# The final step is a Move-Item, and Move-Item into an existing directory
		# moves the file *inside* it - the transfer would report "got" with the
		# data in the wrong place. Naming a directory as the destination is a
		# mistake to report, not to guess at.
		if (Test-Path -LiteralPath $localPath -PathType Container) {
			Fail $EISDIR "$localPath is a directory (name the file: get $remote $localPath\<name>)"
		}
		$localDir = Split-Path -Parent $localPath
		if (-not [string]::IsNullOrEmpty($localDir)) { if (-not (New-LocalDirectory $localDir $remote)) { return } }
		$partial = Get-PartialPath $localPath

		$offset = $null
		if (Test-SafePartial $partial) {
			$sz = (Get-Item -LiteralPath $partial -Force).Length
			if ($sz -gt 0) {
				$offset = $sz
			} else {
				# An attempt that was cut off before its first byte reached the disk:
				# nothing to resume, and the new attempt creates the staging file
				# itself - exclusively, so an empty one left behind would refuse it,
				# whatever -f says.
				try { [System.IO.File]::Delete($partial) } catch { }
			}
		}

		# -f is permission to replace what the rules would refuse: in a run of
		# several files it never throws away a file that is already complete (an
		# identical one is skipped, an appendable one appended - an interrupted run
		# carries on where it stopped); for one named file it starts over even an
		# identical target. Either way the new copy is staged first and replaces the
		# target only when it is complete, so the old file stays intact until then,
		# and a partial already in progress is still resumed (resume never looks at
		# the target).
		$haveTarget = Test-Path -LiteralPath $localPath -PathType Leaf
		# A link to nothing in the way: there is nothing to compare the source with, and it is
		# not replaced unasked (with -f the finished file takes the link's place).
		if ($haveTarget -and (Test-DanglingLink $localPath)) {
			if (-not $Force) {
				Stop-OrCountRefusal "error: $localPath exists and differs; it is a symbolic link whose target does not exist - use -f to overwrite"
				return
			}
			$haveTarget = $false
		}
		# (not $force: PowerShell variable names ignore case, so that would be the
		# -Force switch itself)
		$forceMode = 0
		if ($Force) { $forceMode = if ($script:MultiRun) { 2 } else { 1 } }
		$overwrite = $false
		$appended = $false
		$hold = $false
		$newSize = $null

		if (-not $prechecked) {
			$script:ET.Action = ""; $script:ET.TSig = ""; $script:ET.Reason = ""
			# One read-only STAT, and only when something local already exists (a
			# fresh get into an empty spot costs no extra round trip). Any ERR or
			# non-file answer just falls through to the real GET below, which
			# reports the proper error itself.
			if ($offset -or $haveTarget) {
				$rs = Get-RemoteStat $inStream $outStream $remote $timeoutSec
				if ($null -ne $rs -and $rs.Type -eq "F") {
					$newSize = [int64]$rs.Size
					# A staging file longer than the source cannot be resumed - but it is looked at
					# after the target: an identical target is complete whatever stands next to it
					# (put says the same), and in a run of several files it is the refusal of this
					# one file, not the end of the run.
					$oversized = [bool]($offset -and $offset -gt $rs.Size)
					if ($haveTarget) {
						$lsize = Get-FollowedLength $localPath
						$lmtime = Get-LocalMtime $localPath
						$script:ET.TSig = "${lsize}:${lmtime}"; $script:ET.SMTime = $rs.MTime; $script:ET.SSize = $rs.Size
						Start-ExistingTarget $rs.Size $rs.MTime $lsize $lmtime $forceMode
						if ($script:ET.Need -eq "hash") {
							# the first .Len bytes of both files; a HASH that fails is the
							# responder's error to report, not a verdict on the file
							$rh = Get-RemoteHash $inStream $outStream $remote $script:ET.Len $dataTimeoutSec
							if ($null -eq $rh) { Fail-Server $script:RemoteErr "server: $($script:RemoteErr)" }
							Complete-ExistingTarget ((Get-PrefixHash $localPath $script:ET.Len) -eq $rh)
						}
						if ($script:ET.Action -eq "skip") {
							Write-Note "already complete: $remote -> $localPath ($(Format-HumanSize $lsize), sha256 matches); not copied"
							return
						}
						if ($script:ET.Action -eq "refuse") {
							# A partial next to a target that is not related to the source: if
							# it is a valid prefix of the source (the target was changed
							# behind it, or a forced transfer was cut short) the transfer is
							# finished into the staging file and only the install is held
							# back, for a later -f; otherwise there is nothing to finish: refuse.
							if ($offset -and -not $oversized) {
								$rh = Get-RemoteHash $inStream $outStream $remote $offset $dataTimeoutSec
								if ($null -eq $rh) { Fail-Server $script:RemoteErr "server: $($script:RemoteErr)" }
								if ((Get-PrefixHash $partial $offset) -eq $rh) { $hold = $true }
							}
							if (-not $hold) {
								Stop-OrCountRefusal (Get-RefusalText $localPath)
								return
							}
							Write-Err "warning: $localPath exists and differs from $remote ($($script:ET.Reason)), but $partial already holds $(Format-HumanSize $offset) of $(Format-HumanSize $rs.Size) of it: the copy will be finished but not installed - use -f to install it"
						}
					}
					if ($oversized) {
						if ($Force) {
							Write-Note "discarding $partial ($(Format-HumanSize $offset), larger than the remote's $(Format-HumanSize $rs.Size)) (-f); restarting from 0"
							Remove-Item -LiteralPath $partial -Force
							$offset = $null
						} else {
							Stop-OrCountRefusal "error: $localPath ($partial) is $(Format-HumanSize $offset) but remote $remote is only $(Format-HumanSize $rs.Size) - refusing to resume (use -f to discard the partial and start over)"
							return
						}
					}
				}
			}
		} else {
			$newSize = $script:ET.SSize   # the retry below: the size from the first look at the source
			if ($script:ET.Action -eq "refuse") {
				# the retry below, after a partial turned out not to match: nothing valid
				# is left to finish, and the target still may not be replaced
				Stop-OrCountRefusal (Get-RefusalText $localPath)
				return
			}
		}
		if ($script:ET.Action -eq "restart") { $overwrite = $true }

		# An append starts from a staged copy of the target: its bytes are the first
		# part of the source, so only the rest needs fetching. (A partial already
		# there wins: it resumes as always; an empty target has nothing to copy -
		# the whole file is fetched, and replaces it when complete.)
		if ($script:ET.Action -eq "append" -and -not $offset -and $haveTarget -and $script:ET.Len -gt 0) {
			Copy-TargetToStaging $localPath $script:ET.Len $partial $script:ET.SSize $localPath
			$offset = [int64]$script:ET.Len
			$appended = $true
		}

		# A file that is replaced is built beside the old one, so the new copy has to
		# fit while the old one still stands: asked before a byte is fetched (an append
		# has asked already, when it made its copy). What a staging file already holds
		# counts. A figure that cannot be had is not a reason to stop.
		if ($haveTarget -and -not $appended -and $null -ne $newSize) {
			$need = [int64]$newSize - $(if ($offset) { [int64]$offset } else { 0L })
			$spaceDir = Split-Path -Parent $partial
			if ($need -gt 0 -and -not (Test-SpaceFor $spaceDir $need)) {
				Fail $ENOSPC "error: not enough free space on $(if ($spaceDir) { $spaceDir } else { '.' }) to stage $localPath ($(Format-HumanSize $need) needed, $(Format-HumanSize $script:FreeBytes) free) - nothing was fetched"
			}
		}

		$replyTimeout = $timeoutSec
		if ($offset) {
			$claimedHash = Get-PrefixHash $partial $offset
			Write-Line $outStream "GET $(Format-WireArg $remote) $offset $claimedHash"
			# the responder reads (and hashes) the claimed prefix before it answers
			$replyTimeout = $dataTimeoutSec
		} else {
			Write-Line $outStream "GET $(Format-WireArg $remote)"
		}

		$resp = Read-LineTimeout $inStream $replyTimeout
		if ($null -eq $resp) { Fail-NoReply $replyTimeout }

		if ($resp.StartsWith("OK ")) {
			$n = [int64]$resp.Substring(3)
			$start = if ($offset) { [int64]$offset } else { 0L }
			$ok = $false
			# Copy-ExactBytesTimeout reports a stalled/dead connection by
			# returning $false; anything it *throws* is the local staging file
			# failing to take the data (disk full, permissions) - a local
			# problem that retrying the network won't cure, so it's told apart.
			$localEx = $null
			if ($offset) {
				if ($overwrite) { Write-Note "overwriting $localPath (-f)" }
				if ($appended) {
					Write-Note "appending $localPath ($partial) at $(Format-HumanSize $offset) of $(Format-HumanSize ($offset + $n))"
				} else {
					Write-Note "resuming $localPath ($partial) at $(Format-HumanSize $offset) of $(Format-HumanSize ($offset + $n))"
				}
				try {
					$fs = [System.IO.File]::Open($partial, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write)
				} catch {
					# the staging file will not take more (read-only, held open by
					# another program): the OS's refusal, with its errno
					Fail-Local "cannot open $partial to resume it" $_.Exception
				}
				try {
					[void]$fs.Seek(0, [System.IO.SeekOrigin]::End)
					$ok = Copy-ExactBytesTimeout $inStream $fs $n $dataTimeoutSec $start
				} catch {
					$localEx = $_.Exception
				} finally { $fs.Close() }
			} else {
				$fs = New-ExclusiveFile $partial
				if ($null -eq $fs) {
					$code = Get-LocalErrno $script:LocalEx
					if ($script:MultiGet -and ($code -eq $EINVAL -or $code -eq $ENAMETOOLONG -or $code -eq $EILSEQ)) {
						# the data is already on its way: read and discard it so the
						# next request starts in sync
						if (-not (Copy-ExactBytesTimeout $inStream ([System.IO.Stream]::Null) $n $dataTimeoutSec)) {
							# the stream is out of step now: nothing more can be asked of this connection
							$f = if ($script:DataTimedOut) { Get-NetFailure "stalled" "timed out (no data moved for ${dataTimeoutSec}s) while receiving data" } else { Get-NetFailure "lost" "lost connection while receiving data" }
							Write-Err $f.Msg
							exit $f.Code
						}
						Add-SkippedName $localPath $remote "(cannot create $partial): $($script:LocalEx.Message)" $code
						return
					}
					Fail-Local "cannot create staging file $partial" $script:LocalEx
				}
				if ($overwrite) { Write-Note "overwriting $localPath (-f)" }
				Write-Note "starting $localPath ($partial) at $(Format-HumanSize 0) of $(Format-HumanSize $n)"
				try {
					$ok = Copy-ExactBytesTimeout $inStream $fs $n $dataTimeoutSec 0
				} catch {
					$localEx = $_.Exception
				} finally { $fs.Close() }
			}
			if ($null -ne $localEx) {
				Write-Err "could not write ${partial}: $($localEx.Message)"
				Write-GetInterrupted $remote $localPath $partial $start ($start + $n)
				exit (Get-LocalErrno $localEx)
			}
			if (-not $ok) {
				# The responder had answered (there is a data phase), so Get-NetFailure
				# says EAGAIN: run it again, the partial is kept.
				$f = if ($script:DataTimedOut) { Get-NetFailure "stalled" "timed out (no data moved for ${dataTimeoutSec}s) while receiving data" } else { Get-NetFailure "lost" "lost connection while receiving data" }
				Write-Err $f.Msg
				Write-GetInterrupted $remote $localPath $partial $start ($start + $n)
				exit $f.Code
			}
			# The copy is complete. It replaces the target only if the rules allow it:
			# held back for a target that is not related to the source (the warning
			# at the start said so), or one that changed or appeared meanwhile. The
			# finished copy stays; a later -f installs it.
			if ($hold) {
				Stop-OrCountRefusal "$localPath not replaced: it differs from $remote ($($script:ET.Reason)); the finished copy is kept as $partial - run the same command with -f to install it"
				return
			}
			if (-not (Test-MayInstall $localPath $partial)) {
				Stop-OrCountRefusal "$localPath not replaced: $($script:HbReason); the finished copy is kept as $partial - run the same command with -f to install it"
				return
			}
			# Install-StagedFile throws what the OS said (a refusal is an exception
			# here, never a quiet failure that would fall through to the result line
			# with the data still in the staging file).
			try {
				Install-StagedFile $partial $localPath
			} catch {
				Fail-Local "cannot move $partial to $localPath" $_.Exception
			}
			Write-ResultLine $remote $localPath
		} elseif ($resp.StartsWith("ERR ")) {
			if ($offset) {
				# Only an answer about the partial itself (it is not a prefix of the
				# source, or longer than it) condemns it. A source that is busy, gone
				# for the moment or unreadable says nothing against what was already
				# received: that stays for the next run (our own scratch copy of an
				# existing file does not: it is made again each time).
				$why = $resp.Substring(4)
				if ($why -ne "resume mismatch" -and $why -ne "invalid offset") {
					if ($appended) {
						Remove-Item -LiteralPath $partial -Force
						Fail-Server $why "server: $why"
					}
					Fail-Server $why "server: $why (the partial $partial is kept for a later resume)"
				}
				Remove-Item -LiteralPath $partial -Force
				if ($appended) {
					# Our own staged copy of the target was refused: the source no
					# longer begins with the target's bytes (it changed since the
					# decision). Decide again - once; a second time is the
					# responder's error to report.
					if ($reclassified) { Fail-Server ($resp.Substring(4)) "server: $($resp.Substring(4))" }
					Write-Note "$localPath no longer matches the start of $remote ($($resp.Substring(4))); deciding again"
					Receive-File $inStream $outStream $remote $localPath $timeoutSec $dataTimeoutSec $false $true
					return
				}
				# Our own staging file no longer matches the source (it
				# changed underneath the partial): only the partial is
				# discarded - never the user's target - so no -f needed.
				if ($resp.Substring(4) -eq "resume mismatch") {
					Write-Note "partial ($partial) no longer matches $remote; restarting from 0"
				} else {
					Write-Note "resume rejected ($($resp.Substring(4))); discarding partial ($partial) and retrying fresh"
				}
				Receive-File $inStream $outStream $remote $localPath $timeoutSec $dataTimeoutSec $true $reclassified
				return
			}
			Fail-Server ($resp.Substring(4)) "server: $($resp.Substring(4))"
		} else {
			Fail $EPROTO "unexpected response: $resp"
		}
	}

	# Sends PUT <remote> <size> and reads the responder's offer: an object with
	# Kind = FRESH, RESUME (Offset and Hash: the bytes it holds, and their SHA-256)
	# or ERR (Err). An offer is a question the responder now waits on: the caller
	# answers it (RESTART or RESUME) or ends the session. The reply can take a while
	# - the responder may hash or copy a file before it makes its offer - so it is
	# waited for as long as a data transfer is.
	function Send-PutRequest([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$remote, [int64]$size, [int]$dataTimeoutSec) {
		Write-Line $outStream "PUT $(Format-WireArg $remote) $size"
		$resp = Read-LineTimeout $inStream $dataTimeoutSec
		if ($null -eq $resp) { Fail-NoReply $dataTimeoutSec }
		if ($resp -eq "FRESH") {
			return [PSCustomObject]@{ Kind = "FRESH"; Offset = [int64]0; Hash = ""; Err = "" }
		}
		if ($resp.StartsWith("RESUME ")) {
			$rparts = $resp.Substring(7).Split(" ", 2)
			$n = 0L
			if ($rparts.Length -eq 2 -and [int64]::TryParse($rparts[0], [ref]$n) -and $n -ge 0 -and $rparts[1] -match '^[0-9a-f]{64}$') {
				return [PSCustomObject]@{ Kind = "RESUME"; Offset = $n; Hash = $rparts[1]; Err = "" }
			}
			Fail $EPROTO "unexpected response: $resp"
		}
		if ($resp.StartsWith("ERR ")) {
			return [PSCustomObject]@{ Kind = "ERR"; Offset = [int64]0; Hash = ""; Err = $resp.Substring(4) }
		}
		Fail $EPROTO "unexpected response: $resp"
	}

	# An offer that cannot be answered safely: the run ends - the responder sees the
	# connection close and keeps what it holds - and the user is told to run it again.
	function Stop-PutSession([string]$what) {
		Fail $EAGAIN "error: $what - run the same command again"
	}

	# May the finished copy on the responder replace the existing remote file now?
	# Called after a put's data phase ("OK staged"), when the answer given at the
	# start may be stale: the file can have been created or changed meanwhile. $true
	# = yes; $false = hold the install back, $script:HbReason says why. -Force is
	# permission; a file that is gone, or is exactly the file the decision was made
	# about (.TSig: size and mtime), is fine; anything else is judged again like at
	# the start - with whatever is there now. (A change in the one round trip between
	# this check and the install cannot be seen; the responder takes no locks.)
	function Test-MayCommit([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$localPath, [string]$remote, [int64]$size, [int64]$lmtime, [int]$timeoutSec, [int]$dataTimeoutSec) {
		$script:HbReason = ""
		if ($Force) { return $true }
		$base = $script:ET.TSig
		$rs = Get-RemoteStat $inStream $outStream $remote $timeoutSec
		if ($null -eq $rs) {
			if ($script:RemoteErr -like "not found*") { return $true }
			$script:HbReason = "it could not be examined ($($script:RemoteErr))"
			return $false
		}
		if ($rs.Type -eq "D") { $script:HbReason = "it is a directory now"; return $false }
		if ($rs.Type -ne "F") { return $true }   # only the finished copy is left: nothing to replace
		if ($base -ne "" -and $base -eq "$($rs.Size):$($rs.MTime)") { return $true }
		if ($base -eq "") {
			# it appeared where there was nothing: whatever it is, it is not replaced unasked
			# (get says the same; there is no baseline to say what it was judged against)
			$script:HbReason = "it appeared while the copy was being sent"
			return $false
		}
		Start-ExistingTarget $size $lmtime $rs.Size $rs.MTime 0
		if ($script:ET.Need -eq "hash") {
			$rh = Get-RemoteHash $inStream $outStream $remote $script:ET.Len $dataTimeoutSec
			if ($null -eq $rh) { Fail-Server $script:RemoteErr "server: $($script:RemoteErr)" }
			Complete-ExistingTarget ((Get-PrefixHash $localPath $script:ET.Len) -eq $rh)
		}
		if ($script:ET.Action -eq "skip" -or $script:ET.Action -eq "append") { return $true }
		$script:HbReason = "it changed while the copy was being sent ($($script:ET.Reason))"
		return $false
	}

	# Asks the responder to install the finished copy over the existing remote file:
	# the ordinary resume handshake at the full size, no bytes following. Its offer
	# is checked first - the copy it holds has to be exactly the file that was sent:
	# its hash must be the hash of the whole source. Returns when the install is OK;
	# anything else ends the run.
	function Invoke-PutCommit([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$localPath, [string]$remote, [int64]$size, [int]$dataTimeoutSec) {
		$rpartial = Get-RemotePartialName $remote
		$offer = Send-PutRequest $inStream $outStream $remote $size $dataTimeoutSec
		if ($offer.Kind -eq "ERR") { Fail-Server $offer.Err "server: $($offer.Err)" }
		# an offer of anything but the whole file means there is no finished copy (it
		# is gone, or it is something shorter now)
		if ($offer.Kind -eq "RESUME" -and $offer.Offset -eq $size) {
			if ($offer.Hash -eq (Get-PrefixHash $localPath $size)) {
				Write-Line $outStream "RESUME $size"
				$resp = Read-LineTimeout $inStream $dataTimeoutSec
				if ($null -eq $resp) { Fail-NoReply $dataTimeoutSec }
				if ($resp -eq "OK") { return }
				if ($resp.StartsWith("ERR ")) { Fail-Server ($resp.Substring(4)) "server: $($resp.Substring(4))" }
				Fail $EPROTO "unexpected response: $resp"
			}
			Stop-PutSession "the finished copy $rpartial on the responder is not the file that was sent"
		}
		Stop-PutSession "the responder holds no finished copy $rpartial"
	}

	# Shared single-file PUT - used directly by the `put` command and, via
	# Send-DirectoryRecursive's loop body, by `put -Recursive` too. PUT is
	# a 4-step handshake because, unlike GET, the side with the partial
	# (the responder) isn't the side that knows what to do about it (us) -
	# so it has to offer first. An existing remote file is decided about here,
	# before anything is sent, by the same rules as in get (see
	# Start-ExistingTarget): identical - skipped; appendable - the responder
	# offers the file's own bytes and only the rest is sent; anything else is
	# refused, -Force aside. The responder stages the new copy beside the old file
	# and, once it is complete, tells us ("OK staged"); the install is a separate,
	# explicit step (Invoke-PutCommit) that is only asked for when the rules still
	# allow it.
	function Send-File([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$localPath, [string]$remote, [int]$timeoutSec, [int]$dataTimeoutSec, [string]$displayPath = "") {
		# $localPath is what is opened and hashed; $disp is how the file is named
		# in everything the user reads (the result line, notices, errors) - the
		# path as they gave it, not the absolute one a recursive walk found it by.
		$disp = if ($displayPath) { $displayPath } else { $localPath }
		$size = Get-FollowedLength $localPath
		$lmtime = Get-LocalMtime $localPath
		$rpartial = Get-RemotePartialName $remote
		# (not $force: PowerShell variable names ignore case, so that would be the
		# -Force switch itself)
		$forceMode = 0
		if ($Force) { $forceMode = if ($script:MultiRun) { 2 } else { 1 } }
		$script:ET.Action = ""; $script:ET.TSig = ""; $script:ET.Reason = ""
		$overwrite = $false
		$hold = $false
		$holdN = 0L
		$hadTarget = $false

		# One read-only STAT up front (the only way to learn whether the
		# remote target is already complete, or what an interrupted earlier
		# attempt left behind). Any ERR or other answer just falls through
		# to the real PUT, which reports the proper error itself.
		$rs = Get-RemoteStat $inStream $outStream $remote $timeoutSec
		if ($null -ne $rs) {
			if ($rs.Type -eq "F") {
				$hadTarget = $true
				$script:ET.TSig = "$($rs.Size):$($rs.MTime)"
				Start-ExistingTarget $size $lmtime $rs.Size $rs.MTime $forceMode
				if ($script:ET.Need -eq "hash") {
					# the first .Len bytes of both files; a HASH that fails is the
					# responder's error to report, not a verdict on the file
					$rh = Get-RemoteHash $inStream $outStream $remote $script:ET.Len $dataTimeoutSec
					if ($null -eq $rh) { Fail-Server $script:RemoteErr "server: $($script:RemoteErr)" }
					Complete-ExistingTarget ((Get-PrefixHash $localPath $script:ET.Len) -eq $rh)
				}
				if ($script:ET.Action -eq "skip") {
					Write-Note "already complete: $disp -> $remote ($(Format-HumanSize $size), sha256 matches); not copied"
					return
				}
				if ($script:ET.Action -eq "refuse") {
					# A staging file next to a target that is not related to the source:
					# if it is a valid prefix of the source (the target was changed behind
					# it, or a forced transfer was cut short) the transfer is finished into
					# the staging file and only the install is held back, for a later -f;
					# otherwise there is nothing to finish: refuse. The staging file is an
					# ordinary path to the responder's STAT and HASH.
					$pst = Get-RemoteStat $inStream $outStream $rpartial $timeoutSec
					if ($null -ne $pst -and $pst.Type -eq "F" -and $pst.Size -gt 0 -and $pst.Size -le $size) {
						$holdN = $pst.Size
						$ph = Get-RemoteHash $inStream $outStream $rpartial $holdN $dataTimeoutSec
						if ($null -ne $ph -and $ph -eq (Get-PrefixHash $localPath $holdN)) { $hold = $true }
					}
					if (-not $hold) {
						Stop-OrCountRefusal (Get-RefusalText $remote)
						return
					}
					Write-Err "warning: $remote exists and differs from $disp ($($script:ET.Reason)), but $rpartial already holds $(Format-HumanSize $holdN) of $(Format-HumanSize $size) of it: the copy will be finished but not installed - use -f to install it"
					if ($holdN -ge $size) {
						# it is finished already: nothing to send, and nothing to ask
						Stop-OrCountRefusal "$remote not replaced: it differs from $disp ($($script:ET.Reason)); the finished copy is kept as $rpartial - run the same command with -f to install it"
						return
					}
				}
			} elseif ($rs.Type -eq "P" -and $rs.Size -gt $size) {
				if ($Force) {
					Write-Note "discarding remote partial $rpartial ($(Format-HumanSize $rs.Size), larger than ${disp}'s $(Format-HumanSize $size)) (-f); restarting from 0"
				} else {
					Stop-OrCountRefusal "error: remote $remote ($rpartial) is $(Format-HumanSize $rs.Size) but $disp is only $(Format-HumanSize $size) - refusing to resume (use -f to discard the partial and start over)"
					return
				}
			}
		}
		if ($script:ET.Action -eq "restart") { $overwrite = $true }
		# with the target in place `stat <remote>` shows the target, not the copy being made
		$statHint = "stat $remote $size"
		if ($hadTarget) { $statHint = "stat $rpartial" }

		$offer = Send-PutRequest $inStream $outStream $remote $size $dataTimeoutSec
		$resumeOffset = $null
		if ($offer.Kind -eq "ERR") {
			Fail-Server $offer.Err "server: $($offer.Err)"
		} elseif ($offer.Kind -eq "FRESH") {
			if ($hold) { Stop-PutSession "the responder no longer holds the partial $rpartial" }
		} else {
			if ($offer.Offset -le $size -and $offer.Hash -eq (Get-PrefixHash $localPath $offer.Offset)) {
				# never RESUME at the full size here: that is the install
				if ($hold -and $offer.Offset -ge $size) { Stop-PutSession "the partial $rpartial on the responder changed" }
				$resumeOffset = $offer.Offset
			} elseif ($hold) {
				Stop-PutSession "the partial $rpartial on the responder changed"
			} else {
				# Only the responder's own staging file is discarded
				# (it answers RESTART below) - never the target.
				Write-Note "partial ($rpartial) no longer matches $disp; restarting from 0"
			}
		}

		if ($overwrite) { Write-Note "overwriting $remote (-f)" }
		# (-ne $null, not a truth test: a resume at offset 0 is the install of an
		# empty file, and 0 is falsy)
		if ($null -ne $resumeOffset) {
			Write-Line $outStream "RESUME $resumeOffset"
			if ($script:ET.Action -eq "append" -and $resumeOffset -eq $script:ET.Len) {
				Write-Note "appending $remote ($rpartial) at $(Format-HumanSize $resumeOffset) of $(Format-HumanSize $size)"
			} else {
				Write-Note "resuming $remote ($rpartial) at $(Format-HumanSize $resumeOffset) of $(Format-HumanSize $size)"
			}
		} else {
			Write-Line $outStream "RESTART"
			$resumeOffset = 0L
			Write-Note "starting $remote ($rpartial) at $(Format-HumanSize 0) of $(Format-HumanSize $size)"
		}
		$remaining = $size - $resumeOffset

		if ($remaining -gt 0) {
			$script:SentBytes = 0L
			$sendOk = $false
			try {
				$fs = Open-SharedRead $localPath
			} catch {
				Fail-Local "cannot read $disp" $_.Exception
			}
			try {
				[void]$fs.Seek($resumeOffset, [System.IO.SeekOrigin]::Begin)
				$sendOk = Send-ExactBytesTimeout $fs $outStream $remaining $dataTimeoutSec $resumeOffset
			} finally { $fs.Close() }
			if (-not $sendOk) {
				if ($script:SourceShort) {
					# The file ended before the announced size: it was truncated under
					# the transfer. The responder is waiting for payload bytes that will
					# not come, and a QUIT written now would be taken for the next five
					# of them: gs-netcat is simply ended (Quit-Client).
					$script:NoQuit = $true
					Write-Err "could not read ${disp}: it became shorter while it was being sent"
					Write-Err "put interrupted: $disp -> $remote ($rpartial): $(Format-HumanSize $script:SentBytes) of writes completed this attempt (from $(Format-HumanSize $resumeOffset) of $(Format-HumanSize $size)); the responder's own count may differ - check with: $statHint"
					exit $EIO
				}
				if (-not $script:DataTimedOut) {
					# The responder may have hung up on purpose: when its own
					# filesystem refuses a write mid-upload it says why and ends the
					# session, and that reply is already waiting to be read. Look for
					# it before deciding the connection merely dropped.
					$last = Read-LineTimeout $inStream 2
					if ($null -ne $last -and $last.StartsWith("ERR ")) {
						Write-Err "server: $($last.Substring(4))"
						Write-Err "put interrupted: $disp -> $remote ($rpartial): the responder ended the transfer - how much it kept is unknown here; check with: $statHint"
						Fail-Server ($last.Substring(4)) "put failed: $disp -> $remote ($rpartial): the server reported the error above"
					}
				}
				# An interrupted session: the responder had answered (it offered
				# FRESH/RESUME), so Get-NetFailure says EAGAIN.
				$f = if ($script:DataTimedOut) { Get-NetFailure "stalled" "timed out (no data moved for ${dataTimeoutSec}s) while sending data" } else { Get-NetFailure "lost" "lost connection while sending data" }
				$code = $f.Code
				Write-Err $f.Msg
				# This is only the count of writes that *completed* here, not
				# what the responder kept: a write that failed may have been
				# partly delivered (so the responder can hold more), and
				# completed writes may not all have arrived yet (so it can
				# hold less) - the hint's `stat` has the authoritative
				# number.
				Write-Err "put interrupted: $disp -> $remote ($rpartial): $(Format-HumanSize $script:SentBytes) of writes completed this attempt (from $(Format-HumanSize $resumeOffset) of $(Format-HumanSize $size)); the responder's own count may differ - check with: $statHint"
				exit $code
			}
		}

		$resp = Read-LineTimeout $inStream $dataTimeoutSec
		if ($null -eq $resp) {
			$f = if ($script:ReadTimedOut) { Get-NetFailure "stalled" "timed out (${dataTimeoutSec}s) waiting for a response" } else { Get-NetFailure "lost" "lost connection waiting for a response" }
			$code = $f.Code
			Write-Err $f.Msg
			Write-Err "put interrupted: $disp -> $remote ($rpartial): all $(Format-HumanSize $remaining) of this attempt were sent (from $(Format-HumanSize $resumeOffset) of $(Format-HumanSize $size)) but the responder's final reply never arrived - check with: $statHint"
			exit $code
		}
		if ($resp -eq "OK") {
			# Installed. In hold-back mode that is not what was asked for: the
			# responder replaced an existing file without being told to - an older
			# release, which installs when a data phase ends.
			if ($hold) {
				Fail $EPROTO "error: the responder replaced $remote although the copy was only to be staged - it is an older gs-transfer release; use the same release on both sides"
			}
			Write-ResultLine $disp $remote
		} elseif ($resp -eq "OK staged") {
			# The copy is complete on the responder and the old file is untouched.
			# It replaces it only if the rules allow it: held back for a file that is
			# not related to the source (the warning at the start said so), or one
			# that changed or appeared meanwhile. The finished copy stays; a later
			# -f installs it.
			if ($hold) {
				Stop-OrCountRefusal "$remote not replaced: it differs from $disp ($($script:ET.Reason)); the finished copy is kept as $rpartial - run the same command with -f to install it"
				return
			}
			if (-not (Test-MayCommit $inStream $outStream $localPath $remote $size $lmtime $timeoutSec $dataTimeoutSec)) {
				Stop-OrCountRefusal "$remote not replaced: $($script:HbReason); the finished copy is kept as $rpartial - run the same command with -f to install it"
				return
			}
			Invoke-PutCommit $inStream $outStream $localPath $remote $size $dataTimeoutSec
			Write-ResultLine $disp $remote
		} elseif ($resp.StartsWith("ERR ")) {
			Write-Err "server: $($resp.Substring(4))"
			# the remote file was changed after it was offered: nothing was kept
			if ($resp.Substring(4) -eq "offset mismatch") {
				Fail $EAGAIN "put failed: $disp -> ${remote}: $remote changed while the transfer was starting - run the same command again"
			}
			Fail-Server ($resp.Substring(4)) "put failed: $disp -> $remote ($rpartial): all $(Format-HumanSize $remaining) of this attempt were sent ($(Format-HumanSize $resumeOffset) to $(Format-HumanSize $size)) before the server reported the error above"
		} else {
			Fail $EPROTO "unexpected response: $resp"
		}
	}

	# Uploads $localRoot (a directory) to $remoteDest (already run through
	# Get-EffectiveDest), preserving the local tree structure. Every
	# directory - including empty ones - gets an explicit MKDIR; files go
	# through Send-File. Get-ChildItem -Recurse's default pre-order
	# traversal guarantees a directory's MKDIR always lands before its
	# children.
	function Send-DirectoryRecursive([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$localRoot, [string]$remoteDest, [int]$timeoutSec, [int]$dataTimeoutSec) {
		$script:MultiRun = $true
		Send-RemoteMkdir $inStream $outStream $remoteDest $timeoutSec
		# Get-TreeItems: hidden files and directories are part of the tree (without -Force
		# Get-ChildItem leaves them out, silently), and links are not followed - the
		# protocol has none, so one is said to be skipped instead of left out unseen
		# (the root itself may be a link: it is the operand the user named).
		foreach ($t in (Get-TreeItems $localRoot)) {
			$rel = $t.Rel
			$remotePath = Join-RemotePath $remoteDest $rel
			$shown = Join-Path $localRoot ($rel -replace '/', '\')
			if ($t.Link) {
				Write-Err "warning: $shown is a symbolic link; skipped"
			} elseif ($t.Item.PSIsContainer) {
				Send-RemoteMkdir $inStream $outStream $remotePath $timeoutSec
			} else {
				Send-File $inStream $outStream $t.Item.FullName $remotePath $timeoutSec $dataTimeoutSec $shown
			}
		}
	}

	function Receive-DirectoryRecursive([System.IO.Stream]$inStream, [System.IO.Stream]$outStream, [string]$remoteRoot, [string]$localDest, [int]$timeoutSec, [int]$dataTimeoutSec) {
		$null = New-LocalDirectory $localDest
		$script:MultiGet = $true
		$script:MultiRun = $true
		$callback = {
			param($ctx, $type, $size, $mtime, $relpath, $root)
			$fullRemote = Join-RemotePath $root $relpath
			if (-not (Test-StorableOrSkip $relpath $fullRemote)) { return }
			$fullLocal = Join-Path $ctx.LocalDest ($relpath -replace '/', '\')
			if ($type -eq "D") {
				if (-not (New-LocalDirectory $fullLocal $fullRemote)) { return }
			} else {
				Receive-File $ctx.In $ctx.Out $fullRemote $fullLocal $ctx.Timeout $ctx.DataTimeout
			}
		}
		$ctx = @{ LocalDest = $localDest; In = $inStream; Out = $outStream; Timeout = $timeoutSec; DataTimeout = $dataTimeoutSec }
		Invoke-RemoteWalk $inStream $outStream $remoteRoot $timeoutSec $callback $ctx
	}

	# .NET file APIs resolve a relative path against the *process* working
	# directory, which PowerShell's own cd/Set-Location never changes - so
	# run from an interactive prompt after a `cd`, a staging file was created
	# in one directory while Move-Item/Test-Path (which follow the PowerShell
	# location) looked in another, and a transfer could print "got ..." with
	# its data stranded in the wrong place. Pointing the process directory
	# at the PowerShell location for the length of the command makes every
	# API agree; the finally below puts it back, since this script may be
	# running inside the caller's own session.
	$savedCwd = [System.Environment]::CurrentDirectory
	[System.Environment]::CurrentDirectory = (Get-Location -PSProvider FileSystem).ProviderPath

	# Write-Out/Write-Err put UTF-8 *bytes* on stdout/stderr (see their
	# comment), which is exactly right for a file or a pipe - `ls -1 > list.txt`
	# gets the same bytes the POSIX client would print. A real console, though,
	# decodes those bytes with its output code page (OEM: 437, 850, ...), so
	# an interactive window needs UTF-8 for the length of the command to show
	# them as the characters they are; put back afterwards for the same reason
	# as the directory. Not every host has a console to set this on (service,
	# redirected-only), hence the try.
	$savedOutEnc = $null
	try {
		$savedOutEnc = [Console]::OutputEncoding
		[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
	} catch { }

	try {
		switch ($Command) {
			"ls" {
				# At a prompt a bare -1 is a number to PowerShell - never the
				# [Alias("1")] parameter, which only a -File invocation can name - so
				# it arrives as an operand and would be listed as the path "-1". It
				# means here what it means to ls: one path per line. (A remote path
				# that really is called -1 is ./-1.)
				if ($Arg1 -ceq "-1") { $FullPath = [switch]::Present; $Arg1 = $Arg2; $Arg2 = $null }
				elseif ($Arg2 -ceq "-1") { $FullPath = [switch]::Present; $Arg2 = $null }
				$path = if ($Arg1) { $Arg1 } else { "" }
				if (Test-IsGlob $path) {
					$split = Split-GlobPattern $path
					$regex = ConvertTo-GlobRegex $split.Suffix
					if (Test-GlobIsComplex $split.Suffix) {
						$callback = {
							param($ctx, $type, $size, $mtime, $relpath, $root)
							if (-not (Test-GlobName $relpath $ctx.Regex)) { return }
							$full = Join-RemotePath $root $relpath
							if ($ctx.FullPath) { Write-PathOnlyLine $type $size $mtime $full } else { Write-ListingLine $type $size $mtime $full }
						}
						Invoke-RemoteWalk $clientIn $clientOut $split.Prefix $Timeout $callback @{ Regex = $regex; FullPath = $FullPath.IsPresent } $true
					} else {
						$callback = {
							param($ctx, $type, $size, $mtime, $name)
							if (-not (Test-GlobName $name $ctx.Regex)) { return }
							$full = Join-RemotePath $ctx.Prefix $name
							if ($ctx.FullPath) { Write-PathOnlyLine $type $size $mtime $full } else { Write-ListingLine $type $size $mtime $full }
						}
						Invoke-PaginatedList $clientIn $clientOut $split.ListDir $Timeout $callback @{ Regex = $regex; Prefix = $split.Prefix; FullPath = $FullPath.IsPresent } $true
					}
				} elseif ($Recursive) {
					$pathClean = (Remove-GlobEscapes $path).TrimEnd('/')
					if ([string]::IsNullOrEmpty($pathClean)) { $pathClean = "." }
					$callback = {
						param($ctx, $type, $size, $mtime, $relpath, $root)
						$full = Join-RemotePath $root $relpath
						if ($ctx.FullPath) { Write-PathOnlyLine $type $size $mtime $full } else { Write-ListingLine $type $size $mtime $full }
					}
					Invoke-RemoteWalk $clientIn $clientOut $pathClean $Timeout $callback @{ FullPath = $FullPath.IsPresent }
				} else {
					$path = Remove-GlobEscapes $path
					$callback = {
						param($ctx, $type, $size, $mtime, $name)
						if ($ctx.FullPath) {
							# "dir/" (or nothing, or ".") lists what is in the directory: each entry is shown below
								# it. Any other path is listed as the one entry itself - shown as it was given.
								$shown = if ($ctx.Path -ne "" -and $ctx.Path -ne "." -and -not $ctx.Path.EndsWith("/")) { $ctx.Path } else { Join-RemotePath $ctx.Path $name }
								Write-PathOnlyLine $type $size $mtime $shown
						} else {
							Write-ListingLine $type $size $mtime $name
						}
					}
					Invoke-PaginatedList $clientIn $clientOut $path $Timeout $callback @{ Path = $path; FullPath = $FullPath.IsPresent }
				}
			}
			"get" {
				$remoteRaw = $Arg1
				$destRoot = $Arg2
				if (Test-IsGlob $remoteRaw) {
					$script:MultiGet = $true
					$script:MultiRun = $true
					$split = Split-GlobPattern $remoteRaw
					$regex = ConvertTo-GlobRegex $split.Suffix
					$globDestRoot = if ($destRoot) { $destRoot } else { "." }
					if (Test-GlobIsComplex $split.Suffix) {
						$callback = {
							param($ctx, $type, $size, $mtime, $relpath, $root)
							if (-not (Test-GlobName $relpath $ctx.Regex)) { return }
							if ($type -ne "F") { return }
							$ctx.Matched++
							$fullRemote = Join-RemotePath $root $relpath
							if (-not (Test-StorableOrSkip $fullRemote $fullRemote)) { return }
							Receive-File $ctx.In $ctx.Out $fullRemote (Join-Path $ctx.DestRoot ($fullRemote -replace '/', '\')) $ctx.Timeout $ctx.DataTimeout
						}
						$ctx = @{ Regex = $regex; DestRoot = $globDestRoot; In = $clientIn; Out = $clientOut; Timeout = $Timeout; DataTimeout = $DataTimeout; Matched = 0 }
						Invoke-RemoteWalk $clientIn $clientOut $split.Prefix $Timeout $callback $ctx $true
					} else {
						$callback = {
							param($ctx, $type, $size, $mtime, $name)
							if (-not (Test-GlobName $name $ctx.Regex)) { return }
							if ($type -ne "F") { return }
							$ctx.Matched++
							$fullRemote = Join-RemotePath $ctx.Prefix $name
							if (-not (Test-StorableOrSkip $fullRemote $fullRemote)) { return }
							Receive-File $ctx.In $ctx.Out $fullRemote (Join-Path $ctx.DestRoot ($fullRemote -replace '/', '\')) $ctx.Timeout $ctx.DataTimeout
						}
						$ctx = @{ Regex = $regex; Prefix = $split.Prefix; DestRoot = $globDestRoot; In = $clientIn; Out = $clientOut; Timeout = $Timeout; DataTimeout = $DataTimeout; Matched = 0 }
						Invoke-PaginatedList $clientIn $clientOut $split.ListDir $Timeout $callback $ctx $true
					}
					# a pattern that reaches no file is a failure, not a quiet success (as for hash)
					if ($ctx.Matched -eq 0) { Fail $ENOENT "no files match $remoteRaw" }
				} elseif ($Recursive) {
					$remoteRaw = Remove-GlobEscapes $remoteRaw
					$localDest = Get-EffectiveDest $remoteRaw $destRoot
					$remoteClean = $remoteRaw.TrimEnd('/')
					if ([string]::IsNullOrEmpty($remoteClean)) { $remoteClean = "." }
					# no trailing slash: the source's own name becomes a local level
					if (-not $remoteRaw.EndsWith('/')) {
						$leaf = Get-RemoteLeaf $remoteClean
						if ($leaf -and $leaf -ne ".") { Assert-StorableName $leaf $remoteRaw }
					}
					Receive-DirectoryRecursive $clientIn $clientOut $remoteClean $localDest $Timeout $DataTimeout
				} else {
					$remoteRaw = Remove-GlobEscapes $remoteRaw
					$localPath = if ($destRoot) { $destRoot } else { Get-RemoteLeaf $remoteRaw }
					if ($destRoot) { Assert-StorableDestination $destRoot } else { Assert-StorableName $localPath $remoteRaw }
					Receive-File $clientIn $clientOut $remoteRaw $localPath $Timeout $DataTimeout
				}
			}
			"put" {
				$localRaw = $Arg1
				$destRoot = $Arg2
				if ($Recursive -and (Test-Path -LiteralPath $localRaw -PathType Container)) {
					$remoteDest = Get-EffectiveDest $localRaw $destRoot -RemoteOutput
					Send-DirectoryRecursive $clientIn $clientOut $localRaw $remoteDest $Timeout $DataTimeout
				} else {
					$remote = if ($destRoot) { $destRoot } else { Split-Path -Leaf $localRaw }
					Send-File $clientIn $clientOut $localRaw $remote $Timeout $DataTimeout
				}
			}
			"hash" {
				$hashRaw = $Arg1
				$hctx = @{ In = $clientIn; Out = $clientOut; DataTimeout = $DataTimeout; Multi = $true; Files = 0; Failed = 0; Code = 0 }
				if (Test-IsGlob $hashRaw) {
					# -Recursive changes nothing for a glob (as for get): ** is how it goes deeper
					$split = Split-GlobPattern $hashRaw
					$hctx.Regex = ConvertTo-GlobRegex $split.Suffix
					$hctx.Prefix = $split.Prefix
					if (Test-GlobIsComplex $split.Suffix) {
						$callback = {
							param($ctx, $type, $size, $mtime, $relpath, $root)
							if (-not (Test-GlobName $relpath $ctx.Regex)) { return }
							if ($type -ne "F") { return }
							Invoke-HashFile $ctx (Join-RemotePath $root $relpath)
						}
						Invoke-RemoteWalk $clientIn $clientOut $split.Prefix $Timeout $callback $hctx $true
					} else {
						$callback = {
							param($ctx, $type, $size, $mtime, $name)
							if (-not (Test-GlobName $name $ctx.Regex)) { return }
							if ($type -ne "F") { return }
							Invoke-HashFile $ctx (Join-RemotePath $ctx.Prefix $name)
						}
						Invoke-PaginatedList $clientIn $clientOut $split.ListDir $Timeout $callback $hctx $true
					}
					if ($hctx.Files -eq 0) { Fail $ENOENT "no files match $hashRaw" }
				} else {
					$hashPath = Remove-GlobEscapes $hashRaw
					if (-not $Recursive) {
						$hctx.Multi = $false
						Invoke-HashFile $hctx $hashPath
					} else {
						$rs = Get-RemoteStat $clientIn $clientOut $hashPath $Timeout
						if ($null -eq $rs) { Fail-Server $script:RemoteErr "server: $script:RemoteErr ($hashPath)" }
						if ($rs.Type -eq "D") {
							$hashRoot = $hashPath.TrimEnd('/')
							if ([string]::IsNullOrEmpty($hashRoot)) { $hashRoot = "." }
							$callback = {
								param($ctx, $type, $size, $mtime, $relpath, $root)
								if ($type -ne "F") { return }
								Invoke-HashFile $ctx (Join-RemotePath $root $relpath)
							}
							Invoke-RemoteWalk $clientIn $clientOut $hashRoot $Timeout $callback $hctx
						} elseif ($rs.Type -eq "F") {
							$hctx.Multi = $false
							Invoke-HashFile $hctx $hashPath
						} else {
							Fail-Server "not found" "server: not found ($hashPath)"
						}
					}
				}
				if ($hctx.Failed -gt 0) { Fail $hctx.Code "$($hctx.Failed) file(s) could not be hashed" }
			}
			"pwd" {
				Write-Line $clientOut "PWD"
				$resp = Read-LineTimeout $clientIn $Timeout
				if ($null -eq $resp) { Fail-NoReply $Timeout }
				if ($resp.StartsWith("OK ")) {
					Write-Out $resp.Substring(3)
				} elseif ($resp.StartsWith("ERR ")) {
					Fail-Server ($resp.Substring(4)) "server: $($resp.Substring(4))"
				} else {
					Fail $EPROTO "unexpected response: $resp"
				}
			}
			"mkdir" {
				# No -MkdirP flag: Do-Mkdir on the responder side already
				# creates the whole tree unconditionally (see its own
				# comment), so every mkdir here does too.
				$remotePath = $Arg1
				Send-RemoteMkdir $clientIn $clientOut $remotePath $Timeout
				Write-Out "mkdir $remotePath"
			}
			"stat" {
				$remotePath = if ($Arg1) { $Arg1 } else { "." }
				$statExpected = $null
				if ($Arg2) { $statExpected = [int64]$Arg2 }
				$rs = Get-RemoteStat $clientIn $clientOut $remotePath $Timeout
				if ($null -eq $rs) { Fail-Server $script:RemoteErr "server: $script:RemoteErr" }
				# "path:" shows the responder's real absolute filesystem path,
				# not just whatever (possibly relative, possibly bare)
				# argument the user typed - resolved via a second request,
				# PWD, same wire verb the `pwd` subcommand already uses,
				# joined with the now-known-valid remote path. "." (or a path
				# that trims down to it) means the root itself, no "/."
				# suffix.
				Write-Line $clientOut "PWD"
				$pwdResp = Read-LineTimeout $clientIn $Timeout
				$pwdRoot = if ($null -ne $pwdResp -and $pwdResp.StartsWith("OK ")) { $pwdResp.Substring(3) } else { "" }
				$remoteClean = $remotePath.TrimEnd('/')
				if ([string]::IsNullOrEmpty($pwdRoot)) {
					$absPath = $remotePath
				} elseif ([string]::IsNullOrEmpty($remoteClean) -or $remoteClean -eq ".") {
					$absPath = $pwdRoot
				} else {
					$absPath = "$pwdRoot/$remoteClean"
				}
				Write-Out "path:       $absPath"
				if ($rs.Type -eq "D") {
					Write-Out "type:       directory"
				} elseif ($rs.Type -eq "P") {
					# Target not present, but an interrupted PUT left a
					# partial behind (read-only report - see Do-Stat). Size
					# is the partial's bytes so far; the expected total is
					# only known to the user, so "remaining" is computed
					# here, not asked of the responder.
					Write-Out "type:       partial"
					$pstage = Get-RemotePartialName $remoteClean
					if ($null -eq $statExpected) {
						Write-Out "partial:    ($pstage) $(Format-HumanSize $rs.Size) received"
					} elseif ($statExpected -ge $rs.Size) {
						Write-Out "partial:    ($pstage) $(Format-HumanSize $rs.Size) of $(Format-HumanSize $statExpected) ($(Format-HumanSize ($statExpected - $rs.Size)) remaining)"
					} else {
						Write-Out "partial:    ($pstage) $(Format-HumanSize $rs.Size) received, larger than the expected $(Format-HumanSize $statExpected)"
					}
				} else {
					Write-Out "type:       file"
					Write-Out "size:       $($rs.Size) ($(Format-HumanSize $rs.Size))"
				}
				Write-Out "mtime:      $(Format-HumanDate $rs.MTime)"
				Write-Out "atime:      $(Format-HumanDate $rs.ATime)"
				if ($rs.BTime -eq 0) {
					Write-Out "birthtime:  unknown"
				} else {
					Write-Out "birthtime:  $(Format-HumanDate $rs.BTime)"
				}
				if ($rs.Type -eq "D") {
					Write-Out "files:      $($rs.Files)"
					Write-Out "dirs:       $($rs.Dirs)"
				}
			}
			default {
				# Unreachable: the command was validated before gs-netcat.exe started.
				Fail $ENOSYS "internal error: unhandled command '$Command'"
			}
		}
	} catch {
		# Anything a command did not deal with itself - a local file refusing
		# (a read-only partial to resume, a local read that fails mid-upload) -
		# is the OS's refusal: say so, with its errno, instead of ending in
		# PowerShell's own unhandled error, whose status (1, EPERM) this script
		# never uses on purpose. (Ctrl+C is a pipeline-stop, not a failure.)
		if ($_.Exception -is [System.Management.Automation.PipelineStoppedException]) { throw }
		Fail-Local "$Command failed" $_.Exception
	} finally {
		# A Ctrl-C mid-transfer must not leave half a meter on the line.
		Stop-Progress
		Quit-Client
		# Put the process directory and console encoding back (see where
		# they were changed, above).
		try { [System.Environment]::CurrentDirectory = $savedCwd } catch { }
		if ($null -ne $savedOutEnc) { try { [Console]::OutputEncoding = $savedOutEnc } catch { } }
	}
	# A glob/-Recursive run that had to leave files out: the rest were copied, but
	# the run did not do everything it was asked to, so it says so and exits with
	# the status of the first file that failed. Names the local filesystem can't
	# hold (get) and files that exist and may not be replaced (get and put) each
	# get a line.
	if ($script:RefusedCount -gt 0) {
		Write-Err "$($script:RefusedCount) file(s) not copied: they exist and differ from the source (see above) - use -f to overwrite them"
	}
	if ($script:SkippedCount -gt 0) {
		Write-Err "$($script:SkippedCount) name(s) skipped because this filesystem can't hold them - fetch each under a name of your own: get <remote> <local>"
	}
	if ($script:RefusedCount -gt 0 -or $script:SkippedCount -gt 0) { exit $script:RunCode }
	exit 0
}

# ============================================================================
# Worker mode: gs-netcat.exe's own -e just exec'd this same script fresh
# (GSTRANSFER_WORKER=1 inherited from the launcher's own process
# environment through gs-netcat.exe's child-process creation), with
# stdin/stdout now wired to the tunnel. Unchanged from before standalone
# launching existed - this part has no idea whether it got here via the
# launcher above or a manually-typed gs-netcat.exe -e invocation, and
# doesn't need to. ---
# ============================================================================

$stdin = [Console]::OpenStandardInput()
$stdout = [Console]::OpenStandardOutput()
$script:SanitizeLog = $true

# Confinement, the same as the POSIX responder's is_safe_path (see
# ../PROTOCOL.md's "Path rules"): nothing absolute, no ".." or empty
# component, so a path can never leave the starting directory. / is the only
# separator on the wire; here a backslash would *be* a separator (and
# "..\x" would walk out), and "C:x" / "C:\x" a drive, so those are refused -
# which a POSIX responder, where both are ordinary name characters, does not
# need to do.
#
# Past that this is not a list of names Windows may not hold: each component
# is put to Windows itself (Get-NameRefusal), because a name it would quietly
# rewrite - "a." into "a", CON into a device - must not be taken for the file
# the client asked about. Why, and the platform's own errno for it, are left in
# $script:PathWhy / $script:PathCode for the reply (Write-InvalidPath).
$script:PathWhy = ""
$script:PathCode = $EINVAL
function Test-SafePath([string]$p) {
	$script:PathWhy = ""
	$script:PathCode = $EINVAL
	if ([string]::IsNullOrEmpty($p)) { return $false }
	if ($p.StartsWith("/")) { return $false }
	if ($p.Contains("\")) { return $false }
	if ($p.EndsWith("/")) { return $false }
	if ($p -match "^[A-Za-z]:") { return $false }  # drive-letter-rooted
	foreach ($seg in $p.Split("/")) {
		if ($seg -eq "" -or $seg -eq "..") { return $false }
		$r = Get-NameRefusal $seg
		if ($null -ne $r) {
			$script:PathWhy = "name '$seg' $($r.Why)"
			$script:PathCode = $r.Code
			return $false
		}
	}
	return $true
}

# One trailing "/" off a request path, not all of them - what the bash responder
# does with ${path%/}, so "a//" is still refused as having an empty component
# (TrimEnd('/') would have taken it for "a").
function Remove-OneSlash([string]$p) {
	if ($p.EndsWith("/")) { return $p.Substring(0, $p.Length - 1) }
	return $p
}

# The reply to a path Test-SafePath refused: "ERR invalid path", or - when Windows
# itself said the name was too long - the reason for that, with what was found
# wrong with the name as the hint.
function Write-InvalidPath {
	$reason = Get-ErrnoReason $script:PathCode
	$why = ($script:PathWhy -replace '\s+', ' ').Trim()
	if ($why.Length -gt 200) { $why = $why.Substring(0, 200) }
	if ($why -ne "") { Write-Line $stdout "ERR $reason - $why" } else { Write-Line $stdout "ERR $reason" }
}

# The responder's side of Get-ServerErrno: what its own filesystem refused, said
# in the words a client turns back into the same errno - so a full disk here is
# ENOSPC over there, not a lost connection. The reason is one of a fixed few;
# what the OS actually said follows it as the hint (" - Access to the path ...
# is denied."), unless that only repeats the reason. An errno there is no
# reason for is reported as "i/o error", which the client reads as EIO.
function Get-ErrnoReason([int]$code) {
	if ($code -eq $ENOENT) { return "not found" }
	if ($code -eq $EACCES) { return "permission denied" }
	if ($code -eq $EEXIST) { return "file exists" }
	if ($code -eq $ENOTDIR) { return "not a directory" }
	if ($code -eq $EISDIR) { return "is a directory" }
	if ($code -eq $ENOSPC) { return "no space left on device" }
	if ($code -eq $EROFS) { return "read-only file system" }
	if ($code -eq $ENAMETOOLONG) { return "file name too long" }
	if ($code -eq $EILSEQ) { return "illegal byte sequence" }
	if ($code -eq $EBUSY) { return "resource busy" }
	if ($code -eq $EINVAL) { return "invalid path" }
	return "i/o error"
}

# .NET says "already exists" both when the directory to create is itself a file
# (what mkdir calls "File exists") and when an *ancestor* is (what mkdir calls
# "Not a directory"); tell them apart the way the OS would, so both scripts
# report the same errno for the same situation.
function Get-MkdirErrno($ex, [string]$path) {
	$code = Get-LocalErrno $ex
	if ($code -eq $EEXIST -and -not (Test-Path -LiteralPath $path -PathType Leaf)) { $code = $ENOTDIR }
	return $code
}

# Replies "ERR <reason>[ - <hint>]" for the failed filesystem operation behind
# exception $ex, and returns its errno (a caller that goes on to end the session
# exits with it). $code overrides the errno when the caller knows better
# (Get-MkdirErrno).
function Write-FsError($ex, [int]$code = -1) {
	if ($code -lt 0) { $code = Get-LocalErrno $ex }
	$reason = Get-ErrnoReason $code
	while ($null -ne $ex.InnerException -and $ex.GetType().Namespace -eq "System.Management.Automation") { $ex = $ex.InnerException }
	$hint = (($ex.Message -split "`n")[0] -replace '\s+', ' ').Trim()
	if ($hint.Length -gt 200) { $hint = $hint.Substring(0, 200) }
	if ($hint -eq "" -or $hint -ieq $reason) {
		Write-Line $stdout "ERR $reason"
	} else {
		Write-Line $stdout "ERR $reason - $hint"
	}
	return $code
}

# Reports the responder's own starting directory - what "." on the wire
# actually resolves to from the caller's side, since every path
# LIST/GET/PUT/MKDIR accepts is relative to it.
function Do-Pwd {
	Write-Line $stdout "OK $((Get-Location).Path)"
}

# Shared by Do-List/Do-Recurse: given $dir and an already
# [StringComparer]::Ordinal-sorted array of names relative to it (bare
# basenames for Do-List, full /-joined relpaths for Do-Recurse), streams
# "<type> <size> <mtime> <name>" per entry - honoring an optional
# <maxcount>/<cursor> page window - then a plain "END" or "MORE <cursor>"
# if more remain. Sort order must be stable across calls for cursor-
# skipping to mean anything, which is why both callers force Ordinal
# comparison rather than Sort-Object's culture-aware default.
#
# Cursor matching is exact-equality, never an ordering comparison (a
# culture-aware -lt/-gt could disagree with the Ordinal sort that
# produced this list) - skip everything through the entry equal to
# <cursor>, resume right after. Known, accepted edge case: if the tree
# changed between pages and <cursor>'s exact value no longer exists, the
# rest of this page is skipped entirely rather than guessing a nearby
# resume point.
function Send-PaginatedListing([string]$dir, [Nullable[int64]]$maxcount, [string]$cursor, [string[]]$names) {
	$skipping = -not [string]::IsNullOrEmpty($cursor)
	$count = 0
	$last = $null
	for ($i = 0; $i -lt $names.Length; $i++) {
		$name = $names[$i]
		if ($skipping) {
			if ($name -ceq $cursor) { $skipping = $false }   # exact: the bash responder compares bytes
			continue
		}
		$full = if ($dir -eq ".") { $name } else { Join-Path $dir $name }
		# -Force: a Hidden file is an ordinary one; links are not served (Test-IsLink)
		$item = Get-Item -LiteralPath $full -Force -ErrorAction SilentlyContinue
		if ($null -eq $item -or (Test-IsLink $item)) { continue }
		$mtime = [DateTimeOffset]::new($item.LastWriteTimeUtc, [TimeSpan]::Zero).ToUnixTimeSeconds()
		if ($item.PSIsContainer) {
			Write-Line $stdout "D 0 $mtime $name"
		} else {
			Write-Line $stdout "F $($item.Length) $mtime $name"
		}
		$last = $name
		$count++
		if ($maxcount -and $count -ge $maxcount) {
			# Peek for anything left; each page re-walks from scratch so
			# discarding this one peeked entry costs nothing - it's simply
			# re-produced (and re-skipped-past-cursor) next page.
			if ($i + 1 -lt $names.Length) {
				Write-Line $stdout "MORE $last"
				return
			}
			break
		}
	}
	Write-Line $stdout "END"
}

# A trailing "/" is meaningful here (unlike every other verb, which
# just trims it) - it's what disambiguates "list this directory's own
# entry" from "list its contents", the same distinction real shells
# make (`ls junk` vs `ls junk/`). "." (root) has no parent to show it
# relative to, so it always means contents, slash or not.
function Do-List([string]$dir, [Nullable[int64]]$maxcount, [string]$cursor) {
	if ([string]::IsNullOrEmpty($dir)) { $dir = "." }
	$wantContents = ($dir -eq ".")
	if ($dir.EndsWith("/") -and $dir -ne ".") {
		$dir = Remove-OneSlash $dir
		$wantContents = $true
	}
	if ($dir -ne ".") {
		if (-not (Test-SafePath $dir)) { Write-InvalidPath; return }
		if (Test-PathHasLink $dir) { Write-Line $stdout "ERR not found"; return }
		if (Test-Path -LiteralPath $dir -PathType Leaf) {
			if ($wantContents) {
				# Trailing "/" on a path that's actually a file - mirrors
				# real `ls file.txt/` rather than silently falling back
				# to a single-file listing.
				Write-Line $stdout "ERR not a directory"
				return
			}
			# A single file, not a directory - matches real `ls <file>`:
			# list just that one entry instead of erroring. Re-split into
			# parent/leaf so Send-PaginatedListing's own Join-Path-based
			# lookup resolves it exactly like any other entry.
			$parent = [System.IO.Path]::GetDirectoryName($dir)
			if ([string]::IsNullOrEmpty($parent)) { $parent = "." }
			Send-PaginatedListing $parent $maxcount $cursor @([System.IO.Path]::GetFileName($dir))
			return
		}
		if (-not (Test-Path -LiteralPath $dir -PathType Container)) { Write-Line $stdout "ERR not found"; return }
		if (-not $wantContents) {
			# Bare directory name, no trailing "/": list just this one
			# entry (the directory itself), same as the single-file case
			# above - a trailing "/" is what asks for contents instead.
			$parent = [System.IO.Path]::GetDirectoryName($dir)
			if ([string]::IsNullOrEmpty($parent)) { $parent = "." }
			Send-PaginatedListing $parent $maxcount $cursor @([System.IO.Path]::GetFileName($dir))
			return
		}
	}
	# Every name in the directory, the ones that start with a dot too - leaving
	# those out is the client's rule (Invoke-PaginatedRequest), not the responder's.
	# (-Force: Hidden and System files are listed like any other - the bash responder
	# cannot see the attribute either; links are not served. [string[]]: the sort
	# below is only ordinal for real strings - the PSObject-wrapped ones a pipeline
	# hands over fall back to PowerShell's own, case-insensitive comparison.)
	[string[]]$names = @(Get-ChildItem -LiteralPath $dir -Force | Where-Object { -not (Test-IsLink $_) } | ForEach-Object { $_.Name })
	[Array]::Sort($names, [StringComparer]::Ordinal)
	Send-PaginatedListing $dir $maxcount $cursor $names
}

# Recursive counterpart of Do-List - walks the whole subtree natively
# (Get-ChildItem -Recurse doesn't follow reparse points/symlinks into a
# directory by default, same as the single-level Do-List above never has
# to think about it either) instead of the client doing a BFS via
# repeated LIST calls. Every name at any depth is listed, the ones that
# start with a dot too, as in Do-List.
function Do-Recurse([string]$dir, [Nullable[int64]]$maxcount, [string]$cursor) {
	if ([string]::IsNullOrEmpty($dir)) { $dir = "." }
	if ($dir -ne ".") { $dir = Remove-OneSlash $dir }
	if ($dir -ne ".") {
		if (-not (Test-SafePath $dir)) { Write-InvalidPath; return }
		if ((Test-PathHasLink $dir) -or -not (Test-Path -LiteralPath $dir -PathType Container)) { Write-Line $stdout "ERR not found"; return }
	}
	# Get-TreeItems: Hidden and System files are part of the tree, and so are the names
	# with a leading dot; links are neither listed nor entered (PowerShell 5.1's own
	# -Recurse walks into a junction). [string[]]: the sort is only ordinal for real
	# strings - PSObject-wrapped ones from a pipeline fall back to PowerShell's own,
	# case-insensitive comparison.
	[string[]]$names = @(Get-TreeItems $dir | Where-Object { -not $_.Link } | ForEach-Object { $_.Rel })
	[Array]::Sort($names, [StringComparer]::Ordinal)
	Send-PaginatedListing $dir $maxcount $cursor $names
}

# Cheap single-path metadata - every field exists to let the client make
# some specific decision without an extra round trip (see
# docs/gs-transfer-backend-plan.md for the full per-field reasoning, not
# just "it was available"): <type> decides GET vs RECURSE/LIST next;
# <size> decides whether to even attempt a transfer; <mtime> enables
# sync-style skip-if-unchanged logic; <atime> is included but known-
# unreliable on both platforms (Windows disables last-access tracking by
# default since Vista, Linux commonly mounts noatime/relatime) - don't
# trust it for anything load-bearing; <birthtime> is cleanly available
# via .CreationTimeUtc (NTFS always tracks it); <file_count>/<dir_count>
# (immediate children only, directories only - 0/0 for a file; links are not
# counted, every other name is, the ones that start with a dot too: a
# listing has them all) size whether a client should bother paginating a
# later LIST/RECURSE at all.
#
# Two checks, strictly read-only (nothing is created, removed, or
# touched): the target itself first, then - only if the target isn't
# found - whether a partial left by an interrupted PUT exists for it
# (same Test-SafePartial vetting PUT applies before trusting one). That
# second case is reported as type "P" in the same 7-field record: <size>
# is the partial's bytes so far, the times are the partial file's own,
# counts are 0 0. A path that is itself named like a partial
# (.x.partial) is just an ordinary file here - its own partial would be
# ..x.partial.partial by the same rule.
function Do-Stat([string]$path) {
	$path = Remove-OneSlash $path
	if (-not (Test-SafePath $path)) { Write-InvalidPath; return }
	if (Test-PathHasLink $path) { Write-Line $stdout "ERR not found"; return }
	$item = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
	$isPartial = $false
	if ($null -eq $item) {
		$partial = Get-PartialPath $path
		if (-not (Test-SafePartial $partial)) { Write-Line $stdout "ERR not found"; return }
		$item = Get-Item -LiteralPath $partial -Force
		$isPartial = $true
	}
	$mtime = [DateTimeOffset]::new($item.LastWriteTimeUtc, [TimeSpan]::Zero).ToUnixTimeSeconds()
	$atime = [DateTimeOffset]::new($item.LastAccessTimeUtc, [TimeSpan]::Zero).ToUnixTimeSeconds()
	$btime = [DateTimeOffset]::new($item.CreationTimeUtc, [TimeSpan]::Zero).ToUnixTimeSeconds()
	if ($isPartial) {
		Write-Line $stdout "OK P $($item.Length) $mtime $atime $btime 0 0"
	} elseif ($item.PSIsContainer) {
		$children = @(Get-ChildItem -LiteralPath $path -Force -ErrorAction SilentlyContinue | Where-Object { -not (Test-IsLink $_) })
		$fileCount = @($children | Where-Object { -not $_.PSIsContainer }).Count
		$dirCount = @($children | Where-Object { $_.PSIsContainer }).Count
		Write-Line $stdout "OK D 0 $mtime $atime $btime $fileCount $dirCount"
	} else {
		Write-Line $stdout "OK F $($item.Length) $mtime $atime $btime 0 0"
	}
}

# Deliberately separate from Do-Stat, not an optional extra on it -
# reading a whole file to hash it costs O(file size), the opposite of
# Do-Stat's cheap-lookup nature. Reuses Get-PrefixHash completely
# unchanged: hashing the whole file is just n = the full size instead of
# a resume offset, not new crypto code.
#
# Optional <offset> <length> (both passed, or neither): hash just bytes
# [offset, offset+length) instead of the whole file - cost is O(length),
# and the range has to fit inside the file ("ERR invalid range"
# otherwise). Read-only like every other check.
function Do-Hash([string]$path, [string]$offsetStr, [string]$lengthStr) {
	$path = Remove-OneSlash $path
	if (-not (Test-SafePath $path)) { Write-InvalidPath; return }
	if (Test-PathHasLink $path) { Write-Line $stdout "ERR not found"; return }
	if (Test-Path -LiteralPath $path -PathType Container) { Write-Line $stdout "ERR is a directory"; return }
	if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-Line $stdout "ERR not found"; return }
	$size = (Get-Item -LiteralPath $path -Force).Length
	# 18 digits keeps the arithmetic below inside int64.
	$ranged = -not [string]::IsNullOrEmpty($offsetStr)
	if ($ranged -and ($offsetStr -notmatch '^[0-9]{1,18}$' -or $lengthStr -notmatch '^[0-9]{1,18}$' `
		-or ([int64]$offsetStr + [int64]$lengthStr) -gt $size)) {
		Write-Line $stdout "ERR invalid range"
		return
	}
	# Hashing opens the file: if the filesystem refuses, that refusal is the reply -
	# never the hash of nothing.
	try {
		$digest = if ($ranged) { Get-RangeHash $path ([int64]$offsetStr) ([int64]$lengthStr) } else { Get-PrefixHash $path $size }
	} catch {
		[void](Write-FsError $_.Exception)
		return
	}
	Write-Line $stdout "OK $digest"
}

function Do-Get([string]$path, [string]$offsetStr, [string]$claimedHash) {
	$path = Remove-OneSlash $path
	if (-not (Test-SafePath $path)) { Write-InvalidPath; return }
	if (Test-PathHasLink $path) { Write-Line $stdout "ERR not found"; return }
	if (Test-Path -LiteralPath $path -PathType Container) { Write-Line $stdout "ERR is a directory - use recursive get (-r) instead"; return }
	if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { Write-Line $stdout "ERR not found"; return }
	$size = (Get-Item -LiteralPath $path -Force).Length

	# "OK <n>" promises <n> bytes: a file the filesystem won't let us open has
	# to be refused *now*, not after the client has been told to wait. (A read
	# that fails part-way, after the promise, leaves the client short of bytes
	# with no way to resynchronize on this connection - the dispatch loop ends
	# the session rather than answer its next request into the middle of a
	# payload.)
	try {
		$fs = Open-SharedRead $path
	} catch {
		[void](Write-FsError $_.Exception)
		return
	}
	try {
		if ([string]::IsNullOrEmpty($offsetStr)) {
			$script:Committed = $true
			Write-Line $stdout "OK $size"
			Copy-ExactBytes $fs $stdout $size
			Assert-SentAll $path $size
			return
		}

		# Resume request: offsetStr/claimedHash describe the bytes the
		# client already has. Only the overlap gets hashed here, never the
		# whole file - see ../PROTOCOL.md's "Partial-file safety".
		$offset = 0L
		if (-not [int64]::TryParse($offsetStr, [ref]$offset) -or $offset -lt 0 -or $offset -gt $size) {
			Write-Line $stdout "ERR invalid offset"
			return
		}
		$actualHash = Get-PrefixHash $path $offset
		if ($actualHash -cne $claimedHash) {
			Write-Line $stdout "ERR resume mismatch"
			return
		}
		$remaining = $size - $offset
		$script:Committed = $true
		Write-Line $stdout "OK $remaining"
		if ($remaining -gt 0) {
			[void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin)
			Copy-ExactBytes $fs $stdout $remaining
			Assert-SentAll $path $remaining
		}
	} finally { $fs.Close() }
}

# A GET promised a number of bytes and Copy-ExactBytes sent fewer: the file was
# truncated under the transfer. The client would wait for the rest (and read the
# next reply as payload), so the session ends here - it sees the connection drop
# at once and keeps its partial.
function Assert-SentAll([string]$path, [int64]$promised) {
	if ($script:CopiedBytes -ge $promised) { return }
	Write-Err "gs-transfer: GET for '$path': the file became shorter ($($script:CopiedBytes) of $promised bytes could be read) - ending the session"
	exit 1
}

function Do-Mkdir([string]$path) {
	$path = Remove-OneSlash $path
	if (-not (Test-SafePath $path)) { Write-InvalidPath; return }
	# mkdir -p would create what is missing around a link and leave the link alone:
	# what is in the way is a file the protocol cannot see
	if (Test-PathHasLink $path) { Write-Line $stdout "ERR file exists"; return }
	try {
		# CreateDirectory is mkdir -p (creates the parents, succeeds if the
		# directory is already there, throws if a file is in the way) and,
		# unlike New-Item -Path, has no wildcard reading of [ ] * ? in names.
		[void][System.IO.Directory]::CreateDirectory($path)
		Write-Line $stdout "OK"
	} catch {
		[void](Write-FsError $_.Exception (Get-MkdirErrno $_.Exception $path))
	}
}

# Has this request got to the point where the client will act on what it was
# told - a GET's "OK <n>" (n bytes follow), a PUT's FRESH/RESUME (the client now
# sends its answer and a payload)? Until then an unexpected failure can still be
# answered with an ordinary ERR and the session goes on; after it, the position
# in the stream is unknown and the only safe thing is to end the session (see the
# catch around the dispatch at the bottom). Reset for every request.
$script:Committed = $false

# Reads and discards the next $count bytes of the request stream. A refusal
# that comes before any of a payload was consumed leaves it sitting there; it
# has to be skipped so the next request is read as a request. Streamed in
# chunks - an upload can be far bigger than memory.
function Skip-Payload([int64]$count) {
	if ($count -gt 0) { Copy-ExactBytes $stdin ([System.IO.Stream]::Null) $count }
}

# Copies the next $count bytes of the request stream into the open staging file
# $fs (already positioned where they go) and closes it. If the filesystem
# refuses a write (a full disk, a quota, an I/O error) there is no telling how
# much of the stream the copy had consumed - so the stream can no longer be told
# apart from the next request - and the only safe thing left is to say what the
# filesystem said and END THE SESSION. (The staging file stays: a later PUT
# resumes it.) A stream that merely ends early is not a failure here: it is
# caught by the size check in Do-Put.
function Copy-PutPayload([System.IO.FileStream]$fs, [int64]$count, [string]$partial) {
	try {
		if ($count -gt 0) { Copy-ExactBytes $stdin $fs $count }
	} catch {
		$ex = $_.Exception
		Write-Err "gs-transfer: PUT: writing '$partial' failed ($($ex.Message)) - ending the session, the request stream is out of step"
		$code = Write-FsError $ex
		try { $fs.Close() } catch { }
		exit $code
	}
	$fs.Close()
}

# Does anything exist at $p? Fail closed: only a definite "not there" is absence.
# Get-Item -ErrorAction SilentlyContinue (and Test-Path) say "no" for a file that
# is hidden, unreadable or held open - a target that must not be replaced under
# the client's feet. GetAttributes does not follow a link (a dangling one still
# exists) and says why when it throws: not-found is absence, anything else (access
# denied, a name the OS cannot read) is "something is there".
function Test-TargetExists([string]$p) {
	try {
		[void][System.IO.File]::GetAttributes($p)
		return $true
	} catch [System.IO.FileNotFoundException] {
		return $false
	} catch [System.IO.DirectoryNotFoundException] {
		return $false
	} catch {
		return $true
	}
}

# Copies the first $n bytes of $src into the open stream $dst, hashing them as
# they go: the lowercase hex SHA-256 of what was copied, or $null when the file
# held fewer than $n bytes. What is hashed is what is written, so the caller can
# compare it with what it offered before it accepts anything on top of the copy.
function Copy-PrefixHashing([string]$src, [System.IO.Stream]$dst, [int64]$n) {
	$in = Open-SharedRead $src
	try {
		$sha = [System.Security.Cryptography.SHA256]::Create()
		$buf = New-Object byte[] 65536
		$left = $n
		while ($left -gt 0) {
			$read = $in.Read($buf, 0, $(if ($left -lt $buf.Length) { [int]$left } else { $buf.Length }))   # not [Math]::Min: it binds (Int32, Int32) and throws from 2 GiB on
			if ($read -le 0) { return $null }
			$dst.Write($buf, 0, $read)
			[void]$sha.TransformBlock($buf, 0, $read, $null, 0)
			$left -= $read
		}
		[void]$sha.TransformFinalBlock([byte[]]::new(0), 0, 0)
		return [BitConverter]::ToString($sha.Hash).Replace("-", "").ToLower()
	} finally {
		$in.Close()
	}
}

# PUT is a 4-step handshake, not a single fire-and-forget request -
# see ../PROTOCOL.md's "Wire format". Unlike GET, the client can't
# unilaterally decide whether to resume: the partial lives on *this*
# side, so this side has to offer its state first, before any bytes
# flow, which is also why path validation can fail here with no
# draining needed at all (nothing's been sent yet):
#   1. client:  PUT <path> <size>
#   2. us:      FRESH | RESUME <offset> <hash> | ERR <reason>
#   3. client:  RESTART | RESUME <offset>
#   4. client streams <size> bytes (RESTART) or <size-offset> bytes
#      (RESUME); us: OK | OK staged | ERR <reason>
#
# What is offered is the staging file's bytes (a resume) or - when the staging
# file holds nothing - the first bytes of an existing, shorter target, as the
# start of an append: accepting that offer makes a staging copy of those bytes
# (checked against the offered hash before any of the payload is read) and only
# the rest of the file is sent. This side keeps no policy about whether a file
# may be replaced; it only refuses to *surprise* the client: an existing target
# is never replaced because a data phase ended ("OK staged": the copy is
# complete and waits), only by the ordinary resume handshake at offset == size -
# the client asking for the install, with a zero-byte send. A new copy of an
# existing file needs room for itself while the old one still stands, so that is
# checked before anything is offered.
function Do-Put([string]$path, [int64]$size) {
	if (-not (Test-SafePath $path)) {
		Write-InvalidPath
		return
	}
	# A link above the file means the directory is not there (as far as the protocol
	# goes); a link where the file belongs is something in the way that must not be
	# replaced - or written through.
	$lastSlash = $path.LastIndexOf('/')
	if ($lastSlash -gt 0 -and (Test-PathHasLink $path.Substring(0, $lastSlash))) { Write-Line $stdout "ERR not found"; return }
	if (Test-PathHasLink $path) { Write-Line $stdout "ERR file exists"; return }
	# The final step is a move, and a move into an existing directory puts the
	# file *inside* it - a PUT onto a directory would report OK with the data in
	# the wrong place.
	if (Test-Path -LiteralPath $path -PathType Container) {
		Write-Line $stdout "ERR is a directory"
		return
	}

	$partial = Get-PartialPath $path
	$offerKind = "none"
	$offerOffset = 0L
	$offerHash = ""
	$offerSig = ""
	$soff = 0L
	if (Test-SafePartial $partial) {
		$soff = (Get-Item -LiteralPath $partial -Force).Length
		# Offered when it is a prefix candidate (not longer than the file) - or empty
		# for an empty file, where "all of it" is nothing to send.
		if ($soff -le $size -and ($soff -gt 0 -or $size -eq 0)) {
			$offerKind = "staged"
			$offerOffset = $soff
		}
	}

	# Replacing an existing file means holding the old and the new at once: the
	# new copy has to fit before a byte of it is accepted. Anything at the path
	# counts as existing; only a definite absence does not. A staging file already
	# there is resumed, or removed to start over - either way what it holds is not
	# needed again.
	if (Test-TargetExists $path) {
		$need = $size
		if ($offerKind -eq "staged") { $need = $size - $offerOffset }
		if (-not (Test-SpaceFor (Split-Path -Parent $partial) $need)) {
			Write-Line $stdout "ERR no space left on device - $need bytes needed, $($script:FreeBytes) available"
			return
		}
		# With nothing in the staging file to resume, a plain file that is shorter
		# than the new one may be the start of it: offer its bytes. What the offer is
		# made of (size and modification time to the tick) is remembered, to notice
		# if the file changes before the answer comes.
		if ($offerKind -eq "none" -and $soff -eq 0) {
			$ti = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
			if ($null -ne $ti -and -not $ti.PSIsContainer -and -not ($ti.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -and $ti.Length -gt 0 -and $ti.Length -lt $size) {
				$offerKind = "target"
				$offerOffset = $ti.Length
				$offerSig = "$($ti.Length):$($ti.LastWriteTimeUtc.Ticks)"
			}
		}
	}

	# May throw (a sharing violation): nothing is promised yet, so that is still just an ERR.
	if ($offerKind -eq "staged") {
		$offerHash = Get-PrefixHash $partial $offerOffset
	} elseif ($offerKind -eq "target") {
		$offerHash = Get-PrefixHash $path $offerOffset
	}
	$script:Committed = $true                            # from here the client sends its answer and a payload
	if ($offerKind -ne "none") {
		Write-Line $stdout "RESUME $offerOffset $offerHash"
	} else {
		Write-Line $stdout "FRESH"
	}

	$decision = Read-Line $stdin $script:MaxRequestLine
	if ($null -eq $decision) { return }

	$decParts = $decision.Split(" ", 2)
	$decVerb = $decParts[0]
	$decOffset = 0L
	# -ceq / -cmatch: the verbs are upper case on the wire ("restart" is not RESTART), and the
	# offset is 1 to 18 decimal digits, nothing else ([int64]::TryParse takes a sign and blanks)
	if ($decVerb -ceq "RESTART") {
		$decOffset = 0L
	} elseif ($decVerb -ceq "RESUME" -and $decParts.Length -gt 1 -and $decParts[1] -cmatch '^[0-9]{1,18}$' -and
			[int64]::TryParse($decParts[1], [ref]$decOffset) -and $decOffset -le $size) {
		# parsed into $decOffset above
	} else {
		Write-Line $stdout "ERR unexpected reply"
		return
	}
	$remaining = $size - $decOffset

	$resumeOk = $false
	if ($decVerb -eq "RESUME" -and $offerKind -ne "none" -and $decOffset -eq $offerOffset) {
		if ($offerKind -eq "target") {
			# The offer was made from the target: its first bytes become the start of
			# the staging file. Every refusal here happens before any payload is read,
			# so each drains it and the session carries on in step.
			$ti = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
			$now = if ($null -ne $ti) { "$($ti.Length):$($ti.LastWriteTimeUtc.Ticks)" } else { "" }
			if ($now -ne $offerSig) {
				Skip-Payload $remaining
				Write-Err "gs-transfer: PUT for '$path': the file changed between the offer and the answer"
				Write-Line $stdout "ERR offset mismatch"
				return
			}
			if (-not (Reset-Partial $partial)) {
				Skip-Payload $remaining
				Write-Line $stdout "ERR staging blocked"
				return
			}
			$fs = New-ExclusiveFile $partial
			if ($null -eq $fs) {
				Skip-Payload $remaining
				[void](Write-FsError $script:LocalEx)
				return
			}
			# The copy is only worth keeping if it is exactly what was offered: what
			# the client checked against its own bytes. The file may have been changed
			# (or removed) after all - what is copied is hashed as it goes, and
			# compared before any tail is accepted onto it.
			$copyHash = $null
			$copyEx = $null
			try {
				$copyHash = Copy-PrefixHashing $path $fs $offerOffset
			} catch {
				$copyEx = $_.Exception
			} finally {
				$fs.Close()
			}
			if ($null -ne $copyEx -or $copyHash -ne $offerHash) {
				try { [System.IO.File]::Delete($partial) } catch { }
				Skip-Payload $remaining
				if ($null -ne $copyEx) {
					[void](Write-FsError $copyEx)
				} else {
					Write-Err "gs-transfer: PUT for '$path': the file changed while its first bytes were copied"
					Write-Line $stdout "ERR offset mismatch"
				}
				return
			}
		}
		if (Test-SafePartial $partial) { $resumeOk = $true }
	}

	if ($resumeOk) {
		# Open it for appending *before* reading any of the payload: if the
		# filesystem refuses, nothing has been consumed yet, so the payload can
		# be drained and the session carries on in step.
		try {
			$fs = [System.IO.File]::Open($partial, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write)
			[void]$fs.Seek(0, [System.IO.SeekOrigin]::End)
		} catch {
			if ($null -ne $fs) { $fs.Close() }
			Skip-Payload $remaining
			[void](Write-FsError $_.Exception)
			return
		}
		Copy-PutPayload $fs $remaining $partial
	} elseif ($decVerb -eq "RESUME") {
		# Client echoed an offset we never offered (stale/confused) -
		# drain to stay in sync, but don't write anything anywhere: the
		# incoming bytes are only the *tail* past some offset, never
		# safe to treat as if they were the whole file.
		Skip-Payload $remaining
		Write-Line $stdout "ERR offset mismatch"
		return
	} else {
		# The staging file is a sibling of the target, so the target's
		# directory has to exist before it can be created: a PUT creates
		# any missing parents (a resume never needs this - its partial is
		# already there). [IO.Directory]::CreateDirectory rather than
		# New-Item -Path, which would read [ ] * ? in a name as wildcards.
		#
		# Every refusal below happens before any payload is read, so each
		# drains it and the session carries on in step. What the filesystem
		# said is what the client is told - except when the staging path is
		# occupied by something that isn't ours to remove (a reparse point, a
		# directory): that is our own safety rule, "staging blocked".
		$dir = Split-Path -Parent $path
		if (-not [string]::IsNullOrEmpty($dir)) {
			try {
				[void][System.IO.Directory]::CreateDirectory($dir)
			} catch {
				Skip-Payload $remaining
				[void](Write-FsError $_.Exception (Get-MkdirErrno $_.Exception $dir))
				return
			}
		}
		if (-not (Reset-Partial $partial)) {
			Skip-Payload $remaining
			Write-Line $stdout "ERR staging blocked"
			return
		}
		$fs = New-ExclusiveFile $partial
		if ($null -eq $fs) {
			Skip-Payload $remaining
			[void](Write-FsError $script:LocalEx)
			return
		}
		Copy-PutPayload $fs $remaining $partial
	}

	# Copy-ExactBytes just stops on an early EOF, so a connection that
	# dies mid-upload would otherwise be renamed into place as if it were
	# complete (and the partial that resume depends on would be gone).
	# Only a staging file holding exactly the announced size is ever
	# completed - a short one is kept as the partial for a later resume.
	$got = (Get-Item -LiteralPath $partial).Length
	if ($got -ne $size) {
		Write-Err "gs-transfer: PUT for '$path' ended early ($got of $size bytes) - partial kept for a later resume"
		Write-Line $stdout "ERR incomplete"
		return
	}

	# An existing file is not replaced because a transfer ended: the copy is
	# complete and waits ("OK staged"), and the client - which knows what it was
	# asked to do, and what is at the other end now - asks for the install with the
	# ordinary resume handshake at the full size, no bytes following. Looked at
	# *now*, not as it was when the transfer started.
	if ((Test-TargetExists $path) -and -not ($decVerb -eq "RESUME" -and $remaining -eq 0)) {
		Write-Line $stdout "OK staged"
		return
	}

	# Only an install that actually happened is OK: the move can still be
	# refused (the target is a directory, a permission, the filesystem's own
	# rules about the name) and the client must hear that - the staging file
	# stays, so a later PUT can resume it. (Install-StagedFile throws what the OS
	# said; where there is a target it is replaced in one step, where there is
	# none nothing is overwritten.)
	try {
		Install-StagedFile $partial $path
	} catch {
		Write-Err "gs-transfer: PUT for '$path' could not be installed: $($_.Exception.Message)"
		[void](Write-FsError $_.Exception)
		return
	}
	Write-Line $stdout "OK"
}

# Request arguments. Every path - and the LIST/RECURSE cursor - arrives
# double-quoted, so a path can never be mistaken for the numeric/hash
# fields that follow it, whatever it contains:
#     "<text>"   \\ = a backslash, \" = a double quote, \n / \r = a
#                newline / carriage return; any other \x reads as x
# Read-QuotedArg decodes the quoted token at the front of $s: returns
# $null unless $s starts with a well-formed one, else an object with
# .Value (decoded) and .Rest (what follows it, minus the one separating
# space). [regex]::Replace + MatchEvaluator rather than chained .Replace()
# calls, because the escapes have to be undone left to right in one pass
# ("\\n" is a backslash followed by an n, not a newline).
function Read-QuotedArg([string]$s) {
	if ($s -match '^"((?:\\.|[^"\\])*)"(?: (.*))?$') {
		$body = $Matches[1]
		$rest = if ($Matches[2]) { $Matches[2] } else { "" }
		$value = [regex]::Replace($body, '\\(.)', [System.Text.RegularExpressions.MatchEvaluator]{
			param($m)
			switch -CaseSensitive ($m.Groups[1].Value) {
				'n' { "`n" }
				'r' { "`r" }
				default { $m.Groups[1].Value }
			}
		})
		return [PSCustomObject]@{ Value = $value; Rest = $rest }
	}
	return $null
}

# What may follow the quoted path of a LIST/RECURSE request:
# [<maxcount> ["<cursor>"]]. Returns an object with .Max ($null or an int)
# and .Cursor ($null or the decoded cursor), or $null if malformed.
function Read-PagedTail([string]$t) {
	if ([string]::IsNullOrEmpty($t)) { return [PSCustomObject]@{ Max = $null; Cursor = $null } }
	$max = 0L
	# a number is 1 to 18 decimal digits (leading zeros are just zeros), and a page of no
	# entries could never get anywhere
	if ($t -cmatch '^([0-9]{1,18})$') {
		$max = [int64]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
		if ($max -le 0) { return $null }
		return [PSCustomObject]@{ Max = $max; Cursor = $null }
	}
	if ($t -cmatch '^([0-9]{1,18}) ("[\s\S]*)$') {
		$max = [int64]::Parse($Matches[1], [System.Globalization.CultureInfo]::InvariantCulture)
		if ($max -le 0) { return $null }
		$q = Read-QuotedArg $Matches[2]
		if ($null -ne $q -and $q.Rest -eq "") { return [PSCustomObject]@{ Max = $max; Cursor = $q.Value } }
	}
	return $null
}

# No legitimate request is anywhere near this long (a path of PATH_MAX bytes, every byte of
# it escaped, plus a cursor of the same size); the bash responder's decoder is quadratic in
# the number of escapes, so the limit keeps both responders from being kept busy by one line.
$script:MaxRequestLine = 32768
while ($true) {
	$line = Read-Line $stdin $script:MaxRequestLine
	if ($null -eq $line) { break }  # EOF
	if ($script:LineTooLong) {
		Write-Err "gs-transfer: request line of more than $($script:MaxRequestLine) bytes refused"
		Write-Line $stdout "ERR invalid request"
		continue
	}
	$parts = $line.Split(" ", 2)
	$cmd = $parts[0]
	$rest = if ($parts.Length -gt 1) { $parts[1] } else { "" }
	# Every verb that takes a path takes it as the first, quoted argument:
	# decode it once here and keep whatever follows it for the verb's own
	# trailing fields. A request that doesn't fit is answered right here -
	# every request gets a response.
	$qpath = ""
	$qtail = ""
	if ($cmd -cin @("LIST", "RECURSE", "GET", "PUT", "MKDIR", "STAT", "HASH")) {
		$q = Read-QuotedArg $rest
		if ($null -eq $q) {
			Write-Err "gs-transfer: malformed $cmd request (path must be a quoted argument)"
			Write-Line $stdout "ERR invalid request"
			continue
		}
		$qpath = $q.Value
		$qtail = $q.Rest
		# The provider cmdlets take a leading "~" for the home directory even with
		# -LiteralPath; on the wire it is an ordinary name, as it is for the bash responder.
		if ($qpath.StartsWith("~", [StringComparison]::Ordinal)) { $qpath = "./" + $qpath }
	}
	$script:Committed = $false
	try {
		# -CaseSensitive: the verbs are upper case on the wire, and "get" is not
		# GET (the bash responder says "unknown command" to it).
		switch -CaseSensitive ($cmd) {
			"PWD"  { Do-Pwd }
			"LIST" {
				# "<path>" [<maxcount> ["<cursor>"]]
				$pt = Read-PagedTail $qtail
				if ($null -eq $pt) { Write-Line $stdout "ERR invalid request" } else { Do-List $qpath $pt.Max $pt.Cursor }
			}
			"RECURSE" {
				# Same argument shape as LIST.
				$pt = Read-PagedTail $qtail
				if ($null -eq $pt) { Write-Line $stdout "ERR invalid request" } else { Do-Recurse $qpath $pt.Max $pt.Cursor }
			}
			"STAT" {
				# "<path>" and nothing else.
				if ($qtail -eq "") { Do-Stat $qpath } else { Write-Line $stdout "ERR invalid request" }
			}
			"HASH" {
				# "<path>" [<offset> <length>]
				if ($qtail -eq "") {
					Do-Hash $qpath "" ""
				} elseif ($qtail -cmatch '^([0-9]{1,18}) ([0-9]{1,18})$') {
					Do-Hash $qpath $Matches[1] $Matches[2]
				} else {
					Write-Line $stdout "ERR invalid request"
				}
			}
			"GET"  {
				# "<path>" [<offset> <sha256>]
				if ($qtail -eq "") {
					Do-Get $qpath "" ""
				} elseif ($qtail -cmatch '^([0-9]{1,18}) ([0-9a-f]{64})$') {
					Do-Get $qpath $Matches[1] $Matches[2]
				} else {
					Write-Line $stdout "ERR invalid request"
				}
			}
			"MKDIR" {
				# "<path>" and nothing else.
				if ($qtail -eq "") { Do-Mkdir $qpath } else { Write-Line $stdout "ERR invalid request" }
			}
			"PUT"  {
				# "<path>" <size>
				$putSize = 0L
				if ($qtail -cmatch '^[0-9]{1,18}$' -and [int64]::TryParse($qtail, [ref]$putSize)) {
					Do-Put $qpath $putSize
				} else {
					Write-Line $stdout "ERR invalid request"
				}
			}
			"QUIT" { exit 0 }
			default {
				# Every request must get a response, even a bad one - see the
				# matching comment in gs-transfer.sh for why (an unanswered
				# request leaves the client's read blocked forever).
				Write-Line $stdout "ERR unknown command"
			}
		}
	} catch {
		# A verb threw something it did not handle itself. Say what the
		# filesystem (or whatever) said and carry on - unless the request had
		# got as far as promising something ($script:Committed): a GET that has
		# said "OK <n>" may have started its payload, a PUT that has said
		# FRESH/RESUME is about to be sent one. From there the position in the
		# stream is unknown, a reply could be taken for file data (or the file's
		# bytes for requests), and the only safe thing is to end the session.
		# Before that point (a path check, hashing a partial that another
		# program holds open) nothing has been promised, so an ERR is in step.
		Write-Err "gs-transfer: $cmd failed: $($_.Exception.Message)"
		if ($script:Committed) { exit (Get-LocalErrno $_.Exception) }
		[void](Write-FsError $_.Exception)
	}
}
