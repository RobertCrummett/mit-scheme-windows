"""What the editors' tests (editors.py, sly.py, lsp.py, conjure.py,
geiser.py) share: their checks and how they are counted, the
environment Scheme runs in, starting a Scheme that serves on a port it
writes in a file, and Emacs's side of SWANK and slynk: its reader and
connections that send and read messages as SLIME and SLY do.
"""

import atexit, os, re, signal, socket, subprocess, sys, threading, time, traceback

sys.stdout.reconfigure(errors='backslashreplace')

# ---- The checks ----

class Stopped(Exception):
    """A read that gave up: what it waited for, and how long, with the
    last bytes it had received."""
    def __init__(self, text, received=b''):
        super().__init__(text)
        self.received = received

class Checks:
    """A test script's checks: CHECK(NAME, OK, DETAIL) counts one, and
    prints NAME and DETAIL if it failed."""

    def __init__(self, title):
        self.title = title
        self.passed = 0
        self.failures = []
        self.last = None                # the latest check's name
        self.started = time.time()

    def __call__(self, name, ok, detail=''):
        self.last = name
        if ok:
            self.passed += 1
        else:
            self.failures.append(name)
            print('FAIL  %s: %s' % (name, ascii(detail)[:600]))
            sys.stdout.flush()

    def attempt(self, what, test):
        """Run TEST; if it raises an exception, that is the failed check
        WHAT (a check stopped), which says where the test was, after
        which check, and, when a read gave up, what it waited for and the
        last bytes received.  The processes TEST started end with it."""
        started = len(processes)
        try:
            test()
        except Exception as e:
            frames = traceback.extract_tb(e.__traceback__)
            own = [f for f in frames if os.path.basename(f.filename) != 'common.py']
            f = (own or frames)[-1]
            detail = '%s line %d' % (os.path.basename(f.filename), f.lineno)
            if self.last:
                detail += ', after "%s"' % self.last
            if isinstance(e, Stopped):
                detail += ': %s' % e
                if e.received:
                    detail += '; the last bytes received: %r' % e.received[-200:]
            else:
                detail += ': %s: %s' % (type(e).__name__, e)
            name = what + ' (a check stopped)'
            self.last = name
            self.failures.append(name)
            print('FAIL  %s: %s' % (name, detail))
            sys.stdout.flush()
        finally:
            end_processes(started)

    def finish(self):
        """The summary line; exit status 1 if a check failed."""
        seconds = time.time() - self.started
        if self.failures:
            print('%s: %d checks passed, %d failed (%.0f s)'
                  % (self.title, self.passed, len(self.failures), seconds))
            sys.exit(1)
        print('%s: %d checks passed (%.0f s)' % (self.title, self.passed, seconds))

def arguments():
    """WORK PROGRAM... [--ptytest PTYTEST]: the work folder, the programs
    and the ptytest program, or None."""
    args = sys.argv[1:]
    ptytest = None
    if '--ptytest' in args:
        i = args.index('--ptytest')
        ptytest = args[i + 1]
        del args[i:i + 2]
    return os.path.abspath(args[0]), [os.path.abspath(p) for p in args[1:]], ptytest

def program_name(program):              # mit-scheme or mechanics
    return os.path.basename(program).split('.')[0]

def is_mechanics(program):
    return program_name(program).startswith('mechanics')

# ---- The processes a test starts ----
# Each ends with the test however the test ends: a Scheme left serving
# holds its port, and its folder, until it is killed.  What
# check.attempt ran is killed after it, the rest when the script exits
# (on SIGTERM too).  A script killed outright runs no atexit: on Windows,
# where cmake's TIMEOUT kills so, the script and all it starts are in a
# job that the system ends with it; on Unix a watcher process, told each
# process started and ended, kills those left when its pipe from the
# script closes.
# ptytest's program ends with ptytest.

processes = []                          # those started, perhaps not ended
watcher = None                          # Unix: the pipe to kill_with_script's watcher

def tell_watcher(line):                 # if there is a watcher still reading
    global watcher
    if watcher:
        try:
            watcher.write(line + '\n')
        except OSError:                 # it has gone: the tests go on without it
            watcher = None

def popen(args, **options):
    """subprocess.Popen, for a process that ends with the test."""
    proc = subprocess.Popen(args, **options)
    processes.append(proc)
    tell_watcher('%d' % proc.pid)
    return proc

