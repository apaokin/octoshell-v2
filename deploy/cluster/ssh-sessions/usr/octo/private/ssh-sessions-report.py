#!/usr/bin/env python3
"""Build SSH session report from sshd/PAM/boot events.

Input lines (from rsyslog) have the form "<ISO time> <program> <pid> <message>".
Sessions are reconstructed by (user, client_ip, client_port) from Accepted /
Starting session / close events; boot markers close remaining open sessions as
reboot.  Output is JSON lines (for Octoshell) or TSV (for manual checks).
Warnings go to stderr and fail the command only with --strict.
Compatible with Python 3.6+ (CentOS 7 access nodes).

Octoshell calls this parser through the restricted wrapper
/usr/octo/ssh-sessions-report, which fixes --log and validates arguments.
"""

import argparse
import gzip
import json
import os
import re
import sys
from datetime import datetime, timedelta, timezone

DEFAULT_LOG = "/var/log/ssh-sessions/events.log"

# Only these programs are allowed to open/close SSH sessions.  su/sudo/cron
# write PAM "session opened/closed" under their own program name; they must
# not be interpreted as SSH logins or used to close the parent SSH session.
SSHD_PROGRAMS = {"sshd", "sshd-session", "sshd-auth"}

# Message patterns emitted by OpenSSH/PAM (program and pid are separate columns).
ACCEPTED_RE = re.compile(r"^Accepted\s+(\S+)\s+for\s+(\S+)\s+from\s+(\S+)\s+port\s+(\d+)")
STARTING_RE = re.compile(r"^Starting session:\s+(.*)\s+for\s+(\S+)\s+from\s+(\S+)\s+port\s+(\d+)")
DISCONNECTED_RE = re.compile(r"^Disconnected from user\s+(\S+)\s+(\S+)\s+port\s+(\d+)")
DISCONNECTED_NOUSER_RE = re.compile(r"^Disconnected from\s+(\S+)\s+port\s+(\d+)")
TIMEOUT_KEY_RE = re.compile(r"^Timeout, client not responding from user\s+(\S+)\s+(\S+)\s+port\s+(\d+)")
TIMEOUT_RE = re.compile(r"^Timeout, client not responding\.?")
ISO_TIME_RE = re.compile(
    r"^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})"
    r"(?:\.(\d{1,6}))?(Z|[+-]\d{2}:?\d{2})?$"
)
# PAM/sshd session lines are searched because of the "pam_unix(...): " prefix.
OPENED_RE = re.compile(r"session opened for user\s+([^\s(]+)")
CLOSED_RE = re.compile(r"session closed for user\s+(\S+)")
CONN_CLOSED_USER_RE = re.compile(r"^Connection closed by authenticating user\s+(\S+)\s+(\S+)\s+port\s+(\d+)")
CONN_CLOSED_RE = re.compile(r"^Connection closed by\s+(\S+)\s+port\s+(\d+)")
CONN_RESET_RE = re.compile(r"^Connection reset by\s+(\S+)\s+port\s+(\d+)")
RECV_DISC_RE = re.compile(r"^Received disconnect from\s+(\S+)\s+port\s+(\d+)")
BOOT_RE = re.compile(r"^boot\s+(\S+)")


class Session:
    """One SSH session; key is (user, ip, port)."""

    def __init__(self, user, ip, port, start, method="", accepted_pid=None, start_seq=0):
        self.user = user
        self.ip = ip
        self.port = port
        self.start = start
        self.method = method
        self.accepted_pid = accepted_pid
        self.session_pid = None
        self.end = None
        self.status = "open"
        self.reason = "none"
        self.ambiguous = False
        self.start_seq = start_seq

    @property
    def key(self):
        return (self.user, self.ip, self.port)


