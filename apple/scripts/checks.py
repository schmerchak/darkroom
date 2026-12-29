"""what switch-check, grid-check and add-check share: the start, the app's
automation channel, the waits, and the end"""
import contextlib, json, os, re, shutil, signal, subprocess, sys, time, traceback

here = os.path.dirname(os.path.abspath(__file__))
appstate = os.path.join(here, "appstate")
DOMAIN = "local.darktable.darkroom"
failures, count = [], 0


def keep_prefs():
    """the app writes the user's preferences: all of them are put back at the end"""
    if "PREFERENCES_KEPT" not in os.environ:
        os.execv(os.path.join(here, "keep-prefs"), ["keep-prefs", os.path.abspath(sys.argv[0]), *sys.argv[1:]])


def begin(known, apart=False):
    """the photo and the parts asked for. `apart`: several parts run one after
    the other, each as if named alone, so that none finds what another left
    open, chosen or in the library"""
    parts = sys.argv[2:] or known
    if len(sys.argv) < 2 or not os.path.isfile(sys.argv[1]) or not set(parts) <= set(known):
        sys.exit(f"usage: {sys.argv[0]} <image> [{'] ['.join(known)}]")
    if apart and len(parts) > 1:
        each(parts)
    keep_prefs()
    return sys.argv[1], parts


def each(parts):
    global count
    # stopped, it stops the part, which cleans up. a control-C goes to both
    signal.signal(signal.SIGTERM, lambda *_: (r.terminate(), r.wait(), sys.exit(143)))
    wrong = 0
    for part in parts:
        r = subprocess.Popen([os.path.abspath(sys.argv[0]), sys.argv[1], part], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        *told, last = r.communicate()[0].splitlines() or [""]
        ended = re.fullmatch(r"\w+: (\d+) states, (\d+) wrong", last)
        count += int(ended[1]) if ended else 0
        if r.returncode or not ended:
            wrong += max(int(ended[2]) if ended else 0, 1)
            print("\n".join([f"in {part}:", *told, *([] if ended else [last])]), flush=True)
    finish(wrong)


def finish(wrong):
    print(f"{'FAILED' if wrong else 'PASSED'}: {count} states, {wrong} wrong")
    sys.exit(bool(wrong))


@contextlib.contextmanager
def checked(work, *also):
    """what is done in here ends with the app stopped, `also` called, the folder
    `work` gone, and the failures told. a check that cannot go on is one"""
    try:
        yield
    except Exception as e:
        failures.append(str(e) if isinstance(e, Stopped) else traceback.format_exc())
    finally:
        subprocess.run([appstate, "kill"], capture_output=True)
        for act in also:
            act()
        shutil.rmtree(work, ignore_errors=True)
        if failures:
            seed = [f"SEED={os.environ['SEED']}"] if "SEED" in os.environ else []
            print("\n".join(failures + seed))
    finish(len(failures))


class Stopped(Exception):
    pass


def run(*args, timeout=None):
    try:
        r = subprocess.run([appstate, *args], capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired:
        raise Stopped(f"STOPPED at {' '.join(args)}: no answer in {timeout} s"[:2000])
    if r.returncode:
        raise Stopped(f"STOPPED at {' '.join(args)}: {r.stdout}{r.stderr}"[:2000])
    return r.stdout


def attempt(*args):
    """where the app may refuse: whether it did it"""
    try:
        return subprocess.run([appstate, *args], capture_output=True, timeout=120).returncode == 0
    except subprocess.TimeoutExpired:
        raise Stopped(f"STOPPED at {' '.join(args)}: no answer in 120 s"[:2000])


def channel(cmd, **more):
    return json.loads(run("json", json.dumps({"cmd": cmd, **more}), timeout=60))


def counted():
    global count
    count += 1


def expect(what, got, want):
    counted()
    if got != want:
        failures.append(f"{what}: want {want}, got {got}")


def until(what, ask, want, seconds=30):
    end = time.time() + seconds
    while (got := ask()) != want and time.time() < end:
        time.sleep(0.05)
    expect(what, got, want)


def trouble(what):
    s = channel("state")
    if s.get("alert") or s.get("problem") or s["beeps"]:
        failures.append(f"{what}: {s.get('alert')} {s.get('problem')} beeps {s['beeps']}")


def raised(since):
    """AppKit catches an exception and goes on, but one that went through a Swift
    task leaves the app to crash later: none since then, by the system's log"""
    counted()
    pid = int(channel("state")["pid"])
    log = subprocess.run(["/usr/bin/log", "show", "--style", "compact", "--start", time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(since)),
                          "--predicate", f'processID == {pid} AND (category == "HIExceptions" OR eventMessage CONTAINS "NSInvalidArgumentException")'],
                         capture_output=True, text=True)
    lines = [l for l in log.stdout.splitlines() if f"[{pid}:" in l]
    if log.returncode or lines:
        failures.append(f"exceptions: {len(lines)} lines in the log {log.stderr[:200]}\n" + "\n".join(l[:300] for l in lines[:4]))


def prefer(**values):
    """preferences the app starts with. None: as if never set"""
    for key, value in values.items():
        if value is None:
            subprocess.run(["defaults", "delete", DOMAIN, key], capture_output=True)
        else:
            kind = "-bool" if isinstance(value, bool) else "-string"
            subprocess.run(["defaults", "write", DOMAIN, key, kind, str(value).lower() if kind == "-bool" else value], check=True)


# every section of the sidebar, for `prefer`: the user may have collapsed some
sections_open = {f"sidebarOpen.{name}": True for name in ["library", "ratings", "date", "albums", "folders", "mac"]}


def ends(act):
    """does what ends the app, and waits until its process is gone"""
    pid = int(channel("state")["pid"])
    act(pid)
    end = time.time() + 30
    while time.time() < end:
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.05)
    raise Stopped("the app did not end in 30 s")


def quit_app():
    ends(lambda _: run("quit"))


def kill_app():
    ends(lambda pid: os.kill(pid, signal.SIGKILL))