def end_processes(since=0):
    """Kill those started (from the SINCE'th) that have not ended."""
    for proc in processes[since:]:
        if proc.poll() is None:
            proc.kill()
            try:
                proc.wait(20)
            except subprocess.TimeoutExpired:
                pass
        if proc.returncode is not None:  # its pid may be another's soon
            tell_watcher('-%d' % proc.pid)
    del processes[since:]

def kill_on_close():
    """Put this process, and so each it starts, in a job that the system
    ends when its handle closes: when this process ends."""
    import ctypes
    from ctypes import wintypes as w
    class Limits(ctypes.Structure):     # JOBOBJECT_EXTENDED_LIMIT_INFORMATION
        _fields_ = [('times', ctypes.c_int64 * 2), ('flags', w.DWORD),
                    ('working_set', ctypes.c_size_t * 2), ('processes', w.DWORD),
                    ('affinity', ctypes.c_size_t), ('classes', w.DWORD * 2),
                    ('io', ctypes.c_uint64 * 6), ('memory', ctypes.c_size_t * 4)]
    kernel32 = ctypes.WinDLL('kernel32')
    kernel32.CreateJobObjectW.restype = w.HANDLE
    job = w.HANDLE(kernel32.CreateJobObjectW(None, None))
    limits = Limits(flags=0x2000)       # JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
    kernel32.SetInformationJobObject(job, 9, ctypes.byref(limits), ctypes.sizeof(limits))
    kernel32.AssignProcessToJobObject(job, w.HANDLE(-1))       # -1: this process

def kill_with_script():
    """Fork a watcher, which is sent the pid of each process started (and,
    negated, of each ended) and kills those of this process group still
    running once its pipe from this process closes without "done": when
    this process was killed outright.  The pipe's other end is not
    inherited by what is started.  The watcher outlives the signals that
    end this process, and never returns to the script."""
    read, write = os.pipe()
    if os.fork() == 0:
        try:
            os.close(write)
            for s in (signal.SIGHUP, signal.SIGINT, signal.SIGQUIT, signal.SIGTERM):
                signal.signal(s, signal.SIG_IGN)
            null = os.open(os.devnull, os.O_RDWR)
            for fd in (0, 1, 2):
                os.dup2(null, fd)
            group, pids = os.getpgid(0), set()
            for line in os.fdopen(read):
                if line == 'done\n':
                    break
                pid = int(line)
                if pid > 0:
                    pids.add(pid)
                else:
                    pids.discard(-pid)
            else:                       # closed without "done"
                for pid in pids:
                    try:
                        if os.getpgid(pid) == group:
                            os.kill(pid, signal.SIGKILL)
                    except OSError:
                        pass
        finally:
            os._exit(0)
    os.close(read)
    return os.fdopen(write, 'w', buffering=1)

def at_exit():
    end_processes()
    tell_watcher('done')

atexit.register(at_exit)
signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(128 + signum))
if os.name == 'nt':
    kill_on_close()
else:
    watcher = kill_with_script()

# ---- Scheme's environment, and a Scheme that serves ----

def environment(work):
    """The environment for a Scheme the tests start: no colours or
    terminal, and the user's folders, the REPL's history and settings and
    ide.scm's copies of the library's sources all in WORK."""
    env = {k: v for k, v in os.environ.items()
           if k not in ('NO_COLOR', 'TERM', 'INSIDE_EMACS', 'MITSCHEME_PLAIN_REPL')}
    env['MITSCHEME_REPL_HISTORY'] = os.path.join(work, 'history')
    env['MITSCHEME_REPL_SETTINGS'] = os.path.join(work, 'settings.scm')
    env['SICM_NO_X'] = '1'
    for name in ('APPDATA', 'HOME', 'LOCALAPPDATA'):
        env[name] = work
    return env

def start_scheme(program, work, line):
    """PROGRAM on pipes, given LINE: the process, and a list that its
    output is added to, a byte at a time."""
    proc = popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                 stderr=subprocess.STDOUT, cwd=work, env=environment(work))
    console = []
    threading.Thread(target=lambda: console.extend(iter(lambda: proc.stdout.read(1), b'')),
                     daemon=True).start()
    proc.stdin.write((line + '\n').encode())
    proc.stdin.flush()
    return proc, console

def remove(path):                       # a file from an earlier run
    if os.path.exists(path):
        os.remove(path)

