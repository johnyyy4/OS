#!/usr/bin/env python3
"""The part of felineos-update that decides and does the update. (/usr/bin/felineos-update starts it.)

One function without side effects, decide(), says from facts alone what state this system is in; every
text, the bar button and the exit code come from its answer. What facts can't show is in a small note.
So: facts() collects, decide() decides, tell() puts it into words, and run() updates.

FACTS (plain data. None = can't be read, which never means "nothing's there")
  log        text of pacman's log
  packages   {name: {"version", "date" (install date), "cut" (its entry was completed by
             update_root.py), "needs": [names it depends on], "provides": [names], "against": [packages that can't be
             there next to it, whatever their version]}}
  damaged    {name: time}: entries pacman was writing when it was stopped
  why        {"log", "packages" or "note": why it can't be read}
  lock       time of pacman's lock file, None = there is none
  busy       programs that may be installing something now
  running    "running": another felineos-update is at work (it holds our lock. Who isn't an administrator can't see
             that: then as long as the note says so). "looking": it only looks, but takes very long. Else ""
  temporary  "", "undo" (an Undo waits for the restart) or "snapshot" (started from GRUB's menu)
  root       the id of the subvolume that's running (an Undo makes a new one)
  waiting    names with a newer version waiting (without ignored ones)
  ignored    names with a newer version that the user doesn't want (IgnorePkg)
  sources    {name: version} in the package sources, without those that are older than the installed one or ignored
  instead    {name: [packages in the sources that pacman installs in its place]}
  hooks      {file name: does it work on the whole system?}
  boot       {"bad": {package: [what's wrong]}, "unknown": [what can't be checked], "kernels": [packages],
             "unmounted": [partitions that belong to /boot], "hidden": [files that only root may look at],
             "remarks": [harmless]}
  snapshots  the numbers of those that are there
  note       the note below

NOTE: only what the facts can't show. It's kept in the root subvolume, next to pacman's own database, so
an Undo takes it back together with the system it's about.
  system     {"root", "after": the last run in the log when everything was in order here, or when this subvolume
             was first seen (None: unknown)}: what the log tells after it was done in this system
  running    {"when", "after": the last run in the log before it (None: unknown), "had": [the packages that were
             installed]}: an update by this script that nobody saw the end of
  cut        {start of a transaction whose last steps were cut off: is this system still half updated by it?}
             (once it's not, it never is again)
  failed     {step: {"name", "text", "hook": is it one?, "packages": {name: install date}, "repeated"}}
             step: the hook's file name, or SCRIPT and the package
  lost       {name: {"when", "version", "date", "sure"}}: it was removed to make room for another package, but then
             pacman was stopped. when: that was. version: "" = the log doesn't say anything about it. date: its install
             date, if its entry is still there (then it's only half removed), else 0. sure: it wasn't the user who
             removed it
  forgotten  {name: install date}: the user gave up on this installation. (Or the time a lost one was removed: then
             that's settled)
  tried      {name: install date (or that time)}: an update installed it again (or pacman refused to), and that didn't
             help
  refused    the same, for those that pacman refused to install: they don't hold up other updates anymore
  unsnapped  the last update was refused because snap-pac doesn't work
  anew       the note before this one is gone
  programs   {"text", "dates": sum of all install dates}: these can't start, as long as the packages stay the same
  unread     [lines]: how an update went whose window was closed
  told       start of the last update, if the user knows that there's no snapshot from before it
  log        the time of the log's first line. Another one: the log was replaced since the last update
  undo       number of the snapshot from before the first thing that's still open, 0 = nobody knows which one that is
  danger     something's open that can keep this PC from starting
"""
import array, collections, configparser, errno, fcntl, fnmatch, functools, glob, html, json, os, re, select, shlex
import shutil, signal, stat, subprocess, sys, tempfile, termios, textwrap, time, tty, unicodedata
import encodings.ascii, encodings.latin_1, encodings.utf_8   # (Python itself wants these now and then)
from datetime import datetime

# Everything is imported here and nothing later on: the update may replace Python itself while this runs.
sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # (`python3 -I` leaves it out)
from update_root import BUSY, MARK, NAME, NO_LIST, NOT_NOW, entries, load, package_tools, read_entry, write

# ---- What pacman's log says. No side effects from here to "The facts": no files, programs, settings or clock.

OURS = re.compile(r"pacman -Syu --(?=[ '])")   # how this script always starts pacman, also without names after it
# (A command or hook without its last "'" was cut off by a power cut: that line counts as lost, like those after it.)
LINE = re.compile(r"^\0*\[([^]\n]+)\] \[(PACMAN\] (?:Running '(?=.*'$)|starting full system upgrade$)"
                  r"|ALPM\] (?:transaction (?=\w+$)|running '(?=.*'\.\.\.$)|"
                  rf"(?:installed|upgraded|downgraded|reinstalled|removed) (?={NAME.pattern} \())"
                  r"|ALPM-SCRIPTLET\] (?:==> root:|snapper snapshots skipped$)"
                  r"|(?!(?:PACMAN|ALPM|ALPM-SCRIPTLET)\])[^]\n]+\] )(.*)", re.M)
# What hooks and scripts wrote, and between which of pacman's own steps.
SAID = re.compile(r"^\0*\[[^]\n]+\] \[ALPM(?:-SCRIPTLET\] (.*)|\] (running '|transaction (?=started|completed)|"
                  r"(?:installed|upgraded|downgraded|reinstalled|removed) ))", re.M)
STEP = re.compile(r"^\0*\[[^]\n]+\] \[(?:PACMAN\] Running '|ALPM\] transaction (\w+)$)", re.M)
UPGRADE = re.compile(r" -(?:[Sydqvwu]*u|-sysupgrade)")   # in the command of a full one
REMOVAL = re.compile(r" -(?:[a-zA-Z]*R|-remove\b)")   # in the command of one that only removes packages
EVER = 1 << 62

def stamp(text):
    try:
        return max(int(datetime.fromisoformat(text).timestamp()), 0)
    except (ValueError, OverflowError, OSError):
        return 0

def beginning(log):
    """The time in its first line, "" = it has none."""
    first = re.search(r"^\0*\[([0-9T:+ -]{1,40})\] \[", log or "", re.M)
    return first[1] if first else ""

def apart(log):
    """The log with the first line of every pacman in a line of its own: a line that a power cut has cut off gets the
    next one glued to it. (A script may also have printed such a line. But that's an old one, and nothing starts
    then.)"""
    lines, cut = log.split("\n"), {}
    glued = [(i, m) for i, line in enumerate(lines) if "] [PACMAN] Running '" in line
             and (m := re.search(r"(?<=.)\[([^][]{1,40})\] \[PACMAN\] Running '", line))]
    then, end = None, len(lines)   # pacman's next step after this line (from the last one on: a script can print a lot)
    for i, m in reversed(glued):
        then, end = next(filter(None, map(STEP.match, lines[i + 1:end])), then), i + 1
        begin = re.match(r"\0*\[([^][]{1,40})\] \[", lines[i])
        if not begin or stamp(m[1]) > stamp(begin[1]) or then and then[1] == "started":
            cut[i] = lines[i][:m.start()] + "\n" + lines[i][m.start():]
    return "\n".join(cut.get(i, line) for i, line in enumerate(lines)) if cut else log

def runs(log, over=None, mine=False):
    """What was done with the packages, in the log's order. For each program:
      own         was it this script? None = can't tell: the log begins in the middle of it, or see below
      at, last    where it begins in the log, and where its last line is
      since       when it began, 0 = it didn't log that
      start       when it began to change packages, None = it never did. (Both are a second later if another one has
                  that time already, after the clock was set back: see name().)
      end         "completed", "interrupted", "failed", "refused" (surely: another one went on), None: it was killed,
                  given up, or that's all the log tells. (decide() adds "elsewhere": it was done in another system, or
                  an Undo has taken it back)
      upgrade     a full one? None = can't tell
      removal     does it only remove what the user wants to get rid of? None = can't tell
      snapshot    number of the one from right before it, 0 = it couldn't be made, None = they're turned off
      before, done, after   the hooks before it, what it did [(installed..., package, when)], the hooks after it
      gone        {package it removed: its version}
    Every pacman logs its command, but while another one is at work it's refused: all other lines are from the one that
    has pacman's lock. So what goes on after such a command is still the same one. Only one that was still at its
    question doesn't log whether it went on or was given up: then it may be either, and counts as the later one.
    over: the name of the last one at a time when none was at work, 0 = before all of them. mine: then this script
    started an update that nobody saw the end of. (Maybe a power cut has taken all of its lines.)"""
    found, names = [], {0: 1}   # {each name: the next one that may be free}
    run, called = None, []   # the one at work, and those called since: [(it, own, upgrade, removal)]
    lost = None              # ours, as long as the log has nothing from it
    same = lambda some: some[0] if len(set(some)) == 1 else None
    def unique(t):
        wanted = t
        while t in names:
            t = names[t]
        names[wanted] = names[t] = t + 1
        return t
    def new(at, own, upgrade=None, removal=None, since=0):
        found.append({"own": own, "at": at, "last": at, "since": since, "start": None, "end": None, "upgrade": upgrade,
                      "removal": removal, "snapshot": None, "before": [], "done": [], "after": [], "gone": {}})
        return found[-1], own, upgrade, removal
    for m in LINE.finditer(log):
        when, what, rest = m.groups()
        t = stamp(when)
        if not t:
            continue
        who, what = what.split("] ")
        begun = run and (run["before"] or run["start"])
        if not what and begun and run["start"] and not run["end"]:
            continue   # (a program based on pacman's library writes its own name, also about what it does)
        if what in ("Running '", ""):   # one is called. (Not all of the other programs log that.)
            if over in names:
                run, called, over = run if begun else None, [], None
                lost = {"own": True, "upgrade": True, "removal": False, "end": None} if mine else None
            own = bool(what and OURS.match(rest))
            lost = None if own else lost
            last = called[-1][0] if called else run
            removal = bool(REMOVAL.search(rest)) if what else None
            called.append(new(m.start(), own, bool(UPGRADE.search(rest)) and not removal if what else None, removal,
                              unique(t)))
            if other := last if last and not last["end"] else lost:
                it = called[-1][0]   # (if the next lines are lost, they may have been from the other one)
                it.update({k: same([it[k], other[k]]) for k in ("own", "upgrade", "removal")})
            continue
        full, first, hook = what == "starting full system upgrade", rest == "started", rest.removesuffix("'...")
        if full or what == "running '" or what == "transaction " and first:
            # Is it the next step of the one at work? (Hooks run in the order of their names. And another one's first
            # hooks are followed by its start.)
            goes_on = run and not run["start"] and not full
            if what == "running '" and run:
                then = STEP.search(log, m.end()) if called else None
                goes_on = (goes_on or run["end"] == "completed" and not (then and then[1] == "started")) and all(
                    h.removesuffix(".hook") < hook.removesuffix(".hook")
                    for h in run["after" if run["end"] else "before"][-1:])
            if not (goes_on and begun):   # else those called since have been refused
                able = [(run, run["own"], run["upgrade"], run["removal"])] if goes_on else []
                able += [c for c in called if bool(c[2]) == full]   # (a full upgrade says so first)
                some, *each = zip(*(able or called[-1:] or [new(m.start(), False if found else None)]))
                run = some[-1]
                run["own"], run["upgrade"], run["removal"] = map(same, each)
        if not run:   # (the log begins in the middle of something)
            continue
        run["last"] = m.start()
        if run["start"] and not run["end"]:   # (here it's sure. A hook could be a later one's, if lines are lost.)
            for it, *_ in called:
                it["end"] = "refused"
        called = []
        if full:
            run["upgrade"] = True
        elif what == "running '":
            run["after" if run["end"] else "before"].append(hook)
        elif what == "transaction ":
            if first:
                run["start"] = unique(t)
            elif run["start"]:
                run["end"] = run["end"] or rest
        elif who == "ALPM-SCRIPTLET":
            if not run["start"] and "snap-pac-pre" in "".join(run["before"][-1:]):
                # (Skipped by this script: that's only done after it turned out that none can be made.)
                number = rest.strip()
                run["snapshot"] = (int(number) if re.fullmatch("[0-9]{1,9}", number)
                                   else 0 if what[0] == "=" or run["own"] is not False else None)
        elif run["start"] and not run["end"]:
            package, _, version = rest.partition(" ")
            run["done"].append((what[:-1], package, t))
            if what == "removed ":
                run["gone"][package] = version[1:-1]
            else:   # (one that only removes packages doesn't install any)
                run["removal"] = False
    return found

# ---- What state is this system in?

SCRIPT, FILES = "the install script of ", "the files of "
EMPTY = {"cut": {}, "failed": {}, "forgotten": {}}
SNAPSHOT_HOOK, DKMS, MKINITCPIO = "05-snap-pac-pre.hook", "70-dkms-install.hook", "90-mkinitcpio-install.hook"
# Hooks that can keep this PC from starting. (Install scripts: when their package can, see needed().)
BOOT_STEP = re.compile(r"initcpio|initramfs|dracut|grub|boot|depmod|module dependencies|dkms|sysusers|kernel|linux|"
                       r"filesystem|mkinit|nvidia|sbctl|\buki\b", re.I)
ROOTS = {"base", "mkinitcpio", "grub", "btrfs-progs", "greetd", "greetd-tuigreet", "hyprland"}
OPEN = ("boot", "open", "step")

