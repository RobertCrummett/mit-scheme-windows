#!/usr/bin/env python3
"""What Emacs's Geiser (geiser-mit) gets from MIT Scheme, checked without
Emacs.

geiser-mit starts `PROGRAM --load .../geiser/load.scm', which compiles
and loads its Scheme side and sets the prompt to "1 (user) => ".  Here
that is a copy, in geiser-mit/, of geiser-mit's src/geiser (commit
ddd2ba7 of https://gitlab.com/emacs-geiser/mit, 2024; its license is
geiser-mit/license).  Then each of its requests is a line,
(geiser:eval '#f '(geiser:completions "pre")) and so on, and an
evaluation from a buffer is (geiser:eval '#f '(FORM)); the answer is
what Scheme writes up to the next prompt, from "((result " on, read as
Emacs reads it.  The REPL buffer sends what is typed as it is.

   python3 geiser.py WORK PROGRAM...

Each PROGRAM is mit-scheme or mechanics (by its name).  Exit status 1 if
a check fails.
"""

import os, queue, re, shutil, subprocess, sys, threading, time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from editors import parse, Sym, environment

sys.stdout.reconfigure(errors='backslashreplace')
TIMEOUT = 60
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

PROMPT = re.compile(r'[0-9]+ \([^)]+\) => $')          # geiser-mit--prompt-regexp
DEBUGGER = re.compile(r'[0-9]+ error> $')              # and its debugger's

class Geiser:
    def __init__(self, program, work):
        here = os.path.join(work, 'geiser')
        shutil.copytree(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'geiser-mit'),
                        here, dirs_exist_ok=True)
        env = environment(work)
        env['TERM'] = 'dumb'                            # as comint
        env['INSIDE_EMACS'] = '30.1,comint'
        self.proc = subprocess.Popen([program, '--load', os.path.join(here, 'load.scm')],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, cwd=work, env=env)
        self.reads = queue.Queue()
        threading.Thread(target=self.reader, daemon=True).start()
        self.out = ''

    def reader(self):
        while True:
            data = os.read(self.proc.stdout.fileno(), 65536)
            self.reads.put(data.decode('utf-8', 'replace') if data else None)
            if not data:
                return

    def until_prompt(self, timeout=TIMEOUT):
        """What Scheme writes up to a prompt (Geiser's eot)."""
        end = time.time() + timeout
        while not (PROMPT.search(self.out) or DEBUGGER.search(self.out)):
            try:
                chunk = self.reads.get(timeout=max(0.01, end - time.time()))
            except queue.Empty:
                raise TimeoutError('no prompt: %r' % self.out[-300:])
            if chunk is None:
                raise EOFError('Scheme exited: %r' % self.out[-300:])
            self.out += chunk
        out, self.out = self.out, ''
        return out

    def send(self, line):
        self.proc.stdin.write((line + '\n').encode('utf-8'))
        self.proc.stdin.flush()
        return self.until_prompt()

    def request(self, form):
        """geiser-con--req-form: the retort, as a dict."""
        answer = self.send("(geiser:eval '#f '%s)" % form)
        start = answer.find('((result ')
        if start < 0:
            return {'raw': answer}
        text = answer[start:]
        depth, end, instring, escape = 0, 0, False, False
        for i, c in enumerate(text):        # read-from-string reads one sexp
            if instring:
                if escape:
                    escape = False
                elif c == '\\':
                    escape = True
                elif c == '"':
                    instring = False
            elif c == '"':
                instring = True
            elif c == '(':
                depth += 1
            elif c == ')':
                depth -= 1
                if depth == 0:
                    end = i + 1
                    break
        retort = {'raw': answer}
        for entry in parse(text[:end]):
            if len(entry) >= 3 and entry[1] == Sym('.'):
                retort[entry[0]] = entry[2]
            else:
                retort[entry[0]] = entry[1:]
        return retort

    def result(self, form):
        """geiser-eval--send/result: the result read again."""
        retort = self.request(form)
        values = retort.get('result')
        if not values:
            raise ValueError('no result: %r' % retort['raw'][-300:])
        return parse(values[0]) if values[0] else None

    def stop(self):
        try:
            self.proc.stdin.write(b'(%exit 0)\n')
            self.proc.stdin.close()
            self.proc.wait(15)
        except (OSError, subprocess.TimeoutExpired):
            self.proc.kill()
            self.proc.wait()

def args_of(autodoc, name):
    """From geiser:autodoc's answer, NAME's (required optional) or None."""
    for entry in autodoc or []:
        if entry and entry[0] == Sym(name):
            args = dict((a[0], a[1:]) for a in entry[1][1])
            return args.get('required'), args.get('optional')
    return None

