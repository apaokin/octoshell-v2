#!/usr/bin/env python3
"""Initial SSH session import built on top of ssh-sessions-report.py.

The new full log (events.log) is parsed by ssh-sessions-report.py.  The old
reduced log (sessions.log) is streamed with a small adapter because it only has
accepted / starting / close lines.  Sessions without a close event are checked
against currently running sshd processes.

Output is JSON lines compatible with Core::SshSessionsImporter.
Compatible with Python 3.6+.
"""

import argparse
import copy
import importlib.util
import json
import os
import re
import subprocess
import sys
import time
from datetime import timedelta

OLD_DEFAULT = "/var/log/ssh-sessions/sessions.log"
NEW_DEFAULT = "/var/log/ssh-sessions/events.log"
REPORT_DEFAULT = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                              "ssh-sessions-report.py")
PROCESS_START_TOLERANCE = 3600
CLOSE_TIME_TOLERANCE = timedelta(seconds=5)
CLOSE_LOOKBACK = timedelta(hours=1)
SSHD_PROCESS_RE = re.compile(r"^(?:sshd|sshd-session):\s+([^\s@\[]+)")


def load_report_module(path):
    spec = importlib.util.spec_from_file_location("ssh_sessions_report", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def emit_session(session, report_module, filter_keys=None):
    if filter_keys is not None and session_key(session) not in filter_keys:
        return False
    row = report_module.session_row(session)
    sys.stdout.write(json.dumps(row, ensure_ascii=False) + "\n")
    return True


def session_key(session):
    return (session.user, session.ip, int(session.port),
            round(session.start.timestamp(), 6))


def load_filter_keys(path):
    keys = set()
    with open(path, "r", errors="replace") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) != 4:
                continue
            try:
                keys.add((parts[0], parts[1], int(parts[2]),
                          round(float(parts[3]), 6)))
            except ValueError:
                continue
    return keys


def load_processes(processes_file):
    processes = {}
    if processes_file:
        with open(processes_file, "r", errors="replace") as handle:
            for line in handle:
                parts = line.strip().split(None, 3)
                if len(parts) < 3:
                    continue
                try:
                    pid = int(parts[0])
                    start = float(parts[2])
                except ValueError:
                    continue
                args = parts[3] if len(parts) > 3 else ""
                processes[pid] = (parts[1], start, args)
        return processes

    proc = subprocess.run(
        ["ps", "-e", "-o", "pid=", "-o", "user=", "-o", "etimes=", "-o", "args="],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        universal_newlines=True,
        env=dict(os.environ, LC_ALL="C"),
    )
    if proc.returncode != 0:
        raise RuntimeError("ps failed: %s" % proc.stderr.strip())
    now = time.time()
    for line in proc.stdout.splitlines():
        if "sshd" not in line:
            continue
        parts = line.strip().split(None, 3)
        if len(parts) < 3:
            continue
        try:
            pid = int(parts[0])
            etimes = int(parts[2])
        except ValueError:
            continue
        args = parts[3] if len(parts) > 3 else ""
        processes[pid] = (parts[1], now - etimes, args)
    return processes


def process_username(args):
    match = SSHD_PROCESS_RE.match(args)
    return match.group(1) if match else None


def session_active(session, processes):
    start_ts = session.start.timestamp()
    for pid in (session.accepted_pid, session.session_pid):
        if not pid:
            continue
        proc = processes.get(int(pid))
        if proc is None:
            continue
        _user, proc_start, args = proc
        if process_username(args) != session.user:
            continue
        if abs(proc_start - start_ts) <= PROCESS_START_TOLERANCE:
            return True
    return False


def parse_old_log(old_log, cutoff, stats, report_module, filter_keys=None):
    if not os.path.exists(old_log):
        return [], {}

    Session = report_module.Session
    parse_time = report_module.parse_time
    open_old = {}
    open_by_tuple = {}
    skipped_pids = set()
    boundary = []
    old_closes = {}
    seen_ts = None
    seen_lines = set()

    def remove_open(session, pid):
        open_old.pop(pid, None)
        key = (session.user, session.ip, session.port)
        if open_by_tuple.get(key) == pid:
            open_by_tuple.pop(key, None)

    def should_keep(when):
        return cutoff is None or when < cutoff

    with open(old_log, "r", errors="replace") as handle:
        for line in handle:
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) < 4:
                stats["old_malformed"] += 1
                continue
            if parts[0] != seen_ts:
                seen_ts = parts[0]
                seen_lines = set()
            if line in seen_lines:
                stats["old_duplicates"] += 1
                continue
            seen_lines.add(line)
            try:
                when = parse_time(parts[0])
            except ValueError:
                stats["old_malformed"] += 1
                continue
            kind = parts[1]

            if kind == "accepted" and len(parts) == 6:
                user, pid_str, ip, port = parts[2:]
                if not pid_str.isdigit():
                    stats["old_malformed"] += 1
                    continue
                pid = int(pid_str)
                if not should_keep(when):
                    skipped_pids.add(pid)
                    stats["old_skipped_after_cutoff"] += 1
                    continue
                if pid in open_old:
                    previous = open_old[pid]
                    remove_open(previous, pid)
                    boundary.append(previous)
                session = Session(user, ip, int(port), when, accepted_pid=pid)
                open_old[pid] = session
                open_by_tuple[(user, ip, int(port))] = pid
                stats["old_accepted"] += 1
                continue

            if kind == "starting" and len(parts) == 6:
                user, pid_str, ip, port = parts[2:]
                accepted_pid = open_by_tuple.get((user, ip, int(port)))
                if accepted_pid is not None and accepted_pid in open_old:
                    if pid_str.isdigit():
                        open_old[accepted_pid].session_pid = int(pid_str)
                stats["old_starting"] += 1
                continue

            if kind == "close" and len(parts) == 4:
                user, pid_str = parts[2], parts[3]
                if not pid_str.isdigit():
                    stats["old_malformed"] += 1
                    continue
                pid = int(pid_str)
                if cutoff is not None and when >= cutoff - CLOSE_LOOKBACK:
                    old_closes.setdefault(pid, []).append((when, user))
                session = open_old.get(pid)
                if session is None:
                    if pid not in skipped_pids:
                        stats["old_orphan_close"] += 1
                    skipped_pids.discard(pid)
                    continue
                remove_open(session, pid)
                session.end = when
                session.status = "closed"
                session.reason = "session-close"
                stats["old_closed"] += 1
                if cutoff is None or when < cutoff:
                    if emit_session(session, report_module, filter_keys):
                        stats["emitted"] += 1
                else:
                    boundary.append(session)
                continue

            stats["old_malformed"] += 1

    for session in open_old.values():
        boundary.append(session)
        stats["old_open_at_end"] += 1
    return boundary, old_closes