# A time in here tells what happened at the same moment, not what came first: the clock may have been wrong, or was
# corrected in the middle of an update. What came first is told by the order of the log, and by the note. (Only where a
# power cut has taken the lines themselves, the nearest time has to do.)

def name(t):
    """What the note calls it. The same at every look, also if the line with its start is lost."""
    return t["start"] or t["since"]

def newest(history):
    """The name of the last one, 0 = there's none."""
    return next(filter(None, map(name, reversed(history))), 0)

def place(history, after):
    """Where the one with this name is in the log (-1: before all of them), None = can't tell: it isn't there."""
    return -1 if after == 0 else next((t["at"] for t in reversed(history) if after and name(t) == after), None)

def ours(run, history):
    """The transaction of the update in the note, None = the log has none (it never began, or the log was replaced).
    It's the first after `after` that this script started: a terminal's isn't."""
    at = place(history, run["after"])
    return next((t for t in history if t["start"] and t["own"] is not False
                 and (t["start"] >= run["when"] if at is None else t["at"] > at)), None)

def add_cut(trans, cut, seen):
    """With those that were cut off but aren't in the log. They came after `seen` (a place in the log)."""
    found, lost = [], sorted(cut - {t["start"] for t in trans}, reverse=True)
    for t in (*trans, None):
        while lost and (not t or t["at"] > seen and t["start"] > lost[-1]):
            found.append({"start": lost.pop(), "at": EVER, "end": None, "upgrade": True, "snapshot": None, "done": [],
                          "own": True, "lost": True})
        found.append(t)
    return found[:-1]

def owners(dates, trans, seen):
    """{package: the transaction that installed it}. dates: {package: its install date}. pacman writes that date and the
    package's line in its log at the same moment. Where that line is missing, a power cut has taken the last lines of a
    transaction (maybe even the one with its start), and what's left of them is from shortly before. Up to `seen` (a
    place in the log) everything was in order: so it's rather a later one."""
    found, late = {}, {}
    for t in trans:
        for _, n, when in t["done"]:
            if 0 <= when - dates.get(n, EVER) <= late.get(n, 60):   # (nearly always 0, but a disk can be slow)
                found[n], late[n] = t, when - dates[n]
    cut = [(i, t["done"][-1][2] if t["done"] else name(t)) for i, t in enumerate(trans) if not t["end"]]
    for n in dates.keys() - found.keys():
        near = [(trans[i]["at"] <= seen, dates[n] - when, -i) for i, when in cut
                if when and 0 <= dates[n] - when < 86400]   # (none of them lasts a day)
        if near:
            found[n] = trans[-min(near)[2]]
    return found

def unseen(note, history, lock, same, here, seen):
    """The starts of the transactions whose last steps nobody saw. same: is this the system that the note is about?
    seen: up to this place in the log, the note has all that was open in it."""
    cut, run = {int(t) for t in note["cut"]}, note.get("running")
    names = {x for t in history for x in (t["start"], t["since"])}
    def unnamed(when):   # (what's in the log from the same second is another one: see runs())
        while when in names:
            when += 1
        return when
    t = run and ours(run, history)
    if t and (same or t["start"] in here):   # (else this is the snapshot from before it)
        cut.add(t["start"])
    if lock is not None:
        # pacman makes it before it starts and removes it last of all, and nothing else can run in between. So the last
        # one made it and never got to its end. If that had started before (by a clock that wasn't set back during it),
        # a later one did, which isn't in the log or never started.
        last = next((t for t in reversed(history) if t["start"] and t["end"] != "elsewhere"), None)
        if last and last["at"] > seen and (lock <= last["start"] or last["start"] < last["since"]):
            cut.add(last["start"])
        elif not last or run and not t or last["end"] and last["start"] not in cut:
            cut.add(unnamed(lock))
    elif run and not t:
        cut.add(unnamed(run["when"]))
    return cut

def essential(n, kernels):
    """Does this PC need the package itself to start and to log in?"""
    return n in ROOTS or n in kernels or bool(re.search(r"-ucode$|^linux-firmware|dkms|^nvidia", n))

def needed(packages, kernels):
    """(what this PC needs to start and to log in, is something it needs missing?)"""
    by = {}
    for name, p in packages.items():
        for x in (name, *p["provides"]):
            by.setdefault(x, name)
    todo = [n for n in packages if essential(n, kernels)]
    found, missing = set(todo), False
    while todo:
        for x in packages[todo.pop()]["needs"]:
            n = by.get(x)
            missing |= n is None
            if n and n not in found:
                found.add(n)
                todo.append(n)
    return found, missing

def decide(f):
    """The one decision that every text, the bar and the exit code come from. Its levels, the first that fits: undo,
    snapshot, running, looking, busy (nothing can be said now); boot, open, step (something is open); unsure, programs,
    message; ok. (Its "undo" is the number of the snapshot to go back to, 0 = nobody knows which one it is, None = there
    are none. Its "no_undo" is the start of the last update, if there's no snapshot from before it and nobody has told
    the user.)"""
    s = {"level": "ok", "danger": False, "again": {}, "damaged": {}, "lost": {}, "steps": {}, "help": {}, "stuck": [],
         "targets": [], "resting": [], "ignored": [], "replaced": {}, "half": False, "boot": {}, "unknown": [],
         "hidden": [], "programs": "", "foreign": [], "unread": [], "snapshot": None, "no_undo": 0, "doubts": {},
         "note": None, "undo": 0, "unmounted": [], "remarks": []}
    if f["temporary"] or f["running"]:
        return {**s, "level": f["temporary"] or f["running"]}
    if f["busy"]:
        return {**s, "level": "busy", "programs": " ".join(f["busy"])}
    note, boot, first = {**EMPTY, **(f["note"] or {})}, f["boot"], beginning(f["log"])
    s["doubts"] = {what: f["why"].get(what, "") for what in ("packages", "log", "note") if f[what] is None}
    if f["log"] is not None and note.get("log", first) != first:
        s["doubts"]["old log"] = ""
    if "pacman" in f["why"]:
        s["doubts"]["pacman"] = f["why"]["pacman"]
    if boot["unknown"]:
        s["doubts"]["boot files"] = "; ".join(boot["unknown"])
    s.update(boot=dict(boot["bad"]), unknown=list(boot["unknown"]), unmounted=list(boot["unmounted"]),
             hidden=list(boot["hidden"]), remarks=list(boot["remarks"]), unread=list(note.get("unread", ())))
    if "hooks" in f["why"]:
        s["remarks"].append(f"not all of pacman's hooks can be read: {f['why']['hooks']}")
    def nearest(undo):
        """The snapshot to go back to, see "undo" above. (An older one than that will do as well.)"""
        return undo if f["snapshots"] is None else max(
            (n for n in f["snapshots"] if 0 < n <= undo), default=0 if any(f["snapshots"]) else None)
    if f["packages"] is None:   # nothing new can be said about them now, so the note stays the way it is
        s["half"] = any(note["cut"].values()) or "running" in note   # (nobody knows how that one ended)
        s["lost"] = {n: {**x, "by": []} for n, x in note.get("lost", {}).items()}
        for step, x in note["failed"].items():
            s["help" if x["repeated"] else "steps"][step] = x
        return {**s, "level": "boot" if s["boot"] else "unsure", "undo": nearest(note["undo"]) if "undo" in note else 0,
                "danger": bool(s["boot"] or s["half"] or note.get("danger"))}
    packages, damaged, system = f["packages"], dict(f["damaged"]), note.get("system", {})
    history = runs(f["log"] or "", note.get("running", system).get("after"), "running" in note)
    dates = {**damaged, **{n: p["date"] for n, p in packages.items()}}
    have, same = set(dates), system.get("root") == f["root"]
    known = {int(t): half for t, half in note["cut"].items()}
    good = place(history, system["after"]) if same else None   # (an Undo since: the log has things that are undone)
    seen = -1 if good is None else good
    owner = owners(dates, history, seen)
    for t in (*owner.values(), *(t for t in history if t["since"] in known)):   # (if the line with it is lost)
        t["start"] = name(t)
    here = {t["start"] for t in owner.values()}   # these show in this system: what they installed is still there
    # pacman logs that a package is removed as soon as its files are gone, and deletes its entry after that. Stopped in
    # between, the entry is still there.
    stopped, before = unseen(note, history, f["lock"], same, here, seen), note.get("lost", {})
    torn = {n for t in history if t["done"] and not t["end"] for how, n, when in t["done"][-1:]
            if how == "removed" and n in dates and (t["start"] in stopped or good is not None and t["at"] > good
                                                    or n in before and before[n]["when"] == when)}
    # An Undo doesn't change the log, and pacman can also run in a snapshot started from the boot menu. But then the
    # last line about a package doesn't fit the one that's here.
    for n, t in {n: t for t in history for _, n, _ in t["done"]}.items():
        if n in dates and n not in torn and t["start"] not in here and (n not in owner or owner[n]["at"] < t["at"]):
            t.update(end="elsewhere", done=[])
    logged = [r for r in history if r["start"]]
    now = {"root": f["root"], "after": None if f["log"] is None else newest(history)}
    cut = unseen(note, history, f["lock"], same, here, seen)
    trans = add_cut(logged, cut, seen)
    owner = owners(dates, trans, seen)
    here = {t["start"] for t in owner.values()}
    whole = {t["start"] for t in trans if t["end"] == "completed"} - cut   # this system has seen the end of these
    for t in trans:
        if t["upgrade"] is None:   # can't tell (see runs()): then the worse of both
            t["upgrade"] = t["start"] not in whole
    # Our own updates are in the log, but not in the note? Then it's a new one: somebody has deleted the one before.
    anew = note.get("anew") or f["note"] == {} and any(r["own"] and r["start"] in here for r in history)
    if anew:
        s["doubts"]["no note"] = ""

    # Everything was in order before these, and they were done in this system. (The others only for sure if they show.)
    recent = [t for t in history if good is not None and t["at"] > good]
    later = {t["start"] for t in recent if t["start"]}
    sure = here | later

    # pacman removes a package that gets replaced before it installs anything. Stopped in between, both are missing, and
    # no update offers the new one again: only what's installed gets replaced. (What an earlier look made of the ones up
    # to `good` is in the note: today the log may tell less about who that was.)
    lost, unjudged = dict(before), here | set(known) | cut if good is None else later
    latest = {n: (how, when, t, i) for i, (t, how, n, when) in enumerate(   # the last line about each package
        (t, *line) for t in trans for line in t["done"])}
    for n, (how, when, t, _) in latest.items():
        if how != "removed" or n in dates and n not in torn:
            continue
        # All it wanted to do is done, or only this: then nothing's missing.
        if t["end"] == "completed" or t["removal"] and n not in dates:
            if t["start"] in sure:   # (and here, not in a system that an Undo has replaced)
                lost.pop(n, None)
        elif t["start"] in unjudged:
            lost[n] = {"when": when, "version": clean(t["gone"][n])[:100], "date": dates.get(n, 0),
                       "sure": t["removal"] is False}
    # (A power cut can take that line. But what was there before our own update is in the note.)
    run = note.get("running")
    t = run and ours(run, history)
    if run and f["log"] is not None and "old log" not in s["doubts"] and not (t and t["end"] == "completed"):
        at = place(history, run["after"])
        for n in set(run.get("had", ())) - set(dates) - set(lost):
            how, when, by, _ = latest.get(n, ("", 0, None, 0))
            if t and by is t and how == "removed":   # (the log can also be newer than the list of packages)
                lost[n] = {"when": when, "version": clean(t["gone"][n])[:100], "date": 0, "sure": True}
            elif how != "removed" or at is not None and by["at"] <= at:   # (it was there again after that)
                lost[n] = {"when": run["when"], "version": "", "date": 0, "sure": True}
    lost = {n: {**x, "date": dates.get(n, 0), "by": []} for n, x in lost.items() if dates.get(n, 0) in (0, x["date"])}
    # All that pacman would have installed instead is there, or something else that can't be there next to it: that's
    # the end of it, also if the user removes that again some day.
    settled, provided = {}, {x for p in packages.values() for x in p["provides"]} if lost else ()
    for n, x in lost.items() if f["instead"] is not None else ():
        by, rivals = f["instead"].get(n, []), {m for m, p in packages.items() if n in p["against"]}
        how, when, _, at = latest.get(n, ("", 0, None, 0))
        line = (how, when) == ("removed", x["when"])   # (else the log doesn't have it anymore: only its time is left)
        came = {m for m, (_, when, t, i) in latest.items()
                if t["start"] in sure and (i > at if line else when >= x["when"])}
        x["by"] = [m for m in by if m not in dates and m not in provided and m not in came]
        if not x["date"] and (by and not x["by"] or rivals - set(by)):
            settled[n] = x["when"]
    forgotten = {n: d for n, d in note["forgotten"].items()
                 if n in packages and packages[n]["date"] == d or n in lost and lost[n]["when"] == d} | settled
    lost = s["lost"] = {n: x for n, x in lost.items() if forgotten.get(n) != x["when"]}

    # Installed, but the last steps of its installation are missing.
    for n, p in packages.items():
        t = owner.get(n)
        if (p["cut"] or t and t["start"] not in whole) and forgotten.get(n) != p["date"] and n not in lost:
            s["again"][n] = p["date"]
    s["damaged"] = damaged

    # A full upgrade stopped before all packages were in, and none went through since: old programs may meet new
    # libraries. (Or an old one that gets replaced isn't whole anymore.)
    waits = f["waiting"] is None or f["waiting"] or f["instead"] is None or not have.isdisjoint(f["instead"])
    keep, through = {}, False
    for t in reversed(trans):
        start, half = t["start"], False
        if start in whole:
            through |= t["upgrade"] and start in sure
            continue
        # (Killed: the log's last lines may be missing, and one package half replaced without a trace.)
        if t["end"] != "completed" and (start in here or (t["done"] or not t["end"]) and (
                start in sure or start in known or start in cut and "lost" not in t)):
            half = known.get(start, t["upgrade"]) and not through and bool(waits)
            s["half"] |= half
        if start in here or half or start in sure and not through:
            keep[str(start)] = half

    # The first accident since everything was in order: from then on, something has been open all the time.
    accident, left = None, set()
    for t in trans:
        start = t["start"]
        gone = {n for how, n, _ in t["done"] if how == "removed"}
        mine = {n for n in (*s["again"], *damaged) if owner.get(n) is t} | {
            n for n in gone & set(lost) if latest[n][2] is t and latest[n][1] == lost[n]["when"]}
        names = mine | ({"all"} if keep.get(str(start)) else set())   # ("all": how all packages fit together)
        if start in later:
            names |= {n for _, n, _ in t["done"]} or ({"?"} if not t["end"] else set())   # (its last lines are lost)
            names |= {"all"} if names and t["upgrade"] and known.get(start, True) else set()
        if start in whole and not mine:
            left -= names | {"?"}
        elif names:
            accident = accident if left else t
            left |= names - (gone - mine)
    accident = accident if left else None

    # dkms removes its drivers before an update and builds them after it. Stopped in between they're gone, though no
    # package was changed.
    failed = dict(note["failed"])
    at = max((i for i, r in enumerate(recent)
              if not r["start"] and any("dkms" in h and h != DKMS for h in r["before"])), default=-1)
    since = {n for r in recent[at + 1:] for _, n, _ in r["done"]}
    drivers = {n: p["date"] for n, p in packages.items() if at >= 0 and "-dkms" in n and n not in since
               and forgotten.get(n) != p["date"]}
    if drivers:
        x = failed.get(DKMS,
                       {"name": "Install DKMS modules", "text": "an update was stopped before it", "hook": True,
                        "packages": {}, "repeated": False})
        accident = accident or (recent[at] if at >= 0 else None)
        failed[DKMS] = {**x, "packages": {**drivers, **x["packages"]}}
    # A failed step belongs to one installation of a package: installed again since (not by us, or we'd know better)
    # means it may be fixed: it's repeated once more.
    for step, x in list(failed.items()):
        left = {n: packages[n]["date"] for n in x["packages"] if n in packages}
        if not left:
            del failed[step]
        # (A hook that's gone can't fail anymore.)
        elif f["hooks"] is None or not x["hook"] or step in f["hooks"]:
            repeated = x["repeated"] and all(x["packages"][n] == d for n, d in left.items())
            (s["help"] if repeated else s["steps"])[step] = {**x, "packages": left, "repeated": repeated}

    # What the next update installs again, and what a click can't repair: the sources don't have it (or only an older
    # version), pacman doesn't know it anymore, or that was tried already. (It's tried all the same: the reason may be
    # gone.)
    wanted = (set(s["again"]) | set(damaged) | {n for x in s["steps"].values() for n in x["packages"]}
              | set(s["boot"]) - {""}) - set(lost)
    tried, refused = ({n: d for n, d in note.get(what, {}).items()
                       if d == (lost[n]["when"] if n in lost else None if n not in wanted & have
                                else packages[n]["date"] if n in packages else damaged[n])}
                      for what in ("tried", "refused"))
    if f["sources"] is not None:
        there = {n for n in wanted & have if n in f["sources"]}
        # A lost one comes back itself only if nothing shows that it had to make room, and the rest of the update is in:
        # that may bring what it was for. (And only if the log knows it: everybody in the group wheel can write in the
        # note.)
        itself = {n for n, x in lost.items() if x["sure"] and not x["by"] and (x["date"] or not x["version"])
                  and not s["half"] and n in f["sources"] and n in latest}
        instead = {n: x["by"] or [n] for n, x in lost.items() if n in itself or x["sure"] and x["by"]}
        s["targets"] = sorted(there | {m for some in instead.values() for m in some})
        # (What the sources replace isn't stuck: the update asks about that.)
        s["replaced"] = {n: f["instead"][n] for n in sorted(wanted & have - there) if n in f["instead"]}
        s["stuck"] = sorted({n for n in wanted - set(s["replaced"]) if n in tried or n not in there} | {
            n for n, x in lost.items() if n in tried or n not in instead and not (s["half"] and x["sure"])})
        s["ignored"] = sorted(set(s["stuck"]) & set(f["ignored"]))
        # What pacman refused to install doesn't hold up anything else.
        resting = {m for n in refused for m in instead.get(n, [n])} & set(s["targets"])
        s["resting"] = sorted(resting) if f["waiting"] != [] or set(s["targets"]) - resting else []

    programs = note.get("programs")
    programs = programs if programs and programs["dates"] == sum(p["date"] for p in packages.values()) else None
    s["programs"] = programs["text"] if programs else ""
    s["foreign"] = sorted({n for n in re.findall(r"^/.* \((\S+)\) needs ", s["programs"], re.M)
                           if n in packages and n not in f["sources"]} if f["sources"] is not None else ())
    last = max((t for t in trans if "lost" not in t and t["start"] in here), key=trans.index,
               default={"snapshot": None, "start": 0})
    s["snapshot"], told = last["snapshot"], last["snapshot"] == 0 and note.get("told") == last["start"]
    s["no_undo"] = last["start"] if last["snapshot"] == 0 and not told else 0

    vital, gap = needed(packages, boot["kernels"])
    failing = {**s["steps"], **s["help"]}
    s["danger"] = bool(s["boot"] or s["half"] or set(s["again"]) & vital
                       or any(n in vital or essential(n, boot["kernels"]) or gap for n in (*damaged, *lost))
                       or gap and any(packages[n]["cut"] for n in s["again"])
                       or any(BOOT_STEP.search(step + " " + x["name"]) if x["hook"] else set(x["packages"]) & vital
                              for step, x in failing.items()))
    incomplete = bool(s["boot"] or s["again"] or damaged or lost or s["half"])
    s["level"] = ("boot" if s["boot"] else "open" if incomplete else "step" if failing else "unsure" if s["doubts"]
                  else "programs" if s["programs"]
                  else "message" if s["unread"] or s["no_undo"] else "ok")
    # Where an Undo has to go back to: before the first accident, not before the last try to repair it.
    if s["level"] in OPEN:
        # (Nobody can tell whether it's the one in the note? Then that one may have been the accident, before it.)
        unsure = accident and accident["own"] is None and "running" in note
        undo = note.get("undo", accident and not unsure and accident["snapshot"] or 0)
        s["undo"] = nearest(undo)

    # The note as it should be now: every look writes that down, so it doesn't depend on the log staying there. (What
    # can't matter anymore is dropped.)
    new = {"system": system if good is not None and (s["level"] in OPEN or f["log"] is None) else now, "cut": keep,
           "lost": {n: {k: x[k] for k in ("when", "version", "date", "sure")} for n, x in lost.items()},
           "failed": failed, "forgotten": forgotten, "tried": tried, "refused": refused,
           "running": f["log"] is None and note.get("running"),   # (how it ended can't be told before that can be read)
           "programs": programs, "unread": s["unread"], "told": told and last["start"],
           "log": note.get("log") or first, "anew": anew, "unsnapped": note.get("unsnapped")}
    s["note"] = {k: v for k, v in new.items() if v or k in EMPTY} | (
        {"undo": undo, "danger": s["danger"]} if s["level"] in OPEN else {})
    return s

