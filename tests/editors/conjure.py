#!/usr/bin/env python3
"""What Neovim's Conjure shows of MIT Scheme, checked without Neovim.

Conjure's Scheme client (conjure.client.scheme.stdio, which runs
mit-scheme, or the command it is given) starts the program on pipes with
TERM=dumb, writes each evaluation as one line, and takes the output a
read at a time: a read that ends in its prompt pattern ends the
evaluation, whose last line is the value if it starts with ";Value: ";
the other lines are shown as "; (out) ...".  A read while no evaluation
is waiting is shown by itself.  Its interrupt is SIGINT, which on Windows
ends the process.  This does all that as Conjure's Fennel does
(conjure/remote/stdio.fnl and conjure/client/scheme/stdio.fnl, December
2026), and checks the lines Conjure's log would get, as Conjure is and
with the init.lua lines of package-README.txt, as their Lua does it:
the first evaluation waits for the first prompt; a prompt ends a reply
wherever the reads split it; between evaluations a line is shown as soon
as it cannot be the value or a prompt; and on Windows the interrupt is
C-c on a line of its own, which the REPL takes as C-c.  The session
with the init.lua lines is then given again 1 to 3 bytes at a time,
so that no read ends in a whole prompt, and must log the same.

   python3 conjure.py WORK PROGRAM...

Each PROGRAM is mit-scheme or mechanics (by its name).  Exit status 1 if
a check fails.
"""

import os, queue, random, re, signal, subprocess, sys, threading, time

sys.dont_write_bytecode = True        # no __pycache__ in the sources
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import Checks, arguments, is_mechanics, popen, program_name
from common import environment as scheme_environment

TIMEOUT = 30
check = Checks('conjure')

# ---- Conjure ----

# The client's default prompt pattern, "[%]e][=r]r?o?r?> $" in Lua: a
# read that ends in "]=> " or "error> ".
PROMPT = r'[\]e][=r]r?o?r?> $'
VALUE_PREFIX = ';Value: '
COMMENT = '; '

def format_msg(out):
    """M.format-msg: the lines Conjure logs for OUT."""
    out = re.sub(r'\s*\d* ?' + PROMPT, '', out)    # strip-default-prompt
    out = re.sub(r'^\s*', '', out)
    lines = out.split('\n')
    last = max((i for i, line in enumerate(lines) if line.strip()), default=None)
    shown = []
    for i, line in enumerate(lines):
        if i == last and line.startswith(VALUE_PREFIX):
            shown.append(line[len(VALUE_PREFIX):])
        else:
            shown.append(COMMENT + '(out) ' + line)
    return [line for line in shown if line.strip()]

# ---- The init.lua lines of package-README.txt, as Lua does them ----

LINE_PROMPT = re.compile(r'\n\d+ [\]e][=r]r?o?r?> ')     # at the start of a line
MAYBE_PROMPT = re.compile(r'\d+ ?[\]e]?[=r]?r?o?r?>?')

def replies(text):
    """The replies in TEXT, each ended by a prompt, and what follows the last."""
    found, start = [], 1
    text = '\n' + text
    for m in LINE_PROMPT.finditer(text):
        found.append(text[start:m.start()])
        start = m.end()
    return found, text[start:]

def lines_of(text, fresh):
    """How a reply is shown: its last line can be the value."""
    if fresh:
        text = text.lstrip()
    text = text.rstrip()
    if not text:
        return []
    lines = text.split('\n')
    return [line[len(VALUE_PREFIX):] if i == len(lines) - 1 and line.startswith(VALUE_PREFIX)
            else COMMENT + '(out) ' + line for i, line in enumerate(lines)]

def shim_format_msg(out):
    found, rest = replies(out)
    return [line for reply in found + [rest] for line in lines_of(reply, True)]

def environment(work):
    env = scheme_environment(work)
    # What conjure.remote.stdio adds.
    env['INPUTRC'] = '/dev/null'
    env['TERM'] = 'dumb'
    return env

