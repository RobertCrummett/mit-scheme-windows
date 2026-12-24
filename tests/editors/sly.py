#!/usr/bin/env python3
"""What SLY gets from MIT Scheme's slynk (src/runtime/slynk.scm), checked
without Emacs: a client that sends what SLY 1.0.43 sends, as M-x sly
does when it starts the program with (start-slynk PORT-FILE), and reads
the replies as Emacs does (editors.py's reader: conses, symbols, numbers
and strings only).

   python3 sly.py WORK PROGRAM... [--ptytest PTYTEST]

Each PROGRAM is mit-scheme or mechanics (by its name).  The checks:
connecting, the REPL (mrepl) in both programs, the debugger, completion,
autodoc, M-., the inspector, input, Emacs's interrupt, and "not
supported" for what slynk lacks.  On Windows, --ptytest also types
Ctrl-C into a pseudoconsole while code from SLY runs (the last section).
Exit status 1 if a check fails.
"""

import os, re, socket, subprocess, sys, threading, time

sys.dont_write_bytecode = True        # no __pycache__ in the sources
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from editors import Sym, parse, elisp, plist, head

sys.stdout.reconfigure(errors='backslashreplace')
TIMEOUT = 30
failures = []
passed = 0

# How the program is told to serve: as sly-mit-scheme-init, the :init
# that slynk.scm and the README suggest, but on a port of the test's own
# (a free one, picked at random), not the first free one from 4005.
START_FORM = '(start-slynk %s %d)'

def free_port():
    with socket.socket() as s:
        s.bind(('127.0.0.1', 0))
        return s.getsockname()[1]

def check(name, ok, detail=''):
    global passed
    if ok:
        passed += 1
    else:
        failures.append(name)
        print('FAIL  %s: %s' % (name, ascii(detail)[:600]))
        sys.stdout.flush()

def environment(work):
    env = {k: v for k, v in os.environ.items()
           if k not in ('NO_COLOR', 'TERM', 'INSIDE_EMACS', 'MITSCHEME_PLAIN_REPL')}
    env['MITSCHEME_REPL_HISTORY'] = os.path.join(work, 'history')
    env['MITSCHEME_REPL_SETTINGS'] = os.path.join(work, 'settings.scm')
    env['SICM_NO_X'] = '1'
    env['APPDATA'] = env['HOME'] = work  # the user's folder, on Windows and Unix
    env['LOCALAPPDATA'] = work          # ide.scm's cache of the library's sources
    return env