def clear(folder, *names):
    """Remove the files NAMES ('/' between folders) in FOLDER, which a
    test writes there, as an earlier run left them: run again in the
    same folder, the test starts as it did the first time.  A file that
    cannot be removed ends the run, named."""
    for name in names:
        path = os.path.join(folder, *name.split('/'))
        try:
            remove(path)
        except OSError as e:
            sys.exit('%s: cannot remove %s, left by an earlier run: %s'
                     % (os.path.basename(sys.argv[0]), path, e.strerror or e))

def wait_for_file(path, seconds=60):
    """The number written in the file PATH, once there is one; or None."""
    end = time.time() + seconds
    while time.time() < end:
        if os.path.exists(path):
            with open(path) as f:
                text = f.read().strip()
            if text:
                return int(text)
        time.sleep(0.05)
    return None

def scheme_path(path):                  # as Scheme reads a file name in a string
    return elisp(path.replace(os.sep, '/'))

def free_port():
    """A port free on 127.0.0.1, picked at random: for a test whose port
    no other program looks for, as other programs may hold any from 4005."""
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

def serve(program, work, form, portfile):
    """PROGRAM given FORM, which serves on a port it writes in PORTFILE:
    the process, its output so far, and the port (None if none came)."""
    remove(portfile)
    proc, console = start_scheme(program, work, form)
    return proc, console, wait_for_file(portfile)

def wait_or_kill(proc, seconds=15):
    """Wait for PROC to end; kill it if it has not."""
    try:
        proc.wait(seconds)
    except subprocess.TimeoutExpired:
        proc.kill()

def outside_address():
    """This machine's address on its network, if it has one other than
    127.x: a server that listens on 127.0.0.1 only is not reached there."""
    try:
        u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        u.connect(('192.0.2.1', 9))     # no packet is sent
        address = u.getsockname()[0]
        u.close()
    except OSError:
        return None
    return None if address.startswith('127.') else address

def reachable(address, port):
    try:
        socket.create_connection((address, port), timeout=3).close()
        return True
    except OSError:
        return False

def in_console(ptytest, program, work, form, desktop, seconds):
    """PROGRAM in a pseudoconsole on a desktop of its own, made by
    tools/ptytest, which types FORM at the prompt, then Ctrl-C once
    "spinning" has been written: the ptytest process."""
    script = os.path.join(work, desktop + '.txt')
    with open(script, 'w') as f:
        f.write('wait ]=>\nsend %s\\r\nwait spinning\nsleep 300\nsend \\x03\n' % form)
    pty = popen([ptytest, '-t', str(seconds), '-d', desktop, script, program],
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=work,
                env=environment(work))
    threading.Thread(target=pty.communicate, daemon=True).start()
    return pty

# ---- Emacs's reader, as slime-net-read and slime-net-check-object ----

class Sym(str):
    pass

class ReadError(Exception):
    pass

def parse(text):
    pos, n = 0, len(text)
    def skip():
        nonlocal pos
        while pos < n and text[pos] in ' \t\r\n\f':
            pos += 1
    def item():
        nonlocal pos
        skip()
        if pos >= n:
            raise ReadError('end of input')
        c = text[pos]
        if c == '(':
            pos += 1
            out = []
            while True:
                skip()
                if pos >= n:
                    raise ReadError('unterminated list')
                if text[pos] == ')':
                    pos += 1
                    return out
                if text[pos] == '.' and pos + 1 < n and text[pos + 1] in ' \t\r\n()':
                    pos += 1
                    out += [Sym('.'), item()]
                    skip()
                    if pos >= n or text[pos] != ')':
                        raise ReadError('bad dotted list')
                    pos += 1
                    return out
                out.append(item())
        if c == ')':
            raise ReadError('unexpected )')
        if c == '"':
            pos += 1
            s = []
            while True:
                if pos >= n:
                    raise ReadError('unterminated string')
                c = text[pos]
                pos += 1
                if c == '"':
                    return ''.join(s)
                if c == '\\':
                    c = text[pos]
                    pos += 1
                    s.append({'n': '\n', 't': '\t', '\n': ''}.get(c, c))
                else:
                    s.append(c)
        if c == "'":
            pos += 1
            return [Sym('quote'), item()]
        if c in '#[':
            raise ReadError('%r, which Emacs does not take, at %r' % (c, text[pos:pos + 30]))
        start = pos
        while pos < n and text[pos] not in ' \t\r\n()";':
            pos += 2 if text[pos] == '\\' else 1
        token = text[start:pos]
        if re.fullmatch(r'[-+]?\d+', token):
            return int(token)
        if re.fullmatch(r'[-+]?(\d+\.\d*|\.\d+|\d+)(e[-+]?\d+)?', token):
            return float(token)
        return [] if token == 'nil' else Sym(token)
    v = item()
    skip()
    if pos != n:
        raise ReadError('text after the message: %r' % text[pos:pos + 40])
    return v

