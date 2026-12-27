#!/usr/bin/env python3
"""Root's part of felineos-update: makes pacman work again after it was killed, then becomes pacman.

    sudo python3 -I /usr/lib/felineos/update_root.py -- [packages to install again]

A killed pacman leaves its lock behind, and sometimes an entry in its list of installed packages that
it was still writing. It refuses to work with either of them. This removes the lock if nobody uses it,
and completes the entries: which files belong to such a package is also known from other places. No
entry is deleted and no file of the system is touched, so after that pacman itself can install these
packages again, with all its own checks.

It believes nothing but root's own files: the names it's given only go on to pacman.
(update.py uses the first part of this file too: what a damaged entry is must mean the same in both.)
"""
import errno, glob, gzip, os, re, stat, subprocess, sys, tempfile, zlib

# The description of an entry that was completed here, until its package is installed again.
MARK = "Its installation was cut off: it has to be installed again (entry completed by felineos-update)"
BUSY, NO_LIST, FAILED, NOT_NOW = 20, 21, 22, 23   # exit codes of its own, else it's pacman's
# Of a package: what makepkg allows, and what fits into the name of its folder.
NAME = re.compile(r"[a-zA-Z0-9@_+][a-zA-Z0-9@._+-]{0,250}")

def load(path, limit=1 << 28):
    """What's in a normal file. (Reading a pipe or a device could take forever.)"""
    with open(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC), "rb") as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise OSError(errno.EINVAL, "not a normal file", path)
        data = f.read(limit + 1)
    if len(data) > limit:
        raise OSError(errno.EFBIG, "too big", path)
    return data

# ---- pacman's list of installed packages: a folder NAME-VERSION-RELEASE for each

def entries(db):
    """{path: (package, version)}. (Only what can be a package's name: that ends up in the note and in commands.)"""
    found = {}
    for e in os.scandir(db + "/local"):   # (there's a normal file too: ALPM_DB_VERSION)
        parts = e.name.rsplit("-", 2)
        if len(parts) == 3 and NAME.fullmatch(parts[0]) and all(parts) and e.is_dir():
            found[e.path] = parts[0], parts[1] + "-" + parts[2]
    return found

def sections(text):
    """{"%NAME%": [its lines], ...}: both files of an entry look like that, with a blank line after each part."""
    return {key: lines for key, *lines in (part.split("\n") for part in text.split("\n\n"))}

def described(text, name, version):
    """What an entry's desc says about this package, None = it isn't whole."""
    about = sections(text)
    date = about.get("%INSTALLDATE%") or [""]
    return about if text.endswith("\n\n") and about.get("%NAME%") == [name] and about.get("%VERSION%") == [version] \
        and re.fullmatch("[0-9]{1,15}", date[0]) else None

def read_entry(path, name, version):
    """What pacman wrote down about this package, None = it was stopped in the middle of that."""
    try:
        text = load(path + "/desc").decode("utf-8", "surrogateescape")
        files = os.open(path + "/files", os.O_RDONLY | os.O_NONBLOCK | os.O_CLOEXEC)
    except FileNotFoundError:
        return None
    try:
        size = os.fstat(files).st_size
        whole = size > 1 and os.pread(files, 2, size - 2) == b"\n\n"
    finally:
        os.close(files)
    about = described(text, name, version)
    if about is None:
        return None
    # A package without any files has nothing in there. (After a power cut that can also mean: lost.)
    if not whole and (size or about.get("%SIZE%", ["0"]) != ["0"] or about.get("%DESC%") == [MARK]):
        return None
    return about

def roots_own():
    """The processes that root has started: nobody else can make pacman's lock. Everybody can give his own ones any
    name, any number of open files and command lines without an end: so nothing else of those is even looked at. (The
    real user counts: whoever starts su, say under another name, has root's rights in the other numbers.)"""
    for path in glob.iglob("/proc/[0-9]*"):
        try:
            with open(path + "/status", "rb") as f:   # (as text, a "\r" in the program's name would begin a new line)
                if re.search(rb"^Uid:\t0\t", f.read(4096), re.M):
                    yield path
        except OSError:
            pass