def wait_for_file(path, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        if os.path.exists(path):
            text = open(path).read().strip()
            if text:
                return int(text)
        time.sleep(0.05)
    return None

# ---- A SLY connection ----

class Slynk:
    def __init__(self, port):
        self.sock = socket.create_connection(('127.0.0.1', port), timeout=TIMEOUT)
        self.buf = b''
        self.id = 0

    def send(self, text):
        data = text.encode('utf-8')
        self.sock.sendall(b'%06x' % len(data) + data)

    def read(self, timeout=TIMEOUT):
        self.sock.settimeout(timeout)
        while len(self.buf) < 6 or len(self.buf) < 6 + int(self.buf[:6], 16):
            data = self.sock.recv(65536)
            if not data:
                raise EOFError('the connection closed')
            self.buf += data
        n = int(self.buf[:6], 16)
        text = self.buf[6:6 + n].decode('utf-8')
        self.buf = self.buf[6 + n:]
        return parse(text)

    def until(self, done, timeout=TIMEOUT):
        """The messages up to the first for which DONE is true."""
        events = []
        end = time.time() + timeout
        while True:
            msg = self.read(max(0.1, end - time.time()))
            events.append(msg)
            if done(msg):
                return events

    def start(self, form, package='nil', thread='t'):
        self.id += 1
        self.send('(:emacs-rex %s %s %s %d)' % (form, package, thread, self.id))
        return self.id

    def rex(self, form, package='nil', thread='t', timeout=TIMEOUT):
        """The reply to FORM, (:ok VALUE) or (:abort REPORT), and the
        messages before it."""
        rid = self.start(form, package, thread)
        events = self.until(lambda m: head(m) == ':return' and m[-1] == rid, timeout)
        return events[-1][1], events[:-1]

    def value(self, form, package='nil'):
        reply, _ = self.rex(form, package)
        return reply[1] if head(reply) == ':ok' else ('ABORT', reply)

    def process(self, channel, text):
        self.send('(:emacs-channel-send %d (:process %s))' % (channel, elisp(text)))

def until_all(s, tests, timeout=TIMEOUT):
    """The messages up to one for each of TESTS, in any order."""
    left = list(tests)
    def done(m):
        for t in left:
            if t(m):
                left.remove(t)
                break
        return not left
    return s.until(done, timeout)

def channel_messages(events, channel, kind):
    return [m[2] for m in events
            if head(m) == ':channel-send' and m[1] == channel and head(m[2]) == kind]

def is_prompt(channel):
    return lambda m: head(m) == ':channel-send' and m[1] == channel and head(m[2]) == ':prompt'

class Repl:
    """SLY's mrepl: Emacs's channel 1, the server's ID."""
    def __init__(self, s):
        self.s = s
        reply, self.opening = s.rex('(slynk-mrepl:create-mrepl 1)')
        self.id = reply[1][0] if head(reply) == ':ok' else None
        self.reply = reply

    def eval(self, text, debug=False, timeout=TIMEOUT):
        """The messages up to the prompt after TEXT's values; or, if DEBUG,
        up to the :debug-activate of the debugger that TEXT enters."""
        self.s.process(self.id, text)
        if debug:
            return self.s.until(lambda m: head(m) == ':debug-activate', timeout)
        return self.s.until(is_prompt(1), timeout)

def output_of(events, channel=1):
    return ''.join(m[1] for m in channel_messages(events, channel, ':write-string'))

def values_of(events, channel=1):
    vals = channel_messages(events, channel, ':write-values')
    return [r[0] for r in vals[-1][1]] if vals else None

def prompt_of(events, channel=1):
    prompts = channel_messages(events, channel, ':prompt')
    return prompts[-1] if prompts else None

def debug_of(events):
    return next((m for m in events if head(m) == ':debug'), None)

def restart_index(debug, name):
    restarts = debug[4]
    return next((i for i, r in enumerate(restarts) if r[0] == name), None)

# ---- The checks ----

def serve(program, work, mech):
    name = os.path.basename(program).split('.')[0]
    portfile = os.path.join(work, 'sly-port')
    if os.path.exists(portfile):
        os.remove(portfile)
    proc = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, cwd=work, env=environment(work))
    console = []
    threading.Thread(target=lambda: console.extend(iter(lambda: proc.stdout.read(1), b'')),
                     daemon=True).start()
    proc.stdin.write((START_FORM % (elisp(portfile.replace(os.sep, '/')), free_port())
                      + '\n').encode())
    proc.stdin.flush()
    port = wait_for_file(portfile)
    check(name + ' sly: start-slynk writes its port', port, b''.join(console)[-300:])
    if not port:
        proc.kill()
        return
    try:
        session(name, port, work, mech, console)
    finally:
        try:
            proc.wait(20)
        except subprocess.TimeoutExpired:
            proc.kill()
    check(name + ' sly: quit-lisp ends Scheme', proc.returncode is not None, proc.returncode)

