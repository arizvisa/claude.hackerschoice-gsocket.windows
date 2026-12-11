/*
 * Win32 compatibility shim for the ported gsocket lib/.
 * Included only via gs-common.h's `#ifdef _WIN32` branch.
 *
 * This codebase treats socket descriptors as plain `int` throughout (never
 * SOCKET) and uses -1 as its "invalid fd" sentinel (see XCLOSE/XFD_SET in
 * gs-common.h). We keep that convention on Windows too: socket()/accept()
 * results are narrowed to int at the point of creation, and read()/write()/
 * close() are redirected to their Winsock equivalents for those ints.
 */
#ifndef __GS_WIN32_COMPAT_H__
#define __GS_WIN32_COMPAT_H__ 1

#define WIN32_LEAN_AND_MEAN
#ifndef _CRT_SECURE_NO_WARNINGS
# define _CRT_SECURE_NO_WARNINGS
#endif

/*
 * KNOWN LIMITATION: GS_SELECT_CTX (gs-select.h) indexes several of its
 * bookkeeping arrays directly by raw fd value (e.g. mgr_r[fd], sized
 * [FD_SETSIZE]). That's safe on POSIX, where fds are small sequential
 * integers. On Windows a SOCKET is a real kernel handle value with no such
 * guarantee - Winsock's own fd_set is array/count-based (not a value-indexed
 * bitmask), so bumping FD_SETSIZE only fixes FD_SET/FD_CLR/select() itself;
 * it does NOT guarantee every socket handle value stays under this bound.
 * For this tool's small, short-lived handle count this is true in practice,
 * but it is an empirical assumption, not a proof - a real fix needs a
 * handle->dense-index translation table in gsocket-select.c. Flagged in the
 * port report; not fixed here.
 */
#define FD_SETSIZE 4096

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <basetsd.h>
#include <stdint.h>
#include <malloc.h> /* _alloca */

typedef SSIZE_T ssize_t;
typedef int pid_t; /* unused on Windows builds (GS_getpidwd/GS_daemonize are stubbed out) */

#define strdup _strdup

#ifndef SHUT_RD
# define SHUT_RD   SD_RECEIVE
#endif
#ifndef SHUT_WR
# define SHUT_WR   SD_SEND
#endif
#ifndef SHUT_RDWR
# define SHUT_RDWR SD_BOTH
#endif

/* sleep() takes seconds on POSIX; Sleep() takes milliseconds. */
#define sleep(sec) Sleep((DWORD)(sec) * 1000)

static inline int
gs_win_gettimeofday(struct timeval *tv, void *tz)
{
	(void)tz;
	FILETIME ft;
	ULARGE_INTEGER uli;
	/* 100ns intervals since 1601-01-01 -> usec since 1970-01-01 */
	GetSystemTimeAsFileTime(&ft);
	uli.LowPart = ft.dwLowDateTime;
	uli.HighPart = ft.dwHighDateTime;
	uint64_t usec_since_1601 = uli.QuadPart / 10;
	const uint64_t EPOCH_DIFF_USEC = 11644473600000000ULL;
	uint64_t usec_since_1970 = usec_since_1601 - EPOCH_DIFF_USEC;
	tv->tv_sec = (long)(usec_since_1970 / 1000000ULL);
	tv->tv_usec = (long)(usec_since_1970 % 1000000ULL);
	return 0;
}
#define gettimeofday(tv, tz) gs_win_gettimeofday((tv), (tz))

/*
 * The lib checks errno against POSIX codes (EAGAIN, EINTR, EINPROGRESS,
 * ECONNRESET, EISCONN, ...) after failed socket calls. Winsock reports
 * errors via WSAGetLastError() using WSAE*-numbered codes that do NOT
 * match errno.h's values, so every wrapper below must translate.
 * WSAEWOULDBLOCK -> EAGAIN covers both the read/write "would block" checks
 * AND the non-blocking connect()-in-progress check (which also accepts
 * EAGAIN, since POSIX's EINPROGRESS has no separate Winsock code).
 */