class Report:
    """State machine that turns a chronological event stream into sessions."""

    def __init__(self):
        self.sessions = []
        self.open_by_key = {}
        self.open_by_ip_port = {}
        self.pid_map = {}
        self.timeout_pids = {}
        self.open_sessions = []
        self.recent_closes = []
        self.warnings = []

    def warn(self, text):
        self.warnings.append(text)

    def register(self, session):
        """Add a newly opened session to all lookup indexes."""
        self.sessions.append(session)
        self.open_sessions.append(session)
        self.open_by_key[session.key] = session
        self.open_by_ip_port[(session.ip, session.port)] = session
        if session.accepted_pid:
            self.pid_map[session.accepted_pid] = session

    def create_session(self, when, user, ip, port, method="", accepted_pid=None):
        session = Session(user=user, ip=ip, port=int(port), start=when, method=method,
                          accepted_pid=accepted_pid, start_seq=len(self.sessions))
        self.register(session)
        return session

    def close_by_key(self, when, key, status, reason):
        session = self.open_by_key.get(key)
        if session is None:
            return False
        self.close(session, when, status, reason)
        return True

    def close_by_ip_port(self, when, ip, port, status, reason):
        session = self.open_by_ip_port.get((ip, int(port)))
        if session is None:
            return False
        self.close(session, when, status, reason)
        return True

    def close_key_or_recent(self, when, user, ip, port, status, reason, only_if_closed=False):
        key = (user, ip, int(port))
        if self.close_by_key(when, key, status, reason):
            return True
        recent = self.recent_close(when, key=key)
        if recent is None or (only_if_closed and recent.status != "closed"):
            return False
        recent.status = status
        recent.reason = reason
        if status == "closed":
            recent.end = when
        return True

    def close(self, session, when, status, reason):
        """Close a session once, clean up indexes, and remember it recently."""
        if session.end is not None:
            return
        session.end = when
        session.status = status
        session.reason = reason
        if self.open_by_key.get(session.key) is session:
            del self.open_by_key[session.key]
        if self.open_by_ip_port.get((session.ip, session.port)) is session:
            del self.open_by_ip_port[(session.ip, session.port)]
        for pid in [pid for pid, s in self.pid_map.items() if s is session]:
            del self.pid_map[pid]
        if session in self.open_sessions:
            self.open_sessions.remove(session)
        self.recent_closes.append((when, session))

    def recent_close(self, when, key=None, user=None, ip=None, port=None, pid=None, window=300):
        """Find a recently closed session matching a late/duplicate event."""
        for end_at, session in reversed(self.recent_closes):
            if (when - end_at).total_seconds() > window:
                break
            if key is not None and session.key == key:
                return session
            if user is not None and session.user == user:
                if pid is not None and pid not in (session.accepted_pid, session.session_pid):
                    continue
                return session
            if ip is not None and port is not None and session.ip == ip and session.port == port:
                return session
        return None

    def close_by_pid(self, pid, when, user, status, reason):
        """Close by PAM/sshd pid; fall back to the user's single open session."""
        session = self.pid_map.get(pid)
        if session is not None and session.end is None:
            self.close(session, when, status, reason)
            return session
        # A duplicate close (e.g. timeout followed by PAM close) is not an error.
        if pid is not None and self.recent_close(when, user=user, pid=pid) is not None:
            return None
        candidates = [s for s in self.open_sessions if s.user == user]
        if len(candidates) == 1:
            self.close(candidates[0], when, status, reason)
            return candidates[0]
        if candidates:
            for candidate in candidates:
                candidate.ambiguous = True
            self.warn(f"ambiguous session close for user {user} pid {pid}: {len(candidates)} open sessions")
        elif self.recent_close(when, user=user, pid=pid) is None:
            self.warn(f"session close without start for user {user} pid {pid}")
        return None

    def process(self, when, program, pid, msg):
        """Apply one parsed syslog event to the session state machine."""
        if program == "ssh-sessions-boot":
            if not BOOT_RE.match(msg):
                return
            # Abrupt reboot: close every still-open session and forget recent closes.
            for session in list(self.open_sessions):
                self.close(session, when, "reboot", "reboot")
            self.timeout_pids.clear()
            self.recent_closes.clear()
            return

        # Ignore non-sshd programs (for example su/sudo PAM session events).
        if program not in SSHD_PROGRAMS:
            return

        match = ACCEPTED_RE.match(msg)
        if match:
            method, user, ip, port = match.groups()
            key = (user, ip, int(port))
            if key in self.open_by_key:
                self.warn(f"duplicate open key {key} at {when.isoformat()}")
            self.create_session(when, user, ip, port, method=method, accepted_pid=pid)
            return

        match = STARTING_RE.match(msg)
        if match:
            _command, user, ip, port = match.groups()
            key = (user, ip, int(port))
            session = self.open_by_key.get(key) or self.create_session(when, user, ip, port)
            session.session_pid = pid
            if pid:
                self.pid_map[pid] = session
            return

        match = DISCONNECTED_RE.match(msg)
        if match:
            user, ip, port = match.groups()
            if not self.close_key_or_recent(when, user, ip, port, "closed", "disconnect",
                                            only_if_closed=True):
                self.warn(f"disconnect without open session for {user} {ip} port {port} at {when.isoformat()}")
            return

        match = DISCONNECTED_NOUSER_RE.match(msg)
        if match:
            ip, port = match.groups()
            if not self.close_by_ip_port(when, ip, port, "closed", "disconnect"):
                recent = self.recent_close(when, ip=ip, port=int(port))
                if recent is not None and recent.status == "closed":
                    recent.reason = "disconnect"
                    recent.end = when
                else:
                    self.warn(f"disconnect without open session for {ip} port {port} at {when.isoformat()}")
            return

        match = TIMEOUT_KEY_RE.match(msg)
        if match:
            user, ip, port = match.groups()
            if not self.close_key_or_recent(when, user, ip, port, "timeout", "timeout"):
                self.warn(f"timeout without open session for {user} {ip} port {port} at {when.isoformat()}")
            return

        if TIMEOUT_RE.match(msg):
            if pid:
                self.timeout_pids[pid] = when
                session = self.pid_map.get(pid)
                if session is not None and session.end is None:
                    self.close(session, when, "timeout", "timeout")
            return

        match = OPENED_RE.search(msg)
        if match:
            user = match.group(1)
            candidates = [s for s in self.open_sessions if s.user == user]
            if len(candidates) == 1 and pid:
                self.pid_map[pid] = candidates[0]
            return

        match = CLOSED_RE.search(msg)
        if match:
            user = match.group(1)
            if pid and pid in self.timeout_pids:
                self.close_by_pid(pid, when, user, "timeout", "timeout")
            else:
                self.close_by_pid(pid, when, user, "closed", "session-close")
            return

        # Connection-level events: some include a username, others only ip/port.
        for regex, reason, has_user in (
            (CONN_CLOSED_USER_RE, "connection-closed", True),
            (CONN_CLOSED_RE, "connection-closed", False),
            (CONN_RESET_RE, "connection-reset", False),
            (RECV_DISC_RE, "received-disconnect", False),
        ):
            match = regex.match(msg)
            if not match:
                continue
            if has_user:
                user, ip, port = match.groups()
                if not self.close_by_key(when, (user, ip, int(port)), "closed", reason):
                    self.warn(f"connection closed without open session for {user} {ip} port {port} at {when.isoformat()}")
            else:
                ip, port = match.groups()
                self.close_by_ip_port(when, ip, port, "closed", reason)
            return

    def finish(self):
        """Classify sessions that were never closed by any event."""
        for session in self.open_sessions:
            session.status = "ambiguous" if session.ambiguous else "open"
            session.reason = "ambiguous" if session.ambiguous else "none"