# ---- How did an update go?

# What pacman itself writes about an update that's going on, as it stays on the screen. (And sudo, before that.)
SCREEN = re.compile(r":: (Running pre-|Processing package|Running post-)|\(\s*(\d{1,9})/\d+\) *(.*)"
                    r"|(?:installing|upgrading|reinstalling|downgrading|removing) \S+\.\.\.$"
                    r"|(?:error|warning(?=: warning given when extracting )): (.*)|(Interrupt|Hangup) signal received"
                    r"|(sudo: \d+ incorrect password attempt|.* is not in the sudoers file|"
                    r"Sorry, user .* (?:is not allowed to|may not) )")
PHASES = {"Running pre-": 1, "Processing package": 2, "Running post-": 3}
OFFLINE = re.compile(r"failed retrieving file|failed to synchronize|failed to retrieve|download library error")
KEYS = re.compile(r'signature from ".*" is (?!invalid)|required key missing|key ".*" could not be|\(PGP signature\)')
# How a package's script, or starting it, fails. (pacman copies it to /tmp first.)
STARTING = re.compile(r"command |call to |unable to (?:write|read)|could not (?:create (?:temp|pipe)|copy tempfile|"
                      r"fork |change directory|get current|restore working)|"
                      r"(?:could not extract|warning given when extracting) \.INSTALL")
# pacman only warns if it can't replace a file. These are about its owner, times and so on (always so on a FAT disk).
HARMLESS = re.compile(r"\((?:Can(?:'t|not) (?:set |restore (?!this))|Failed to set )")
CRASHES = {signal.SIGILL, signal.SIGABRT, signal.SIGBUS, signal.SIGFPE, signal.SIGSEGV, signal.SIGSYS}

def clean(line):
    """As it looks on the screen: without colours and other control characters."""
    if not (line.isascii() and line.isprintable()):
        line = re.sub(r"\x1b(\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1b]*(\x07|\x1b\\)|\([A-Z0-9])", "", line)
        line = "".join(" " if c.isspace() else c for c in line if c.isspace() or unicodedata.category(c)[0] != "C")
    return line.strip()

def visible(line):
    """What SCREEN looks for in one line of output. (pacman draws a progress bar over itself again and again.)"""
    found = []
    for part in line.split("\r"):
        part = clean(part)
        rest, _, percent = part.rpartition(" ")
        if percent[-1:] == "%" and percent[:-1].isdecimal():
            rest = rest.rstrip()
            part = rest[:rest.rfind("[")].rstrip() if rest[-1:] == "]" and "[" in rest else rest
        if SCREEN.match(part) and part not in found[-1:]:
            found.append(part)
    return found

def our_part(log, run, lines):
    """What the log has of this update: (its transaction, None = it never began one, or that's not in there; what
    pacman did, None = nothing's in there; where the next program begins). lines: see judge()"""
    history = runs(log or "")
    t, at = ours(run, history), place(history, run["after"])
    # (Did ours go on after its question? The log can't always tell whose the next steps were, but the screen can.)
    went_on = any(line[0] == ":" for line in lines)
    if t and t["own"] is None and not any(line.startswith(":: Processing") for line in lines):
        t = None
    mine = t or next((r for r in (reversed(history) if at is None else history) if (at is None or r["at"] > at)
                      and (r["own"] or r["own"] is None and went_on) and bool(r["before"]) == went_on), None)
    last = mine["last"] if mine else at   # (nothing's in there? Then all that's new is from others.)
    return t, mine, next((r["at"] for r in history if last is not None and r["at"] > last), None)

def left_behind(f, code, run, lines, lock):
    """The facts, as far as they come from this update: another program may have waited for pacman's lock, and be at
    work already. (That's not about this update, and the next look sees how it ended.) lock: the one from before it"""
    t, _, end = our_part(f["log"], run, lines)
    f = {**f, "log": f["log"] and f["log"][:end]}
    # pacman always gives its lock back, except when it was killed. (Whose is it? See unseen().)
    if f["lock"] is None or code and (f["lock"] == lock or t and (f["lock"] <= t["start"] or t["start"] < t["since"])):
        return f
    return {**f, "lock": None, "damaged": {n: d for n, d in f["damaged"].items() if d < f["lock"]}}