class Conjure:
    """conjure.remote.stdio and the Scheme client's eval-str, with a log;
    with SHIM, also the init.lua lines.  PROGRAM None: no process, the
    output is given to feed (a replay)."""

    def __init__(self, program, work, shim):
        self.proc = None
        self.reads = queue.Queue()
        if program:
            self.proc = popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, cwd=work, env=environment(work))
            for source, pipe in (('out', self.proc.stdout), ('err', self.proc.stderr)):
                threading.Thread(target=self.reader, args=(source, pipe), daemon=True).start()
        self.log = []
        self.raw = ''
        self.sends = []         # (where in raw, code) of each evaluation asked for
        self.queue = []
        self.current = {} if shim else None     # {}: waiting, with no callback
        self.prompts = []
        self.shim = shim
        self.held, self.fresh = '', True

    def reader(self, source, pipe):
        while True:
            data = os.read(pipe.fileno(), 65536)
            if not data:
                self.reads.put((source, None))
                return
            self.reads.put((source, data.decode('utf-8', 'replace')))

    def write(self, text):
        if self.proc:
            self.proc.stdin.write(text.encode('utf-8'))
            self.proc.stdin.flush()

    def next_in_queue(self):
        if self.queue and self.current is None:
            self.current = self.queue.pop(0)
            self.write(self.current['code'])

    def feed(self, source, chunk):
        """on-message: one read."""
        self.raw += chunk
        done = re.search(PROMPT, chunk) is not None
        if done:
            self.prompts.append(chunk)
        cb = (self.current or {}).get('cb', self.stray)
        cb({source: chunk, 'done': done})
        if done:
            self.current = None
            self.next_in_queue()

    def pump(self, until, timeout=TIMEOUT):
        """Handles reads until UNTIL() is true."""
        end = time.time() + timeout
        while not until():
            try:
                source, chunk = self.reads.get(timeout=max(0.01, end - time.time()))
            except queue.Empty:
                return False
            if chunk is not None:
                self.feed(source, chunk)
        return True

    def next_eval(self):
        """The init.lua lines: what the transport does at a prompt it did
        not see, split across reads."""
        self.current = None
        self.next_in_queue()

    def stray(self, msg):
        text = msg.get('out') or msg.get('err')
        if not self.shim:
            if 'out' in msg:        # format-msg fails on :err, under pcall
                self.log += format_msg(text)
            return
        # The init.lua lines: a line goes out as soon as it cannot be the
        # value or a prompt; the rest when the prompt has come.
        found, self.held = replies(self.held + text)
        for reply in found:
            self.log += lines_of(reply, self.fresh)
            self.fresh = True
        if found and not self.held and not msg['done'] and self.current == {}:
            self.next_eval()
        held = self.held
        partial = held[held.rfind('\n') + 1:]
        complete = held[:len(held) - len(partial)]
        cut = len(complete)
        if not partial.strip() or MAYBE_PROMPT.fullmatch(partial):
            m = re.search(r'[^\n]*\S[^\n]*\n\s*\Z', complete)
            if not m:
                cut = 0
            elif complete.startswith(VALUE_PREFIX, m.start()):
                cut = m.start()
            else:
                cut = complete.index('\n', m.start()) + 1
        out = held[:cut]
        if self.fresh:
            out = out.lstrip()
        if out:
            self.log += [COMMENT + '(out) ' + line for line in out[:-1].split('\n')]
            self.fresh = False
        self.held = held[cut:]

    def send(self, code):
        """M.eval-str: CODE and a newline; the reads up to a prompt make
        its result, logged and given to on-result."""
        box = {'done': False}
        msgs = []
        self.sends.append((len(self.raw), code))
        def cb(msg):
            msgs.append(msg)
            text = ''.join(m.get('out') or m.get('err') for m in msgs)
            seen = self.shim and re.search(PROMPT, text)    # the init.lua lines
            if msg['done'] or seen:
                lines = (shim_format_msg if self.shim else format_msg)(text)
                self.log += lines
                box.update(done=True, lines=lines, result=lines[-1] if lines else None)
                if not msg['done']:
                    self.next_eval()
        self.queue.append({'code': code + '\n', 'cb': cb})
        self.next_in_queue()
        return box

    def eval(self, code, timeout=TIMEOUT):
        box = self.send(code)
        self.pump(lambda: box['done'], timeout)
        return box.get('result'), box.get('lines')

    def ready(self):
        return self.pump(lambda: self.current is None)

    def settle(self, seconds=0.5):
        self.pump(lambda: False, seconds)

    def interrupt(self):
        if os.name == 'nt':
            self.write('\x03\n')    # immediate-send, as the init.lua lines
        else:
            os.kill(self.proc.pid, signal.SIGINT)

    def stop(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(15)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
            self.proc.wait()

def replay(session, seed):
    """SESSION's output again, as reads of 1 to 3 bytes, with its
    evaluations asked for where they were: the log Conjure would have."""
    rand = random.Random(seed)
    c = Conjure(None, None, shim=True)
    sends, pos, raw = list(session.sends), 0, session.raw
    while pos < len(raw) or sends:
        while sends and sends[0][0] <= pos:
            c.send(sends.pop(0)[1])
        end = min(pos + rand.randint(1, 3), sends[0][0] if sends else len(raw), len(raw))
        if end > pos:
            c.feed('out', raw[pos:end])
        pos = end
    return c

def conjure(program, work, mech):
    name = os.path.basename(program).split('.')[0] + ' conjure'

    # As Conjure is, once Scheme has started.
    c = Conjure(program, work, shim=False)
    c.pump(lambda: c.prompts)
    result, lines = c.eval('(+ 1 2)')
    check(name + ': a value', lines == ['3'], lines)
    if mech:
        result, lines = c.eval("((D square) 'x)")
        check(name + ': a value simplified', lines == ['(* 2 x)'], lines)
    box = c.send('(let loop () (loop))')
    c.settle(1)
    c.interrupt()
    c.pump(lambda: box['done'], 10)
    check(name + ': interrupting a loop', box.get('lines') == ['; (out) ;Quit!'], box.get('lines'))
    result, lines = c.eval('(+ 4 4)')
    check(name + ': the REPL after the interrupt', lines == ['8'] and c.proc.poll() is None, lines)
    c.stop()

    # The editor has closed its end of the output, its input still open:
    # Scheme's next output ends it at once, quietly, with the status a
    # shell gives a program that SIGPIPE ends (128 + 13), as on Unix.
    proc = popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                 stderr=subprocess.PIPE, cwd=work, env=environment(work))
    out = b''
    deadline = time.time() + TIMEOUT
    while not out.endswith(b']=> ') and time.time() < deadline:
        data = os.read(proc.stdout.fileno(), 65536)
        if not data:
            break
        out += data
    proc.stdout.close()
    proc.stdin.write(b'(display "gone")\n')
    proc.stdin.flush()
    try:
        status = proc.wait(15)
    except subprocess.TimeoutExpired:
        status = None
    closed = 141 if os.name == 'nt' else -signal.SIGPIPE
    check(name + ': its output closed, it ends', status == closed,
          (status, out[-40:], proc.stderr.read() if status is not None else ''))
    proc.stdin.close()
    if status is None:
        proc.kill()
        proc.wait()

    # With the init.lua lines: the first evaluation, sent as Scheme
    # starts, waits for the first prompt.
    name += ' (init.lua)'
    c = Conjure(program, work, shim=True)
    result, lines = c.eval('(+ 1 2)')
    check(name + ': the first evaluation, sent at once', lines == ['3'], lines)
    banner = [line for line in c.log if 'running under' in line or 'Release 12.1' in line]
    check(name + ': the banner, line by line',
          len(banner) == 2 and banner[0].startswith('; (out) MIT/GNU Scheme running under ')
          and banner[1].startswith('; (out)   Release 12.1 || SF'), c.log)
    result, lines = c.eval('"str"')
    check(name + ': a string', lines == ['"str"'], lines)
    result, lines = c.eval('(begin (display "hi") (newline) 7)')
    check(name + ': output, then the value', lines == ['; (out) hi', '7'], lines)
    result, lines = c.eval('(define (sq x) (* x x))')
    check(name + ': a definition', lines == ['sq'], lines)
    if mech:
        result, lines = c.eval("(up 1 'a)")
        check(name + ': an up', lines == ['(up 1 a)'], lines)
        result, lines = c.eval("(((Lagrange-equations (lambda (local) (- (* 1/2 'm (square (velocity local)))"
                               " (* 1/2 'k (square (coordinate local)))))) (literal-function 'x)) 't)")
        check(name + ': Lagrange equations, on one line',
              lines == ['(+ (* k (x t)) (* m (((expt D 2) x) t)))'], lines)
        result, lines = c.eval("(show-expression (square 'y))")
        rows = [line[len('; (out) '):].rstrip() for line in lines or []]
        check(name + ': show-expression, drawn',
              rows[:1] == ['(expt y 2)'] and ' 2' in rows and 'y' in rows
              and rows.index(' 2') + 1 == rows.index('y'), lines)

    # Several forms in one evaluation: each value, as a value, however
    # the reads split the replies.
    start = len(c.log)
    result, lines = c.eval('(define a 1) (+ a 1)')
    c.pump(lambda: len(c.log) >= start + 2, 10)
    check(name + ': two forms, two values', c.log[start:] == ['a', '2'], c.log[start:])
    start = len(c.log)
    result, lines = c.eval('(define c 3) (begin (display "one") (newline) (display "  two")'
                           ' (newline) c)')
    c.pump(lambda: len(c.log) >= start + 4, 10)
    check(name + ': two forms, output between them',
          c.log[start:] == ['c', '; (out) one', '; (out)   two', '3'], c.log[start:])

    # An error, an evaluation at its level, and back to the top.
    result, lines = c.eval('(car 1)')
    check(name + ': an error',
          '; (out) ;The object 1, passed as the first argument to car, is not the correct type.'
          in (lines or []) and c.raw.endswith('2 error> '), (lines, c.raw[-40:]))
    result, lines = c.eval('(+ 2 3)')
    check(name + ': at the error level', lines == ['5'], lines)
    result, lines = c.eval('(restart 1)')
    check(name + ': (restart 1)', c.raw.endswith('1 ]=> '), (lines, c.raw[-40:]))
    c.eval('(car 1)')
    start = len(c.log)
    c.interrupt()
    c.pump(lambda: c.raw.endswith('1 ]=> '), 10)
    check(name + ': the interrupt, from an error level',
          c.log[start:] == ['; (out) ;Quit!'] and c.raw.endswith('1 ]=> '),
          (c.log[start:], c.raw[-40:]))

    # Interrupting a computation: back to the top level, Scheme still there.
    box = c.send('(let loop () (loop))')
    c.settle(1)
    c.interrupt()
    c.pump(lambda: box['done'], 10)
    check(name + ': interrupting a loop', box.get('lines') == ['; (out) ;Quit!'], box.get('lines'))
    result, lines = c.eval('(+ 4 4)')
    check(name + ': the REPL after the interrupt', lines == ['8'] and c.proc.poll() is None, lines)
    result, lines = c.eval('(string-length "a\x03b")')
    check(name + ': C-c inside a line is a character', lines == ['3'], lines)

    # Loading a file, as eval-file does.
    source = os.path.join(work, 'conjure-file.scm')
    with open(source, 'w') as f:
        f.write('(define (twice x) (* 2 x))\n')
    c.eval('(load "%s")' % source.replace('\\', '\\\\'))
    result, lines = c.eval('(twice 21)')
    check(name + ': a loaded file', lines == ['42'], lines)

    check(name + ': no escape sequences', '\x1b' not in c.raw, c.raw[-300:])
    c.stop()
    check(name + ': exits', c.proc.returncode == 0, c.proc.returncode)

    # All of it again, read 1 to 3 bytes at a time: no read ends in a
    # whole prompt, and the log is the same.
    for seed in (1, 2, 3):
        r = replay(c, seed)
        check(name + ': read in pieces (%d), the same log' % seed,
              r.log == c.log and not r.prompts and r.current is None and not r.queue,
              [(i, a, b) for i, (a, b) in enumerate(zip(r.log, c.log)) if a != b][:3]
              or (len(r.log), len(c.log), r.prompts[:2], r.current))

def main():
    work, programs, _ = arguments()
    for program in programs:
        mech = is_mechanics(program)
        here = os.path.join(work, program_name(program))
        os.makedirs(here, exist_ok=True)
        check.attempt(os.path.basename(program) + ' conjure', lambda: conjure(program, here, mech))
    check.finish()

if __name__ == '__main__':
    main()