def package_tools():
    """Programs that may be installing something now. (checkupdates' pacman works on a list of its own: --dbpath.)"""
    tools = {"pacman", "pacstrap", "pacman-db-upgrade", "makepkg", "yay", "paru", "pikaur", "trizen", "aura", "pamac",
             "pamac-daemon", "pamac-manager", "pamac-installer", "packagekitd", "octopi", "octopi-helper",
             "octopi-sudo", "topgrade"}
    known, found = {name[:15] for name in tools}, set()   # (the kernel keeps 15 characters)
    for path in roots_own():
        try:
            with open(path + "/comm") as comm, open(path + "/cmdline", errors="replace") as cmdline:
                name, args = comm.read(64).strip(), cmdline.read(65536).split("\0")
        except (OSError, ValueError):
            continue
        if name in known and args != [""] and not any(a.startswith("--dbpath") for a in args):
            found.add(name)
    return sorted(found)

# ---- Which files does a package have? As bytes: a file's name can be anything.

def own_files(names):
    """The names in a whole package without those about the package itself: these begin with a dot. None = that's no
    whole package."""
    files = sorted({n for n in names if n and n[:1] != b"." and b"\n" not in n})
    return files if files or b".PKGINFO" in names else None   # (some really have none: base, for example)

def in_mtree(path):
    """As the entry's own list has them."""
    try:
        text = gzip.decompress(load(path + "/mtree"))
    except (OSError, EOFError, zlib.error):
        return None
    normal, names = b"file", []
    for line in text.split(b"\n"):
        name, _, rest = line.partition(b" ")
        kind = re.search(rb"(?:^| )type=(\w+)", rest)
        if name == b"/set" and kind:
            normal = kind[1]
        elif name[:2] == b"./":
            name = re.sub(rb"\\([0-3][0-7]{2})", lambda m: bytes([int(m[1], 8)]), name[2:])
            names.append(name + (b"/" if (kind[1] if kind else normal) == b"dir" else b""))
    return own_files(names)

def in_package(path):
    """As a downloaded package has them. (Only for one whose signature has been checked: files that aren't really from
    it would be deleted when it's updated.)"""
    escapes = dict(zip(b"abfnrtv", b"\a\b\f\n\r\t\v"))
    r = subprocess.run(["bsdtar", "-tf", path], stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                       stderr=subprocess.DEVNULL, env={**os.environ, "LC_ALL": "C.UTF-8"})
    files = own_files([re.sub(rb"\\([0-3][0-7]{2}|.)",
                              lambda m: bytes([int(m[1], 8) if len(m[1]) == 3 else escapes.get(m[1][0], m[1][0])]), n)
                       for n in r.stdout.split(b"\n")])
    return files if r.returncode == 0 else None