def judge(code, lines, log, run, script, triggers, before=()):
    """What became of an update, for conclude() and tell(). pacman's exit code is 0 after a failed or interrupted step
    too, and its log doesn't have failures at all: only the screen shows them.
      code, lines   its exit code, and what's left of the screen (see Watcher)
      log           pacman's log, up to the end of this update (None = can't be read)
      run           what the note says about this update
      script(package)            the text of its install script
      triggers(hook, packages)   which of these make that hook run
      before        the steps that were open before it"""
    script = functools.cache(script)   # (a script can print thousands of errors)
    t, mine, _ = our_part(log, run, lines)
    # A script can write anything, also what looks like pacman's own words. But the log has all that hooks and scripts
    # wrote, step by step in the same order: what's not in there is really pacman's.
    said, own, begun = collections.deque([collections.deque()]), [], False
    for text, step in SAID.findall(log or "", mine["at"] if mine else 0):
        if step:
            said.append(collections.deque())
        said[-1].extend(visible(text))
    imitated = {line for part in said for line in part}
    for line in lines:
        if said[0] and line == said[0][0]:
            said[0].popleft()
        elif not own or line != own[-1]:
            own.append(line)
            begun |= line[0] == ":"   # (what it checks before that isn't in the log)
            # pacman's next step
            if begun and line[0] in "(:iurd" and not line.startswith(":: Running pre-") and len(said) > 1:
                passed = said.popleft()
                if line[0] not in "(:":   # (without progress bars that line comes before the script at its beginning)
                    said[0].extendleft(reversed(passed))
    phase, count, at, failed, errors, others, stopped, denied = 0, 0, "", {}, [], [], False, ""
    named = [x.split()[-2:] for x in own
             if re.match(r"(\(.*\) *)?(installing|upgrading|reinstalling|downgrading|removing) \S", x)]
    # (Without the log: what was on the screen. A narrow window cuts the names off.)
    done = [x[:2] for x in t["done"]] if t else [(how[:-3] + "ed", n.removesuffix("...")) for how, n in named]
    def fails(step, name, packages):
        """packages: which ones make it run, a function = it's a hook, and that tells them."""
        if step not in failed:   # (its first error counts)
            hook = callable(packages)
            failed[step] = {"name": name, "hook": hook, "for": packages() if hook else packages, "text": error[:200]}
    for line in own:
        title, number, about, error, signalled, refusal = SCREEN.match(line).groups()
        if title:
            phase, count, at = max(phase, PHASES[title]), 0, ""
        elif signalled:
            stopped = True
        elif refusal:
            denied = denied or ("password" if refusal[:5] == "sudo:" else "forbidden")
        elif error is None:
            count, at = count + 1 if phase == 2 else int(number or 0), line
        else:
            errors += [error] * (line[0] == "e")
            broken = re.search(r"/([^/\s]+\.hook)\b", error)
            if phase in (1, 3):   # the hook that's running: its number on the screen is its place in the log
                hooks = mine["before" if phase == 1 else "after"] if mine else []
                name = SCREEN.match(at)[3] or "" if at else ""
                step = hooks[count - 1] if 0 < count <= len(hooks) else ""
                about = clean(f"{name} ({step})" if name and step else step or name)[:200]
                fails(step or name, about or "a step pacman didn't name",
                      (lambda: triggers(step, [n for _, n in done])) if step else None)
            elif phase == 2:
                # Between two packages it's what the last one runs at its end, or the next one before it begins. Without
                # progress bars its name comes first; but if a script wrote the same words, these can be the ones after
                # it.
                bars = at[:1] in ("(", "")
                now, later = done[max(count - 1, 0):count], done[count:count + 1] if bars else []
                if STARTING.match(error):
                    last = done[max(count - 1 - (not bars and line in imitated), 0):count]
                    names = [n for some, when in ((last, "post_"), (later if bars else last, "pre_")) for how, n in some
                             if when + {"installed": "install", "removed": "remove"}.get(how, "upgrade") in script(n)]
                    for n in names:
                        fails(SCRIPT + n, SCRIPT + n, [n])
                    if not names:   # (ldconfig, for example: it's the last one)
                        how, n = (*now, *later, ("removed", ""))[0]
                        step = f"a step {'after' if now else 'before'} {n}" if n else "a step pacman didn't name"
                        fails(step, step, None if not t else [n] if how != "removed" else [])
                elif line[0] == "w":
                    for how, n in now if not HARMLESS.search(error) else ():
                        fails(FILES + n, FILES + n, [n] if t else None)
                elif broken and not error.startswith("cannot "):   # pacman can't read that hook, and leaves it out
                    fails(broken[1], broken[1], lambda: triggers(broken[1], [n for _, n in done]))
                else:
                    others.append(error)
    if t:
        began, completed = True, t["end"] == "completed"
    else:   # (the log can't be read, or was replaced: then the screen has to do)
        began, completed = phase >= 2, phase == 3 or code == 0
    through = began and completed and code == 0 and not stopped   # (then it has also given its lock back)
    went = through or not began and code == 0
    why = ("" if went or began else "hopeless" if code == NO_LIST
           else "broken" if code in (126, 127) or (-code if code < 0 else code - 128) in CRASHES
           else "busy" if code == BUSY or any("unable to lock database" in e for e in errors)
           # (Only the last error counts: one server of several can fail.)
           else "offline" if code == NOT_NOW or errors and OFFLINE.search(errors[-1]) and not KEYS.search(errors[-1])
           else "keys" if any(map(KEYS.search, errors)) else "refused" if errors else denied or "declined")
    ran = {*t["before"], *t["after"]} if t else set()
    # dkms' hook never fails: it only says so when it couldn't build a driver. (Kernels without headers can be meant to
    # have none. But a driver that was there for more of them than now is missing.)
    drivers = [clean(x)[:200] for x, _ in SAID.findall(log, t["at"])] if t and DKMS in t["after"] else []
    kernels = lambda what: collections.Counter(
        m[1] for x in drivers if (m := re.match(rf"==> dkms {what} (?:--no-depmod )?(\S+)/\S+ -k ", x)))
    worse = DKMS in before or bool(kernels("remove") - kernels("install"))
    if error := next((x for x in drivers if re.match(r"==> WARNING: `(?:dkms install|depmod) ", x)
                      or worse and x.startswith("==> ERROR: Missing ")), ""):
        fails(DKMS, f"Install DKMS modules ({DKMS})", lambda: triggers(DKMS, [n for _, n in done]))
    return {**run, "phase": 3 if through else 2 if began else 1, "went": went, "why": why, "completed": completed,
            "changed": not t or bool(t["done"]) or not t["end"], "failed": failed, "ran": sorted(ran),
            # Did it do what it could? Not if the user, another program or the network stopped it.
            "fair": went or why in ("refused", "keys", "hopeless") or began and bool(t) and t["end"] == "failed",
            "unlogged": began and not t,
            "start": t["start"] if t else run["when"], "snapshot": t and t["snapshot"] or 0,
            "unsnapped": not began and SNAPSHOT_HOOK in failed,
            # (Of an update that was stopped, the other errors tell why.)
            "said": [*(f"dkms: {x}" for x in drivers if x != error
                       and re.match(r"==> (ERROR|WARNING): (Missing|Failed|`dkms)", x)),
                     *(f"pacman went on after this: {x[:200]}" for x in dict.fromkeys(others)
                       if completed or x.startswith("cannot remove "))][:5]}

def conclude(s, was, after, run):
    """The note after an update. s: the state it started from. was: {package: its install date} then. after: the facts
    now. run: see judge(), and
      targets         the packages it was asked to install
      failed[...]["for"]   packages of this update that make that step run, None = that can't be told
      programs        which ones can't start, None = not checked"""
    packages, cut = after["packages"], dict(s["note"]["cut"])
    if run["phase"] == 2:
        cut[str(run["start"])] = True
    mine = {n: p["date"] for n, p in packages.items() if was.get(n) != p["date"]} if run["phase"] >= 2 else {}
    failed, before = {}, {**s["steps"], **s["help"]}
    for step, x in before.items():
        left = x["packages"]
        # It worked this time. (A hook that does the whole system did it for all of them.)
        if run["phase"] == 3 and step not in run["failed"]:
            left = ({} if step in run["ran"] and (after["hooks"] or {}).get(step)
                    else {n: d for n, d in left.items() if n not in mine})
        left = {n: mine.get(n, d) for n, d in left.items() if n in packages}
        if left:
            failed[step] = {**x, "packages": left}
    for step, x in run["failed"].items() if run["phase"] >= 2 else ():
        old = before.get(step)
        left = {**failed.pop(step, {"packages": {}})["packages"],
                **{n: d for n, d in mine.items() if x["for"] is None or n in x["for"]}}
        if left:
            failed[step] = {"name": x["name"], "text": x["text"], "hook": x["hook"], "packages": left,
                            "repeated": bool(old and (old["repeated"] or set(old["packages"]) & set(run["targets"])))}
    # (A new note, or another log: that has been said now.)
    note = {k: v for k, v in s["note"].items() if k not in ("unread", "log", "anew", "unsnapped")} | {
        "cut": cut, "failed": failed}
    if after["log"] is not None:
        note["log"] = beginning(after["log"])
    if run["unsnapped"]:
        note["unsnapped"] = True
    if s["level"] not in OPEN:   # (else the snapshot from before this update already has what was open then)
        note["undo"] = run["snapshot"]
    if run["fair"]:   # what still isn't whole wasn't helped by it
        dates = {**after["damaged"], **{n: p["date"] for n, p in packages.items()}}
        asked = {n: dates[n] for n in run["targets"] if n in dates and n not in s["lost"]} | {
            n: x["when"] for n, x in s["lost"].items() if {n, *x["by"]} & {*run["targets"]}}
        still = {n: d for n, d in asked.items() if run["phase"] < 3 or n not in mine or n in after["boot"]["bad"]}
        # (Those left out this time get another chance: what pacman refused them for may be gone with this update.)
        chance = {*asked, *(s["note"].get("refused", ()) if run["phase"] == 3 else ())}
        for what, new in ("tried", still), ("refused", still if run["why"] == "refused" else {}):
            note[what] = {n: d for n, d in s["note"].get(what, {}).items() if n not in chance} | new
    if run["programs"] is not None:
        note["programs"] = {"text": run["programs"], "dates": sum(p["date"] for p in packages.values())}
    return note

def forget(s):
    """The user gives up on what's open. (What's really still broken stays: damaged entries, boot files, a half updated
    system.)"""
    note = {k: v for k, v in s["note"].items() if k not in ("programs", "unread", "tried", "log", "anew")}
    steps = [x["packages"] for x in (*s["steps"].values(), *s["help"].values())]
    gone = {n: x["when"] for n, x in s["lost"].items()}
    return {**note, "failed": {},
            "forgotten": {n: d for some in (note["forgotten"], s["again"], gone, *steps) for n, d in some.items()}}

LONG, MANY = 300, 12   # characters in a line of the note, and lines in one text: also a limit for what's written there

def parse(text):
    """The note from its file, None = that's none. (Every administrator of this PC can write it, and its texts get shown
    then, also to another one: so there's only room for short lines without control characters, as clean() makes
    them.)"""
    number = lambda v: type(v) is int and 0 <= v < EVER
    string = lambda v: isinstance(v, str) and len(v) <= LONG and (v.isascii() and v.isprintable() or not any(
        unicodedata.category(c)[0] == "C" or unicodedata.category(c) in ("Zl", "Zp") for c in v))
    flag = lambda v: type(v) is bool
    start = lambda v: v is None or number(v)
    some = lambda v: isinstance(v, list) and all(map(string, v)) and len(v) <= MANY
    package = lambda v: isinstance(v, str) and bool(NAME.fullmatch(v))   # (they're part of commands to copy)
    names = lambda v: isinstance(v, list) and all(map(package, v))
    table = lambda of: lambda v: isinstance(v, dict) and all(map(package, v)) and all(map(of, v.values()))
    fits = lambda **of: lambda v: isinstance(v, dict) and set(v) == set(of) and all(of[k](v[k]) for k in of)
    fields = {
        "system": fits(root=string, after=start),
        "running": lambda v: isinstance(v, dict) and fits(when=number, after=start, had=names)({"had": [], **v}),
        "cut": lambda v: isinstance(v, dict) and all(re.fullmatch("[0-9]{1,15}", k) for k in v) and all(
            map(flag, v.values())),
        # (Its keys are hooks' file names, whatever these are. They're never shown.)
        "failed": lambda v: isinstance(v, dict) and all(map(
            fits(name=string, text=string, hook=flag, packages=table(number), repeated=flag), v.values())),
        "lost": table(fits(when=number, version=string, date=number, sure=flag)),
        "forgotten": table(number), "tried": table(number), "refused": table(number),
        "programs": fits(text=lambda v: isinstance(v, str) and some(v.split("\n")), dates=number),
        "unread": some, "told": number, "log": string, "undo": number, "danger": flag, "anew": flag, "unsnapped": flag}
    try:
        note = json.loads(text)
    except (ValueError, RecursionError):
        return None
    return (note if isinstance(note, dict) and set(note) <= set(fields) and all(fields[k](v) for k, v in note.items())
            else None)

# ---- In words

NEUTRAL = {
    "undo": "An Undo is waiting for the restart: it replaces this system, and an update would be lost. Restart the "
            "computer first.",
    "snapshot": "This is a snapshot, started from the boot menu: its changes are lost at the next restart. Restart "
                "normally, or keep this snapshot first (Undo in the felineOS panel).",
    "running": "Another update is already running, maybe without a window. Don't turn off the computer, and try again "
               "when it's done.",
    "looking": "The state of the last update is being checked (for the bar, say), and that takes very long. Try again "
               "in a few minutes.",
    "busy": "Another program is installing or updating now, or still open: {}. Wait until it's done (or close it), "
            "then click the update button again."}
DOUBTS = {"packages": "pacman's list of installed packages can't be read", "log": "pacman's log can't be read",
          "note": "felineOS's own note can't be read, so failed steps of earlier updates aren't known",
          "no note": "felineOS's own note is gone, so failed steps of earlier updates aren't known",
          "old log": "pacman's log was replaced since the last update, so what happened in between isn't known",
          "pacman": "pacman can't start", "boot files": "these boot files can't be checked"}
BROKEN = ("Another click doesn't help as long as pacman can't start. Undo in the felineOS panel goes back to a "
          "snapshot from before that.")