def merge_new_sessions(new_sessions, boundary, old_closes, stats):
    used_boundary = set()
    boundary_index = {}
    for index, session in enumerate(boundary):
        key = (session.user, session.ip, session.port)
        boundary_index.setdefault(key, []).append(index)
    result = []

    for session in new_sessions:
        if session.end is None and session.accepted_pid is not None:
            for when, user in old_closes.get(int(session.accepted_pid), []):
                if user != session.user:
                    continue
                if when < session.start - CLOSE_TIME_TOLERANCE:
                    continue
                session.end = max(when, session.start)
                session.status = "closed"
                session.reason = "session-close"
                stats["new_closed_by_old_log"] += 1
                break

        key = (session.user, session.ip, session.port)
        match_index = None
        for index in boundary_index.get(key, []):
            if index in used_boundary:
                continue
            old = boundary[index]
            if old.end is not None:
                overlap = old.start <= session.start <= old.end + CLOSE_TIME_TOLERANCE
            else:
                same_pid = (
                    (old.session_pid is not None and old.session_pid == session.session_pid)
                    or (old.accepted_pid is not None and old.accepted_pid == session.accepted_pid)
                )
                overlap = same_pid or abs((session.start - old.start).total_seconds()) <= PROCESS_START_TOLERANCE
            if overlap:
                match_index = index
                break

        if match_index is None:
            result.append(session)
            stats["new_sessions"] += 1
            continue

        used_boundary.add(match_index)
        old = boundary[match_index]
        merged = copy.copy(session)
        if old.end is None:
            same_pid = (
                (old.session_pid is not None and old.session_pid == merged.session_pid)
                or (old.accepted_pid is not None and old.accepted_pid == merged.accepted_pid)
            )
            if same_pid:
                merged.start = old.start
        if merged.end is None and old.end is not None:
            merged.end = old.end
            merged.status = old.status
            merged.reason = old.reason
        merged.accepted_pid = old.accepted_pid or merged.accepted_pid
        merged.session_pid = merged.session_pid or old.session_pid
        result.append(merged)
        stats["new_merged_with_old"] += 1

    for index, session in enumerate(boundary):
        if index not in used_boundary:
            result.append(session)
    return result


def main():
    parser = argparse.ArgumentParser(
        description="Initial SSH session import from old and new logs")
    parser.add_argument("--old-log", default=OLD_DEFAULT)
    parser.add_argument("--new-log", default=NEW_DEFAULT)
    parser.add_argument("--report", default=REPORT_DEFAULT)
    parser.add_argument("--processes-file",
                        help="test process snapshot: 'pid user start_epoch args'")
    parser.add_argument("--only-keys",
                        help="TSV file: user, ip, port, start_epoch to emit only matching sessions")
    parser.add_argument("--stats", action="store_true")
    args = parser.parse_args()
    filter_keys = load_filter_keys(args.only_keys) if args.only_keys else None

    stats = {
        "old_accepted": 0, "old_starting": 0, "old_closed": 0,
        "old_open_at_end": 0, "old_orphan_close": 0, "old_malformed": 0,
        "old_duplicates": 0, "old_skipped_after_cutoff": 0, "new_sessions": 0,
        "new_merged_with_old": 0, "new_closed_by_old_log": 0,
        "active_by_process": 0, "closed_by_process": 0, "emitted": 0,
    }

    report_module = load_report_module(args.report)
    # First pass only to know where the new log starts (cutoff old/new).
    initial_report = report_module.build_report(args.new_log)
    cutoff = min((s.start for s in initial_report.sessions), default=None)

    boundary, old_closes = parse_old_log(args.old_log, cutoff, stats, report_module,
                                         filter_keys=filter_keys)

    # Re-read the new log after the potentially long old-log pass: sessions
    # that started and closed during that pass are now closed in the new log.
    new_report = report_module.build_report(args.new_log)
    for warning in new_report.warnings:
        sys.stderr.write("warning: %s\n" % warning)
    new_sessions = new_report.sessions
    sessions = merge_new_sessions(new_sessions, boundary, old_closes, stats)
    if filter_keys is not None:
        sessions = [s for s in sessions if session_key(s) in filter_keys]

    processes = load_processes(args.processes_file)
    for session in sorted(sessions, key=lambda s: s.start):
        if session.end is None:
            if session_active(session, processes):
                stats["active_by_process"] += 1
            else:
                session.status = "closed"
                session.reason = "session-close"
                stats["closed_by_process"] += 1
        emit_session(session, report_module)
        stats["emitted"] += 1

    if args.stats:
        sys.stderr.write("stats: %s\n" % json.dumps(stats, sort_keys=True))


if __name__ == "__main__":
    main()