def elisp(s):
    return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'

def plist(lst):
    return dict(zip(lst[::2], lst[1::2])) if isinstance(lst, list) else {}

def head(msg):
    return msg[0] if isinstance(msg, list) and msg else None

def debug_of(events):                   # the debugger's (:debug ...), if one came
    return next((m for m in events if head(m) == ':debug'), None)

# ---- Connections, as SLIME's and SLY's ----

class Connection:
    """A connection to SWANK or slynk on PORT: each message is 6 hex
    digits of its length in UTF-8 bytes, then an s-expression, which
    Emacs ends with a newline."""
    timeout = 20

    def __init__(self, port):
        self.sock = socket.create_connection(('127.0.0.1', port), timeout=self.timeout)
        self.buf = b''
        self.id = 0
        self.received = b''             # the last bytes received
        self.waiting = 'a message'      # what a read waits for,
        self.seconds = self.timeout     # and for how long

    def send(self, text):
        data = (text + '\n').encode('utf-8')
        self.sock.sendall(b'%06x' % len(data) + data)

    def read(self, timeout=None):
        self.sock.settimeout(timeout or self.timeout)
        while len(self.buf) < 6 or len(self.buf) < 6 + int(self.buf[:6], 16):
            try:
                data = self.sock.recv(65536)
            except socket.timeout:
                raise Stopped('timed out after %g s waiting for %s'
                              % (self.seconds, self.waiting), self.received) from None
            if not data:
                raise Stopped('the connection closed while waiting for %s' % self.waiting,
                              self.received)
            self.buf += data
            self.received = (self.received + data)[-200:]
        n = int(self.buf[:6], 16)
        text = self.buf[6:6 + n].decode('utf-8')
        self.buf = self.buf[6 + n:]
        return parse(text)

    def until(self, done, timeout=None, what=None):
        """The messages up to the first for which DONE is true.  WHAT that
        is, said if the read gives up, is by default the caller's line."""
        if what is None:
            caller = traceback.extract_stack(limit=2)[0]
            what = 'what %s line %d waits for (%s)' % (
                os.path.basename(caller.filename), caller.lineno, (caller.line or '')[:100])
        self.waiting, self.seconds = what, timeout or self.timeout
        events = []
        end = time.time() + self.seconds
        while True:
            msg = self.read(max(0.1, end - time.time()))
            events.append(msg)
            if done(msg):
                return events

    def request(self, form, package, thread):
        """Send (:emacs-rex FORM PACKAGE THREAD ID): the ID."""
        self.id += 1
        self.send('(:emacs-rex %s %s %s %d)' % (form, package, thread, self.id))
        return self.id

class Swank(Connection):
    """SLIME's: requests in the package nil, to a thread."""

    def start(self, form, thread='t'):
        return self.request(form, 'nil', thread)

    def rex(self, form, thread='t'):
        """(:emacs-rex ...): its reply, and the messages before it; or, if
        the request entered the debugger, None and the messages up to
        the :debug-activate."""
        rid = self.start(form, thread)
        seen = []
        def done(m):
            seen.append(m)
            return ((head(m) == ':return' and m[-1] == rid)
                    or (head(m) == ':debug-activate' and any(head(e) == ':debug' for e in seen)))
        events = self.until(done, what=':return %d, or the debugger, for %s' % (rid, form[:100]))
        last = events[-1]
        return (last[1] if head(last) == ':return' else None), events[:-1]

class Slynk(Connection):
    """SLY's: requests in a package, and the REPL's channels."""
    timeout = 30

    def start(self, form, package='nil', thread='t'):
        return self.request(form, package, thread)

    def rex(self, form, package='nil', thread='t', timeout=None):
        """The reply to FORM, (:ok VALUE) or (:abort REPORT), and the
        messages before it."""
        rid = self.start(form, package, thread)
        events = self.until(lambda m: head(m) == ':return' and m[-1] == rid, timeout,
                            ':return %d for %s' % (rid, form[:100]))
        return events[-1][1], events[:-1]

    def value(self, form, package='nil'):
        reply, _ = self.rex(form, package)
        return reply[1] if head(reply) == ':ok' else ('ABORT', reply)

    def process(self, channel, text):
        self.send('(:emacs-channel-send %d (:process %s))' % (channel, elisp(text)))