REASONS = {"declined": "Click the update button again when you're ready.",
           "busy": NEUTRAL["busy"].replace(", or still open: {}", ""),
           "offline": "The package servers couldn't be reached, or didn't have every file. Try again later.",
           "refused": "pacman refused to do it, for the reasons above. Try again later, or ask for help with them.",
           "keys": "pacman doesn't trust a signature, see above.",
           "broken": BROKEN,
           "password": "The password was wrong. After a few wrong ones, the right one may not be accepted for a while "
                       "either (usually 10 minutes).",
           "forbidden": "Your account isn't allowed to do that: ask an administrator of this PC.",
           "hopeless": "The reason is above."}
BAR = {"boot": "This PC can't start the way it is now", "open": "The last update didn't finish",
       "step": "A step of the last update failed",
       "unsure": "Not everything about the last update can be checked",
       "programs": "Some programs can't start since the last update",
       "message": "There's something to know about the last update"}

def listed(names, most=12):
    names = sorted(names)
    return " ".join(names[:most]) + (f" … and {len(names) - most} more" if len(names) > most else "")

def left(s):
    """What's open."""
    lines = [f"This PC can't start{' with ' + p if p else ''}: {', '.join(wrong)}" for p, wrong in s["boot"].items()]
    if s["damaged"]:
        lines.append(f"pacman was stopped in the middle of installing: {listed(s['damaged'])}")
    if s["again"]:
        lines.append(f"Installed, but the last steps of that are missing: {listed(s['again'])}")
    for n, x in list(s["lost"].items())[:10]:
        # (What nobody knows isn't said: it may also have been the user who removed it.)
        lines.append((f"Only half removed: {n}" if x["date"] else f"Gone since pacman was stopped: {n}"
                      if not (x["version"] and x["sure"])
                      else f"Removed to make room, but what that was for is missing: {n}")
                     + f" ({' '.join(x['by'])} replaces it)" * bool(x["by"]))
    if s["half"]:
        lines.append("A full update stopped halfway: old programs may not work with the new libraries.")
    for what, when in (("steps", "Failed"), ("help", "Failed again when it was repeated")):
        lines += [f"{when}: {x['name']}: {x['text']}" for x in list(s[what].values())[:10]]
    return lines

def known(s):
    """What else has to be said."""
    lines = [DOUBTS[what] + (f" ({why})" if why else "") for what, why in s["doubts"].items()]
    lines = [f"Can't tell everything: {'; '.join(lines)}."] if lines else []
    if s["programs"]:
        broken = s["programs"].split("\n")
        built = [x for x in broken if any(f" ({n}) needs " in x for n in s["foreign"])]
        lines += ["Some programs can't start." + " Update again in a few hours to get the fixed packages." * (
            len(built) < len(broken)), *("- " + x for x in broken)]   # (only commands to copy begin with a space)
        if built:
            lines.append(f"These aren't from your package sources: build them again. {listed(s['foreign'])}")
    if s["no_undo"]:
        lines.append("The last update can't be undone: the snapshot from before it couldn't be made.")
    return lines

def repairable(s):
    """May another click repair something of it?"""
    return s["note"] is not None and "pacman" not in s["doubts"] and bool(
        s["half"] or {*s["again"], *s["damaged"], *s["boot"], *s["lost"],
                      *(n for x in s["steps"].values() for n in x["packages"])} - {"", *s["stuck"]})

def advice(s, why=""):
    """How it gets whole again. why: see judge()"""
    refused, targets, lost = why in ("refused", "keys", "broken"), set(s["targets"]), s["lost"]
    lines, stuck = [], set(s["stuck"]) - set(lost)
    tried = targets & (stuck | {m for n in lost if n in s["stuck"] for m in (n, *lost[n]["by"])})
    if s["unmounted"]:
        lines.append("First mount what's missing: " + "; ".join("sudo mount " + m for m in s["unmounted"]))
    resting = s["resting"] and why not in ("keys", "broken")
    if refused and not resting:
        lines.append("Another click can't repair it as long as pacman "
                     + ("can't start: ask for help with its message above." if why == "broken"
                        else "refuses: ask for help with its reasons above."))
    elif not refused and repairable(s):
        lines.append("To repair it, click the update button again.")
    if resting:
        lines.append(f"pacman refused to install these again, so the next click tries the update without them: "
                     f"{listed(s['resting'])}")
    if s["replaced"]:
        lines += [f"Your package sources replace {n} with {' '.join(by)} now: say yes when the update asks about that."
                  for n, by in list(s["replaced"].items())[:10]]
    if s["ignored"]:
        lines += [f"Your pacman settings ignore {n} (IgnorePkg), so a click leaves it alone. This installs it all the "
                  f"same: sudo pacman -S {n}" for n in s["ignored"][:10]]
    if away := stuck - targets - set(s["ignored"]):
        lines.append(f"A click can't repair these: {listed(away)}. Your package sources don't have them in this "
                     "version, or pacman doesn't know them anymore. Install them again the way you did before.")
    if tried and not refused:
        lines.append(f"Installing these again didn't help: {listed(tried)}. Ask for help with the messages above.")
    for n, x in [(n, x) for n, x in lost.items() if n in s["stuck"] and not {n, *x["by"]} & targets][:10]:
        lines += ([f"This finishes removing {n}: sudo pacman -R {n}"] if x["date"] and not x["sure"] else
                  [f"If you still need {n}: sudo pacman -S {' '.join(x['by']) or n}",
                   "If you don't, this stops the reminder: felineos-update forget"])
    if s["help"]:
        lines.append("Another click can't repair a step that failed twice: ask for help with its messages. Once it's "
                     "fixed, this stops the reminder: felineos-update forget")
    if "" in s["boot"]:
        lines.append("Install a kernel, for example: sudo pacman -S linux-zen")
    if s["undo"] is not None:
        back = f"snapshot #{s['undo']} from before this happened"
        lines.append("If nothing else helps: Undo in the felineOS panel, back to "
                     + (back if s["undo"] else "a snapshot from before the first time you saw this") + ".")
    if s["danger"]:
        lines.append("Don't restart the computer yet: it may not start again.")
    return list(dict.fromkeys(lines))

def tell(s, run=None):
    """All that's said about a state: "lines" (in the window), "about" (what of it the state alone doesn't say), "title"
    and "text" (a notification), "bar" (the button's, "" = nothing to say) and "code" (the exit code). run: the update
    that just ended, see judge() and run(); None = somebody just looks."""
    if s["level"] in NEUTRAL:
        text = NEUTRAL[s["level"]].format(s["programs"])
        return {"lines": ["Not updated: " + text], "about": [], "title": "Not updated", "text": text, "bar": "",
                "code": 1}
    code, open_, bar = {"ok": 0, "unsure": 3}.get(s["level"], 2), left(s), BAR.get(s["level"], "")
    if bar:
        bar += ((": click to repair it" if repairable(s) else ": click to see more")
                + (".\nDon't restart the computer until it's repaired." if s["danger"] else ""))
    if not run:
        return {"lines": open_ + known(s), "about": [], "title": "", "text": "", "bar": bar, "code": code}
    more = ([f"A step failed: {x['name']}: {x['text']}" for step, x in run["failed"].items()
             if step not in {**s["steps"], **s["help"]}] if run["went"] else [])
    more += run["said"]
    if run["went"] and run["skipped"] is None:
        more.append("It couldn't be checked whether every package was updated.")
    elif run["went"] and run["skipped"]:
        more.append(f"Left out, and still the old version: {listed(run['skipped'])}")
    if run["went"] and run["programs"] is None:
        more.append("It couldn't be checked whether every program can start.")
    unseen_boot = s["hidden"] if run["unlogged"] or MKINITCPIO in run["ran"] else []
    if unseen_boot:
        more.append("Only root may look at the new boot files, so they couldn't be checked. Before you restart, look "
                    f"whether none is missing or empty: sudo ls -l {' '.join(map(shlex.quote, unseen_boot))}")
    if run["unlogged"]:
        more.append("pacman's log has nothing about this update: this goes by what was on the screen.")
    if run["unsaved"]:
        more.append(f"The result couldn't be saved, so the button shows more than what's really open: {run['unsaved']}")
    if run["went"]:
        first = ("The update went through, but something is still open:" if open_
                 else "Done, but there's more to say:" if more or known(s) else "Done: your system is up to date.")
        code = code or 2 * bool(more)
    elif run["phase"] == 2 and (open_ or run["changed"]):
        first, code = ("The packages were updated, but the update was STOPPED before its last steps were done."
                       if run["completed"] else
                       "The update STOPPED HALFWAY: some packages may be updated and others not."), code or 2
    else:
        first, code = "Not updated: no package was changed. " + (REASONS.get(run["why"]) or run["reason"]), code or 1
    lines = [first, *more] + open_ + known(s)
    if run["why"] == "keys":
        lines += ["If your last update was long ago, pacman's own list of keys may be too old. This gets the new one, "
                  "then click the update button again:", "  sudo pacman -Sy --needed archlinux-keyring"]
    lines += (advice(s, run["why"]) * bool(open_ or s["note"] is None)
              + [f"({x})" for x in s["remarks"]] * run["went"])
    if run["restart"] and not s["danger"] and not unseen_boot:
        lines.append("A new kernel was installed: restart the computer to use it.")
    if s["danger"]:
        title, text = "Don't restart the computer", "It may not start again. " + (
            "Click the update button: it repairs what it can and shows the rest." if repairable(s)
            else "Click the update button to see more.")
    elif code == 0:
        title, text = ("Update done", "Restart the computer to use the new kernel." if run["restart"]
                       else "Your system is up to date.")
    else:
        title, text = "Click the update button", re.sub(":$", ".", first)
    return {"lines": lines, "about": [x[:LONG] for x in [first, *more][:MANY]] * bool(more), "title": title,
            "text": text, "bar": bar, "code": code}

# ---- The facts. Everything from here on has side effects.

FOLDER = "/var/lib/felineos/update"
NOTE, LOCK = FOLDER + "/state.json", FOLDER + "/lock"
ROOT_PART = os.path.join(os.path.dirname(os.path.abspath(__file__)), "update_root.py")
# for `felineos-update news`
STAMP = os.path.join(os.environ.get("XDG_STATE_HOME") or os.path.expanduser("~/.local/state"), "felineos/last-update")
SPACE = 500 << 20   # with less free than that there's no use in trying a snapshot
QUIET = 300         # seconds without any output, in a closed window, before saying so

def answer(*command, limit=60):
    """(exit code, output, errors) of a program. 127 = it can't be started, 124 = no answer within `limit` seconds."""
    try:
        # (pacman breaks its lines at COLUMNS, also if it's not writing to a terminal.)
        p = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             start_new_session=True,
                             env={**{k: v for k, v in os.environ.items() if k != "COLUMNS"}, "LC_ALL": "C.UTF-8"})
    except OSError as e:
        return 127, "", f"{command[0]}: {e.strerror}"
    try:
        out, errors = p.communicate(timeout=limit)
    except subprocess.TimeoutExpired:   # (without waiting for it: that could take forever as well)
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except OSError:
            pass
        return 124, "", f"{command[0]} doesn't answer"
    return p.returncode, out.decode(errors="replace"), errors.decode(errors="replace")

def reason(e):
    return f"{e.filename}: {e.strerror}" if e.filename else str(e.strerror or e)

def complaint(errors, else_):
    """The last thing a program wrote about its problem."""
    return clean((errors.strip().splitlines() or [else_])[-1])[:200]

def put_aside(path):
    """Gives a folder, link or pipe another name where a normal file has to be. (Nothing gets followed or deleted.)"""
    try:
        if not stat.S_ISREG(os.lstat(path).st_mode):
            os.rename(path, f"{path}.{time.time_ns()}")
    except FileNotFoundError:
        pass

def changed(path):
    """When, and its size. None = it isn't there."""
    try:
        st = os.stat(path)
        return st.st_mtime_ns, st.st_size
    except OSError:
        return None

def settings():
    """({name: [values]}, why pacman's settings can't be read)"""
    code, text, errors = answer("pacman-conf", "DBPath", "LogFile", "HookDir", "IgnorePkg", "IgnoreGroup", limit=10)
    found = {}
    for line in text.splitlines():
        name, _, value = line.partition(" = ")
        found.setdefault(name, []).append(value)
    if code or not {"DBPath", "LogFile"} <= set(found):
        return None, complaint(errors, "pacman-conf doesn't work")
    return found, ""

def installed(db):
    """(packages, damaged, {path of a damaged entry: (package, version)}), see FACTS."""
    packages, damaged, cut = {}, {}, {}
    name_only = lambda lines: [re.split("[<>=]", x, maxsplit=1)[0] for x in lines]
    for path, (name, version) in entries(db).items():
        about = read_entry(path, name, version)
        if about is None:
            damaged[name], cut[path] = max(int(os.stat(path).st_mtime), 0), (name, version)
        else:
            packages[name] = {"version": version, "date": int(about["%INSTALLDATE%"][0]),
                              "cut": about.get("%DESC%") == [MARK],
                              "needs": name_only(about.get("%DEPENDS%", ())),
                              "provides": name_only(about.get("%PROVIDES%", ())),
                              "against": [x for key in ("%REPLACES%", "%CONFLICTS%") for x in about.get(key, ())
                                          if not re.search("[<>=]", x)]}
    if not packages and not damaged:   # (no system is without any)
        raise OSError(errno.ENODATA, "it's empty", db + "/local")
    return packages, damaged, cut