def geiser(program, work, mech):
    name = os.path.basename(program).split('.')[0] + ' geiser'
    g = Geiser(program, work)
    started = g.until_prompt()
    check(name + ': starts, with its prompt', started.endswith('\n1 (user) => '), started[-300:])

    completions = g.result('(geiser:completions "string-pad")')
    check(name + ': completions', 'string-pad-left' in (completions or []), completions)
    if mech:
        completions = g.result('(geiser:completions "Lagrange-eq")')
        check(name + ": completions of scmutils' names", 'Lagrange-equations' in (completions or []),
              completions)
    retort = g.request('(define (my-proc a #!optional b) a)')
    check(name + ': a definition', retort.get('result') == ['my-proc'], retort)
    completions = g.result('(geiser:completions "my-pr")')
    check(name + ': completions of the user\'s names', completions == ['my-proc'], completions)

    autodoc = g.result("(geiser:autodoc '(my-proc string-pad-left))")
    check(name + ': autodoc', args_of(autodoc, 'my-proc') == ([Sym('a')], [Sym('b')])
          and args_of(autodoc, 'string-pad-left') == ([Sym('string'), Sym('n')], [Sym('char')]),
          autodoc)
    if mech:
        # Lagrange-equations is compiled without the names of its
        # parameters; they come from its source (ide-arglist), from
        # (define ((Lagrange-equations Lagrangian #!optional
        # dissipation-function) q) ...), as called first.
        autodoc = g.result("(geiser:autodoc '(Lagrange-equations Gamma literal-function))")
        check(name + ": autodoc of scmutils' compiled procedures",
              args_of(autodoc, 'Lagrange-equations')
              == ([Sym('Lagrangian')], [Sym('dissipation-function')])
              and (args_of(autodoc, 'Gamma') or [[]])[0][:1] == [Sym('q')]
              and 'No' not in repr(autodoc), autodoc)
        doc = g.result("(geiser:symbol-documentation 'Lagrange-equations)")
        check(name + ": documentation of scmutils' names", bool(doc) and 'docstring' in repr(doc), doc)

    retort = g.request('(+ 1 2)')
    check(name + ': a value', retort.get('result') == ['3'], retort)
    retort = g.request('(begin (display "hi") "str")')
    check(name + ': output and a string', retort.get('result') == ['"str"']
          and retort.get('output') == 'hi', retort)
    if mech:
        retort = g.request("((D square) 'x)")
        check(name + ': a value simplified', retort.get('result') == ['(* 2 x)'], retort)
        retort = g.request("(up 1 'a)")
        check(name + ': an up', retort.get('result') == ['(up 1 a)'], retort)
        retort = g.request("(literal-function 'f)")
        check(name + ': a literal function', retort.get('result') == ['f'], retort)

    # What is typed in the REPL buffer, as it is.
    answer = g.send('(+ 2 3)')
    check(name + ': the REPL buffer', ';Value: 5' in answer and answer.endswith('\n1 (user) => '),
          answer)
    if mech:
        answer = g.send("((D cube) 'y)")
        check(name + ': the REPL buffer, simplified', ';Value: (* 3 (expt y 2))' in answer, answer)

    # An error: the debugger's prompt ends the answer; back with (restart 1).
    answer = g.send("(geiser:eval '#f '(car 1))")
    check(name + ': an error', 'is not the correct type' in answer
          and answer.endswith('\n2 error> '), answer)
    answer = g.send('(restart 1)')
    check(name + ': (restart 1)', answer.endswith('\n1 (user) => '), answer)
    retort = g.request('(* 6 7)')
    check(name + ': after the error', retort.get('result') == ['42'], retort)

    check(name + ': no escape sequences', '\x1b' not in started + answer, answer)
    g.stop()
    check(name + ': exits', g.proc.returncode == 0, g.proc.returncode)

def main():
    work, programs = os.path.abspath(sys.argv[1]), [os.path.abspath(p) for p in sys.argv[2:]]
    started = time.time()
    for program in programs:
        mech = os.path.basename(program).startswith('mechanics')
        here = os.path.join(work, os.path.basename(program).split('.')[0])
        os.makedirs(here, exist_ok=True)
        try:
            geiser(program, here, mech)
        except Exception as e:
            check(os.path.basename(program) + ' geiser (a check stopped)', False,
                  '%s: %s' % (type(e).__name__, e))
    seconds = time.time() - started
    if failures:
        print('geiser: %d checks passed, %d failed (%.0f s)' % (passed, len(failures), seconds))
        sys.exit(1)
    print('geiser: %d checks passed (%.0f s)' % (passed, seconds))

if __name__ == '__main__':
    main()