def parse_time(value):
    """Parse an ISO-8601 timestamp; naive values are treated as local time.

    Manual parsing keeps the script compatible with Python 3.6
    (datetime.fromisoformat was added in Python 3.7).
    """
    match = ISO_TIME_RE.match(value.strip())
    if not match:
        raise ValueError(f"invalid timestamp: {value!r}")
    year, month, day, hour, minute, second, fraction, offset = match.groups()
    micro = int((fraction or "").ljust(6, "0")) if fraction else 0
    tz = None
    if offset == "Z":
        tz = timezone.utc
    elif offset:
        sign = 1 if offset[0] == "+" else -1
        digits = offset[1:].replace(":", "")
        tz = timezone(sign * timedelta(hours=int(digits[:2]), minutes=int(digits[2:4])))
    dt = datetime(int(year), int(month), int(day), int(hour), int(minute),
                  int(second), micro, tzinfo=tz)
    if tz is None:
        dt = dt.replace(tzinfo=datetime.now().astimezone().tzinfo)
    return dt


def event_files(path):
    """Return current and rotated log files, oldest first."""
    directory = os.path.dirname(path) or "."
    base = os.path.basename(path)
    names = os.listdir(directory) if os.path.isdir(directory) else []
    result = []
    for name in names:
        full = os.path.join(directory, name)
        if name == base:
            result.append(full)
            continue
        if re.fullmatch(re.escape(base) + r"\.\d+(\.gz)?", name) or name == base + ".gz":
            result.append(full)

    def order(full):
        name = os.path.basename(full)
        if name == base:
            return -1
        match = re.search(r"\.(\d+)(?:\.gz)?$", name)
        return int(match.group(1)) if match else 0

    result.sort(key=order, reverse=True)
    return result


def read_events(path, scan_since=None):
    """Read, deduplicate, time-bound and parse log lines into event tuples."""
    events = []
    seen = set()
    seq = 0
    bad = 0
    for full in event_files(path):
        opener = gzip.open if full.endswith(".gz") else open
        try:
            with opener(full, "rt", errors="replace") as handle:
                for raw in handle:
                    # NUL-separated fragments come from an unclean shutdown.
                    for chunk in raw.rstrip("\n").split("\x00"):
                        if not chunk or chunk in seen:
                            continue
                        seen.add(chunk)
                        # Expected input: "<ISO time> <program> <pid> <message...>".
                        parts = chunk.split(None, 3)
                        if len(parts) < 4:
                            bad += 1
                            continue
                        try:
                            when = parse_time(parts[0])
                        except ValueError:
                            bad += 1
                            continue
                        if scan_since and when < scan_since:
                            continue
                        pid = int(parts[2]) if parts[2].isdigit() else None
                        events.append((when, seq, parts[1], pid, parts[3].strip()))
                        seq += 1
        except OSError as exc:
            print(f"warning: cannot read {full}: {exc}", file=sys.stderr)
    return events, bad