def accepted(keys, path):
    """Which package is in this file? [name, version], or [] if pacman wouldn't install it: it leaves those that it has
    refused in the cache. Only pacman itself can tell: `pacman-key --verify` also says yes to a key that's revoked, or
    that nobody trusts. (-p: it only checks and prints. And without any settings it demands a signature by a trusted
    key, whatever the ones of this PC say.)"""
    with tempfile.TemporaryDirectory() as own:   # (it won't do this with the damaged entry either)
        r = subprocess.run(["pacman", "--config", "/dev/null", "--dbpath", own, "--gpgdir", keys, "--logfile",
                            "/dev/null", "--noconfirm", "--ask", "64", "-Uddp", "--print-format", "%n %v", "--", path],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    return r.stdout.decode(errors="replace").split() if r.returncode == 0 else []

def in_cache(keys, folders, name, version):
    """From the cache, if pacman takes it for that package."""
    for folder in folders:
        for file in sorted(os.listdir(folder)) if os.path.isdir(folder) else ():
            path = os.path.join(folder, file)
            if (re.fullmatch(re.escape(f"{name}-{version}-") + r"[^-]+\.pkg\.tar(\.\w+)?", file)
                and accepted(keys, path) == [name, version]):
                files = in_package(path)
                if files is not None:
                    return files
    return None

def in_sources(db, folders, name, version):
    """From the package sources, if they have exactly this version: pacman checks it, also one that's in the cache
    already. Returns (the files, does it make sense to try that again later?)"""
    with tempfile.TemporaryDirectory() as own:   # pacman won't do this with the damaged entry: a list without any
        os.mkdir(own + "/local")
        os.symlink(db + "/sync", own + "/sync")
        # (It takes no new keys: that's a question of its own, and --noconfirm would say yes to it.)
        pacman = ["pacman", "--dbpath", own, "--logfile", "/dev/null", "--noconfirm", "--ask", "64"]
        r = subprocess.run([*pacman, "-Sddp", "--print-format", "%n %v %f", "--", name], stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE)
        found = r.stdout.decode(errors="replace").split()
        if found[:2] != [name, version] or len(found) != 3:
            return None, False
        for _ in range(2):   # (a damaged file in the cache is only deleted by the first)
            if subprocess.run([*pacman, "-Swdd", "--", name], stdin=subprocess.DEVNULL).returncode == 0:
                path = next(filter(os.path.isfile, (f"{d}/{os.path.basename(found[2])}" for d in folders)), None)
                return path and in_package(path), False
    return None, True

def removed(log, name, version):
    """Is that the last thing pacman's log says about it? Then it was stopped while it deleted the entry: the files were
    already gone."""
    try:
        text = load(log).decode(errors="replace")
    except OSError:
        return False
    lines = re.findall(r"^\[[^]\n]+\] \[ALPM\] (installed|upgraded|downgraded|reinstalled|removed) "
                       + re.escape(name) + r" \((.*)\)$", text, re.M)
    return lines[-1:] == [("removed", version)]

# ---- Making it work again

def stop(code, why):
    print(f"error: {why} No package was changed.", file=sys.stderr)
    sys.exit(code)

def free(lock):
    """Removes a lock that was left behind."""
    try:
        st = os.stat(lock)
    except FileNotFoundError:
        return
    tools = package_tools()
    if tools:
        stop(BUSY, f"another program is installing or updating now ({', '.join(tools)}).")
    # pacman and everything based on its library keep the file open as long as they need it.
    for fd in (fd for path in roots_own() for fd in glob.iglob(path + "/fd/*")):
        try:
            used = os.readlink(fd).endswith("/" + os.path.basename(lock)) and os.path.samestat(os.stat(fd), st)
        except OSError:
            continue
        if used:
            stop(BUSY, f"another program is still using pacman's lock (process {fd.split('/')[2]}).")
    try:
        now = os.stat(lock)   # (a new one can have the old one's number)
        if os.path.samestat(now, st) and now.st_mtime_ns == st.st_mtime_ns:
            os.unlink(lock)
    except FileNotFoundError:
        pass

def write(path, data):
    """All of it or nothing, whenever the power goes."""
    try:
        os.unlink(path + ".new")   # left behind
    except FileNotFoundError:
        pass
    with open(os.open(path + ".new", os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC, 0o644), "wb") as f:
        os.fchmod(f.fileno(), 0o644)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
    os.rename(path + ".new", path)
    folder = os.open(os.path.dirname(path), os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    os.fsync(folder)
    os.close(folder)

def complete(db, caches, log, keys):
    """Completes every damaged entry, or none if one can't be."""
    damaged, others = {}, set()
    for path, (name, version) in entries(db).items():
        if read_entry(path, name, version) is None:
            damaged[path] = name, version
    for path in set(entries(db)) - set(damaged):   # (two packages never share a file, only folders)
        others.update(f for f in load(path + "/files").split(b"\n\n")[0].split(b"\n") if f[-1:] != b"/")
    lists = {}
    for path, (name, version) in damaged.items():
        files, again = in_mtree(path), False
        if files is None:
            files = in_cache(keys, caches, name, version)
        if files is None:
            files, again = in_sources(db, caches, name, version)
        if files is None and removed(log, name, version):
            files = []
        if files is None and again:
            stop(NOT_NOW, f"pacman was stopped while it was installing {name} {version}, and which files belong to it "
                          "has to come from the package servers. That didn't work now (see above): try again later.")
        if files is None:
            stop(NO_LIST, f"pacman was stopped while it was installing {name} {version}, and nothing tells which files "
                          "belong to it. Undo (in the felineOS panel) goes back to a snapshot from before that.")
        lists[path] = [f for f in files if f not in others]
    for path, (name, version) in damaged.items():
        # The time of the accident: pacman's log tells by it which update that was.
        when = os.stat(path)
        try:
            desc = load(path + "/desc").decode("utf-8", "surrogateescape")
        except FileNotFoundError:
            desc = ""
        about = described(desc, name, version) or {"%NAME%": [name], "%VERSION%": [version],
                                                   "%INSTALLDATE%": [str(max(int(when.st_mtime), 0))]}
        about["%DESC%"] = [MARK]
        # The mark first: pacman may have written a whole desc already, and with the files it would look finished.
        write(path + "/desc",
              "".join("\n".join([key, *lines, "", ""]) for key, lines in about.items()
                      if key).encode("utf-8", "surrogateescape"))
        os.utime(path, ns=(when.st_atime_ns, when.st_mtime_ns))
        write(path + "/files", b"\n".join([b"%FILES%", *lists[path], b"", b""]))
        os.utime(path, ns=(when.st_atime_ns, when.st_mtime_ns))
        print(f"Completed pacman's entry of {name} {version}: its installation was cut off.", flush=True)
    os.sync()

def main(names):
    if not all(map(NAME.fullmatch, names)):
        stop(FAILED, "that's not the name of a package.")
    settings = {}
    conf = subprocess.run(["pacman-conf", "DBPath", "CacheDir", "LogFile", "GPGDir"], stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE)
    for line in os.fsdecode(conf.stdout).splitlines():
        key, _, value = line.partition(" = ")
        settings.setdefault(key, []).append(value)
    if conf.returncode or "DBPath" not in settings:
        stop(FAILED, "pacman's settings can't be read.")
    db = settings["DBPath"][0].rstrip("/")
    lock = db + "/db.lck"
    free(lock)
    if any(read_entry(path, *package) is None for path, package in entries(db).items()):
        try:
            held = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_CLOEXEC, 0)
        except FileExistsError:
            stop(BUSY, "another program has just started installing.")
        try:
            complete(db, settings.get("CacheDir", []), settings.get("LogFile", [""])[0],
                     settings.get("GPGDir", ["/etc/pacman.d/gnupg"])[0])
        finally:
            os.unlink(lock)
            os.close(held)
    # (This is how the updater finds its own updates in pacman's log.)
    os.execvp("pacman", ["pacman", "-Syu", "--", *names])

if __name__ == "__main__":
    # sudo and pkexec can pass on the caller's: then everybody could write to what pacman downloads, or only root could
    # read it. And his own folders could come first when programs are started.
    os.umask(0o022)
    os.environ["PATH"] = "/usr/bin"
    try:
        if sys.argv[1:2] != ["--"]:
            sys.exit(__doc__)
        main(sys.argv[2:])
    except KeyboardInterrupt:
        sys.exit(130)
    except OSError as e:
        stop(FAILED, f"{e.filename or 'pacman'}: {e.strerror}.")
# (`felineos-update` looks for the next line: no part may be cut off or from another version.)
# felineos-update, part 3 of 3, version 1: the last line.