def session(name, port, work, mech, console):
    # Only 127.0.0.1 listens.
    try:
        outside = socket.gethostbyname(socket.gethostname())
    except OSError:
        outside = None
    if outside and not outside.startswith('127.'):
        try:
            socket.create_connection((outside, port), timeout=3).close()
            reached = True
        except OSError:
            reached = False
        check(name + ' sly: not listening outside 127.0.0.1', not reached, outside)

    s = Slynk(port)

    # Connecting, as sly-connect: connection-info, then the REPL.
    info = plist(s.value('(slynk:connection-info)'))
    impl = plist(info.get(Sym(':lisp-implementation')))
    check(name + ' sly: connection-info',
          isinstance(info.get(Sym(':pid')), int)
          and info.get(Sym(':style')) == ':sigio'
          and info.get(Sym(':version')) == '1.0.43'
          and 'slynk/mrepl' in info.get(Sym(':modules'), [])
          and impl.get(Sym(':name')) == ('mechanics' if mech else 'mit-scheme')
          and impl.get(Sym(':version')) == '12.1'
          and plist(info.get(Sym(':package'))).get(Sym(':name')),
          info)
    v = s.value("(slynk:slynk-require '(\"SLYNK/MREPL\"))")
    check(name + ' sly: slynk-require', isinstance(v, list) and v[1] == ['SLYNK/MREPL'], v)

    repl = Repl(s)
    check(name + ' sly: create-mrepl', isinstance(repl.id, int), repl.reply)
    prompt = prompt_of(repl.opening)
    check(name + ' sly: the REPL\'s first prompt',
          prompt and prompt[2] == ('mechanics' if mech else 'user') and prompt[3] == 0,
          repl.opening)
    check(name + ' sly: the REPL\'s banner', 'MIT/GNU Scheme' in output_of(repl.opening),
          repl.opening)
    package = elisp(prompt[1]) if prompt else 'nil'

    # The REPL.
    ev = repl.eval('(+ 1 2)')
    check(name + ' sly: REPL value', values_of(ev) == ['3'], ev)
    check(name + ' sly: REPL prompt after a value',
          prompt_of(ev) and prompt_of(ev)[3] == 0 and prompt_of(ev)[4] == 1, ev)
    ev = repl.eval('(begin (display "hello") (newline) 42)')
    check(name + ' sly: REPL output', output_of(ev) == 'hello\n' and values_of(ev) == ['42'], ev)
    ev = repl.eval('(define (sly-square x) (* x x)) (sly-square 12)')
    check(name + ' sly: REPL, two forms', values_of(ev) == ['144'], ev)
    ev = repl.eval('(vector-fill! (make-vector 2) 0)')
    check(name + ' sly: REPL, no value', values_of(ev) == [], ev)
    if mech:
        ev = repl.eval("((D square) 'x)")
        check(name + ' sly: REPL value simplified', values_of(ev) == ['(* 2 x)'], ev)
        ev = repl.eval("(up 1 2)")
        check(name + ' sly: REPL value, scmutils', values_of(ev) == ['(up 1 2)'], ev)
    else:
        ev = repl.eval('"a string"')
        check(name + ' sly: REPL value written', values_of(ev) == ['"a string"'], ev)

    # The debugger: the prompt counts the error, sly-db opens, and a
    # restart closes it.
    ev = repl.eval('(car 1)', debug=True)
    d = debug_of(ev)
    p = prompt_of(ev)
    check(name + ' sly: an error enters sly-db',
          d and d[2] == 1 and 'car' in d[3][0] and d[4] and d[5]
          and head(ev[-1]) == ':debug-activate', ev)
    check(name + ' sly: the REPL\'s prompt after an error',
          p and p[3] == 1 and len(p) == 6 and 'car' in p[5], ev)
    if d:
        info = s.value('(slynk:debugger-info-for-emacs 0 10)')
        check(name + ' sly: debugger-info-for-emacs',
              isinstance(info, list) and len(info) == 4 and 'car' in info[0][0], info)
        frames = s.value('(slynk:backtrace 0 nil)')
        check(name + ' sly: backtrace', isinstance(frames, list) and frames and frames[0][0] == 0,
              frames)
        locals_ = s.value('(slynk:frame-locals-and-catch-tags 0)')
        check(name + ' sly: frame locals', isinstance(locals_, list) and len(locals_) == 2,
              locals_)
        v = s.value('(slynk:eval-string-in-frame "(+ 20 22)" 0 %s)' % package)
        check(name + ' sly: eval in a frame', v == '42', v)
        loc = s.value('(slynk:frame-source-location 0)')
        check(name + ' sly: frame-source-location',
              head(loc) in (':location', ':error'), loc)
        # A second level, left by its abort restart: level 1 is sent again.
        ev2 = repl.eval('(vector-ref (vector) 0)', debug=True)
        d2 = debug_of(ev2)
        check(name + ' sly: a second level', d2 and d2[2] == 2, ev2)
        if d2:
            k = next((i for i, r in enumerate(d2[4]) if 'level 1' in r[1]), None)
            rid = s.start('(slynk:invoke-nth-restart-for-emacs 2 %d)' % k)
            ev3 = until_all(s, [lambda m: head(m) == ':debug-activate',
                                lambda m: head(m) == ':return' and m[-1] == rid])
            check(name + ' sly: back to level 1',
                  any(head(m) == ':debug-return' and m[2] == 2 for m in ev3)
                  and any(head(m) == ':debug' and m[2] == 1 for m in ev3), ev3)
        rid = s.start('(slynk:throw-to-toplevel)')
        ev = until_all(s, [is_prompt(1), lambda m: head(m) == ':return' and m[-1] == rid])
        check(name + ' sly: q leaves sly-db',
              any(head(m) == ':debug-return' and m[2] == 1 for m in ev)
              and channel_messages(ev, 1, ':evaluation-aborted')
              and prompt_of(ev)[3] == 0, ev)
    ev = repl.eval('(+ 2 2)')
    check(name + ' sly: the REPL after sly-db', values_of(ev) == ['4'], ev)

    # Evaluation from a buffer: C-x C-e, C-c C-p.
    v = s.value('(slynk:interactive-eval "(* 6 7)")')
    check(name + ' sly: interactive-eval', v == '42', v)
    if mech:
        v = s.value('(slynk:interactive-eval "((D cube) (quote y))")')
        check(name + ' sly: interactive-eval simplified', v == '(* 3 (expt y 2))', v)
    v = s.value('(slynk:eval-and-grab-output "(begin (display 1) 2)")')
    check(name + ' sly: eval-and-grab-output', v == ['1', '2'], v)

    # Completion, as sly-completion's flex and simple completers.
    v = s.value('(slynk-completion:flex-completions "string-app" %s :limit 10)' % package)
    first = v[0][0] if isinstance(v, list) and v and v[0] else None
    check(name + ' sly: flex completion', first and first[0] == 'string-append'
          and first[2] == [[0, 'string-app']] and first[3] == 'fn', v)
    v = s.value('(slynk-completion:flex-completions "mkvec" %s)' % package)
    check(name + ' sly: flex completion, not a prefix',
          isinstance(v, list) and any(c[0] == 'make-vector' for c in v[0]), v)
    v = s.value('(slynk-completion:simple-completions "call-with-output-s" %s)' % package)
    check(name + ' sly: simple completion',
          isinstance(v, list) and 'call-with-output-string' in v[0], v)
    if mech:
        v = s.value('(slynk-completion:flex-completions "simplif" %s)' % package)
        check(name + ' sly: completion of scmutils names',
              isinstance(v, list) and any(c[0] == 'simplify' for c in v[0]), v)

    # Autodoc: the arglist, with the argument at point marked.
    v = s.value("(slynk:autodoc '(\"list-tail\" \"x\" \"\" slynk::%cursor-marker%) "
                ":print-right-margin 80)")
    check(name + ' sly: autodoc',
          isinstance(v, list) and isinstance(v[0], str) and v[0].startswith('(list-tail')
          and '===> ' in v[0], v)
    v = s.value("(slynk:autodoc '(\"sly-square\" \"\" slynk::%cursor-marker%))")
    check(name + ' sly: autodoc of a REPL definition',
          isinstance(v, list) and v[0] == '(sly-square ===> x <===)', v)
    v = s.value("(slynk:autodoc '(\"no-such-procedure-here\" \"\" slynk::%cursor-marker%))")
    check(name + ' sly: autodoc, nothing', isinstance(v, list) and v[0] == ':not-available', v)

    # M-.: a definition in a file loaded from SLY, and one of the runtime's.
    source = os.path.join(work, 'sly-definitions.scm')
    with open(source, 'w', newline='\n') as f:
        f.write(';;; For M-.\n\n(define (sly-test-cube x)\n  (* x x x))\n')
    v = s.value('(slynk:load-file %s)' % elisp(source.replace(os.sep, '/')))
    check(name + ' sly: load-file', isinstance(v, str) and v.startswith('Loaded'), v)
    v = s.value('(slynk:find-definitions-for-emacs "sly-test-cube")')
    loc = v[0][1] if isinstance(v, list) and v else None
    check(name + ' sly: M-. in a loaded file',
          loc and head(loc) == ':location'
          and os.path.normcase(plist(loc[1]).get(Sym(':file'), '')) == os.path.normcase(source)
          and loc[2] == [Sym(':line'), 3, 0], v)
    v = s.value('(slynk:find-definitions-for-emacs "string-append")')
    loc = v[0][1] if isinstance(v, list) and v else None
    file = plist(loc[1]).get(Sym(':file')) if loc and head(loc) == ':location' else None
    check(name + ' sly: M-. into the runtime', file and os.path.exists(file), v)
    v = s.value('(slynk:find-definitions-for-emacs "no-such-procedure-here")')
    check(name + ' sly: M-., nothing', v == [], v)
    # C-c C-c on a definition in a file never loaded: evaluated, and found by M-.
    unloaded = os.path.join(work, 'sly-unloaded.scm')
    with open(unloaded, 'w', newline='\n') as f:
        f.write('(define (sly-test-next x)\n  (+ x 1))\n')
    v = s.value('(slynk:compile-string-for-emacs "(define (sly-test-next x)\\n  (+ x 1))" '
                '"sly-unloaded.scm" \'((:position 1) (:line 1 0)) %s nil)'
                % elisp(unloaded.replace(os.sep, '/')))
    check(name + ' sly: C-c C-c', head(v) == ':compilation-result' and v[2] == Sym('t'), v)
    v = s.value('(slynk:interactive-eval "(sly-test-next 41)")')
    check(name + ' sly: C-c C-c defined it', v == '42', v)
    v = s.value('(slynk:find-definitions-for-emacs "sly-test-next")')
    loc = v[0][1] if isinstance(v, list) and v else None
    check(name + ' sly: M-. after C-c C-c',
          loc and os.path.normcase(plist(loc[1]).get(Sym(':file'), '')) == os.path.normcase(unloaded),
          v)
    # C-c C-k: compiled with cf, then loaded as SLY does.
    v = s.value('(slynk:compile-file-for-emacs %s t)' % elisp(source.replace(os.sep, '/')))
    fasl = v[5] if head(v) == ':compilation-result' and len(v) == 6 else None
    check(name + ' sly: C-c C-k compiles', fasl and os.path.exists(fasl) and v[4] == Sym('t'), v)
    if fasl:
        v = s.value('(slynk:load-file %s)' % elisp(fasl))
        check(name + ' sly: C-c C-k loads', isinstance(v, str) and v.startswith('Loaded'), v)
        v = s.value('(slynk:interactive-eval "(sly-test-cube 3)")')
        check(name + ' sly: the compiled definition', v == '27', v)
    v = s.value("(slynk:xref ':calls \"car\")")
    check(name + ' sly: xref not implemented', v == ':not-implemented', v)

    # Documentation and apropos.
    v = s.value('(slynk:describe-symbol "list-tail")')
    check(name + ' sly: describe-symbol', isinstance(v, str) and 'list-tail' in v, v)
    v = s.value('(slynk:operator-arglist "sly-square" %s)' % package)
    check(name + ' sly: operator-arglist', v == '(sly-square x)', v)
    v = s.value('(slynk-apropos:apropos-list-for-emacs "string-app" t nil nil)')
    found = [plist(e) for e in v] if isinstance(v, list) else []
    hit = next((e for e in found if e.get(Sym(':designator'), [None])[0] == 'string-append'), None)
    check(name + ' sly: apropos',
          hit and hit.get(Sym(':bounds')) == [[1, 11]] and Sym(':function') in hit, v)

    # The inspector.
    v = s.value("(slynk:eval-for-inspector nil nil 'slynk:init-inspector \"(list 1 2 3)\")")
    check(name + ' sly: inspector', plist(v).get(Sym(':title')) == '(1 2 3)', v)
    parts = plist(v).get(Sym(':content'), [[]])[0]
    part = next((p[2] for p in parts if head(p) == ':value' and p[1] == '2'), None)
    v = s.value("(slynk:eval-for-inspector nil nil 'slynk:inspect-nth-part %s)" % part)
    check(name + ' sly: inspector, a part', plist(v).get(Sym(':title')) == '2', (parts, v))
    v = s.value("(slynk:eval-for-inspector nil nil 'slynk:inspector-pop)")
    check(name + ' sly: inspector, back', plist(v).get(Sym(':title')) == '(1 2 3)', v)

    # Input: (read-line) waits for a line typed in the REPL.
    s.process(repl.id, '(read-line)')
    ev = s.until(lambda m: head(m) == ':channel-send' and m[2] == [Sym(':set-read-mode'), Sym(':read')])
    s.send('(:emacs-channel-send %d (:process "typed in SLY\n"))' % repl.id)
    ev = s.until(is_prompt(1))
    check(name + ' sly: input from the REPL',
          values_of(ev) == ['"typed in SLY"']
          and any(m[2] == [Sym(':set-read-mode'), Sym(':finished-reading')]
                  for m in ev if head(m) == ':channel-send'), ev)

    # Output while the code runs, sent before it ends.
    started = time.time()
    s.process(repl.id, '(begin (display "early") (let ((end (+ (runtime) 1.5)))'
                       ' (let loop () (if (< (runtime) end) (loop)))) (quote late))')
    ev = s.until(lambda m: head(m) == ':channel-send' and head(m[2]) == ':write-string')
    early = time.time() - started
    rid = s.start('(slynk-completion:simple-completions "call-with-output-s" %s)' % package)
    ev2 = s.until(lambda m: is_prompt(1)(m) or (head(m) == ':return' and m[-1] == rid))
    check(name + ' sly: completion answered while the code runs',
          head(ev2[-1]) == ':return' and not any(is_prompt(1)(m) for m in ev2), ev2)
    ev += ev2 + ([] if any(is_prompt(1)(m) for m in ev2) else s.until(is_prompt(1)))
    check(name + ' sly: output sent while the code runs',
          early < 1.2 and 'early' in output_of(ev) and values_of(ev) == ['late'], (early, ev))

    # Emacs's interrupt (C-c C-c): sly-db, from which continue goes on.
    s.process(repl.id, '(let loop ((i 0)) (if (< i 20) (begin (sleep-a-little) (loop (+ i 1)))'
                       ' (quote finished)))'.replace('(sleep-a-little)',
                       '(let ((end (+ (runtime) .1))) (let wait () (if (< (runtime) end) (wait))))'))
    time.sleep(0.5)
    s.send('(:emacs-interrupt 0)')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    d = debug_of(ev)
    check(name + ' sly: interrupt enters sly-db', d and 'Interrupted' in d[3][0], ev)
    if d:
        k = restart_index(d, 'continue')
        check(name + ' sly: interrupt, continue restart', k is not None, d[4])
        if k is not None:
            s.start('(slynk:invoke-nth-restart-for-emacs 1 %d)' % k)
            ev = s.until(is_prompt(1), 60)
            check(name + ' sly: continued after the interrupt',
                  values_of(ev) == ['finished']
                  and any(head(m) == ':debug-return' for m in ev), ev)
    s.process(repl.id, '(let loop () (loop))')
    time.sleep(0.5)
    s.send('(:emacs-interrupt 0)')
    ev = s.until(lambda m: head(m) == ':debug-activate')
    if debug_of(ev):
        s.start('(slynk:throw-to-toplevel)')
        ev = s.until(is_prompt(1))
        aborted = channel_messages(ev, 1, ':evaluation-aborted')
        check(name + ' sly: interrupt, then q',
              aborted and 'Interrupted' in str(aborted[0][1:]), ev)
    ev = repl.eval('(+ 3 4)')
    check(name + ' sly: the REPL after interrupts', values_of(ev) == ['7'], ev)

    # What slynk lacks is said so, at once.
    reply, _ = s.rex('(slynk-stickers:fetch nil)')
    check(name + ' sly: not supported, said',
          head(reply) == ':abort' and 'Not supported' in reply[1], reply)
    reply, _ = s.rex('(slynk:sly-db-step 0)')
    check(name + ' sly: stepping not supported', head(reply) == ':abort', reply)

    # A request's own error is its reply, not the debugger.
    reply, ev = s.rex('(slynk:inspector-nth-part-or-lose 999)')
    check(name + ' sly: a request\'s error', head(reply) == ':abort' and not debug_of(ev), reply)

    s.start('(slynk:quit-lisp)')

