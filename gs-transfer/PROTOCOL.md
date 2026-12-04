# gs-transfer protocol

A minimal, text-based file-transfer protocol designed to run entirely
inside an already-established `gsocket`/`gs-netcat` tunnel. It does not
touch GSRN rendezvous or SRP-TLS itself - `gs-netcat` (the real upstream
binary on POSIX, `gs-netcat.exe` on Windows) is used unmodified, purely as
the transport, in one of two ways:

- **Responder** (the `-l` / listening side): `gs-netcat` execs a gs-transfer
  responder script via its existing `-e <command>` flag. The script's
  stdin/stdout are the tunnel - no socket code needed in the script at all.
  The responder script is itself both halves of this: run standalone
  (`gs-transfer-server.sh`/`.ps1 [-s <secret>|-k <file>] [-T]`), it launches
  `gs-netcat` itself with `-e` pointing back at itself, so there's no
  `gs-netcat` command line to construct by hand - or it can still be
  exec'd manually exactly as above, unchanged. See **Standalone launching**
  below for how one script manages to be both the launcher and the `-e`
  target.
- **Dialer** (the client side): a gs-transfer client script spawns
  `gs-netcat`/`gs-netcat.exe` itself as a subprocess (a bash `coproc`, or
  the platform equivalent) to get a pipe to the tunnel, then speaks this
  protocol over it.

This keeps gs-transfer purely supplemental: it never modifies `gs-netcat`,
`gs-tunnel`, or any file under `lib/`/`tools/`.

## Secret handling

Same convention as the rest of this project - `gs-transfer-client.sh` and
the standalone-launcher half of each responder script accept `gs-netcat`'s
own secret/proxy flags directly and pass them straight through unmodified,
inventing nothing new:

- `-s <secret>`: the secret as a literal argument.
- `-k <file>`: the secret read from a file's contents instead - `gs-netcat`'s
  own man page recommends this specifically, since a secret on the command
  line is visible in `ps`/shell history (`-k` wins if both `-s` and `-k` are
  given - `gs-netcat`'s own precedence, not reimplemented here).
- `-T`: route the connection through a SOCKS5 proxy (normally TOR, default
  `127.0.0.1:9050`, overridable via `gs-netcat`'s own `GSOCKET_SOCKS_IP`/
  `GSOCKET_SOCKS_PORT` environment variables - not flags of `-T` itself).

If none of `-s`/`-k` are given, falls through to the `gs-netcat` subprocess's
own `GSOCKET_ARGS` environment-variable handling (`tools/utils.c`'s
`GS_getenv("GSOCKET_ARGS")` - the same mechanism upstream's own `blitz`
script uses to avoid putting secrets in `ps` output). gs-transfer does not
add any new secret-storage or alias mechanism.

## Standalone launching

Each responder script (`gs-transfer-server.sh`, `gs-transfer-server.ps1`)
is both the thing a user runs directly *and* the thing `gs-netcat`'s `-e`
execs - the same file plays both roles, detected at runtime rather than
split into two files, so there's nothing extra to deploy:

1. **Launcher**: run with no special environment/stdin state, it parses
   `-s`/`-k`/`-T`, builds `gs-netcat -l [those flags] -e <itself>`, and
   execs/launches that.
2. **Worker**: `gs-netcat`'s own `-e` then runs that same script again,
   this time with stdin/stdout wired to the tunnel - this half is
   completely unchanged from before standalone launching existed, and
   has no idea whether it was reached via the launcher above or a
   manually-typed `gs-netcat -l -e /path/to/this/script`.

### Telling the two apart

- **An explicit marker** (`GSTRANSFER_WORKER=1` / `$env:GSTRANSFER_WORKER`)
  the launcher sets on itself just before becoming `gs-netcat` - inherited
  through `gs-netcat`'s own child-process creation for its `-e` command,
  so by the time *that* process starts, the marker is already there.

**POSIX**: the marker is the *only* signal - `GSTRANSFER_WORKER=1` must be
set for worker mode to trigger. This used to be OR'd with a second,
fallback signal ("does stdin look like a pipe?", via bash's `-p` test) to
keep a manually-typed `gs-netcat -l -e /path/to/this/script` (no launcher,
no marker) working. Dropped: a pipe-type stdin isn't unique to `gs-netcat`'s
`-e` - e.g. `parallel -j1 --ungroup gs-transfer.sh -s secret ls {} ::: ...`
tripped it for an ordinary client invocation, which then read immediate
EOF and exited instead of running the client. The manual invocation style
now needs the marker set explicitly too:
`GSTRANSFER_WORKER=1 gs-netcat -s <secret> -l -e /path/to/gs-transfer.sh`.

**Windows**: still uses the marker OR a fallback pipe check, unchanged -
`gs-netcat.exe` wires a `-e` child's stdin to a pipe (confirmed directly
against this project's own `win_childproc.c`: `CreatePipe`, not a console
or file handle). This is deliberately a precise pipe-or-not check (the raw
Win32 `GetFileType`, checked for exactly `FILE_TYPE_PIPE` i.e. `3`) - not
.NET's `Console.IsInputRedirected`, which was tried first and rejected:
it's also true for a plain `/dev/null` redirect, which would have been
misread as a worker. It also requires *no console window*
(`GetConsoleWindow() == NULL`) at the same time, specifically to avoid
misreading an interactive ConPTY session (which also has pipe-backed
stdio under the hood) as a worker.

### Windows: a bare script path doesn't work as `-e`'s value

`-e`'s value becomes whatever the underlying `gs-netcat` directly execs -
on Windows, confirmed against this project's own `win_childproc.c`,
that's a raw Win32 `CreateProcess` call with the value passed through
*verbatim* as the command line, no shell in between at all. A shebang
line is a convention the *kernel* interprets on `exec()` - Windows'
`CreateProcess` has no concept of it, so a bare `.sh` path there isn't
something it can run directly, and (confirmed by direct testing) isn't
even a path it can resolve at all if it's POSIX-style (`/c/Users/...` -
a leading `/` means "root of the current drive" to Win32, not an MSYS
path). The bash launcher works around both problems together: on
MSYS/Cygwin specifically (detected via `uname -o`), it resolves its own
interpreter (`command -v bash`) and its own script path, converts both to
Windows-style via `cygpath -w`, and builds the `-e` value as
`"<bash.exe>" "<script.ps1-or-.sh path>"` - naming the interpreter
explicitly rather than relying on execute-bit-plus-shebang, which also
works unconditionally on real POSIX (`bash <path>` needs neither a
shebang nor `+x`), so there's no reason to make this MSYS-only beyond the
path-style conversion. The PowerShell launcher never had this problem in
the first place - `$PSCommandPath` is already native Windows-style, and
it already explicitly names `powershell.exe` rather than relying on any
exec-by-association convention.

## Wire format

Line-oriented for control (one request/response per line, LF-terminated),
exact-byte-count for data - never delimiter-based for binary payloads, so
a file's own content can never be confused with protocol framing.

### Requests (client -> responder)

```
LIST    "<path>" [<maxcount> ["<cursor>"]]
RECURSE "<path>" [<maxcount> ["<cursor>"]]
GET     "<path>" [<offset> <hash>]
PUT     "<path>" <size>
MKDIR   "<path>"
STAT    "<path>"
HASH    "<path>" [<offset> <length>]
PWD
QUIT
```
Every path (and the `LIST`/`RECURSE` cursor) is a double-quoted argument;
numbers and the hash are bare - see **Quoted arguments** below. `PWD`
takes no argument and answers `OK <absolute path of the responder's
starting directory>` - what `"."` means in every path.

