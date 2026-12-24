#!/usr/bin/env python3
"""What Neovim's Conjure shows of MIT Scheme, checked without Neovim.

Conjure's Scheme client (conjure.client.scheme.stdio, which runs
mit-scheme, or the command it is given) starts the program on pipes with
TERM=dumb, writes each evaluation as one line, and takes the output a
read at a time: a read that ends in its prompt pattern ends the
evaluation, whose last line is the value if it starts with ";Value: ";
the other lines are shown as "; (out) ...".  A read while no evaluation
is waiting is shown by itself.  Its interrupt is SIGINT, which on Windows
ends the process: there the user's mapping writes C-c on a line of its
own (ConjureSchemeInput), which the REPL takes as C-c.  This does all
that as Conjure's Fennel does (conjure/remote/stdio.fnl and
conjure/client/scheme/stdio.fnl, December 2026), and checks the lines
Conjure's log would get, as Conjure is and with the init.lua lines of
package-README.txt, which make it wait for the first prompt (the
transport's await-initial-prompt?) and log what comes between
evaluations when a prompt ends it.

   python3 conjure.py WORK PROGRAM...

Each PROGRAM is mit-scheme or mechanics (by its name).  Exit status 1 if
a check fails.
"""

import os, queue, re, signal, subprocess, sys, threading, time

sys.stdout.reconfigure(errors='backslashreplace')
TIMEOUT = 30
failures = []
passed = 0

def check(name, ok, detail=''):
    global passed
    if ok:
        passed += 1
    else:
        failures.append(name)
        print('FAIL  %s: %s' % (name, ascii(detail)[:600]))
        sys.stdout.flush()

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

def environment(work):
    env = {k: v for k, v in os.environ.items()
           if k not in ('NO_COLOR', 'TERM', 'INSIDE_EMACS', 'MITSCHEME_PLAIN_REPL')}
    env['MITSCHEME_REPL_HISTORY'] = os.path.join(work, 'history')
    env['MITSCHEME_REPL_SETTINGS'] = os.path.join(work, 'settings.scm')
    env['SICM_NO_X'] = '1'
    env['APPDATA' if os.name == 'nt' else 'HOME'] = work
    # What conjure.remote.stdio adds.
    env['INPUTRC'] = '/dev/null'
    env['TERM'] = 'dumb'
    return env

class Conjure:
    """conjure.remote.stdio and the Scheme client's eval-str, with a log."""

    def __init__(self, program, work, shim):
        self.proc = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, cwd=work, env=environment(work))
        self.reads = queue.Queue()
        for source, pipe in (('out', self.proc.stdout), ('err', self.proc.stderr)):
            threading.Thread(target=self.reader, args=(source, pipe), daemon=True).start()
        self.log = []
        self.raw = ''
        self.queue = []
        self.current = {} if shim else None     # {}: waiting, with no callback
        self.prompts = []
        self.shim = shim
        self.pending = []

    def reader(self, source, pipe):
        while True:
            data = os.read(pipe.fileno(), 65536)
            if not data:
                self.reads.put((source, None))
                return
            self.reads.put((source, data.decode('utf-8', 'replace')))

    def write(self, text):
        self.proc.stdin.write(text.encode('utf-8'))
        self.proc.stdin.flush()

    def next_in_queue(self):
        if self.queue and self.current is None:
            self.current = self.queue.pop(0)
            self.write(self.current['code'])

    def pump(self, until, timeout=TIMEOUT):
        """Handles reads, as on-message does, until UNTIL() is true."""
        end = time.time() + timeout
        while not until():
            try:
                source, chunk = self.reads.get(timeout=max(0.01, end - time.time()))
            except queue.Empty:
                return False
            if chunk is None:
                continue
            self.raw += chunk
            done = re.search(PROMPT, chunk) is not None
            if done:
                self.prompts.append(chunk)
            cb = (self.current or {}).get('cb', self.stray)
            cb({source: chunk, 'done': done})
            if done:
                self.current = None
                self.next_in_queue()
        return True

    def stray(self, msg):
        if self.shim:
            self.pending.append(msg.get('out') or msg.get('err'))
            if msg['done']:
                self.log += format_msg(''.join(self.pending))
                self.pending = []
        elif 'out' in msg:          # format-msg fails on :err, under pcall
            self.log += format_msg(msg['out'])

    def send(self, code):
        """M.eval-str: CODE and a newline; the reads up to a prompt make
        its result, logged and given to on-result."""
        box = {'done': False}
        msgs = []
        def cb(msg):
            msgs.append(msg)
            if msg['done']:
                lines = format_msg(''.join(m.get('out') or m.get('err') for m in msgs))
                self.log += lines
                box.update(done=True, lines=lines, result=lines[-1] if lines else None)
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
            self.write('\x03\n')    # immediate-send, as ConjureSchemeInput
        else:
            os.kill(self.proc.pid, signal.SIGINT)

    def stop(self):
        try:
            self.proc.stdin.close()
            self.proc.wait(15)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
            self.proc.wait()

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

    # Several forms in one evaluation: each value, as a value.
    start = len(c.log)
    result, lines = c.eval('(define a 1) (+ a 1)')
    c.settle()
    check(name + ': two forms, two values', c.log[start:] == ['a', '2'], c.log[start:])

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

def main():
    work, programs = os.path.abspath(sys.argv[1]), [os.path.abspath(p) for p in sys.argv[2:]]
    started = time.time()
    for program in programs:
        mech = os.path.basename(program).startswith('mechanics')
        here = os.path.join(work, os.path.basename(program).split('.')[0])
        os.makedirs(here, exist_ok=True)
        try:
            conjure(program, here, mech)
        except Exception as e:
            check(os.path.basename(program) + ' conjure (a check stopped)', False,
                  '%s: %s' % (type(e).__name__, e))
    seconds = time.time() - started
    if failures:
        print('conjure: %d checks passed, %d failed (%.0f s)' % (passed, len(failures), seconds))
        sys.exit(1)
    print('conjure: %d checks passed (%.0f s)' % (passed, seconds))

if __name__ == '__main__':
    main()