def two_servers(program, work):
    """(start-slynk FILE), as M-x sly starts it, takes the first free port
    from 4005: two servers at once get two ports, each its own."""
    name = os.path.basename(program).split('.')[0]
    procs, ports = [], []
    for i in (1, 2):
        portfile = os.path.join(work, 'sly-port-%d' % i)
        if os.path.exists(portfile):
            os.remove(portfile)
        proc = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                stderr=subprocess.STDOUT, cwd=work, env=environment(work))
        proc.stdin.write(('(start-slynk %s)\n' % elisp(portfile.replace(os.sep, '/'))).encode())
        proc.stdin.flush()
        procs.append(proc)
        ports.append(wait_for_file(portfile))
    try:
        check(name + ' sly: two servers, two ports',
              all(ports) and ports[0] != ports[1] and min(ports) >= 4005, ports)
        if all(ports) and ports[0] != ports[1]:
            pids = [plist(Slynk(port).value('(slynk:connection-info)')).get(Sym(':pid'))
                    for port in ports]
            check(name + ' sly: two servers, each its own',
                  pids == [proc.pid for proc in procs], (pids, [proc.pid for proc in procs]))
    finally:
        for proc in procs:
            proc.kill()
            proc.wait(20)

# ---- Windows: Ctrl-C at the console ----
# Emacs on Windows starts Scheme without a console it can type into;
# Ctrl-C typed at the console Scheme does have (here a pseudoconsole on a
# desktop of its own, made by tools/ptytest) enters sly-db too.