`LIST ""` (an empty path, same as `LIST "."`) lists the responder's
current working directory;
`LIST "<path>"` lists a subdirectory relative to it. If `<path>` names a
plain file rather than a directory, `LIST` returns a listing of exactly
that one entry (matching real `ls <file>`) instead of an error - and a
bare *directory* path (no trailing `/`) gets the same one-entry
treatment, matching real `ls dirname` vs `ls dirname/`: `LIST dirname`
lists the `dirname` entry itself, `LIST dirname/` lists what's inside
it. A trailing `/` on a path that turns out to be a plain file is
`ERR not a directory`, not a silent single-file listing. This
distinction is `LIST`-only - every other verb's path is never a
"contents vs. entry" question, so a trailing `/` is simply stripped
there (see **Path rules** below). `RECURSE <path>` walks
the whole subtree under `<path>` instead of just its immediate children -
see **Pagination (LIST, RECURSE)** below for `<maxcount>`/`<cursor>` on
both verbs, and **Recursion (`-r`)**/**Globbing** below for how the
client actually uses it. `<path>` in
`GET`/`PUT`/`MKDIR`/`RECURSE`/`STAT`/`HASH` may include `/`-separated
subdirectories (e.g. `logs/2026-11-01.txt`) - see **Path rules** below for
exactly what's allowed. `GET`'s optional `<offset> <hash>` is a resume
request - see **Resume and partial-file safety** below; plain
`GET <path>` is still a complete, from-scratch request exactly as always.
A `PUT` request line is *not* immediately followed by data the way it
used to be - see the same section for the handshake that now sits in
between, and for why a `PUT` never replaces an existing file just because
its data has arrived. `MKDIR <path>` creates a directory, plus any missing
intermediate parents (`mkdir -p`-equivalent, same as `PUT`'s own
auto-created parent directories). It exists so a recursive upload can
preserve an empty directory - a plain `PUT` only ever creates the parents
of a file it's actually writing, so a directory with nothing in it would
otherwise be silently dropped. `STAT <path>` reports cheap metadata for
one path directly, without listing its parent - see **`STAT`** below.
`HASH <path>` is a separate, deliberately expensive full-content SHA256
(optionally of just a byte range) - see **`HASH`** below for why it isn't
just another `STAT` field.

Note: `<path>` here is always the single *remote* path - there's no
concept of a local path at the wire-protocol level at all. A client tool
is free to expose separate local/remote arguments on its own CLI (e.g.
`gs-transfer-client.sh put <local-path> [remote-path]`, defaulting one from
the other's basename) - that's purely a client-side UX decision, not
something the wire format needs to know about.

### Quoted arguments

Every path - and the `LIST`/`RECURSE` cursor, which is the last name of the
previous page and so free-form text exactly like a path - is sent as a
**double-quoted** argument. Numbers (`<maxcount>`, `<offset>`, `<length>`,
`<size>`) and the hash stay bare. A quoted argument ends at its closing
quote, so whatever follows it is always the verb's own numeric/hash fields
and can never be confused with the path, whatever the path contains
(`Chapter 1 Notes`, `dir 5`, `log 2026 12`, `x" 1 "y`).

Inside the quotes:

| written          | means                    |
|------------------|--------------------------|
| `\\`             | a backslash              |
| `\"`             | a double quote           |
| `\n`, `\r`       | a newline, a carriage return |
| any other `\x`   | `x`                      |

Nothing else is escaped - spaces, digits, tabs and UTF-8 are literal. An
encoder doubles the backslash first, then escapes the rest; a decoder
undoes the escapes left to right in a single pass (`\\n` is a backslash
followed by an `n`, not a newline). Since a newline can only travel as
`\n`, a path can never smuggle a second request line onto the wire.

A request that doesn't fit its verb's grammar gets `ERR invalid request`:
a path that isn't quoted, a quote that never closes, anything after the
closing quote that isn't that verb's own fields (`STAT "x" extra`,
`LIST "x" abc`, `GET "x" 5` with no hash), a missing argument. There is
no unquoted form to fall back on, on purpose: before arguments were quoted,
`LIST`/`RECURSE` peeled their trailing `<maxcount> [<cursor>]` off the end
of the line with a greedy pattern, so any path containing a space-delimited
number (`Chapter 1 Notes/`, `report 2024 final.txt`, `n 10 20/`) was split
in the wrong place and answered `not found`; `HASH` had the same problem
with two trailing numbers, and a cursor containing digits could break a
page boundary. Quoting removes the whole class instead of narrowing it.
Both ends ship together, so there is no compatibility shim.

**Numbers, hashes and verbs are exact.** A number is 1 to 18 decimal digits
and nothing else: no sign, no space, no `0x`, and leading zeros stay decimal
(`010` is ten - in bash arithmetic it would be an octal eight, so the
responder converts it explicitly). Nineteen digits is more than any size or
offset can be, so that is a malformed request, not an overflow. A page size
(`<maxcount>`) must also be greater than zero: a page of no entries could
never get anywhere. A hash is 64 *lowercase* hexadecimal digits - the form
both tools print - and a verb, `RESTART` and `RESUME <offset>` (the client's
answers during a `PUT`) included, is spelled exactly as in this document: no
case folding. Finally, a request line - verb, quoted path and numbers
together - is at most 32768 bytes. No real request comes near it (a path of
4096 bytes with every byte escaped, plus a cursor of the same size, is half
of it), and decoding a longer one would only keep the responder busy: it is
answered `ERR invalid request` and the next line is read as the next request.

Known limit: a name containing a newline can be *requested* (`\n`) but
never appears in a listing - both responders enumerate names line by
line.

### Names are bytes

A name on the wire - every path, and the cursor - is a **byte string**:
UTF-8 by convention, but any bytes except NUL are legal, well-formed UTF-8
or not. A POSIX filesystem will hold names that aren't valid UTF-8 (Latin-1
names, a sequence cut short by a length limit), so the protocol has to carry
them, and a name must come back out exactly as it went in or the file could
never be requested again. Neither responder decodes, normalizes or "repairs"
a name; a control line is not text.

How each implementation honors that:

- **POSIX (bash).** A name already *is* bytes. The script runs in the C
  locale, so every string operation works on bytes whatever the caller's
  locale is - a UTF-8 locale makes the C library's regex engine refuse a name
  containing an invalid sequence (a `.` or `[^x]` will not match it), which
  would turn a Latin-1 name into `ERR invalid request` or a silently missing
  file - and the request parser never runs a regex over a name.
- **Windows (PowerShell).** Names are UTF-16 here, and `Encoding.UTF8` would
  replace each invalid byte with U+FFFD, losing it. The script uses a
  lossless mapping instead (the idea behind Python's "surrogateescape"):
  well-formed UTF-8 is the characters it spells (astral ones as a surrogate
  pair); **a byte that isn't part of a well-formed sequence is the lone low
  surrogate U+DC00+byte** (U+DC80..U+DCFF); a lone surrogate that came from
  an NTFS name is its 3-byte WTF-8 form. NTFS stores lone surrogates in names
  verbatim, so a name that arrived as stray bytes can be created, listed
  back, and requested again as the same bytes. For every byte string,
  decoding and then encoding returns exactly those bytes (checked on 20,000
  random ones, and on the cases that break naive schemes: overlong forms,
  encoded surrogates, a lone high surrogate that would pair with a
  neighbor). The script also writes names to stdout and stderr as *bytes*, so
  `ls -1 > list.txt` holds the bytes of the names, not a console code page's
  rendering of them.

**A filesystem can refuse what the wire carries - and the refusal is its
own.** Whether a name can be *stored* is the receiving filesystem's business.
Neither script keeps a list of characters or names it won't touch: it tries,
and what the filesystem (or the platform's file API) says is what is
reported, never worked around by renaming. The only things a script decides
for itself are *confinement* (below, **Path rules**) and the one case no
filesystem would ever report:

- **Refused by the filesystem**: a filesystem that insists on valid UTF-8
  (macOS APFS, ZFS `utf8only`, ...) refuses a stray byte - the OS says
  "Illegal byte sequence", the status is `EILSEQ`; too long is
  `ENAMETOOLONG`; Windows refuses `< > : " | ? *`, control characters and
  device names through its own API (.NET: "Illegal characters in path", "The
  given path's format is not supported"). The status is the errno the OS gave,
  on the responder as well (see the reasons under **Responses**).
- **Rewritten by the platform, not refused**: Windows drops a trailing dot or
  space without a word, so `a.` would be stored as `a` - the data in the wrong
  file, two remote names on one, no error anywhere - and CON, NUL, COM1...
  name a device, not a file. Those names are the ones a Windows script
  declines on its own, but it does not decide *which* names that is: it asks
  Windows (`[IO.Path]::GetFullPath` on the name) and declines only a name
  Windows refuses, or would turn into something else. A **Windows
  responder** answers `ERR invalid path - <what Windows said>` (or
  `ERR file name too long` when that is what it said); a **Windows client**
  won't store such a name a responder lists. Lone surrogates are not a problem
  there: NTFS keeps them as they are.
- The refusal names the cause and the way out: a single-file `get` fails
  with `EINVAL`/`EILSEQ`/`ENAMETOOLONG` and says to name the local file
  yourself (`get <remote> <local>`: the name you type is yours - the bash
  client takes it as it is and the filesystem decides, a **Windows client**
  puts its last component to Windows exactly like a name from a responder, so
  `nul` or `x.` is refused at once, `EINVAL`, `cannot store '<dest>' on this
  filesystem: its name '<name>' ...`, instead of discarding the data or storing
  it under another name after the whole download).
  In a glob or `-r` `get` that one name is *skipped* with a message (once per
  refused name, however many files hang off a refused directory), the rest
  are fetched, and the run ends with `N name(s) skipped` and the first
  refusal's errno.
- Bash on MSYS/Cygwin is a special case: the runtime itself turns an invalid
  byte into the Latin-1 character with that value on the way to NTFS, and
  `*`, `"`, `<`, `|`, ... into private-use characters, so it never refuses on
  those grounds - and can't hold stray bytes faithfully either (an invalid
  byte and its Latin-1 character become the *same file*). The byte-exact
  guarantee is for the wire and for the matching.
- The staging file has to be a name the filesystem holds whenever the target
  is (see **Where the partial lives**): a name close to the limit must not be
  refused because of the 9 bytes `.NAME.partial` adds.

**Matching.** A glob's `?` and `[!...]` match one *character*: a whole
well-formed UTF-8 sequence or, in a name that isn't well-formed, a single
stray byte (so a Latin-1 `café.txt` matches `caf?.txt`, and `caf??.txt`
matches neither it nor the well-formed one). `*` matches any bytes. A
positive bracket set may list non-ASCII characters outright (`[éñ]`);
negating such a set, or a range with a non-ASCII end, isn't supported - the
`[` is then literal, like any malformed bracket. In PowerShell an emoji (a
surrogate pair) is one character to `?` as well, never half.

### Responses (responder -> client)

```
LIST/RECURSE success : zero or more "<type> <size> <mtime> <name>" lines, then
                        one of "END" (no more pages) | "MORE <cursor>" (more
                        remain, see Pagination below) | "ERR <reason>"
LIST failure   : "ERR not found" | "ERR invalid path" | "ERR not a directory"
                  (the last one only for a trailing "/" on a plain file -
                  see above)
GET success    : "OK <n>" followed by exactly <n> raw bytes - <n> is the
                  full file size for a plain GET, or just the remaining
                  bytes for a resume GET (see below)
GET failure    : "ERR not found" | "ERR invalid path" | "ERR is a directory"
                  | a filesystem reason (below) - sent *instead of* "OK <n>"
                  when the file can't be opened: the responder opens it
                  before it promises <n> bytes
PUT, step 1    : "FRESH" | "RESUME <offset> <hash>" | "ERR invalid path" |
                  "ERR is a directory" (the target is an existing directory:
                  the final move would put the file *inside* it and report
                  success with the data in the wrong place) | "ERR no space
                  left on device - <n> bytes needed, <m> available" (a file
                  is at the target and the new copy would not fit beside it)
                  | "ERR file exists" (a symbolic link is at the target) |
                  "ERR not found" (one is on the way to it) - see Symbolic
                  links
PUT, step 2    : (final) "OK" | "OK staged" | "ERR <reason>". "OK": the file
                  is in place. "OK staged": the data is complete, but a file
                  is already at the target and was NOT replaced - the
                  finished copy waits in the staging file (see PUT resume).
                  "ERR <reason>" includes "ERR incomplete" when the data
                  stream ended before the announced size (the staging file
                  is kept for a later resume, never installed as the
                  target), "ERR offset mismatch" (the answer does not fit
                  what was offered), "ERR staging blocked" (the staging path
                  is occupied by something that isn't ours to remove: a
                  symlink, a directory), and a filesystem reason (below) for
                  a refusal while the file is being set up, written or moved
                  into place
MKDIR success  : "OK"
MKDIR failure  : "ERR invalid path" | a filesystem reason (below)
any ERR        : "ERR <reason>" - the reason may carry a hint after " - "
                  ("ERR is a directory - use recursive get (-r) instead");
                  a client reads the reason proper, the text before it
STAT success   : "OK <type> <size> <mtime> <atime> <birthtime> <file_count> <dir_count>"
STAT failure   : "ERR not found" | "ERR invalid path" | a filesystem reason (below)
HASH success   : "OK <sha256-hex>"
HASH failure   : "ERR not found" | "ERR invalid path" | "ERR is a directory"
                  | "ERR invalid range" | a filesystem reason (below) - never
                  the hash of nothing for a file that couldn't be read
PWD            : "OK <absolute path>"
any verb with a path : "ERR invalid request" when the request doesn't fit
                 its grammar (see Quoted arguments above) - checked before
                 anything else, so it takes precedence over the failures
                 listed for each verb
QUIT           : no response - the responder process exits, which ends the
                 gs-netcat -e child and tears down the tunnel session
```

**The filesystem's own reasons.** When the responder's filesystem refuses
something - creating a directory or the staging file, writing the payload,
moving it into place, opening a file to read it, `stat`/`HASH` - the reply is
what it said, in a fixed set of words a client turns back into the same errno
(the responder never invents a cause, and never says "lost connection" for a
full disk):

| reason | errno | |
|---|---|---|
| `not found` | `ENOENT` | |
| `permission denied` | `EACCES` | |
| `file exists` | `EEXIST` | e.g. `MKDIR` where a regular file is in the way |
| `not a directory` | `ENOTDIR` | e.g. a regular file where a parent directory is needed |
| `is a directory` | `EISDIR` | |
| `no space left on device` | `ENOSPC` | |
| `read-only file system` | `EROFS` | |
| `file name too long` | `ENAMETOOLONG` | |
| `illegal byte sequence` | `EILSEQ` | a name the filesystem refuses as not valid in its encoding |
| `resource busy` | `EBUSY` | e.g. a Windows sharing violation |
| `invalid path` | `EINVAL` | also what a confinement rule says |
| `i/o error` | `EIO` | anything else |

The text after ` - ` is what the OS actually said (its `strerror`, .NET's
message), unless that only repeats the reason; it is one line, at most 200
characters.

**A refused write mid-`PUT` ends the session.** Everything above that is
refused *before* any payload byte is read (opening the staging file, creating a
directory) is answered after the announced payload has been read and
discarded, so the next request is read as a request and the session goes on. A
write that fails *while* the payload is being copied (a full disk, a quota, an
I/O error) leaves no way to know how much of the stream was consumed - what
follows on the wire could be taken for file bytes, or the file bytes for
requests - so the responder replies with the reason and **ends the session**.
The staging file stays, so the same `PUT` run again resumes it. A client that
is still sending when the responder hangs up reads the reply that is waiting
for it before it decides the connection merely dropped. In the same way, a
`GET` whose file cannot be read to the end after `OK <n>` has been sent (an I/O
error) ends the session instead of answering the next request into the middle
of a payload. The line is drawn at what the client has been *promised*: until
a `GET` has said `OK <n>`, or a `PUT` has said `FRESH`/`RESUME`, any failure
(hashing a partial that another program holds open, say) is an ordinary `ERR`
and the session goes on; from there on the position in the stream is unknown
and the session ends.

`PUT` gets *two* responses, not one - see **Resume and partial-file safety**
for the full 4-step exchange this implies.

`<type>` is `F` (regular file) or `D` (subdirectory) - entries of any
other type (symlinks, devices, etc.) are omitted - see **Symbolic links**.
(`STAT` additionally
reports `P`, a partial - see **`STAT`** below.) `<size>` is a decimal
byte count (`0` for directories - their size isn't meaningful here, and
for `STAT` on a directory too, same placeholder convention). `<mtime>` is
a decimal Unix timestamp. `<name>` in a `LIST` response is always a bare
name (no path prefix), relative to whatever directory was listed; in a
`RECURSE` response it's a path relative to the requested `<path>` and may
itself contain `/` - the existing line parser already treats everything
after the 3rd space as an opaque name, so this needed no new parsing
shape on the client side, only the new verb and terminator.

### `STAT`

```
STAT "<path>"  ->  OK <type> <size> <mtime> <atime> <birthtime> <file_count> <dir_count>
               |   ERR not found | ERR invalid path
```
`STAT` is strictly **read-only**: it never creates, removes, renames, or
touches anything on the responder.

It makes two checks. First, the target itself (`<type>` `F` or `D`, as
above). Only if the target is *not found* does it make the second: whether
a partial left by an interrupted `PUT` exists for that name (the same
`.<name>.partial` sibling and the same plain-regular-file vetting `PUT`
itself applies before trusting one). If so, the reply is the same 7-field
record with `<type>` `P` (a "partial": the target is not present yet):
`<size>` is the partial's bytes so far, the three times are the partial
file's own (`<mtime>` is therefore "last bytes received"), and both counts
are `0`. If the target *does* exist, the partial isn't consulted - a
re-`PUT` over an existing file shows only the target. The responder never
learns the intended total size (nothing persists the `<size>` a `PUT`
announced), so "bytes remaining" is only ever computed client-side from a
size the user supplies. A path that is itself named like a partial
(`.x.partial`) gets no special treatment: it is an ordinary file here, and
its own partial would be `..x.partial.partial` by the same rule.

That ordinariness is also the way to look at what a `PUT` has staged *next
to an existing file*, where the answer above shows only the file:
`STAT ".x.partial"` reports the staging file as a file (type `F`, its size
and times), and `HASH ".x.partial" 0 <n>` hashes its first `<n>` bytes. A
client uses that to ask about a copy that is only waiting to be installed
(see **Client behavior around existing targets and partials**); neither verb
has anything new in it.

Every field exists for a specific client *decision*, not just because
it's available metadata - full reasoning per field in
`docs/gs-transfer-backend-plan.md` (kept local, not part of this repo).
Short version: `<type>` picks `GET` vs `LIST`/`RECURSE` next; `<size>`
decides whether to even attempt a transfer before spending a round trip
on `GET`; `<mtime>` enables sync-style skip-if-unchanged logic; `<atime>`
is included but known-unreliable on both platforms (Linux commonly mounts
`noatime`/`relatime`, Windows has disabled last-access tracking by
default since Vista) - don't rely on it for anything load-bearing;
`<birthtime>` is creation time, cleanly available both sides (`0` if a
POSIX filesystem can't report it - GNU `stat`'s own `%W` fallback, passed
straight through); `<file_count>`/`<dir_count>` are the directory's
*immediate* children only (both `0` for a file) - never a recursive
total, which would need exactly the kind of full walk pagination exists
to avoid.

Deliberately excluded, not oversights: symlink visibility (a symlinked
path reports `ERR not found`, same as `LIST`/`RECURSE` already treat
symlinks as invisible); `ctime`/metadata-change-time (no faithful
Windows/.NET equivalent to expose); permissions/ownership (this
protocol's trust model has no partial-access concept).

The client exposes this directly as `stat [path] [expected-bytes]` - no
`LIST`/`RECURSE` pagination involved, printing the fields above in a
human-readable form (sizes/dates formatted the same way `ls` already
does, `birthtime: unknown` for the `0`-means-unknown case), plus a `path:`
line showing the responder's real absolute filesystem path rather than
whatever (possibly relative, possibly bare) argument the user actually
typed. That line costs a second request - `PWD`, the same verb the `pwd`
subcommand already uses - joined with the given path client-side; `.`
(or anything that trims down to it) means the root itself, no trailing
`/.`. For type `P` it prints `type: partial` (so the type is `file`,
`directory` or `partial`) and a `partial:`
line with the staging file's name in parentheses and the bytes received -
`partial: (.name.partial) 4.2MB received`, or, when the optional
`expected-bytes` is given, `4.2MB of 10.0MB (5.8MB remaining)` (or
"larger than the expected ..." if the partial is already past it). The
expected size is purely client-side arithmetic; nothing about it goes on
the wire.

### `HASH`

```
HASH "<path>"                    ->  OK <sha256-hex>        (whole file)
HASH "<path>" <offset> <length>  ->  OK <sha256-hex>        (bytes [offset, offset+length))
                                 |   ERR not found | ERR invalid path | ERR is a directory
                                 |   ERR invalid range
```
The optional range (both fields, or neither) hashes just bytes
`[offset, offset+length)` of the file, so a client can check that a
partial destination matches the same range of the source without moving
any data - cost is O(`length`), not O(file size). `ERR invalid range`
means an `offset+length` past the end of the file or a number too large to
be one; `length` 0 is allowed and returns the SHA-256 of the empty string.
Giving only one of the two numbers is `ERR invalid request`, like any other
malformed argument list. This client sends `HASH "<path>" 0 <size>` rather
than the bare form, so the digest covers exactly the size `STAT` just
reported even if the file grows before the `HASH` is served. (The resume
handshakes below carry their own embedded prefix hashes and are
unaffected.)
Deliberately a separate verb from `STAT`, not an optional extra on it:
reading an entire file to hash it costs O(file size), the opposite of
`STAT`'s cheap-lookup nature - folding it in would make every `STAT`
call's cost unpredictable depending on whether a hash was requested.
Reuses the same SHA256 machinery `GET`/`PUT` resume validation already
uses (hashing the whole file is just that function called with the full
file size instead of a resume offset, not new crypto code). A client
reading `HASH`'s response needs the same `DATA_TIMEOUT` bound a `GET`/
`PUT` data phase gets, not the shorter control-line timeout - hashing
scales with file size the same way a transfer's duration does.

**The `hash` command.** `hash [-r] <path-or-glob>` (PowerShell: `hash
[-Recursive] <path-or-glob>`) is this verb put in the user's hands: a
read-only list of digests to compare with what the user has locally
(`sha256sum`, `Get-FileHash`). It sends the *bare* whole-file form,
`HASH "<path>"` - no `STAT` first, no size pinned (the file is hashed as it
is when the responder gets to it) - and prints one line per file in
`sha256sum`'s own format:

    <64 hex digits>  <remote path>

The path is spelled the way `get` would be given it: `hash sub/x.txt` prints
`sub/x.txt`, `hash -r dir` and `hash -r dir/` print `dir/<relpath>`, a glob
prints `<prefix>/<match>` (just `<match>` when the pattern has no directory
part). The lines are the only thing on stdout and end in a bare LF in both
clients - a CR would end up in the last name when `sha256sum -c` reads them. A
name that contains a backslash or a newline is written the way GNU
`sha256sum` writes it: a leading `\` on the line, and `\\` / `\n` for the
characters, so a line is always one line.

What it is given decides what it hashes. A name: that file. A glob (see
**Globbing**): every *file* it matches - directories are skipped, `**` is how
to go deeper, and `-r` changes nothing, as for `get`. `-r <dir>`: every file
under it, by `RECURSE` (found out by a `STAT` first; `-r` on a plain file just
hashes it, and the client leaves out the names that start with a dot, as for
`ls -r` - see **Hidden files**). A
directory without `-r` is `ERR is a directory`, status `EISDIR`, with a hint
to use `-r`. A glob that reaches no file is `ENOENT` (`no files match
<pattern>` - an empty output would hand `sha256sum -c` nothing to check and
call that success); `-r` on an empty directory is not an error and prints
nothing. There is one operand (`EINVAL` otherwise): a glob does the job of a
list.

Asked for one file by name, a failure ends the run with its errno. Among
many files, an `ERR` for one of them (it vanished since the listing, it can't
be read) is reported as `server: <reason> (<path>)`, the others are still
hashed, and the run ends with `N file(s) could not be hashed` and the first
failure's errno; a lost connection or a protocol error still ends it at once.
While the responder reads a file nothing arrives, so on a terminal (and not
under `-q`) the client shows `hashing <path>` on one line of stderr, wiped
when the reply is in. The wait for a reply is `DATA_TIMEOUT` *as a whole*, not
an idle timeout - a one-line reply has no liveness to measure - so a file
that takes longer than that to hash ends the run like any other reply that
does not come (see **Exit status**).

### Pagination (`LIST`, `RECURSE`)

Both verbs accept the same optional trailing fields:

```
LIST "<path>"                          -> everything, one response, ends in plain END (unchanged from before pagination existed)
LIST "<path>" <maxcount>               -> first page: up to <maxcount> entries
LIST "<path>" <maxcount> "<cursor>"    -> next page: resume strictly after <cursor>
RECURSE "<path>"                       -> everything under <path>, same shape
RECURSE "<path>" <maxcount>            -> first page
RECURSE "<path>" <maxcount> "<cursor>" -> next page
```
The cursor is quoted like a path (it *is* a name - the last one returned),
so a name containing spaces, digits or quotes pages correctly. The `MORE`
line that carries it back is the one place it appears unquoted, as the
rest of that line: `MORE <cursor>`.
Exists because a single request returning an unbounded amount of data is
a problem independent of recursion - a flat directory with tens of
thousands of files hits it through plain `LIST` just as much as a deep
tree does through `RECURSE`. Omitting both fields is byte-for-byte
identical to how `LIST` always behaved before this existed.

Each page is a **fresh, stateless walk**, not a held-open server-side
session: the responder sorts the full candidate list, skips everything
through the entry equal to `<cursor>` (exact match, never an ordering
comparison - see below), and streams up to `<maxcount>` entries from
there. This mirrors `GET`'s own resume mechanism - the client echoes a
marker, the responder re-derives its position from that marker alone,
nothing is remembered between requests.

**Sort order must be stable across calls**, or cursor-skipping resumes
from the wrong place - both responders force plain byte-ordinal
lexicographic comparison on the full name/relpath explicitly
(`LC_ALL=C sort` on POSIX, `[System.StringComparer]::Ordinal` on
Windows), never the locale/culture-aware default either language's
`sort`/`Sort-Object` normally uses. Accepted, documented-not-solved edge
case, same spirit as this file's Cygwin-symlink caveat below: non-ASCII
names aren't guaranteed byte-for-byte identically ordered between a
POSIX responder (UTF-8 byte order) and a Windows one (UTF-16 code-unit
order). Separately: if the tree changes between pages and `<cursor>`'s
exact value no longer exists, the rest of that page is skipped entirely
rather than guessing a nearby resume point.

### Path rules

These apply to the path *after* the quoting is removed (see **Quoted
arguments**) - a path containing a backslash or a quote reaches this check
intact. They are **confinement**, not a list of names the filesystem may not
hold: whatever the characters, a path must not be able to leave the
responder's starting directory or be taken for something else. Applied by both
responders (`gs-transfer.sh`, `gs-transfer.ps1`, worker mode) to every `path`
in `LIST`/`RECURSE`/`GET`/`PUT`/`MKDIR`/`STAT`/`HASH`:

- Must be relative - no leading `/`.
- No `..` path component, anywhere in the path.
- `/` is the only separator on the wire. On a **POSIX** responder every other
  byte is part of a name - a backslash included (a file called `a\b` is
  just a file called `a\b`), as is `C:x`. On a **Windows** responder (the
  PowerShell script, and the bash one under MSYS/Cygwin) a backslash would
  *be* a separator (`..\x` walks out of the directory) and `C:x` / `C:/x`
  are drive paths, so both are refused (`ERR invalid path`) - exactly what
  the filesystem itself would do with them.
- No empty components (`a//b`) and no empty path.
- A bare `.` component is allowed (resolves to "this directory").
- The rules are judged on the *whole* path, newlines included: a name may
  contain one (the wire carries it as `\n`), and a `..` after it is still a
  `..` - `ok<LF>../../x` is refused, while `ok<LF>..` on its own is just an
  odd directory name. (A check that split the path line by line would have
  stopped reading at the first newline and let the rest walk out of the
  directory.) The bash responder tests the whole string with a pattern, never
  by splitting it with `read`; the PowerShell one splits on `/` only.
- **Windows responder only:** each component is put to Windows itself (see
  **Names are bytes**): one it refuses, or would store under another name (a
  trailing dot or space, a device name), is answered `ERR invalid path` with
  Windows' own words as the hint. There is no list of such names in the
  script. A POSIX responder has nothing to add - the filesystem decides when
  the file is created. Lone surrogates and any other not-well-formed UTF-8
  are *not* a reason to refuse.

A single *trailing* `/` is handled before this check ever runs, not by
it, and differently depending on the verb: every verb except `LIST`
simply strips it (`mydir` and `mydir/` are the same request) since none
of them have a "contents vs. entry" distinction to make. `LIST` is the
one exception - a trailing `/` is meaningful there (see **Wire
format**'s `LIST` description above) - and `PUT`'s target path is the
other: a trailing `/` on a `PUT` target is rejected outright, since a
`PUT` target is always a specific file, never a directory, and there's
no sensible way to normalize it away.

Anything failing these checks gets `ERR invalid path`. For `PUT` that is
the answer to the request line itself (step 1 of the handshake), before any
data has been sent, so there is nothing to drain and the next request can
follow at once.

`PUT` creates any missing intermediate directories for its target path
(`mkdir -p`-equivalent) before writing the file.

A leading `~` is an ordinary character, not the home directory: neither
responder expands it (`STAT "~"` is `ERR not found` unless a file is called
`~`). A client does expand a `~`, `~/x` or `~\x` in a *local* path it is given
(the PowerShell client itself; a POSIX shell does it before the bash client
runs) - what goes on the wire is never expanded.

### Symbolic links

**A symbolic link is not there.** A symbolic link - on Windows a junction too,
to a file or to a directory, dangling or not - is neither a file nor a
directory as far as the protocol goes. (Other reparse points - a OneDrive
placeholder, a deduplicated file - are ordinary files to everything that reads
them, and are treated as such.) A link can lead anywhere: following one would
let a `PUT "link/x"` write outside the directory the responder serves, and a
`GET` read what was never meant to be served. Both responders therefore treat
a link, and everything *below* one, as absent:

- `LIST`, `RECURSE`, `GET`, `HASH` and `STAT` of a link, or of a path that goes
  through one, are `ERR not found`. `LIST` and `RECURSE` leave links out (a
  `RECURSE` never descends into one), and `STAT`'s `<file_count>` and
  `<dir_count>` do not count them.
- `PUT` onto a link - the last component of the path, whether it leads
  somewhere or not - is `ERR file exists`, answered to the request line before
  any data is sent; `PUT` through one (a link is one of the directories on the
  way) is `ERR not found`. `MKDIR` onto a link, or below one, is `ERR file
  exists`. Nothing is created outside the served directory, and nothing a link
  leads to is touched.
- A staging file that is a link is `ERR staging blocked`, never followed (see
  **Where the partial lives**).

The clients look at their own filesystem, which serves nobody, so they are more
forgiving - and say so where they leave something out. A file the user names is
followed: `put app.log` sends the bytes of the file `app.log` leads to. Links
*inside* a `put -r` tree are skipped, each with `warning: <path> is a symbolic
link; skipped` (copying what they lead to would send files that are not part of
the tree, and a link back up the tree would never end). The responder's links
are not there for `ls`, `get -r` or a glob. A `get` whose local destination is a
link replaces the *link* with the finished file - what it led to is not touched
- and one whose link leads nowhere is refused without `-f` (see **Client
behavior around existing targets and partials**).

**Hidden files.** A file or directory with the Windows Hidden or System
attribute is an ordinary one to both responders and clients: listed, read,
hashed, written, and copied by `-r`. So is one whose name begins with a dot: a
responder has no rule about names. `LIST` and `RECURSE` list every one there
is (a link excepted, see above; `.` and `..` are never listed, and a `RECURSE`
lists what is below a dot directory too), `STAT`'s `<file_count>` and
`<dir_count>` count them, and the responder's own staging files
(`.<name>.partial`) are among them - which is how a leftover one is seen from
the other side.

Leaving them out is the client's rule, the way a shell's `ls` has one. Unless
the user asked for them (`ls -a`), a client drops from what it gets back - for
anything but a glob, which keeps all of it and lets its pattern decide
(**Globbing**) -

- for a `LIST` of the *inside* of a directory (the path is empty, `.` or ends
  with `/`): every name that starts with a dot;
- for a `RECURSE`: every path with a component that starts with a dot - the
  name itself and everything below it. (Paths are relative to the one the walk
  started from, so a walk that starts in a dot directory the user named keeps
  what is in it.)

A name the user typed is never dropped: a `LIST` of one entry (`LIST ".profile"`
is that entry, `LIST ".config"` the directory's own entry) is shown, and
`GET`, `STAT` and `HASH` of an exact name work whatever it starts with. A glob
is not filtered either: the dot names reach the pattern, which matches them
only where it is written with a dot, as a shell's does (**Globbing**). The
cursor a page ends with is a name the responder listed, hidden or not, and the
client pages by it as it is - a page that holds nothing the client shows is not
the last one. `get -r` and `hash -r` keep the rule, there being no `-a` for
them (a staging file is not something to download); `ls -a` is the only thing
that lifts it, and for a glob it makes every wildcard match the dot names too
(a shell's `dotglob`). What it costs, having the rule in the client: a
`RECURSE` carries the hidden directories too (a `.git`, say), only to have them
dropped - or, for a glob, matched against the pattern one by one.

### Every request gets a response

Both responders guarantee this, including for a request they don't
recognize (`ERR unknown command`) - confirmed necessary by direct
testing: before this was enforced, an unrecognized command left the
*client* blocked forever on its next read, even though the connection
itself stayed healthy for later requests. A responder that silently
drops any request (a bug, a future protocol extension the other side
doesn't know about yet) will hang whatever's waiting on a reply - this
is a hard protocol invariant, not just a style preference. `PUT`'s two
responses (the `FRESH`/`RESUME`/`ERR` offer, then the final `OK`/`ERR`)
are each held to this just as strictly as any other response.

Three things keep the stream readable as "request, response, request, ...":

- **A line is a line only once it has ended.** Every request and every reply
  line ends in LF. End of input in the middle of one is not a line - a
  connection that dropped part-way through `OK 1234567890` is not the reply
  `OK 12`, and a request cut off before its LF is not a request. (Both scripts
  agree on this.)
- **Verbs are exact.** `GET` is a verb; `get` is `ERR unknown command`, as is
  `quit` (it does not end the session). Both responders agree.
- **A payload is exactly its announced count.** A file that has grown since
  its size was read is sent only up to that size (a `GET`'s `OK <n>`, a `PUT`'s
  `<size>`): bytes past it would be read by the other side as the start of its
  next message. A responder that cannot read a promised payload to the end
  ends the session instead (see **Responses**).

This is a strictly synchronous, non-pipelined protocol: a responder reads
one request, fully writes that request's entire response, and only then
reads the next request. A client must fully drain a response (read
through `END` for `LIST`, or through all `<size>` payload bytes for
`GET`) before sending its next request - never send request *N+1* while
any part of response *N* might still be in flight. This bit the client's
own `-r` implementation during development: a first draft issued a `GET`
for a file as soon as that file's `LIST` entry line was read, without
waiting for `LIST`'s trailing entries and `END` - the responder hadn't
even read the `GET` yet, so the bytes the client next read back were the
rest of the still-in-flight `LIST` response, misread as the `GET`'s
reply. Fixed by buffering an entire `LIST` response before acting on any
of it. Any client implementation that recurses (or otherwise issues a
request in response to something read mid-stream) needs the same
discipline.

### Client-side timeouts

The client bounds every blocking read: control-line responses default to
30s (`-t <seconds>` to change), and the data phase of a `GET`/`PUT` gets a
separate, larger bound (`DATA_TIMEOUT`, 300s by default, edit the script to
change - not exposed as a flag since it's rarely the right thing to tune
per-invocation).

**The data timeout is an idle timeout**: how long the connection may stand
still, not how long the transfer may take. A transfer that is slow but
moving - a 500 MB file over a 1 MB/s link - is not cut short; one that
moves no data for `DATA_TIMEOUT` seconds is declared stalled (`timed out (no
data moved for 300s) while receiving data`, status `EAGAIN`). The PowerShell
client gives each read/write (64 KiB at most) that bound. The bash client
moves the payload in chunks - the first is 64 KiB, each next one is what
the pace of the chunk before suggests (about a second's worth of data, at
most four times the previous chunk, at most 64 MiB) - and gives every
chunk the bound. The clock is per chunk, so a link that slows to a crawl in
the middle of a chunk is declared stalled once that chunk has taken
`DATA_TIMEOUT` seconds, a little sooner than a strict idle clock would; the
chunk boundaries are also where its progress meter advances. A file of 64 KiB or less is one chunk. Chunking changes nothing on the
wire: the payload is the same bytes after the same request. A single `HASH`
reply has no such liveness - the responder says nothing while it reads the
file - so it is bounded as a whole by `DATA_TIMEOUT`: a file that takes
longer than that to hash ends the request with `EAGAIN`.

A stalled transfer is **abandoned, not closed**: the peer has stopped
reading, so even a `QUIT` written to gs-netcat could block, and nobody
would read it - the client sends none and ends gs-netcat. The partial is
kept. (A bash client's `head` that is ended by the timeout can lose what it
had read but not yet written - at most one stdio buffer - so the partial can
be a little shorter than what arrived; it is always an exact prefix of the
file, and the resume handshake checks it by hash before using it.)

A `GET` or `PUT` that times out mid-transfer never corrupts the target at
its real name - see **Resume and partial-file safety** below for exactly
where the in-progress bytes go instead, and why that same mechanism is what
later lets the transfer pick up where it left off rather than starting
over. This is purely a dialer-side concern (the one issuing requests and
waiting on replies) - a responder invoked via `-e` has no equivalent "give
up and move on" since gsocket's own connection/ping handling already
governs how long a `-e` child's tunnel stays alive. `MKDIR` has no
equivalent partial-state concern - it either completes or fails
atomically, there's no byte stream to truncate.

### Exit status (client)

The exit status is an **`errno.h` value**: a failure exits with the error
code the C runtime has for that kind of failure, so a status reads the way a
C program's would and a script can branch on it (`2` = nothing there, `22` =
bad argument, `11` = run it again). `0` is success - including a `get`/`put`
skipped because the destination is already identical. gs-transfer has no
failure `errno.h` can't describe, so there is no private numbering.

| errno          | status | when |
|----------------|--------|------|
| `EAGAIN`       | 11  | **run the same command again.** The responder had been answering, and then the connection reset or stalled - mid-transfer or between requests. Nothing is wrong with the request; a transfer cut short keeps its partial (the summary says how far it got), and running the same command again resumes it (one that had finished is skipped). The message says what actually happened (`timed out (no data moved for 300s) while receiving data`, `lost connection ... (gs-netcat exited 203)`); also what a responder's `ERR incomplete` means, and a file that changed underneath a `put` while it was being set up or installed (the message says which; nothing was replaced) |
| `EINVAL`       | 22  | a bad option (POSIX client: an unknown one, or one without its value; both clients: `-a` with any command but `ls`), unknown subcommand, a missing or surplus operand or a malformed number (nothing was sent); the responder's `ERR invalid path`; a name this client can't store - one a responder lists, or the local destination typed on the command line (see **Names are bytes**) |
| `ENOENT`       | 2   | nothing there: a local source, a remote path (`ERR not found`), a `get` or `hash` glob that matches no file, or `gs-netcat` itself |
| `EISDIR`       | 21  | a directory where a file is needed: `put <dir>` without `-r`, `hash <dir>` without `-r`, a `get`/`put` whose destination is an existing directory (the move would put the file *inside* it), `ERR is a directory` |
| `ENOTDIR`      | 20  | a file where a directory is needed: a destination whose parent is a file, `ERR not a directory` |
| `EACCES`       | 13  | permission denied on a local file or - `ERR permission denied` - on the responder's; `gs-netcat` found but not executable |
| `ENOEXEC`      | 8   | (PowerShell) `gs-netcat.exe` isn't a program this system can run |
| `ENOSPC`       | 28  | the disk is full - here, or on the responder (`ERR no space left on device`); also an append or replacement whose new file would not fit beside the one it replaces (checked before anything is copied, so nothing was) |
| `EROFS`        | 30  | the filesystem is read-only - here, or on the responder |
| `ENAMETOOLONG` | 38  | a name or path too long for the filesystem that has to hold it - here, or on the responder (`ERR file name too long`) |
| `EILSEQ`       | 42  | a name that filesystem rejects as an illegal byte sequence (macOS APFS, ZFS `utf8only`, ...) |
| `EEXIST`       | 17  | refused to overwrite: the destination exists and differs from the source in a way that is not an append (same size but different, a smaller or older source, first bytes that differ), its finished copy was held back instead of installed, or a partial is larger than the source; `-f` overrides (see **Client behavior around existing targets and partials**). Also what the OS says when a directory to be created exists as a file (`ERR file exists`) |
| `EBUSY`        | 16  | the responder's staging path is blocked (`ERR staging blocked`), or its filesystem says the file is busy (`ERR resource busy` - a Windows sharing violation) |
| `ECONNREFUSED` | 107 | no server is listening for this secret - gs-netcat's own status 61. A mistyped secret looks exactly like this; so does a server that isn't up yet |
| `ENETUNREACH`  | 118 | gs-netcat could not reach the gsocket network - its status 203 (a TCP error to the relay) |
| `ETIMEDOUT`    | 138 | the responder **never answered** in time (`-t`/`-Timeout`), or gs-netcat's own alarm fired (its status 202). A stall *after* the responder has answered is `EAGAIN` |
| `ECONNRESET`   | 108 | the connection ended before the responder ever answered, and gs-netcat's status says nothing more specific (0, 255, a signal) |
| `EPROTO`       | 134 | a reply this client doesn't understand; the responder's `ERR invalid request` / `unexpected reply` / `offset mismatch` / `resume mismatch` |
| `ERANGE`       | 34  | `ERR invalid range` / `ERR invalid offset` |
| `ENOSYS`       | 40  | `ERR unknown command` (the responder doesn't implement the verb); also this client's own internal error |
| `EIO`          | 5   | any other I/O failure: a local one the OS didn't classify, or an `ERR` reason this client doesn't know (`i/o error`, anything newer) |

How the status is chosen:

- **A responder's `ERR <reason>` becomes the errno that says the same
  thing** (the table above, and the reasons under **Responses**). A reason may
  carry a hint after ` - ` (`is a directory - use recursive get (-r)
  instead`); the reason proper is what precedes it. The responder reports
  what *its* filesystem said, so a full disk over there is `ENOSPC` here.
- **A connection that fails is classified by whether the responder had ever
  answered.** It had (any reply, even an `ERR`): the session was working and
  got interrupted - `EAGAIN`, whatever else is known (including gs-netcat's
  own exit status, which the message then mentions). It never had: nothing
  shows the other end is there, and the status is the most specific thing
  known - a stall is `ETIMEDOUT`; a connection that ended is what gs-netcat's
  exit status says (it is read once the pipe to it has ended): 61 is
  `ECONNREFUSED`, 203 is `ENETUNREACH`, 202 is `ETIMEDOUT`, anything else
  (0, 255, a signal) `ECONNRESET`. So a retry loop keyed on `11` retries
  exactly the failures that are worth retrying, and never spins on a mistyped
  secret.
- **A failed local file operation becomes the errno the OS reported.** bash
  maps the text the failing command printed - the script runs in the C
  locale, so it is English: "No space left on device" is `ENOSPC`, "File
  name too long" `ENAMETOOLONG`, "Illegal byte sequence" `EILSEQ`, ...;
  PowerShell maps the .NET exception and the Win32 error under it (112
  `ERROR_DISK_FULL` is `ENOSPC`, 206 `ERROR_FILENAME_EXCED_RANGE` is
  `ENAMETOOLONG`, ...). The same situation gives the same errno in both
  (a directory to create that exists as a file is `EEXIST`; one whose
  *parent* is a file is `ENOTDIR`).
- **A failed data phase is told apart**: a stall or a connection that ended
  is `EAGAIN` (the responder had answered, or there would be no data phase),
  the local staging file refusing the bytes is whatever the OS said
  (`ENOSPC`, `EACCES`, ...) - a local problem that running it again won't
  cure. The partial is kept in both.
- **A glob or `-r` `get` skips what the local filesystem can't hold** - a
  name it refuses as `ENAMETOOLONG`, `EILSEQ` or `EINVAL` (see **Names are
  bytes**) - with a message, carries on with the rest, and ends with the
  first such name's errno. Every other failure ends the run at once with its
  own status, and so does any failure of a single-file `get`.
- **A `-r` or glob transfer reports a file it may not replace** - one that
  exists and differs from its source, or whose finished copy was held back
  (see **Client behavior around existing targets and partials**) - with a
  message, carries on with the rest, and ends with `N file(s) not copied`
  and `EEXIST` (or the errno of an earlier skipped name, whichever came
  first). A single named file ends at once.
- **A glob or `-r` `hash` reports a file it can't hash** and carries on with
  the others, then ends with the first such file's errno and a count (see
  **`HASH`**); a `hash` of one file by name ends with that file's errno.
- `-h` (PowerShell: `-Help`) prints the usage on stdout and exits `0`; a
  usage error prints it on stderr and exits `EINVAL`.
- A client ended by signal *n* has status 128+*n* (130 on Ctrl-C). The bash
  client traps SIGINT: during the data phase of a `get`/`put` it stops at
  once, prints the `get/put interrupted` summary (the partial is kept, a run
  again resumes it), sends no `QUIT` (the responder is busy streaming or
  receiving and would not read it) and exits 130; at any other moment (a
  listing, a reply being waited for) it exits 130 on the spot, also without a
  `QUIT` - the terminal sent `gs-netcat` the same signal. The PowerShell client
  does not catch it: PowerShell stops the pipeline, the `finally` blocks clear
  the progress meter and end the session, no interrupted summary is printed,
  and the status is the host's (not necessarily 130). Listener mode (`-l`/`-Listen`) just becomes `gs-netcat`, so its
  status is `gs-netcat`'s (61, 201-255: see gs-netcat's own `EX_*` codes) - the
  one place the status is not an `errno.h` value. The responder (worker)
  exits `0` on `QUIT` or end of input, and with the errno of a write that
  failed mid-`PUT` when it ends the session for that. `EPERM` (1) is never
  used on purpose - it is what PowerShell exits with on an unhandled error.

**The numbers** are the Windows UCRT `errno.h`'s (checked against the
header). Every platform agrees on 1-34 (`EAGAIN` is 11 on Linux and on the
UCRT, 35 on macOS/BSD); above that they differ (`ETIMEDOUT` is 138 there, 110
on Linux, 60 on macOS), so they are fixed here - and in both scripts - so that
both report the same number everywhere. Each script defines them once as
named constants and every exit site uses the name. Statuses above 125 look
like "killed by signal" (138 = 128+10) to tools that read them that way; they
are not signals. The status a retry loop wants, `EAGAIN`, is not among them.

## Resume and partial-file safety

`get`/`put` resume automatically whenever an interrupted attempt left a
usable partial behind - there's no flag for it, and no cost at all on
the common, uninterrupted path.

### Where the partial lives

A deterministic sibling of the target, `.<basename>.partial` - computed
directly from the target path, never discovered by scanning a
directory. (For a long name, see **The staging name of a long name**
below.) This is a deliberate departure from the obvious alternative
(a `mktemp`-random name, which is what an earlier version of this
mechanism used): resume needs to find the *same* staging file on a
later attempt, which a random name defeats by design, and globbing a
whole directory for candidates is unnecessary when the name can just be
computed. Making the name predictable again looks like it reopens the
exact symlink-planting hazard the random name existed to close - a
party with write access to the destination directory could pre-create
a symlink at this exact, guessable path. It doesn't, because safety
here comes from two independent checks performed every time, not from
the name being hard to guess:

1. **Exclusive, atomic creation.** A brand-new partial is created with
   bash's `noclobber` (`set -C; : > path`) or, on Windows,
   `[System.IO.File]::Open(path, [System.IO.FileMode]::CreateNew)`.
   Both refuse outright if *anything* already exists at that exact
   path - a plain file, a directory, or a symlink/reparse point, it
   doesn't matter which - rather than following or truncating it. This
   is the same `O_EXCL`-style guarantee `mktemp` relies on, just at a
   path this code chose instead of one `mktemp` randomized.
2. **Vetting before trusting an existing one.** Before a partial is
   ever appended to, hashed, or removed-and-replaced, both sides check
   that it's a plain regular file - bash's `[[ -f "$p" && ! -L "$p" ]]`,
   or on Windows an explicit `(Get-Item -Force $p).Attributes` check
   for `ReparsePoint`. A symlink (even one pointing at a wholly
   legitimate file) always fails this check and is never touched -
   not read, not removed, not written through. If vetting fails, the
   operation errors out (`ERR staging blocked` / a local "staging path
   blocked" message) rather than trying to automatically clean up or
   work around whatever's there - a path that fails this check might
   not be this code's to touch at all.

   On MSYS/Cygwin specifically (detected via `uname -o`, which reports
   `Msys` or `Cygwin` there and fails safely to neither on real
   Linux/macOS), there's a second kind of "symlink" `-L` can't see at
   all: their own symlink emulation represents one as an ordinary file
   starting with the literal bytes `!<symlink>` followed by a
   UTF-16LE-encoded target - not a Windows reparse point, so invisible
   to both Windows itself and to `-f`/`-L`, which see nothing but a
   plain regular file. Confirmed directly with a hand-built file in
   this exact format: it passes `[[ -f "$p" && ! -L "$p" ]]` cleanly.
   Both POSIX-side scripts check for this magic prefix too, but only
   when `uname -o` says it's worth looking - the check is meaningless
   (and never runs) anywhere else. Git-for-Windows' own `ln -s` doesn't
   actually produce this format by default (see the environment traps
   below), but other MSYS2/Cygwin configurations can.

Both of these were verified directly against a *real* symlink, not
assumed from documentation - and doing so surfaced two environment
traps worth knowing about if this is ever re-verified:

- Git-Bash's own `ln -s` silently falls back to **copying** the target
  instead of creating a real symlink when it lacks the privilege to do
  so, with no error - confirmed against Git for Windows' own
  documentation, which states this plainly: it's the documented
  default, not a one-off fluke of this particular install. A noclobber
  test against a "symlink" made this way looks like it passed (the
  "victim" file is untouched) without having tested anything at all,
  since there was never a real symlink in play. Use `cmd /c mklink` to
  get a genuine one for testing on Windows - and note this also means
  Git for Windows' bundled bash won't produce the `!<symlink>`-style
  pseudo-symlink described above either; that failure mode needed a
  hand-built file to verify, not `ln -s`.
- PowerShell's `Set-Location` does **not** update .NET's own process
  working directory, which raw static calls like
  `[System.IO.File]::Open` resolve relative paths against. A test that
  calls `Set-Location` and then passes a bare relative path to a .NET
  API can silently operate on a same-named file in a *different*
  directory than intended, making `CreateNew` look like it isn't
  protecting anything when it actually is. Always use fully-resolved
  absolute paths with raw .NET file APIs - which is what this
  responder already does throughout, since it never calls
  `Set-Location` in the first place. The *client* can be run from an
  interactive prompt after a `cd`, where the two directories genuinely
  differ: it used to create its staging file in the process directory
  while `Move-Item` looked in the PowerShell location, and could print
  the file as transferred with the data stranded in the wrong place. It now points the
  process directory at the PowerShell location for the length of the
  command (and restores it afterwards).

### The staging name of a long name

`.<basename>.partial` is 9 bytes longer than the name it stages. A name
within 9 bytes of a filesystem's limit (255 on NTFS, ext4, APFS) would then be
refused *because of the staging file* although the filesystem holds the name
itself - a refusal that is not the filesystem's to make, and one that
measured: a 246-character name transferred, a 250-character one failed with
`ENAMETOOLONG`. So the staging name is:

- `.<name>.partial` for a name of at most **128 bytes** (the wire bytes of the
  name, UTF-8 or not);
- otherwise `.<the first 100 bytes of the name>~<16 hex digits>.partial`,
  where the 16 digits are the start of the SHA-256 of the *whole* name. That is
  at most 126 bytes - never longer than the name it stands for, and short
  enough for any filesystem that holds a name that long at all (it also fits
  eCryptfs's 143). The cut is moved back to a character boundary, so a
  well-formed name does not get a stray byte; the hash covers the whole name,
  so two long names that start alike stage separately.

It is computed from the name's bytes alone, and both scripts compute the same
thing (checked byte for byte over names of every shape, stray bytes and
newlines included): the client needs the *responder's* staging name in advance
- for `stat`, for the start/resume notices - whichever script that is. Everything
else about the staging file (exclusive creation, vetting, resume) is as above.

### Validating a resume with a bounded hash

A partial existing and passing vetting isn't enough on its own - it
also has to actually be the right bytes, not a stale leftover from
transferring a *different* version of the same-named file, and not
silently corrupted. Both sides hash **only the overlap** - the bytes
already transferred - never the whole file, so validating a resume
never costs more than the resume itself already did, and an ordinary,
never-interrupted transfer pays nothing extra at all (there's no
partial to validate in the first place). Hashing the whole file to
*name* the partial (an earlier design considered for this) was rejected
for exactly this reason: it would have charged every single transfer
the cost of hashing the entire file, whether or not resume ever mattered
for it.

### GET resume

The client already knows everything it needs before sending anything -
its own local partial, if any, is right there on disk - so there's no
extra round-trip:

```
GET "<path>"                  - no local partial: fresh, as always
GET "<path>" <offset> <hash>  - local partial of <offset> bytes exists;
                                 <hash> is its content hash
```
The responder hashes its own first `<offset>` bytes of `<path>` and
compares. Match: `OK <size-offset>` followed by just the remaining
bytes, which the client appends to its partial. Mismatch or an offset
larger than the real file: `ERR resume mismatch` / `ERR invalid offset`
- the client discards its partial and retries as a plain `GET "<path>"`. Any
other `ERR` (the file is gone, busy or unreadable, permission denied) is about
the request and says nothing against the partial: the transfer ends with that
error and the partial is kept for the next run.
(A partial larger than the real file is normally caught before this by
the client's own pre-check and reported as an error instead - see
**Client behavior around existing targets and partials** below.) The same
request serves an *append*: the client copies the existing target's first
bytes into its staging file itself, and asks for the rest with the size of
what it copied.

### PUT resume

Here the roles don't line up the same way: the partial lives on the
*responder's* side, but the responder isn't the one who gets to decide
what to do about it - only the client (which holds the complete file)
can verify a resume is safe. That forces an extra round-trip before any
bytes move, turning `PUT` into a 4-step exchange instead of a
fire-and-forget request:

```
client:    PUT "<path>" <size>
responder: FRESH                      - nothing to offer
         | RESUME <offset> <hash>     - <offset> bytes it holds, this hash
         | ERR <reason>               - bad path; handshake ends here
client:    RESTART                    - send all <size> bytes from byte 0
         | RESUME <offset>            - send just the remaining bytes
[client streams the declared byte count]
responder: OK | OK staged | ERR <reason>
```
The client only replies `RESUME <offset>` if hashing its own first
`<offset>` bytes matches the hash the responder just offered; otherwise
it replies `RESTART` and sends the whole file. The responder, on
`RESTART`, resets its partial (vetting it first, per above) and creates
a fresh one; on a `RESUME <offset>` that doesn't match what it actually
offered (a confused or stale client), it drains the declared byte count
to stay in sync but writes nothing anywhere - those bytes are only ever
a *tail*, never safe to treat as a complete file (`ERR offset mismatch`).

**What is offered.** In this order:

1. The bytes of the staging file, when it is a plain file (vetted as above)
   of `n` bytes with `0 < n <= <size>` - or an empty one when `<size>` is 0
   (`RESUME 0 <hash of nothing>`: "all of it" is nothing to send).
2. When the staging file holds nothing and a plain file (not a symlink) of
   `n` bytes with `0 < n < <size>` is at the target: **the target's own first
   bytes**, `RESUME <n> <hash of those n bytes>` - an offer to build the new
   file on top of the old one, so that only the rest has to travel. It is
   never made for an empty, equal-sized or longer file, and never while the
   staging file holds something (a copy in progress is the one to finish).
   The offer remembers the target's size and modification time (to the
   fraction of a second); if either has changed when the answer arrives the
   answer is refused (`ERR offset mismatch`) and nothing is kept.
3. Otherwise `FRESH`.

Accepting an offer made from the target (`RESUME <n>` with that `<n>`) makes
the staging file: the responder copies the target's first `<n>` bytes into a
freshly created staging file (an empty leftover is removed first), hashing
them as it copies, and compares size and hash with what it offered *before it
reads a byte of the tail*. A mismatch or any failure removes the scratch copy,
drains the payload and answers `ERR offset mismatch` (or the filesystem's
reason). The tail is then appended, and the staging file is, byte for byte,
the file the client is sending. The copying and hashing happen while the
client waits - for the reply to the `PUT` (hashing the target for the offer)
and for the reply after the data - so a client waits for both as it waits for
a data phase (`DATA_TIMEOUT`), not for a control line.

**Room for the new copy.** While a file is at the target, the new copy needs
room beside it. Before it offers anything the responder checks that `<size>`
bytes (less what the staging file already holds) fit on the filesystem of the
staging file, and if they do not, answers `ERR no space left on device - <n>
bytes needed, <m> available` - before a byte has been copied or accepted. A
free-space figure that cannot be had is not a reason to refuse. (With nothing
at the target there is no check: the staging file *is* the new file.)

**An existing target is not replaced because a data phase ended.** Anything
at the target path counts as existing - a symlink, a file that cannot be
examined; only a definite "not there" does not - and it is looked at when the
data has arrived, not as it was at the start (it may have appeared or vanished
meanwhile). When the staging file holds exactly `<size>` bytes:

- if nothing is at the target, or the client's answer was `RESUME <size>`
  (nothing following it), the staging file is moved into place and the reply
  is `OK`. The move is one step that leaves the old file as it was if it
  fails: `rename` on POSIX; on Windows `ReplaceFile` where there is a file to
  replace and a plain move where there is none (so a file that appeared
  meanwhile is never clobbered by a move that overwrites). The bash responder
  gives the new file the permission bits of the one it replaces;
- otherwise - a file is at the target and the client has not asked for the
  install - the target is left alone, the finished copy stays in the staging
  file, and the reply is **`OK staged`**.

The install is therefore a separate, explicit step made with messages that
already exist: `PUT "<path>" <size>`, the responder offers `RESUME <size>
<hash of the finished copy>`, and the client answers `RESUME <size>` with zero
bytes to follow - "the file you hold is the one; put it in place". The
responder keeps no policy about whether that is wise (it cannot know whether
the file at the target is an earlier version of the same file or something
that must not be touched); the client decides, from what it can see (see
**Client behavior around existing targets and partials**), and says so only
when it is. There is no new request word and no flag - and a client that
never sends that last step never causes an existing file to be replaced.

### What a resumed completion does *not* re-check

The overlap hash proves the already-transferred prefix is intact before
trusting it; the freshly-streamed remainder in the same session carries
the same trust as any ordinary, non-resumed transfer always has - there
is no additional whole-file hash of the finished result. Adding one
would be a reasonable belt-and-suspenders option but was left out to
keep the common case free of avoidable hashing, consistent with the
bounded-overlap reasoning above.

### Completion is only ever of a *full-size* staging file

Both sides refuse to complete a transfer whose data stream ended early. A
`head -c N`-style read exits successfully on an early EOF, so without an
explicit check a connection that simply dropped mid-transfer was
indistinguishable from a finished one: the short staging file was renamed
over the target and reported as done, destroying the partial that resume
depends on. Now the receiver compares the staging file's size to the
announced total before the rename. On the responder a short `PUT` replies
`ERR incomplete` (to a connection that is usually already gone), keeps
the partial, and installs nothing; on the client a short `GET` stops with
a "lost connection" error and keeps its partial. In both cases a later
`get`/`put` resumes from what arrived. ("Short" is the *stream* ending early.
A *write* that fails - a full disk - is not that: the responder answers it
with the filesystem's own reason and ends the session, see **Responses**; it
used to look the same as a stream that ended early, and so was reported as a
lost connection.)

### Client behavior around existing targets and partials

The decisions here are the *client's*, built from `STAT`/`HASH` replies (both
read-only); the responder is told nothing about them except, at the very end,
the explicit install step (see **PUT resume**). `get` does the check only when
something local already exists (a local target or partial), `put` always does
it (the one `STAT` is the only way to learn whether the remote target is
complete or what an earlier attempt left). An `ERR` or unexpected answer to
the pre-check `STAT` is ignored and the real `GET`/`PUT` runs, so the genuine
error still comes from it.

**The rules.** `T` is a complete file already at the destination and `S` is the
source. A file that is merely *different* is never overwritten without `-f`;
the one thing done on its own is to *append* to a file that is a true prefix:

| `T` against `S` | no `-f` | `-f`, one named file | `-f`, `-r` or glob run |
|---|---|---|---|
| identical | skipped | started over from byte 0 | skipped |
| **appendable**: `S` is larger, **not older**, and begins with exactly `T`'s bytes (an empty `T` does) | **appended**: only the tail travels | appended | appended |
| anything else: same size but different, `S` smaller, `S` older, or first bytes that differ | **refused** (`EEXIST`) | started over from byte 0 | started over from byte 0 |

- **Identical -> skip.** The target exists, has the same size as the source,
  and a `HASH` of the one equals the SHA-256 of the other: say `already
  complete: <src> -> <dst> (<size>, sha256 matches); not copied` on stderr
  (nothing on stdout - see **What is printed where**) and transfer nothing.
  The `HASH` is only taken when the sizes match (different sizes already prove
  different content). A skip writes nothing, anywhere - not even the target's
  mtime.
- **Appendable -> append.** All three must hold: the source is *larger* than
  the target; the source's mtime is *not older* than the target's (epoch
  seconds, from `STAT` and from a plain local `stat`, compared as whole
  seconds - equal counts as not older); and the target's bytes are exactly the
  source's first `|T|` bytes (a `HASH "<path>" 0 <|T|>` on one side against the
  same range hashed locally; an empty target is a prefix of anything and needs
  no hash). Only the tail travels, and only into a *staging copy*: the file the
  destination becomes is built beside it as `.NAME.partial` (the target's bytes,
  then the tail) and replaces the target when it is complete, so the target is
  whole and unchanged until that moment. `get` makes the copy itself - the
  first `|T|` bytes of the target into a fresh staging file - and then resumes
  it like any partial (`GET "<path>" <|T|> <hash>`); `put` takes the responder's
  offer made from the target (**PUT resume**: `RESUME <|T|> <hash>`) and sends
  the rest. It is announced on stderr once the transfer is certain to run:
  `appending <dest> (<staging>) at <|T|> of <|S|>`. The whole new file has to
  fit on the disk beside the old one (`|S|` bytes free, less what a staging file
  already holds); if it does not, the client stops - `get` by its own
  measurement, `put` on the responder's `ERR no space left on device` - with
  `ENOSPC` before a byte is copied, and the target is as it was. A free-space
  figure that cannot be had is not a reason to stop.
- **Anything else -> refuse.** The destination is left exactly as it is,
  nothing is staged, and the run ends (one named file) with `EEXIST` and
  `error: <dest> exists and differs; <reason> - use -f to overwrite`, where
  the reason is the first condition that failed: `source is smaller (<|S|> <
  <|T|>)`, `source is older (<date> < <date>)`, `same size, content differs`,
  or `the first <n> bytes differ` (the source is larger and not older, but the
  target is not its beginning). `-q` does not silence it.
- **`-f` is permission to start over.** A refused target is transferred again
  from byte 0 into the staging file - announced `overwriting <dest> (-f)` - and
  replaced only when the copy is complete (the same move as ever), so the old
  file stays intact until then, which also means there must be room for both
  (checked up front, as above). What `-f` does *not* do is throw away work that
  is still good: a partial that is a valid prefix of the source is resumed as
  usual (an interrupted forced transfer carries on when the same command is run
  again), an appendable target is appended to, and - in a `-r` or glob run,
  where files that are already finished must not be sent again - an identical
  file is skipped. Only for one *named* file does `-f` also re-send an identical
  one. (`put` may send less than a restart: the responder's offer made from the
  target is accepted whenever the target really is the beginning of the source,
  an older prefix for instance, so that only the tail travels - the file that
  results is the same.) A partial *larger* than the complete source can't be a
  prefix of it: that is an error without `-f`, and `-f` discards it and starts
  from byte 0 - for `put` the only way to clear a remote partial, since the
  protocol has no delete.
- **A partial next to a target that may not be replaced.** A valid partial (a
  prefix of the source, checked by hash) can sit beside a target the rules
  refuse: an interrupted `put -f`, or a target that was changed after the
  transfer began. The client says so up front - `warning: <dest> exists and
  differs from <src> (<reason>), but <staging> already holds X of Y of it: the
  copy will be finished but not installed - use -f to install it` - finishes the
  transfer into the staging file, does not install it, and ends with `EEXIST`:
  `<dest> not replaced: it differs from <src> (<reason>); the finished copy is
  kept as <staging> - run the same command with -f to install it`. Run again
  without `-f` it says the same, with nothing left to send; with `-f` it is
  installed without a data byte moving (`get`: a resume at the full size, `OK
  0`; `put`: the install step of **PUT resume**). To look at a remote partial
  `put` asks two ordinary things - a `STAT` and a ranged `HASH` of the staging
  name (see **`STAT`**) - and only when the target is refused.
- **The target is looked at again when the copy is complete.** A transfer can
  take long, and what was decided at the start may no longer be true when it
  ends. Before a finished copy replaces the target the client checks that the
  target is still what it decided about (same size and mtime) or gone; if it
  changed it is judged again by the rules above, with the finished copy as the
  source; if it appeared where there was nothing, it is never replaced unasked,
  whatever it holds (an identical file too: nothing was decided about it that
  could be kept). What the rules no longer allow is held back: `<dest> not
  replaced: it changed while the copy was being sent|fetched (<reason>); the
  finished copy is kept as <staging> - run the same command with -f to install
  it`, or, for one that appeared, `<dest> not replaced: it appeared while the
  copy was being sent|fetched; the finished copy is kept as <staging> - run the
  same command with -f to install it` (`EEXIST`). `-f` is permission here as
  well. `get` does this check
  locally, just before the move. `put` does it with a `STAT` after the
  responder's `OK staged`, then asks for the install: `PUT "<path>" <size>`,
  checks that the responder's offer is `RESUME <size>` with the hash of the
  *whole source* - the copy it holds is exactly the file that was sent - and
  only then answers `RESUME <size>`. Anything else (no offer, another size or
  hash, a copy that vanished or changed) ends the run with `EAGAIN` - run the
  same command again - and nothing replaced. A change in the one round trip
  between the check and the install cannot be seen without locking, and is not
  closed.
- **An offer is answered, or the session ends.** After sending `PUT` the client
  either answers the responder's offer or ends the session with `EAGAIN` (`...
  - run the same command again`); it never carries on with an offer unanswered.
  Where an install is to be held back it takes only an offer shorter than the
  whole file with a matching hash (never `RESUME <size>`, which would install),
  and a bare `OK` where `OK staged` was expected means the responder installed
  anyway - a release that does not know `OK staged` - and is reported as a
  protocol error (`EPROTO`), not taken for success.
- **A run of several files** (`get -r`, a glob, `put -r`) does not stop at a
  file the rules refuse: it is reported (the same message), counted, and the run
  goes on; it ends with `N file(s) not copied: they exist and differ from the
  source (see above) - use -f to overwrite them` and `EEXIST`. A single named
  file ends at once.
- **No mtime preservation, on purpose.** Nothing is sent to the responder for
  any of this, and a transfer does not stamp the source's mtime onto the
  destination: a destination written by a transfer carries the time the
  transfer ended (on the responder's clock, for a `put`). Only `mtime` is used -
  it is the one timestamp always available (`birthtime` is `0` on some
  filesystems, `atime` is unreliable) - and only between two *complete* files;
  a partial is validated by content (the prefix hashes), never by date. Known
  limits: one-second resolution; the clocks of the two machines are compared as
  they are, so skew can mislead the rule in either direction, as it does for
  `make`/`rsync -u`; a source that grew *while* a slow transfer ran and was then
  left alone reads as older than the destination on the next run (the
  destination's mtime is the end of that transfer) and is refused until `-f` -
  which is cheap, the matching offer sends only the tail; a source restored
  with an *older* mtime than the last transfer (backup restore, `cp -p`,
  unzip) reads the same way.
- **What it costs.** An append reads the target about four times (the pre-check
  hash on each side, the responder's offer, its copy-and-verify, the commit's
  hash of the finished copy) and needs room for the whole new file; every
  replacement adds a handshake and two whole-file hashes (the commit). That is
  small next to the bytes an append saves. A held-back finished copy stays until
  a `-f` run installs it or someone removes it by hand (there is no delete
  verb), and there is one staging slot per target: a later `put` of a different
  source to the same target discards it.
- **Resume with a partial that no longer matches** (the source changed
  underneath it, so the prefix hash fails) is *not* an error and needs no
  `-f`: only the staging file - never the user's target - is discarded,
  with `partial (<staging>) no longer matches <src>; restarting from 0`. (For
  a `get` that was appending - the staged copy of the target was refused by the
  responder, so the source no longer begins with the target's bytes - the client
  decides again, once, from the top: `<dest> no longer matches the start of
  <src> (<reason>); deciding again`.)
- **Refuse to resume an oversized partial.** A partial *larger than the
  complete source* can't be a prefix of it. The target is looked at first: an
  identical one is `already complete` whatever stands beside it (the oversized
  file is left alone), and one the rules refuse is refused as usual. Otherwise
  `get` (local partial vs. the remote size from `STAT`) and `put` (the remote
  partial's size from a type-`P` `STAT` reply vs. the local file) stop with an
  error naming the staging file, before any `GET`/`PUT` is sent, leaving the
  partial untouched - in a `-r` or glob run that is the refusal of this one
  file (counted with the others), not the end of the run. `-f` discards it and
  restarts from byte 0.
- **A destination that is a symbolic link** is compared as the file it leads
  to and replaced *as a link*: the finished file takes the link's place, and
  what the link led to is not touched. A link that leads nowhere has nothing to
  be compared with: it is refused without `-f` (`error: <dest> exists and
  differs; it is a symbolic link whose target does not exist - use -f to
  overwrite`), and `-f` replaces it with the file. (On the responder a link is
  never a target at all: see **Symbolic links**.)
- **Start notice.** Before data moves, the client says where the transfer
  begins, on stderr (stdout keeps only the result lines, see **What is
  printed where**):
  `resuming <dest> (<staging>) at <offset> of <total>` for a resume,
  `appending <dest> (<staging>) at <|T|> of <total>` for an append, and
  `starting <dest> (<staging>) at 0 of <total>` for a transfer from the
  beginning - the same shape, so one pattern reads all three. `<dest>` is the
  target's path (local for `get`, remote for `put`), `<staging>` the
  `.NAME.partial` the data lands in, `<total>` the complete file's size.
  It is printed once the transfer is certain to run - `get`: after the
  responder's `OK <n>` and the creation of the staging file; `put`: after
  the client's `RESTART`/`RESUME` answer - so a refused request, a name the
  local filesystem will not take, and a skip print no notice, and a
  discarded partial (`restarting from 0`) is followed by `starting`. Every
  file of a `-r`/glob transfer gets one. The staging file's name is shown
  in parentheses on the notice, the interrupted-transfer summary, and
  `stat`'s `partial:` line.

### What is printed where (client)

**stdout carries results only**, so it can be redirected to a file or piped
on; everything else - notices, the progress meter, skip notes, summaries,
errors - is on stderr. No notice and no meter text ever reaches stdout.

The result of a `get`/`put` is one line per file *actually transferred*,
written the way `cp -v` writes it, `'<source>' -> '<destination>'` (`get`:
remote, then local; `put`: local, then remote; `-r` and globs: one line per
file, directories print nothing), flushed as each file completes. Names are
quoted as GNU `cp -v` quotes them: in single quotes; in double quotes when
the name has a `'` and none of `"` `$` `` ` `` `\`; otherwise in single
quotes with each `'` written `'\''`; a control character as a `$'\t'`-style
escape, so a result is always one line; a byte that is not part of
well-formed UTF-8 as `$'\377'`; well-formed UTF-8 as it is. That is
display only - it never goes on the wire (see **Names are bytes**). A file
that was already complete is not copied and prints nothing on stdout, as
with `cp -n`; the note about it is on stderr. So is a file that was refused or
whose finished copy was held back. `ls`, `stat`, `pwd` and
`mkdir` print what they always did; `hash` prints `sha256sum`'s lines (see
**`HASH`**).

**`-q`** (PowerShell `-Quiet`/`-q`) silences the stderr *information* and
nothing else: the `starting`/`resuming`/`appending` notices, the
`overwriting`/`discarding`/`no longer matches`/`resume rejected`/`deciding
again` announcements, the `already complete` note, the progress meter and
`hash`'s `hashing <path>` note. Errors, refusals (`<dest> exists and
differs ...`, `<dest> not replaced ...`, the `warning:` about a copy that will
be finished but not installed, the `warning:` about a symbolic link `put -r`
skipped), the `get/put interrupted` summaries, the `N
name(s) skipped` and `N file(s) not copied` summaries and all of stdout are
kept. `-q` may stand anywhere an option may (see **Options and
operands**).

**The progress meter.** While the data of a `get`/`put` moves - and only
when stderr is a terminal and `-q` is not given - one line on stderr is
rewritten in place (a carriage return, no escape sequences, no file name:
the `starting` notice names it):

    41%  4.1MB of 10.0MB  1.2MB/s  eta 0:05

Both sizes include a resume's offset; the rate is this attempt's, and it and
the eta appear once there is a rate. The meter first shows after the
transfer has run for a second (a file that is done sooner never flashes
one) and is redrawn at most four times a second. It is cleared before
anything else is written - on every way out of the data phase: the end, an
error, a timeout, Ctrl-C - so it never glues onto a message.

### Interrupted transfers

When the data phase of a `get`/`put` fails (timeout, lost connection, a
server `ERR` after the data, Ctrl-C), the client prints a one-line summary of how
far it got, with the staging file parenthesized, and exits with the status
the failure has (see **Exit status**): `EAGAIN` - run it again - for the
timeout and for a lost connection (or a server `ERR incomplete`), whatever
the OS said (`ENOSPC`, `EACCES`, ...) if the local staging file couldn't
take the data, and the reason's own errno for any other server `ERR` - which
includes the responder's filesystem refusing the write (`ENOSPC` for *its*
full disk, with the responder having ended the session, see **Responses**):
`get interrupted: <remote> -> <local> (<staging>): 4.2MB of 10.0MB
received (1.2MB this attempt); partial kept for a later resume`. For `get`
this is exact (measured from the partial on disk). For `put` the client
can't know what the responder actually kept: both clients report how many
bytes' worth of writes completed (the bash client counts whole chunks; not
authoritative - a failed write can be partly delivered, and completed ones
may not all have arrived), and both end with the authoritative follow-up,
`stat <remote> <size>`, which asks the responder for its partial against
the expected size. (Where a file was already at the destination, `stat` of it
would show that file and hide the copy being made, so the follow-up names the
staging file instead: `stat .NAME.partial`.) A Ctrl-C in the bash client prints the same summary and
exits 130; the PowerShell client leaves the line clean (the meter is cleared)
and ends the session without one - the partial is kept either way.

## Recursion (`-r`)

`ls -r`/`get -r` walk a remote directory tree via one paginated `RECURSE`
call (see **Pagination (LIST, RECURSE)** above) instead of a client-side
BFS over repeated `LIST` calls - the server does the actual recursion;
the client just pages through the flat result stream `RECURSE` returns
and creates directories (`MKDIR`)/fetches files (`GET`) to match. `put -r`
is unaffected - it walks the *local* filesystem (no wire calls for that
part at all), so there's nothing for `RECURSE` to do there. Responders
need nothing beyond `RECURSE`/`MKDIR`; they have no notion of a
"recursive request" as such - a client driving the old repeated-`LIST`
approach by hand would still work identically, `RECURSE` is just what
this client actually uses now.

- `ls -r [path]`: walks `path` (the responder's own directory if
  omitted), printing every file and subdirectory found, with paths shown
  relative to `path`. The names that start with a dot are left out, as in a
  plain `ls`, unless `-a` is given (`ls -a -r`; see **Hidden files**).
- `hash -r <dir>`: hashes every file under `dir` (one `HASH` per file; see
  **`HASH`**), printing `dir/<relpath>`.
- `get -r <remote> [local]` / `put -r <local> [remote]`: replicates a
  whole directory tree across the tunnel, creating directories (via
  `MKDIR`) and files (via `PUT`/`GET`) to match. If the source argument
  is a plain file rather than a directory, `-r` is a no-op and the
  single-file behavior applies unchanged. Each file in the tree goes
  through the same single-file `GET`/`PUT` implementation the
  non-recursive commands use, so **Resume and partial-file safety**
  above applies per-file here too - an interrupted recursive transfer
  resumes the one file it was on, not the whole tree from scratch. The
  existing-target rules apply per file too, with two differences from a single
  named file (see **Client behavior around existing targets and partials**): a
  file the rules refuse does not stop the run - it is reported, counted, and
  the run goes on, ending with `N file(s) not copied` and `EEXIST` - and `-f` is
  permission only: a file that is already complete is skipped, an appendable one
  appended, a valid partial resumed, and only a refused file started over, so an
  interrupted `put -r -f` carries on where it stopped instead of sending
  everything again. Links are not part of a tree (see **Symbolic links**):
  `put -r` skips the ones it meets, with a warning, and `get -r` never sees the
  responder's.

**Options and operands.** Both clients read an option wherever it stands on
the command line, up to a `--`: `get things -f` and `get -f things` are the
same command, and so are `-s secret get things` and `get things -s secret`.
Every other word is an operand, and the first operand is the subcommand. A
lone `--` ends the options: every word after it is an operand, a leading dash
or not - the usual way to reach a remote file whose name itself starts with
`-` (`get -- -oddly-named-file`), or to give a local name that does (`get
things -- -f` saves `things` into a file called `-f`; `-- get things -f` does
the same, the barrier covers the subcommand too). Where an option may stand
depends on what it is: `-l` (server mode) only before the subcommand, a
subcommand's own flags (`-r`, `-1`, `-a`, `-f`) only after it (`-r ls` is an
error), and the connection options (`-s`, `-k`, `-T`, `-t`), `-q` and `-h`
anywhere.

The POSIX client does this itself, in one pass over its arguments, and takes
single-letter options that share a word (`-rf`, `-qs secret`, `-t30`). An option
that does not exist, one missing its value, and a word that starts with two
dashes (there are no long options) are `EINVAL` there, before anything is sent.
The PowerShell client leaves the reading to PowerShell's parameter binder, which
also takes every option anywhere, and takes `--` the same way when the script is
run from a prompt or with `-Command`. Under `powershell -File` the host rejects
a `--` argument before the script runs (`parameter name '' is ambiguous`, status
1), so there a name that starts with a dash is written `.\-name` (a local path)
or `./-name` (a remote one - a bare `.` component is allowed, see **Path
rules**). The binder does not take options that share a word (write `-r -f`);
an option missing its value is its own error (`Missing an argument for
parameter`, status 1); and a word with a leading dash that names no parameter is
not refused - it counts as an operand and is otherwise ignored (`pwd x -rf`
fails only because that is two operands, `get a -rf` is a plain `get a`).

### Trailing-slash destination rule (matches `rsync -r`)

The *source* path's trailing slash controls whether its own basename
becomes an extra level in the destination, exactly like `rsync -r`;
whether or not an explicit destination argument was given doesn't change
the rule - only the default destination root does (`.` when omitted):

```
put -r photos     dst   ->  dst/photos/...   (no trailing slash: source's
                                               own name is kept as a level)
put -r photos/    dst   ->  dst/...          (trailing slash: only the
                                               contents move, flattened
                                               directly into dst)
put -r photos         (no dst, no slash)  ->  ./photos/...
put -r photos/        (no dst, w/ slash)  ->  . itself (contents land in cwd)
```
`get -r <remote> [local]` applies the identical rule with remote/local
swapped (the remote path is the source, the local path is the
destination). This is a purely client-side UX convention, resolved
before anything is put on the wire - the trailing slash itself is never
sent as part of a `path` (it would fail **Path rules**' "no trailing /"
check anyway); the client strips it locally and uses it only to decide
the destination layout.

## Globbing

`ls`/`get`/`hash` accept `*`, `?`, `**`, `[...]` bracket expressions, `{...}`
brace expansion, and backslash escaping in the path argument -
auto-detected (any *unescaped* `*`/`?`/`[`/`{` anywhere means "treat as
a pattern"), no separate flag. Still purely client-side, same as `-r` -
the responder has no concept of a pattern at all, it only ever sees
plain `LIST`/`RECURSE` requests for a literal path the client already
resolved.

**Escaping**: a `\` makes the very next character literal,
unconditionally - not just before a special one - and the escaping
backslash itself is discarded, the same rule bash itself uses. This is
the escape hatch for a real filename that happens to contain `*`, `?`,
`[`, or `{` (e.g. `ls weird\*file` reaches a file literally named
`weird*file`).

**Splitting a pattern into prefix + suffix**: split on `/`; the first
segment containing an *unescaped* `*`/`?`/`[`/`{` is where the literal
part ends - everything before it is the `prefix` (`.` if the very first
segment has one), that segment through the end is the `suffix`. The prefix
is a path on the wire, so its own backslash escapes are removed (`br\{1\}/*`
has the prefix `br{1}`). No unescaped wildcard anywhere in the whole pattern
-> not a glob, exact-path behavior unchanged.

**Simple case** (suffix is one segment, no `**`): one paginated `LIST
"<prefix>/"` (`LIST "."` without a prefix), matching each entry's bare name;
`ls photos/*.jpg` never walks anything beneath `photos`, since a
single-segment pattern structurally can't match anything deeper. The
trailing slash matters: a bare directory path lists the directory's *own
entry*, not what is inside it (`LIST dirname` vs `LIST dirname/`, under
**Requests** above).

**Complex case** (suffix spans multiple segments, with or without
`**`): one paginated `RECURSE <prefix>`, matching the *whole* suffix
against each entry's relpath - `**/*.txt` matches a file at any depth
(including the root), `logs/202*/file.txt` matches exactly two levels
below `logs`.

**Names that start with a dot** follow the rule of a shell's pathname
expansion, and the client does not leave them out before the pattern is matched
(**Hidden files**): the responder lists every name, and the pattern decides. A
name, or a path component of one, that starts with a dot is matched only by a
pattern component that is itself written with a leading dot (`.`, or `\.`; the
first character of a brace alternative counts when the group begins the
component); `*`, `?`, `[...]` and `**` never match a leading dot. Hence `ls '*'`
and `ls '*.txt'` show no dot name - not even one called just `.txt` - while
`ls '.*'`, `ls '.h*'`, `ls '.?id'` and `ls '{.hid,a.txt}'` do, `ls '*/.sh'`
finds `sub/.sh`, `**` goes through no dot directory (`ls '**/.*'` finds `.hid`
and `sub/.sh`, not `.cfg/.hid`), and a literal prefix that names a dot
directory is the user's own choice (`ls '.cfg/*'` lists in it, its own dot names
excepted: `ls '.cfg/.*'` is the pattern that finds them). `ls -a` makes the
wildcards match them too, as `dotglob` does: `ls -a '*'` lists every name.
`get` and `hash` take the same globs and no `-a`: `get '.*'` fetches the files
of a directory whose names start with a dot - the responder's own staging files
(`.<name>.partial`) among them, being dot files like any other, as no name is
excepted - and `get '*'` fetches none.

**Glob-to-regex translation** (identical in both `gs-transfer.sh` and
`gs-transfer.ps1`): one left-to-right scan over the suffix, anchored at
both ends - `*` -> `[^/]*`, `?` -> one *character* other than `/` (not one
byte: a multi-byte UTF-8 character, or in PowerShell a surrogate pair, is a
single `?`; **Matching** under **Names are bytes** has the details, and how
a name that isn't well-formed is matched), a `**` immediately followed by
`/` -> `(.*/)?` (zero-or-more whole segments, including the slash - the
part that makes `**/*.txt` match both a root-level file and a nested
one), a bare `**` with nothing after it -> `.*`, everything else escaped
as a literal (an escaped character is always escaped as a literal too,
regardless of what it is). Known, accepted asymmetry: a *trailing* bare
`**` (`photos/**`) falls through to the generic `.*` branch rather than
getting the same "optional" treatment as the leading case - not worth
special-casing for a pattern shape nobody's asked for.

**The leading dot in that translation** is the same in both clients. Unless
`-a` was given, the dot that starts the name being matched - and the one that
starts each of its path components - is replaced by a mark for the match (the
octet `0xFF` in the POSIX client, which is never part of well-formed UTF-8; a
NUL in the PowerShell client). `*` (`[^/<mark>]*`), `**` (`[^<mark>]*`: it
does not cross a dot component), `?` and a negated bracket expression never
match the mark; what does is a literal dot at the start of a pattern component
(`[.<mark>]`: at the start of the pattern, after a `/`, at the start of a brace
alternative when the group begins the component, and after a group that has an
empty alternative), while a literal dot anywhere else matches a dot only - so
`*.txt` does not match a file called `.txt`, and `.*` and `{,.}txt` do. With
`-a` no dot is replaced and the wildcards are what they were.

**`[...]` bracket expressions** translate almost verbatim - POSIX ERE
(bash) and .NET regex (PowerShell) both already support the same plain
set/range/negation syntax bash's own bracket expressions use (`[abc]`,
`[a-z]`, `[!0-9]`/`[^0-9]` - bash accepts either `!` or `^` for
negation, both regex flavors only recognize `^`, so a leading `!` is
normalized to `^`). A `]` immediately after `[`, or immediately after a
leading negation marker, is a literal member of the set rather than the
closing bracket (bash's own rule). No POSIX named classes (`[:alpha:]`
etc.) - deliberately excluded: those need a `.NET`-side translation
table matching each class name to an equivalent, an asymmetry (bash's
own regex engine supports them natively) not worth taking on; a literal
`[:` sequence just becomes ordinary bracket-set characters, a known,
accepted quirk rather than an error. No matching `]` at all -> the `[`
is treated as a literal character instead (same "incorrectly formed...
left unchanged" philosophy bash itself uses for a malformed construct).

**`{...}` brace expansion** supports both forms bash does - comma-lists
(`{a,b,c}`, including an empty alternative like `{,txt}`) and sequence
expressions (`{x..y}` / `{x..y..incr}`, numeric with optional
zero-padding/negative numbers, or a single a-z/A-Z letter, direction
inferred from `x`/`y`, descending included). Scoped to **one,
non-nested, same-segment group per pattern** - an alternative may not
contain `/` - which is what keeps this a pure extension of the
prefix/suffix split above rather than needing a different prefix/
suffix per alternative (the rearchitecture that would require was
explicitly scoped out). Each alternative/term is recursively run back
through the same translation, so an alternative can itself contain
`*`/`?`/`[...]` (`*.{txt,log}`, `img{1,[2-4]}.png`), just not another
`{...}` or a `/`. No matching `}`, a `/` inside, or content that's
neither a comma-list nor a valid sequence expression -> the `{` is
treated as a literal character instead, same philosophy as a malformed
bracket. One cross-platform subtlety worth noting: an empty alternative
(`{,txt}`) can't become a bare empty branch inside a group (`(|txt)`) -
.NET regex tolerates that, but POSIX ERE (bash's own `[[ =~ ]]` engine)
rejects it outright as a syntax error - so both implementations instead
make the whole group *optional* over the remaining alternatives
(`(txt)?`), keeping behavior identical on both platforms rather than
letting one silently diverge. Deliberately excluded: `extglob`
operators (`?(...)`/`*(...)`/`+(...)`/`@(...)`/`!(...)`) - not just
lower-value (an opt-in, rarely-typed bash feature), but `!(...)`
(negative match) has no translation into POSIX ERE at all (no
lookahead/lookaround support), so it would need an entirely different
two-pass matching strategy rather than a regex-string addition like
everything else here; nested or multiple brace groups in one pattern,
also excluded for the same same-segment-only reasoning as the `/`
restriction.

**Display and destination**: `ls` on a glob match always prints the full
path relative to the responder's root, never a bare basename, since
matches can come from different directories - same shape `-r`'s own
listing already prints. `get` on a glob downloads every matched
**file** (matched directories are skipped - no implicit recursion into
them beyond what the pattern itself already expresses via `**`) to the
complete matched remote path, recreated under the destination root
(default `.`) - reuses the same single-file `GET` implementation (and
therefore the same per-file resume) `-r` already uses. `-r`/`-Recursive`
is simply ignored once a pattern is detected, not an error - the pattern
itself already says how deep to go. A pattern that matches no file at all (a
directory is not one) is `ENOENT`, `no files match <pattern>`, rather than a
success that fetched nothing. `hash` takes a pattern the same way and
hashes every matched **file**, printing `<prefix>/<match>`.

`put` has no glob support, deliberately: the local side is already
expanded by the calling shell before `gs-transfer` ever sees an
argument (natively in bash; a PowerShell caller can pipe `Get-ChildItem`
results in), so a remote-side pattern-matching engine would have
nothing to do there.

## Scope / accepted limitations

Deliberately minimal, matching this tool's "very minimalistic" brief:

- A filename containing a newline can be *requested* from a POSIX
  responder (it travels as `\n`, see **Quoted arguments**; a Windows
  responder refuses it as a control character) but never appears in a
  listing, because both responders enumerate names line by line - so a glob
  or `-r` can't reach it, only a `get`/`stat` of its exact name can.
- No server-side glob expansion - the responder only ever sees plain
  `LIST`/`RECURSE`/`GET`/`PUT` requests for a literal path; pattern
  matching happens entirely client-side (see **Globbing** above). `put`
  gets no glob support at all - the local side is already expanded by
  the calling shell before `gs-transfer` ever sees an argument.
- Resume (see **Resume and partial-file safety** above) only ever
  validates the already-transferred overlap, never the whole finished
  file, and only ever resumes a byte-for-byte contiguous prefix - there's
  no block-level resume for a prefix that's *partly* wrong (unlike
  `rsync`'s own rolling-checksum delta algorithm, which this protocol
  deliberately doesn't reimplement). A partial that fails vetting (not a
  plain regular file - most likely a symlink) is never auto-removed or
  worked around; the transfer errors out until a human clears it.
- Client and responder must be the same release. There is no capability
  exchange, and what depends on the responder (the offer made from the
  target, `OK staged`, the install handshake) cannot be probed for. A
  responder of an older release replaces an existing file when a data phase
  ends - which a client that was holding the install back reports as a
  protocol error (`EPROTO`), after the fact but never as success - and it never
  offers the target's bytes, so a `put` that expected an append sends the
  whole file. Every refusal is made by the client before anything is sent, so
  those stay safe whatever the responder is.
- No locking. Two sessions working on one target at once - two `put`s of the
  same file, a `get` and a `put` of the same name - are not coordinated: each
  goes through the one staging file (`.NAME.partial`) the target has. The
  PowerShell script opens a staging file exclusively, so the second session
  fails with a sharing violation (`EBUSY`) and nothing is damaged; the bash
  script cannot, and two writers into one staging file can interleave their
  bytes. Run one transfer per target at a time.
- A modification time before 1970 with a fractional second is rounded toward
  zero by the bash side and downward by the PowerShell side, so one file can be
  a second apart between them and the date rule (whole seconds) can read the
  pair either way. When the destination of a `get` is a symbolic link, the
  PowerShell client takes the date of the link itself and the bash client that
  of the file it leads to.
- A NUL byte inside a request line. The PowerShell responder refuses the name
  (`ERR invalid path`: Windows does not allow it in a path); the bash
  responder's `read` drops the byte, so the request is answered for the name
  without it (`STAT "a<NUL>b"` is taken as `STAT "ab"`). Confinement is judged
  after the byte is gone, so nothing outside the served directory becomes
  reachable.
- The responder's starting directory is its own current working
  directory - same convention gsocket's own native file-transfer
  protocol uses - and no `path` can ever resolve outside of it.
- A Windows responder looks at paths with PowerShell's `Test-Path` and
  `Get-Item`, and those hide a file called `COM0` or `LPT0` (they apply a
  device-name rule of their own that Windows itself does not): such a file is
  answered `ERR not found`. The other end of the same coin: Windows names the
  responder cannot reach are declined, not reached some other way - the
  extended-length `\\?\` form would store a trailing dot or a device name
  verbatim, but the result is files Explorer, `cmd` and most tools cannot
  open or delete, so it is not used.
- Listener mode (`-l`/`-Listen`) is gs-netcat itself, so its exit status is
  gs-netcat's raw one (61, 201-255), not an `errno.h` value. Client mode
  reads gs-netcat's status once the pipe to it ends, and translates the
  ones that matter (see **Exit status**).
- No authentication beyond the gsocket secret itself (whoever can
  establish the tunnel can list/get/put - identical trust model to every
  other gsocket tool in this project).
- `get -r` always assumes its remote source is a directory and starts
  with a `LIST` - there's no `STAT` verb to check first. Pointed at a
  remote path that's actually a plain file, it gets back `ERR not found`
  (the same error `LIST` gives for a missing directory, since the
  responder's directory check also fails for a file) rather than falling
  back to a single-file `GET`. Use plain `get` (no `-r`) for a single
  remote file.