def build_report(path, scan_since=None):
    """Parse all selected log lines, sort them and replay them into a Report."""
    report = Report()
    events, bad = read_events(path, scan_since=scan_since)
    if bad:
        report.warn(f"skipped {bad} malformed event lines")
    # Rotations and duplicate events are merged by timestamp; seq breaks ties.
    for when, _seq, program, pid, msg in sorted(events):
        report.process(when, program, pid, msg)
    report.finish()
    return report


def format_ts(value):
    """Format an optional datetime as ISO-8601 (empty string for open end)."""
    return value.isoformat() if value is not None else ""


def duration(session):
    """Session duration in seconds, or empty for open/reboot sessions."""
    if session.end is None or session.status == "reboot":
        return ""
    return str(int((session.end - session.start).total_seconds()))


def session_row(session):
    """Convert a Session to the JSON-compatible dict used by Octoshell."""
    return {
        "start": format_ts(session.start),
        "end": format_ts(session.end),
        "duration_s": int(duration(session)) if duration(session) else None,
        "user": session.user,
        "ip": session.ip,
        "port": session.port,
        "status": session.status,
        "reason": session.reason,
        "accepted_pid": session.accepted_pid,
        "session_pid": session.session_pid,
        "method": session.method,
    }


def rows(report, only_open=False):
    """Return sessions in chronological order, optionally only open ones."""
    return [
        session
        for session in sorted(report.sessions, key=lambda s: (s.start, s.start_seq))
        if not only_open or session.status in ("open", "ambiguous")
    ]


def main():
    """CLI entry point: build report, filter rows, print JSON/TSV + warnings."""
    parser = argparse.ArgumentParser(description="Build SSH session report from sshd event log")
    parser.add_argument("--log", default=DEFAULT_LOG, help="path to events.log")
    parser.add_argument("--open", action="store_true", help="show only open/ambiguous sessions")
    parser.add_argument("--json", action="store_true", help="output JSON lines")
    parser.add_argument("--since", help="only sessions started at or after this ISO time")
    parser.add_argument("--changed-since",
                        help="only sessions started, still open, or ended at/after this ISO time")
    parser.add_argument("--scan-since",
                        help="skip event lines older than this ISO time (bounded incremental scan)")
    parser.add_argument("--strict", action="store_true", help="exit 2 if warnings were produced")
    args = parser.parse_args()

    since = parse_time(args.since) if args.since else None
    changed_since = parse_time(args.changed_since) if args.changed_since else None
    scan_since = parse_time(args.scan_since) if args.scan_since else None
    try:
        report = build_report(args.log, scan_since=scan_since)
    except FileNotFoundError:
        print(f"error: event log not found: {args.log}", file=sys.stderr)
        return 1
    except PermissionError:
        print(f"error: permission denied reading {args.log} (run as root or a user with access)", file=sys.stderr)
        return 1

    selected = rows(report, only_open=args.open)
    # --since: legacy filter on session start only.
    if since:
        selected = [s for s in selected if s.start >= since]
    # --changed-since: sessions relevant to an incremental Octoshell import:
    # newly started, still open (end is None), or closed within the window.
    if changed_since:
        selected = [
            s for s in selected
            if s.start >= changed_since
            or s.end is None
            or s.end >= changed_since
        ]

    if args.json:
        # JSON keys are mapped by Core::SshSessionsImporter.
        for session in selected:
            print(json.dumps(session_row(session), ensure_ascii=False))
    else:
        # Human-readable TSV for manual checks on the access node.
        print("start\tend\tduration_s\tuser\tip\tport\tstatus\treason\taccepted_pid\tsession_pid")
        for session in selected:
            print("\t".join([
                format_ts(session.start),
                format_ts(session.end),
                duration(session),
                session.user,
                session.ip,
                str(session.port),
                session.status,
                session.reason,
                "" if session.accepted_pid is None else str(session.accepted_pid),
                "" if session.session_pid is None else str(session.session_pid),
            ]))

    # Warnings are diagnostics; the importer logs them but treats only
    # non-"warning:" stderr lines as fatal.  --strict turns warnings into exit 2.
    for warning in report.warnings:
        print(f"warning: {warning}", file=sys.stderr)
    if args.strict and report.warnings:
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