static inline void
gs_win_xlate_errno(void)
{
	switch (WSAGetLastError())
	{
		case WSAEWOULDBLOCK:  errno = EAGAIN; break;
		case WSAEINTR:        errno = EINTR; break;
		case WSAEINPROGRESS:  errno = EINPROGRESS; break;
		case WSAECONNRESET:   errno = ECONNRESET; break;
		case WSAECONNABORTED: errno = ECONNABORTED; break;
		case WSAEISCONN:      errno = EISCONN; break;
		case WSAENOTCONN:     errno = ENOTCONN; break;
		case WSAETIMEDOUT:    errno = ETIMEDOUT; break;
		case WSAECONNREFUSED: errno = ECONNREFUSED; break;
		case WSAEALREADY:     errno = EALREADY; break;
		case WSAENETUNREACH:  errno = ENETUNREACH; break;
		case WSAEHOSTUNREACH: errno = EHOSTUNREACH; break;
		case WSAENETDOWN:     errno = ENETDOWN; break;
		case WSAENETRESET:    errno = ENETRESET; break;
		case WSAEADDRNOTAVAIL: errno = EADDRNOTAVAIL; break;
		case WSAEACCES:       errno = EACCES; break;
		case WSAENOTSOCK:     errno = EBADF; break;
		default:              errno = EIO; break;
	}
}

static inline int
gs_win_socket(int af, int type, int proto)
{
	SOCKET s = socket(af, type, proto);
	if (s == INVALID_SOCKET)
	{
		gs_win_xlate_errno();
		return -1;
	}
	return (int)s;
}
#define socket(af, type, proto) gs_win_socket((af), (type), (proto))

static inline int
gs_win_close(int fd)
{
	if (fd < 0)
		return 0;
	return closesocket((SOCKET)fd) == 0 ? 0 : -1;
}
#define close(fd) gs_win_close(fd)

static inline ssize_t
gs_win_read(int fd, void *buf, size_t len)
{
	int ret = recv((SOCKET)fd, (char *)buf, (int)len, 0);
	if (ret == SOCKET_ERROR)
	{
		gs_win_xlate_errno();
		return -1;
	}
	return (ssize_t)ret;
}
#define read(fd, buf, len) gs_win_read((fd), (buf), (len))

static inline ssize_t
gs_win_write(int fd, const void *buf, size_t len)
{
	int ret = send((SOCKET)fd, (const char *)buf, (int)len, 0);
	if (ret == SOCKET_ERROR)
	{
		gs_win_xlate_errno();
		return -1;
	}
	return (ssize_t)ret;
}
#define write(fd, buf, len) gs_win_write((fd), (buf), (len))

/*
 * A non-blocking connect() ends differently on Winsock and on POSIX, and the lib is POSIX code
 * that only ever watches the read and write sets (every caller of select() passes e == NULL):
 *
 *   POSIX    a failed connect() (ECONNREFUSED, ETIMEDOUT, ...) makes the socket writable, and
 *            calling connect() again - which is how the lib completes a connect - returns the error.
 *   Winsock  a failed connect() is reported in the EXCEPT set only: the socket never becomes
 *            writable, so select() just runs into its timeout. A second connect() does not return
 *            the error either, it starts a new attempt (WSAEWOULDBLOCK). The reason is in SO_ERROR.
 *
 * Left alone, a gs-netcat whose GSRN connection had been reset, and whose next connect() then
 * failed (the GSRN restarting, unreachable or refusing for a while), printed "Connecting to GSRN
 * [...] takes longer than expected. Still trying..." and never tried again, however long it ran.
 * So the shim does the translation: gs_win_select() also watches the sockets of a connect() that
 * is not complete for failure and reports a failed one as writable, and gs_win_connect() then
 * hands the lib the error from SO_ERROR, as a POSIX connect() would.
 */
#ifndef SO_CONNECT_TIME
# define SO_CONNECT_TIME 0x700C /* mswsock.h: seconds the socket has been connected, 0xFFFFFFFF while it is not */
#endif