def windows_interrupt(program, work, ptytest):
    name = os.path.basename(program).split('.')[0]
    portfile = os.path.join(work, 'sly-port-pty')
    if os.path.exists(portfile):
        os.remove(portfile)
    script = os.path.join(work, 'sly-interrupt.txt')
    with open(script, 'w') as f:
        f.write('wait ]=>\nsend %s\\r\nwait spinning\nsleep 300\nsend \\x03\n'
                % (START_FORM % (elisp(portfile.replace(os.sep, '/')), free_port())))
    pty = subprocess.Popen([ptytest, '-t', '90', '-d', 'mitscheme-sly-test', script, program],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, cwd=work,
                           env=environment(work))
    threading.Thread(target=pty.communicate, daemon=True).start()
    port = wait_for_file(portfile)
    check(name + ' sly: start-slynk in a console', port)
    if not port:
        pty.kill()
        return
    s = Slynk(port)
    repl = Repl(s)
    s.process(repl.id, '(begin (write-string "spinning" (console-i/o-port))'
                       ' (flush-output (console-i/o-port)) (let loop () (loop)))')
    ev = s.until(lambda m: head(m) == ':debug-activate', 60)
    d = debug_of(ev)
    check(name + ' sly: Ctrl-C at the console enters sly-db', d and 'nterrupt' in d[3][0], ev)
    if d:
        s.start('(slynk:throw-to-toplevel)')
        s.until(is_prompt(1))
    ev = repl.eval('(+ 2 2)')
    check(name + ' sly: the REPL after Ctrl-C', values_of(ev) == ['4'], ev)
    s.start('(slynk:quit-lisp)')
    try:
        pty.wait(20)
    except subprocess.TimeoutExpired:
        pty.kill()

def main():
    args = sys.argv[1:]
    ptytest = None
    if '--ptytest' in args:
        i = args.index('--ptytest')
        ptytest = args[i + 1]
        del args[i:i + 2]
    work, programs = os.path.abspath(args[0]), [os.path.abspath(p) for p in args[1:]]
    started = time.time()
    for program in programs:
        mech = os.path.basename(program).startswith('mechanics')
        here = os.path.join(work, os.path.basename(program).split('.')[0])
        os.makedirs(here, exist_ok=True)
        tests = [lambda: serve(program, here, mech)]
        if not mech:
            tests.append(lambda: two_servers(program, here))
        if ptytest:
            tests.append(lambda: windows_interrupt(program, here, ptytest))
        for test in tests:
            try:
                test()
            except Exception as e:
                check(os.path.basename(program) + ' sly (a check stopped)', False,
                      '%s: %s' % (type(e).__name__, e))
    seconds = time.time() - started
    if failures:
        print('sly: %d checks passed, %d failed (%.0f s)' % (passed, len(failures), seconds))
        sys.exit(1)
    print('sly: %d checks passed (%.0f s)' % (passed, seconds))

if __name__ == '__main__':
    main()