def offered(packages, cut, gone, conf, *lists):
    """{"waiting", "ignored", "sources", "instead"}, see FACTS, and "broken": why pacman can't start, "" = it can.
    gone: {name: version} of those that were removed. conf: see settings(). lists: where other package lists than
    pacman's own are."""
    code, text, errors = answer("pacman", "-Qu", *lists)
    found = {"waiting": None, "ignored": [], "sources": None, "instead": None,
             "broken": complaint(errors, "pacman doesn't work") if code < 0 or code in (126, 127) else ""}
    # (It also complains about damaged entries, and goes on.)
    if (code not in (0, 1) or "database file for" in errors
        or any(l.startswith("error:") and not any(p in l for p in cut) for l in errors.splitlines())):
        return found
    newer = {l.split()[0]: l.endswith("[ignored]") for l in text.splitlines() if l.strip()}
    found["waiting"] = sorted(n for n, ignored in newer.items() if not ignored)
    found["ignored"] = sorted(n for n, ignored in newer.items() if ignored)
    code, text, errors = answer("pacman", "-Si", *lists)
    if code or not text or "database file for" in errors:
        return found
    versions = {**{n: p["version"] for n, p in packages.items()}, **dict(cut.values())}
    unwanted = {what: re.compile("|".join(map(fnmatch.translate, conf.get(what, ()))) or "(?!)").match
                for what in ("IgnorePkg", "IgnoreGroup")}
    sources, instead = {}, {}   # {name: version}, {name: (the source that replaces it, [with these])}
    for about in re.split(r"^(?=Repository )", text, flags=re.M)[1:]:
        x = {key: [] if value == "None" else value.split()
             for key, value in re.findall(r"^(Repository|Name|Version|Groups|Replaces) +: (.*)$", about, re.M)}
        source, name, version = (" ".join(x.get(key, ())) for key in ("Repository", "Name", "Version"))
        if not NAME.fullmatch(name):
            continue
        # The first source with it counts, and there first what replaces it. (Not what the user wants to be ignored.)
        for old, how, limit in (re.fullmatch("([^<>=]*)([<>=]*)(.*)", r).groups() for r in x.get("Replaces", ())):
            if (instead.get(old, (source,))[0] == source and (old not in sources or sources[old][1] == source)
                and old != name and not any(map(unwanted["IgnorePkg"], (old, name)))
                and not any(map(unwanted["IgnoreGroup"], x.get("Groups", ())))
                and (not how or fits_in(versions.get(old) or gone.get(old), how, limit))):
                instead.setdefault(old, (source, []))[1].append(name)
        sources.setdefault(name, (version, source))
    def older(name, version):
        if name in newer:
            return newer[name]
        if name in dict(cut.values()):
            return version != versions[name] and compared(version, versions[name]) != 1
        return name in packages and version != versions[name]
    found["sources"] = {n: v for n, (v, _) in sources.items() if not older(n, v)}
    found["instead"] = {n: by for n, (_, by) in instead.items()}
    return found

def compared(one, other):
    """1 = the first version is newer, 0 = they're the same, -1 = it's older, None = can't tell."""
    text = answer("vercmp", one, other)[1].strip()
    return int(text) if text in ("-1", "0", "1") else None

def fits_in(version, how, limit):
    """Is it within a limit, like ("<", "2")?"""
    result = compared(version, limit) if version else None
    return result is not None and {-1: "<", 0: "=", 1: ">"}[result] in how

def on_servers(db, *about):
    """The same as offered(), as the package servers have it now, {} = can't tell. pacman only fetches its lists when
    the update has begun: too late to leave out what isn't there anymore, or only in an older version."""
    try:
        with tempfile.TemporaryDirectory(prefix="felineos-update.", ignore_cleanup_errors=True) as folder:
            # (With their times: only what's new gets downloaded. `pacman -F`'s big lists aren't needed, and others are
            # left from a download that was stopped: only root can read those.)
            shutil.copytree(db + "/sync", folder + "/sync",
                            ignore=lambda _, names: [n for n in names if not re.search(r"\.db(\.sig)?$", n)])
            if answer("env", "CHECKUPDATES_DB=" + folder, "checkupdates")[0] not in (0, 2):
                return {}
            now = offered(*about, "--dbpath", folder)
            return {k: now[k] for k in ("sources", "instead")} if now["sources"] is not None else {}
    except OSError:
        return {}

def all_hooks(folders):
    """({file name: does it work on the whole system?}, why one of them can't be read: then None). As pacman takes them:
    the last one with a name counts, and one without triggers (or a link to /dev/null) turns it off."""
    found = {}
    try:
        for folder in ("/usr/share/libalpm/hooks", *folders):
            for file in os.listdir(folder) if os.path.isdir(folder) else ():
                path = os.path.join(folder, file)
                if file.endswith(".hook") and not os.path.isdir(path):
                    text = "" if os.path.realpath(path) == os.devnull else load(path).decode(errors="replace")
                    found[file] = not re.search(r"^\s*NeedsTargets\s*$", text, re.M) if "[Trigger]" in text else None
    except OSError as e:
        return None, reason(e)
    return {file: everywhere for file, everywhere in found.items() if everywhere is not None}, ""

def snapshots():
    """The numbers of those that are there, None = can't tell."""
    code, text, _ = answer("snapper", "--jsonout", "-c", "root", "list", "--disable-used-space", limit=10)
    try:
        return [int(x["number"]) for x in json.loads(text)["root"]] if not code else None
    except (ValueError, KeyError, TypeError):
        return None

# Where mkinitcpio's preset (a piece of bash) puts a kernel's files.
PRESET = r'''
. "$1" >/dev/null 2>&1 || exit 1
[[ -v PRESETS ]] || exit 0
p=${PRESETS[0]}
for x in "${PRESETS[@]}"; do [[ $x != default ]] || p=default; done
for x in kver image uki kerneldest; do
    a=${p}_$x b=ALL_$x
    printf '%s=%s\n' "$x" "${!a:-${!b:-}}"
done
'''

def filled(path):
    try:
        return os.stat(path).st_size > 0
    except OSError:
        return False

def image_version(path):
    """The version inside a kernel's image, "" = can't tell. (It can't be compared with the package's file: signing it
    for Secure Boot changes it.)"""
    with open(path, "rb") as f:
        head = f.read(0x210)
        if head[0x202:0x206] != b"HdrS":
            return ""
        f.seek(0x200 + int.from_bytes(head[0x20e:0x210], "little"))
        return f.read(200).split(b"\0")[0].decode("ascii", "replace").split(" ")[0]

def boot_files(names):
    """See FACTS. Each kernel needs its modules, its image and its initramfs (or one unified image). names: all
    packages, damaged ones too, None = that can't be read."""
    bad, unknown, unmounted, hidden, remarks, kernels, spare = {}, [], [], [], [], {}, False
    for path in glob.glob("/usr/lib/modules/*/pkgbase"):
        try:
            base = load(path).decode(errors="replace").strip()
        except OSError as e:
            unknown.append(reason(e))
            continue
        if base:
            kernels.setdefault(base, []).append(os.path.dirname(path))
    for path in glob.glob("/etc/mkinitcpio.d/*.preset"):   # (it stays when a kernel was cut off in the middle)
        base = os.path.basename(path).removesuffix(".preset")
        if base in (names or ()):
            kernels.setdefault(base, [])
    mkinitcpio = (os.path.exists("/usr/share/libalpm/hooks/" + MKINITCPIO)
                  and not os.path.lexists("/etc/pacman.d/hooks/" + MKINITCPIO))
    try:
        mounts = [l.split() for l in load("/etc/fstab").decode(errors="replace").splitlines() if l.strip()
                  and not l.lstrip().startswith("#")]
    except OSError:
        mounts = []
    packages = []
    for base, folders in kernels.items():
        package, wrong = base, []
        whole = [d for d in folders if filled(d + "/vmlinuz")
                 and (filled(d + "/modules.dep") or filled(d + "/modules.dep.bin"))]
        if names is not None and base not in names:
            _, owner, errors = answer("pacman", "-Qqo", *(d + "/pkgbase" for d in folders))
            if not owner and "No package owns" in errors:   # made by hand, or a removed one's leftovers
                spare |= bool(whole)
                if not whole:
                    remarks.append(f"{' '.join(folders)}: a kernel that no package owns, and it isn't complete")
                continue
            if not owner:
                unknown.append(f"{base}: can't tell which package this kernel belongs to")
                continue
            package = owner.split()[0]
        packages.append(package)
        if not whole:
            wrong.append("its files in /usr/lib/modules are incomplete")
        preset, files = (f"/etc/mkinitcpio.d/{base}.preset",
                         {"kver": f"/boot/vmlinuz-{base}", "image": f"/boot/initramfs-{base}.img"})
        if not mkinitcpio:
            remarks.append(f"{package}: its boot files aren't made by mkinitcpio, so they aren't checked")
            files = {}
        elif os.path.exists(preset):   # (an interrupted update removes it too: mkinitcpio puts them there then)
            code, text, _ = answer("bash", "-c", PRESET, "bash", preset, limit=10)
            if code:
                unknown.append(f"{package}: can't read {preset}")
                files = {}
            elif text:
                files = dict(l.split("=", 1) for l in text.splitlines() if "=" in l)
        image = files.get("kerneldest") or files.get("kver", "")
        for path in (image, files.get("image"), files.get("uki")):
            if not path or not path.startswith("/"):
                continue
            for m in mounts:
                if (len(m) > 3 and m[1] != "/" and path.startswith(m[1].rstrip("/") + "/")
                    and "noauto" not in m[3].split(",") and not os.path.ismount(m[1])):
                    wrong.append(f"the partition for {m[1]} isn't mounted")
                    unmounted.append(m[1])
            try:
                if os.stat(path).st_size == 0:
                    wrong.append(path + " is empty")
                elif path == image and whole and image_version(path) not in ("", *map(os.path.basename, whole)):
                    wrong.append(f"{path} is another version ({image_version(path)})")
            except (FileNotFoundError, NotADirectoryError):
                wrong.append(path + " is missing")
            except OSError as e:
                # (Its partition is only for root: that's how some set it up.)
                if e.errno == errno.EACCES and not os.access(os.path.dirname(path), os.X_OK):
                    hidden.append(path)
                else:
                    unknown.append(f"{package}: {reason(e)}")
        if wrong:
            bad[package] = list(dict.fromkeys(wrong))
    if not packages and not spare and not unknown:
        bad[""] = ["no kernel is installed"]
    return {"bad": bad, "unknown": unknown, "kernels": packages, "unmounted": sorted(set(unmounted)),
            "hidden": sorted(set(hidden)), "remarks": remarks}

# ---- pacman, in a terminal of its own

class Watcher:
    """Reads along with pacman's output and keeps only the lines judge() needs: no copy of the session is ever
    stored."""
    def __init__(self):
        self.rest, self.lines, self.phase, self.step = b"", [], 0, "preparing"

    def feed(self, data):
        *lines, rest = (self.rest + data).split(b"\n")
        self.rest = rest[-65536:]
        for line in lines:
            kept = bytearray()
            for part in re.split(rb"(\x08+)", line):   # typed and deleted again
                if part[:1] == b"\b":
                    del kept[max(len(kept) - len(part), 0):]
                else:
                    kept += part
            for part in visible(kept.decode(errors="replace")):
                self.lines.append(part)
                title, number, about = SCREEN.match(part).groups()[:3]
                self.phase, self.step = max(self.phase, PHASES.get(title, 0)), about or self.step