/* A socket whose connect() is not complete: still pending, or failed. */
static inline int
gs_win_not_connected(SOCKET s)
{
	DWORD secs = 0;
	int len = (int)sizeof secs;

	if (getsockopt(s, SOL_SOCKET, SO_CONNECT_TIME, (char *)&secs, &len) != 0)
		return 0;
	return secs == 0xFFFFFFFF;
}

static inline int
gs_win_connect(int fd, const struct sockaddr *addr, int addrlen)
{
	int soerr = 0;
	int len = (int)sizeof soerr;

	/* An earlier connect() on this socket has failed (see above): report why, as POSIX does. */
	if ((getsockopt((SOCKET)fd, SOL_SOCKET, SO_ERROR, (char *)&soerr, &len) == 0) && (soerr != 0))
	{
		WSASetLastError(soerr);
		gs_win_xlate_errno();
		return -1;
	}
	if (connect((SOCKET)fd, addr, addrlen) == SOCKET_ERROR)
	{
		gs_win_xlate_errno();
		return -1;
	}
	return 0;
}
#define connect(fd, addr, addrlen) gs_win_connect((fd), (addr), (addrlen))

static inline int
gs_win_select(int nfds, fd_set *r, fd_set *w, fd_set *e, struct timeval *tv)
{
	fd_set xs;	/* the sockets of a connect() that is not complete, watched for its failure (see above) */
	fd_set *px = e;
	u_int i;
	int ret;

	(void)nfds; /* Winsock's select() ignores nfds and only looks at the fd_sets */

	if ((e == NULL) && (w != NULL))
	{
		xs.fd_count = 0;
		for (i = 0; i < w->fd_count; i++)
		{
			if (gs_win_not_connected(w->fd_array[i]))
				xs.fd_array[xs.fd_count++] = w->fd_array[i];
		}
		if (xs.fd_count > 0)
			px = &xs;
	}

	/*
	 * No socket in any set: POSIX select() then waits for the timeout, and the lib relies on it. Between two
	 * connect() attempts (GS_RECONNECT_DELAY) it has closed its socket and GS_select() has nothing to watch but
	 * the clock; GS_heartbeat() after it starts the next attempt. Winsock refuses such a call (WSAEINVAL), which
	 * ended gs-netcat with "GS_select() failed: Input/output error" when a reset GSRN connection could not be
	 * re-established at once.
	 */
	if ((tv != NULL) && (tv->tv_sec >= 0) && (tv->tv_usec >= 0)
	    && ((r == NULL) || (r->fd_count == 0)) && ((w == NULL) || (w->fd_count == 0)) && ((px == NULL) || (px->fd_count == 0)))
	{
		ULONGLONG ms = (ULONGLONG)tv->tv_sec * 1000 + ((ULONGLONG)tv->tv_usec + 999) / 1000;	/* never earlier than asked */

		Sleep((DWORD)((ms < 0xFFFFFFFEULL) ? ms : 0xFFFFFFFEULL));
		return 0;
	}

	ret = select(0, r, w, px, tv);
	if (ret == SOCKET_ERROR)
	{
		gs_win_xlate_errno();
		return -1;
	}

	/* A connect() that failed is "writable" to the lib: it completes the connect and finds the error. */
	if (px != e)
	{
		for (i = 0; i < xs.fd_count; i++)
			FD_SET(xs.fd_array[i], w);
	}

	return ret;
}
#define select(nfds, r, w, e, tv) gs_win_select((nfds), (r), (w), (e), (tv))

/*
 * One-time Winsock init/teardown. gs-tunnel.c calls these from main();
 * the ported lib itself has no program-lifecycle hook to do it implicitly.
 */
static inline int
gs_win_wsa_init(void)
{
	WSADATA wsa;
	return WSAStartup(MAKEWORD(2, 2), &wsa);
}
#define gs_win_wsa_cleanup() WSACleanup()

#endif /* !__GS_WIN32_COMPAT_H__ */