def stay_awake():
    """No shutdown or suspend halfway. It ends when its input closes, so also if this script dies. (Not being allowed to
    is fine.)"""
    try:
        return subprocess.Popen(["systemd-inhibit", "--no-ask-password", "--what=shutdown:sleep:handle-lid-switch",
                                 "--mode=block",
                                 "--who=felineOS update", "--why=Installing updates", "cat"], stdin=subprocess.PIPE,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
    except OSError:
        return None

class Computer:
    """All that run(), look() and forgetting do to this PC. (The tests have a made-up one.)"""
    def __init__(self):
        # locked: False = another update has our lock, None = can't tell. barred: why it can't be used, "" = it can.
        # slow: somebody has it for long, but only looks.
        self.locked, self.barred, self.slow, self.gone, self.lock_file = False, "", False, False, None

    # -- the state

    def lock(self, change):
        """Only one update at a time, also when the window of the first one was closed. change: to change something,
        else only to look (then others may look as well). Returns: is it ours now?"""
        def take(how):
            try:
                fcntl.flock(self.lock_file, how | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                return False
        self.barred, self.slow = "", False
        try:
            if self.lock_file is None:
                if change:
                    for path in (LOCK, NOTE, NOTE + ".new"):
                        put_aside(path)
                # (Without waiting for it: a pipe would take forever.)
                file = os.open(LOCK, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW | os.O_CLOEXEC
                               | (os.O_CREAT if change else 0), 0o660)
                if not stat.S_ISREG(os.fstat(file).st_mode):
                    os.close(file)
                    raise OSError(errno.EINVAL, "not a normal file", LOCK)
                self.lock_file = file
            looking = self.locked
            for tries in range(150):
                if take(fcntl.LOCK_EX if change else fcntl.LOCK_SH):
                    self.locked = True
                    return True
                # Another update has it for long. Somebody who only looks (the bar, say) is done in a moment.
                if looking or tries >= 5 and not (change and take(fcntl.LOCK_SH)):
                    return False
                take(fcntl.LOCK_UN)
                time.sleep(0.1)
            self.slow = True
            return False
        except OSError as e:
            # No such folder, say: then nothing gets saved, and save() tells why. Or it's somebody who isn't an
            # administrator: only those can use it (everybody else could keep it, and no update would ever begin).
            self.barred, self.locked = reason(e), True if os.access(FOLDER, os.W_OK) else None
            return False

    def temporary(self):
        """Is this system gone after the next restart?"""
        try:
            if re.search(r'subvol="?/?@snapshots/[0-9]+/snapshot', load("/proc/cmdline").decode(errors="replace")):
                return "snapshot"
        except OSError:
            pass
        # (felineos-rollback renames the running system to @old-DATE, or to @kept-DATE.)
        undone = any(re.search(r"[ ,]subvol=/?@(?:old|kept)-[0-9]{8}-[0-9]{6}(,|$)", " ".join(m))
                     for m in self.mounted())
        return "undo" if undone or os.path.exists("/run/felineos-rollback.restored") else ""

    def mounted(self):
        """What /proc says about the root file system."""
        try:
            return [l.split() for l in load("/proc/self/mountinfo").decode(errors="replace").splitlines()
                    if l.split()[4:5] == ["/"]]
        except OSError:
            return []

    def facts(self, full=True, fetch=False):
        """See FACTS. Not full: without what pacman has to be asked for. That takes a moment, and only matters if
        something is open. fetch: with what the package servers have now, not at the last update."""
        f = {"temporary": self.temporary(),
             "running": "looking" if self.slow else "running" if self.locked is False else ""}
        if not full and (f["temporary"] or f["running"]):
            return f
        conf, broken = settings()
        db, log = (conf["DBPath"][0].rstrip("/"), conf["LogFile"][0]) if conf else ("", "")
        def moment():
            return [changed(path) for path in (db + "/db.lck", db + "/local", log)]
        for _ in range(3):   # (a package tool may be at work right now)
            before = moment()
            f.update(self.collect(db, log, conf or {}, broken, full, fetch))
            if moment() == before:
                break
        if self.locked is None and "running" in (f["note"] or {}):
            f["running"] = "running"
        ids = [re.search(r"\bsubvolid=(\d+)", " ".join(m)) for m in self.mounted()]
        f["root"] = ids[-1][1] if ids and ids[-1] else ""
        f["hooks"], why = all_hooks(conf.get("HookDir", ())) if conf and full else (None, "")
        f["why"].update({"hooks": why} if why else {})
        f["snapshots"] = snapshots() if full else None
        return f

    def collect(self, db, log, conf, broken, full, fetch):
        f, why, cut = ({"packages": None, "damaged": {}, "lock": None, "busy": [], "log": None, "waiting": None,
                        "ignored": [], "sources": None, "instead": None}, {}, {})
        if broken:
            why = {"packages": broken, "log": broken}
        else:
            lock = changed(db + "/db.lck")
            f["lock"] = lock and max(lock[0] // 10**9, 0)
            try:
                f["packages"], f["damaged"], cut = installed(db)
            except OSError as e:
                why["packages"] = reason(e)
            try:
                f["log"] = apart(load(log).decode(errors="replace"))
            except FileNotFoundError:
                f["log"] = ""
            except OSError as e:
                why["log"] = reason(e)
        if f["lock"] is not None:
            f["busy"] = package_tools()
        try:
            f["note"] = parse(load(NOTE, 1 << 24))
            why.update({} if f["note"] is not None else {"note": "it's damaged"})
        except FileNotFoundError:
            f["note"] = {}
        except OSError as e:
            f["note"], why["note"] = None, reason(e)
        if full and f["packages"] is not None:
            gone = {n: x["version"] for n, x in (f["note"] or {}).get("lost", {}).items()}
            gone.update(re.findall(r"^\[[^]\n]+\] \[ALPM\] removed (\S+) \((\S+)\)$", f["log"] or "", re.M))
            about = f["packages"], cut, gone, conf
            f.update(offered(*about))
            f.update(on_servers(db, *about) if fetch else {})
            if broken := f.pop("broken"):
                why["pacman"] = broken
        return {**f, "why": why,
                "boot": boot_files({*f["packages"], *f["damaged"]} if f["packages"] is not None else None)}

    def save(self, note):
        """Returns why it can't be saved, "" = it is. (Never without the lock, so no update begins without it.)"""
        if self.barred:
            return self.barred
        try:
            write(NOTE, json.dumps(note).encode())
            return ""
        except OSError as e:
            return reason(e)

    def repair(self):
        """How the folder for all that gets made: (a sentence, the command). (Everybody in the group wheel can change
        what's in it: put_aside() does that. But the folder itself belongs to root.)"""
        make = "sudo systemd-tmpfiles --create felineos-update.conf"
        if os.path.lexists(FOLDER) and (os.path.islink(FOLDER) or not os.path.isdir(FOLDER)):
            return ("There's something else in the place of its folder. This puts it aside:",
                    f"sudo mv -T --backup=numbered {FOLDER} {FOLDER}.away && {make}")
        return "If the folder is missing or not open to administrators, this repairs it:", make

    def now(self):
        return int(time.time())

    def fetched(self, when):
        """Remembers for the next time which news was shown before an update: `when` it was fetched, "" = it couldn't
        be. (The second line is until when pacman's log has nothing newer to say.)"""
        try:
            with open(STAMP) as f:
                old = f.readline().strip()
        except (OSError, ValueError):
            old = ""
        try:
            os.makedirs(os.path.dirname(STAMP), exist_ok=True)
            with open(STAMP, "w") as f:
                f.write(f"{when or old}\n{datetime.now().astimezone().isoformat(timespec='seconds')}\n")
        except OSError:
            pass   # (then it's shown once more)

    # -- the user

    def say(self, *lines):
        """The window may be closed: it goes on without it. (Lines that begin with a space stay as they are: commands to
        copy.)"""
        try:
            width = max(os.get_terminal_size(1).columns, 20)
        except OSError:
            width = 100
        try:
            for line in lines:
                print(line if len(line) < width or line[:1] == " "
                      else textwrap.fill(line, width - 1, break_long_words=False, break_on_hyphens=False), flush=True)
        except OSError:
            self.gone = True
            # (What's still buffered would make Python itself fail at the end.)
            os.dup2(os.open(os.devnull, os.O_WRONLY), 1)

    def closed(self):
        """The window?"""
        try:
            termios.tcgetattr(1)
        except termios.error as e:
            self.gone |= e.args[0] == errno.EIO
        return self.gone

    def notify(self, title, text, urgent=True):
        answer("notify-send", "-a", "felineOS", "-u", "critical" if urgent else "normal", title,
               html.escape(text, False), limit=10)

    def unless_stopped(self, do):
        """What do() returns, None = the user pressed Ctrl+C. (Only this can be stopped with it.)"""
        before = signal.signal(signal.SIGINT, signal.default_int_handler)
        try:
            return do()
        except KeyboardInterrupt:
            self.say("")
            return None
        finally:
            signal.signal(signal.SIGINT, before)

    def ask(self, question):
        """Enter, Ctrl+C, a closed window and no terminal at all mean no."""
        def answered():
            try:
                termios.tcflush(0, termios.TCIFLUSH)   # typed before the question: not an answer
                return input(question + " [y/N] ").strip().lower().startswith("y")
            except (EOFError, OSError, termios.error, UnicodeError):
                self.say("")
                return False
        return bool(self.unless_stopped(answered))

    # -- before an update, and after it

    def news(self):
        """(0: none, 10: some, 11: some need a step by hand, else: can't tell; the text)"""
        return answer("/usr/bin/felineos-update", "news")[:2]

    def safety(self):
        """(0: today's updates work, 20: they don't, else: can't tell; the text)"""
        code, text, errors = answer("/usr/bin/felineos-update", "safety")
        return code, text or errors

    def no_snapshot(self, hooks):
        """Why there can't be a snapshot before the update, "" = there can, None = the user turned them off. (snap-pac
        only tries when pacman has already started, and then the update goes on without one. So this looks before.)"""
        if hooks is not None and SNAPSHOT_HOOK not in hooks:
            return None
        try:
            names = [l.split("=", 1)[1].strip("\"' ").split() for l in load("/etc/conf.d/snapper").decode().splitlines()
                     if re.match("SNAPPER_CONFIGS.*=", l)]
            if not names:
                return "/etc/conf.d/snapper is damaged"
            wanted = configparser.ConfigParser()   # (as in snap-pac)
            wanted["root"] = {"snapshot": "True"}
            wanted.read("/etc/snap-pac.ini")
            if "root" not in names[0] or not wanted.getboolean("root", "snapshot"):
                return None
        except (OSError, ValueError, configparser.Error) as e:
            return "its settings can't be read: " + clean(str(e).replace("\n", " "))[:200]
        space = os.statvfs("/")
        if space.f_bavail * space.f_frsize < SPACE:
            return f"only {space.f_bavail * space.f_frsize >> 20} MB are free on the disk"
        code, _, errors = answer("snapper", "-c", "root", "list", "--disable-used-space", limit=30)
        # (Who may use snapper is its own setting, and pacman's root always may.)
        return ("" if not code or "No permissions" in errors
                else clean((errors.strip().splitlines() or ["snapper doesn't work"])[0])[:200])

    def programs(self):
        """Which ones can't start, "" = all can, None = can't tell."""
        code, text, _ = answer("felineos-check-libs", limit=600)   # (it reads every program)
        broken = [clean(line)[:LONG] for line in text.splitlines() if line.startswith("  /")]
        if len(broken) > MANY:
            broken[MANY - 1:] = [f"… and {len(broken) - MANY + 1} more"]
        return "" if not code and text else "\n".join(broken) or None if code == 1 else None

    def script(self, name):
        """The text of a package's install script."""
        conf, _ = settings()
        for path, (package, _) in entries(conf["DBPath"][0].rstrip("/")).items() if conf else ():
            if package == name:
                try:
                    return load(path + "/install").decode(errors="replace")
                except OSError:
                    break
        return ""

    def triggers(self, hook, names):
        """Which of these packages make that hook run? All of them, if that can't be told."""
        conf, _ = settings()
        found, text = set(), ""
        for folder in ("/usr/share/libalpm/hooks", *conf.get("HookDir", ())) if conf else ():
            try:
                text = load(os.path.join(folder, hook)).decode(errors="replace")
            except OSError:
                pass
        places = {name: path for path, (name, _) in entries(conf["DBPath"][0].rstrip("/")).items()} if conf else {}
        for trigger in text.split("[Trigger]")[1:]:
            trigger = trigger.split("[Action]")[0]
            targets = re.findall(r"^\s*Target\s*=\s*(\S.*?)\s*$", trigger, re.M)
            if not targets:
                continue
            some = re.compile("|".join(fnmatch.translate(t.lstrip("!")) for t in targets)).match
            def fits(item):   # (the last one that fits decides, "!" = not)
                return (some(item)
                        and next(t[0] != "!" for t in reversed(targets) if fnmatch.fnmatchcase(item, t.lstrip("!"))))
            for name in names:
                items = [name]
                if not re.search(r"^\s*Type\s*=\s*Package\s*$", trigger, re.M):
                    try:
                        items = load(places[name] + "/files").decode(errors="replace").split("\n\n")[0].split("\n")[1:]
                    except (OSError, KeyError):
                        return names
                if any(map(fits, items)):
                    found.add(name)
        return sorted(found) or names

    def new_kernel(self):
        """Is the running one gone?"""
        return not os.path.isdir("/usr/lib/modules/" + os.uname().release)

    def sync(self):
        os.sync()

    def session(self, names, repair, unsafe, watcher):
        """The update itself: `sudo pacman -Syu -- names`. repair: root's part has to remove an old lock and complete
        damaged entries before. unsafe: without a snapshot. Returns the exit code. One terminal for all of its output
        keeps that in order (its questions go to stderr, the package list to stdout), and closing the window doesn't
        reach it: this goes on reading until pacman is done."""
        command = ["sudo", *["SNAP_PAC_SKIP=y"] * unsafe,
                   *(["python3", "-I", ROOT_PART] if repair else ["pacman", "-Syu"]), "--", *names]
        gone = []
        signal.signal(signal.SIGHUP, lambda *_: gone.append(1))
        master, slave = os.openpty()
        try:
            old = termios.tcgetattr(0)
            keys = [*old[:6], list(old[6])]
            keys[6][termios.VKILL], keys[6][termios.VEOF] = b"\x15", b"\x04"   # (sent below)
            termios.tcsetattr(slave, termios.TCSANOW, keys)
        except (termios.error, OSError):
            old = None

        def resize(*_):
            try:
                size = array.array("H", [0] * 4)
                fcntl.ioctl(1, termios.TIOCGWINSZ, size)
                fcntl.ioctl(master, termios.TIOCSWINSZ, size)
            except OSError:
                pass
        resize()
        signal.signal(signal.SIGWINCH, resize)

        def send(keys):
            try:
                os.write(master, keys)
            except OSError:   # it has just ended, or nobody reads them (then there's no use in waiting)
                pass

        pid = os.fork()
        if pid == 0:
            try:
                for s in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM, signal.SIGPIPE, signal.SIGWINCH):
                    signal.signal(s, signal.SIG_DFL)
                os.close(master)
                os.login_tty(slave)
                os.execvpe(command[0], command, {**os.environ, "LC_ALL": "C.UTF-8"})
            except BaseException as e:
                os.write(2, f"error: {command[0]}: {e}\r\n".encode())
            os._exit(127)
        os.close(slave)
        os.set_blocking(master, False)
        status, silent, awake, last, told = None, False, None, time.monotonic(), False
        try:
            if old:
                # Keys go through as they are: the inner terminal handles them (Ctrl+C, no echo while sudo asks for the
                # password).
                try:
                    tty.setraw(0, termios.TCSAFLUSH)
                except (termios.error, OSError):   # the window has just been closed
                    gone.append(1)
            while True:
                ready = select.select([master] if silent else [master, 0], [], [], 0 if status is not None else 1)[0]
                if master in ready:
                    try:
                        data = os.read(master, 65536)
                    except BlockingIOError:
                        continue
                    except OSError:   # everything in it has ended
                        data = b""
                    if not data:
                        break
                    watcher.feed(data)
                    if clean(data.decode(errors="replace")):   # (not the echo of the keys sent below)
                        last = time.monotonic()
                    if watcher.phase and not awake:
                        awake = stay_awake()
                    try:
                        while data and not gone:
                            data = data[os.write(1, data):]
                    except OSError:
                        gone.append(1)
                if 0 in ready:
                    try:
                        keys = os.read(0, 4096)
                    except OSError:
                        keys = b""
                    if keys:
                        # No Ctrl+Z, Ctrl+\ and Ctrl+S: there's no shell here to continue pacman from, and nothing may
                        # kill or stop it.
                        send(keys.translate(None, b"\x1a\x1c\x13"))
                    else:   # the end of the input: nobody can answer. In a terminal: the window was closed
                        silent = True
                        gone += [1] * bool(old)
                if gone:
                    silent = self.gone = True
                    if not told and time.monotonic() - last > QUIET:
                        told = True
                        self.notify("Don't turn off the computer",
                                    f"The update has gone quiet. It's still busy with: {watcher.step}")
                if silent and not ready:
                    # Nobody can answer anymore: "end of input" makes sudo give up and pacman take a no (first Ctrl+U:
                    # it would also submit a "y" that was typed without Enter). Again and again, because both throw away
                    # what was typed before their question. It does nothing to an update that's already going on.
                    send(b"\x15\x04")
                if status is not None and not ready:
                    break
                if status is None:
                    done, st = os.waitpid(pid, os.WNOHANG)
                    status = st if done else None
        finally:
            if old:
                try:
                    termios.tcsetattr(0, termios.TCSADRAIN, old)
                except termios.error:
                    pass
            signal.signal(signal.SIGWINCH, signal.SIG_DFL)
            signal.signal(signal.SIGHUP, signal.SIG_IGN)
        if status is None:
            status = os.waitpid(pid, 0)[1]
        if awake:
            awake.stdin.close()
        os.close(master)
        watcher.feed(b"\n")
        return os.waitstatus_to_exitcode(status)

# ---- The update

NOT_YET = {"phase": 0, "went": False, "why": "", "reason": "", "completed": False, "changed": False, "failed": {},
           "ran": [], "said": [], "programs": None, "skipped": [], "restart": False, "unlogged": False, "unsaved": ""}

def agreed(pc, f, s):
    """What the user has to know, or to do, before it begins. Returns (when the news was fetched, "" = it couldn't be;
    why there can't be a snapshot, see no_snapshot()), None = the user doesn't want to update now."""
    def anyway(*lines):
        pc.say(*lines, *["But this system isn't whole now: not repairing it is the bigger risk."] * s["danger"])
        return pc.ask("Update anyway?")

    if s["unmounted"]:
        pc.say("A new kernel would land in the wrong place. Mount this first:",
               *("  sudo mount " + m for m in s["unmounted"]))
        if not pc.ask("Update anyway?"):
            return None
    fetched = datetime.now().astimezone().isoformat(timespec="seconds")
    code, text = pc.news()
    if code in (10, 11):
        pc.say("Arch Linux news since your last update:", "", *text.splitlines(), "")
    elif code:
        pc.say("(Arch's news couldn't be checked: offline?)", "")
        fetched = ""   # (what's new now has to be shown the next time)
    if code == 11:
        pc.say("One of these needs MANUAL INTERVENTION: open its link and read it before updating. It says what to do "
               "(often: nothing, or one "
               "command before or after the update).")
        if not pc.ask("Read it and want to update now?"):
            return None
    code, text = pc.safety()
    pc.say(*text.splitlines(), "")
    if code == 20 and not anyway("Updating now may break something; the fix usually follows within hours."):
        return None
    no_snapshot, can = pc.no_snapshot(f["hooks"]), "can"
    if no_snapshot == "" and s["note"].get("unsnapped"):   # (so this time pacman does without it, see session())
        no_snapshot, can = "snap-pac stopped the last update", "will"
    if no_snapshot is None:
        pc.say("(Snapshots are turned off, so this update can't be undone.)", "")
    elif (no_snapshot
          and not anyway(f"No snapshot {can} be made before this update: {no_snapshot}.",
                         "Without one, the update can't be undone.")):
        return None
    return fetched, no_snapshot

def run(pc):
    """One update, from the lock to the verdict. pc: a Computer. Returns the exit code."""
    def stop(s, **why):
        told = tell(s, {**NOT_YET, **why})
        pc.say("", *told["lines"])
        return told["code"]

    pc.lock(True)
    s = decide(f := pc.facts())
    if s["targets"] or s["stuck"]:
        pc.say("Something of an earlier update is still open: checking what the package servers have for it…", "")
        s = decide(f := pc.facts(fetch=True))
    if s["level"] in NEUTRAL:
        pc.say(*tell(s)["lines"])
        return 1
    if s["note"] is None:   # (without the list of packages nobody could tell afterwards how it went)
        return stop(s, reason="Ask for help with the message below.")
    if "pacman" in s["doubts"]:
        return stop(s, why="broken")
    if s["unread"]:
        pc.say("How the last update went (its window was closed):", *("- " + x for x in s["unread"]), "")
    if told := left(s) + known(s):
        pc.say("Before this update:", *told, "")
    if (s["unread"] or s["no_undo"]) and not pc.closed():   # now the user knows
        s = decide({**f, "note": {**s["note"], "unread": [], **({"told": s["no_undo"]} if s["no_undo"] else {})}})
        pc.save(s["note"])
    targets = [n for n in s["targets"] if n not in s["resting"]]
    if targets:
        pc.say("To repair that, it also installs these packages: " + listed(targets), "")
    if s["resting"]:
        pc.say("Left out, because pacman refused to install them the last time: " + listed(s["resting"]), "")

    go = pc.unless_stopped(lambda: agreed(pc, f, s))
    if not go:
        return stop(s, why="declined")
    fetched, no_snapshot = go

    # From here on it's remembered that an update is going on, whatever stops it.
    watcher, was = Watcher(), {**f["damaged"], **{n: p["date"] for n, p in f["packages"].items()}}
    mark = {"when": pc.now(), "after": None if f["log"] is None else newest(runs(f["log"])), "had": sorted(was)}
    if failed := pc.save({**s["note"], "running": mark}):
        why, command = pc.repair()
        return stop(s, reason=f"How it goes has to be remembered, and that can't be saved: {failed}. {why}",
                    said=["  " + command])
    code = pc.session(targets, f["lock"] is not None or bool(f["damaged"]), bool(no_snapshot), watcher)
    pc.sync()

    f = left_behind({**pc.facts(), "temporary": "", "busy": []}, code, mark, watcher.lines, f["lock"])
    how = {**NOT_YET, **judge(code, watcher.lines, f["log"], mark, pc.script, pc.triggers, {**s["steps"], **s["help"]}),
           "targets": targets}
    if how["went"]:
        how["skipped"], how["restart"] = f["waiting"], pc.new_kernel()
        # (Failed steps that were in the note are forgotten with it, so that isn't a plain "Done". But without the log,
        # everything installed since is installed again.)
        gone = {what: why for what, why in s["doubts"].items() if what in ("note", "no note")}
        how["said"] += known({**s, "doubts": gone, "programs": "", "no_undo": 0})
    if how["went"] or how["phase"] == 2:
        # Arch sometimes publishes a new library before the programs rebuilt for it (2026-12-07: fuzzel, i.e. every
        # felineOS menu).
        pc.say("", "Checking that every program can still start…")
        how["programs"] = pc.programs()
    if how["phase"] == 3:
        pc.fetched(fetched)
    after = decide(f)
    if after["note"] is not None:
        after = decide({**f, "note": conclude(s, was, f, how)})
        # (Not about what this PC may need to start, nor about what hasn't been tried: pacman refused the whole update,
        # or it was left out.)
        if (how["fair"] and how["why"] not in ("refused", "keys") and after["level"] in ("open", "step")
            and not (repairable(after) or after["damaged"] or after["danger"] or after["resting"])):
            pc.say("", *left(after), "Another click can't repair that.")
            if pc.ask("Stop reminding you about it?"):
                how["said"] += ["Left as it is: " + x for x in left(after)]
                after = decide({**f, "note": forget(after)})
        if failed := pc.save(after["note"]):   # then what's saved is still that nobody saw its end
            how["unsaved"], after = failed, decide({**f, "note": {**s["note"], "running": mark}})
    told = tell(after, how)
    pc.say("", *told["lines"])
    if pc.closed():
        if told["about"] and after["note"] is not None:
            pc.save({**after["note"], "unread": told["about"]})
        pc.notify(told["title"], told["text"], told["code"] != 0)
    return told["code"]

def look(pc):
    """The state now. That changes nothing, except that it writes down what the facts show: pacman's log and lock don't
    stay forever."""
    pc.lock(False)
    f = pc.facts(full=False)
    s = decide(f)
    if s["level"] in OPEN:
        f = pc.facts()
        s = decide(f)
    if s["note"] is not None and f["note"] not in (None, s["note"]) and pc.lock(True):
        pc.save(s["note"])
    return s

def give_up(pc):
    """The user doesn't want to be reminded anymore. Returns the exit code."""
    pc.lock(True)
    f = pc.facts()
    s = decide(f)
    if s["level"] in NEUTRAL:
        pc.say(tell(s)["text"])
        return 1
    if s["note"] is None:
        pc.say(*known(s))
        return 3
    after = decide({**f, "note": forget(s)})
    if {**after, "note": 0} == {**s, "note": 0}:
        pc.say(*left(s), *known(s), "There's nothing to forget." if s["level"] == "ok" else "This can't be forgotten.",
               *advice(s) * (s["level"] in OPEN))
        return tell(s)["code"]
    pc.say(*s["unread"], *left(s), *known(s),
           "This PC may not start again until that's repaired, and this repairs nothing. Only say yes if you have "
           "repaired it yourself." if s["danger"] else
           "Once it's fixed (or if you don't need it), the reminder can stop.")
    if not pc.ask("Stop reminding you about it?"):
        return tell(s)["code"]
    if failed := pc.save(after["note"]):
        pc.say(f"That can't be saved: {failed}")
        return 3
    pc.say("The reminder is off." if after["level"] == "ok" else "The reminder is off, but not for this:", *left(after),
           *known(after), *advice(after) * (after["level"] in OPEN))
    return tell(after)["code"]

def waybar(code, text, s):
    """The bar button. code, text: from `felineos-update list` (0 = there are updates, 2 = there are none). The text's
    first line is what felineOS's test of today's updates found, "" = nothing."""
    problem, *updates = html.escape(text, False).split("\n")
    updates = [l for l in updates if l]
    if code == 0:
        about = (f"{len(updates)} update{'s' * (len(updates) != 1)} (click to install):\n"
                 + "\n".join(updates[:20] + [f"… and {len(updates) - 20} more"] * (len(updates) > 20)))
        about += f"\n\n⚠ felineOS's test of today's updates found a problem:\n{problem}" if problem else ""
    else:
        problem, about = ("", "Up to date" if code == 2
                          else "Couldn't check for updates (offline?)\nClick to update anyway")
    kind = "warning" if problem else {0: "pending", 2: "updated"}.get(code, "unknown")
    if bar := tell(s)["bar"]:
        kind, about = "warning", html.escape(bar, False) + (f"\n\n{about}" if code != 2 else "")
    return {"text": f"󰮯 {len(updates)}" if code == 0 else "󰮯", "tooltip": about, "class": kind}

def main(command, *rest):
    for s in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):   # nothing may stop it in the middle of an update
        signal.signal(s, signal.SIG_IGN)
    pc = Computer()
    if command == "run":
        return run(pc)
    if command == "forget":
        return give_up(pc)
    s = look(pc)
    if command == "state":
        print(json.dumps({k: list(v) if k == "doubts" else v for k, v in s.items()}))
        return {"ok": 0, "unsure": 3}.get(s["level"], 2)
    print(json.dumps(waybar(int(rest[0]), sys.stdin.read(), s), ensure_ascii=False))
    return 0

if __name__ == "__main__":
    os.umask(0o022)   # whoever starts this: others may read what it makes (the lock, say), but not write to it
    # (Not 0 to 3 themselves: Python has its own uses for some of them.)
    sys.exit(10 + main(*sys.argv[1:]))
# (`felineos-update` looks for the next line: no part may be cut off or from another version.)
# felineos-update, part 2 of 3, version 1: the last line.
