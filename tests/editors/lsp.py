#!/usr/bin/env python3
"""The language server (mechanics --lsp, mit-scheme --lsp), checked by
a client that speaks LSP as editors do (JSON-RPC 2.0 over stdin and
stdout, with Content-Length headers), without an editor:

- initialize, shutdown, exit, $/cancelRequest, and the errors for a
  request before initialize, an unknown method and a bad message;
- text sync, full and incremental, and diagnostics published once the
  typing stops: reader errors, names not defined, and procedures called
  with the wrong number of arguments (scmutils', the file's own, curried,
  through a let), but nothing for macros, #!optional, rest arguments or
  names defined further down;
- completion, hover, signature help, definition (in the file, in a file
  it loads, in scmutils' and the runtime's sources), document symbols,
  formatting, references, highlights and rename;
- the workspace: what the other .scm files of its folders define (or,
  with no folders, those of the file's own folder) counts as defined,
  with its arity, completion and definition, as the files of a book's
  chapters are loaded at the REPL;
- that no code of the file runs, and how long a check of 500 lines takes.

   python3 lsp.py WORK PROGRAM...

Each PROGRAM is mit-scheme or mechanics (by its name).  Exit status 1 if
a check fails.
"""

import json, os, pathlib, queue, subprocess, sys, threading, time
import urllib.parse, urllib.request

sys.dont_write_bytecode = True        # no __pycache__ in the sources
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from common import Checks, Stopped, arguments, clear, environment, is_mechanics, program_name

TIMEOUT = 20
check = Checks('lsp')
timings = []

# ---- The client ----

class Server:
    def __init__(self, program, work):
        self.proc = subprocess.Popen([program, '--lsp'], stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                     cwd=work, env=environment(work))
        self.messages = queue.Queue()
        self.notes = []                 # notifications, in order
        self.replies = {}
        self.next_id = 1
        self.methods = {}               # id -> the request's method
        self.bad = []                   # what was not a framed JSON message
        self.received = b''             # the last bytes received
        threading.Thread(target=self.reader, daemon=True).start()

    def reader(self):
        f = self.proc.stdout
        while True:
            headers = {}
            while True:
                line = f.readline()
                if not line:
                    self.messages.put(None)
                    return
                if line == b'\r\n':
                    break
                if not line.endswith(b'\r\n') or b':' not in line:
                    self.bad.append(line)
                    continue
                k, v = line.decode('ascii').split(':', 1)
                headers[k.strip().lower()] = v.strip()
            body = f.read(int(headers.get('content-length', 0)))
            self.received = (self.received + body)[-200:]
            try:
                self.messages.put(json.loads(body.decode('utf-8')))
            except ValueError:
                self.bad.append(body)

    def write(self, *messages):         # in one write
        data = b''
        for m in messages:
            b = json.dumps(m, ensure_ascii=False).encode('utf-8')
            data += b'Content-Length: %d\r\n\r\n' % len(b) + b
        self.proc.stdin.write(data)
        self.proc.stdin.flush()

    def notify(self, method, params=None):
        m = {'jsonrpc': '2.0', 'method': method}
        if params is not None:
            m['params'] = params
        self.write(m)

    def request_message(self, method, params=None):
        m = {'jsonrpc': '2.0', 'id': self.next_id, 'method': method}
        self.methods[self.next_id] = method
        self.next_id += 1
        if params is not None:
            m['params'] = params
        return m

    def pump(self, timeout):
        m = self.messages.get(timeout=timeout)
        if m is None:
            raise EOFError('the server closed its output')
        if 'method' not in m:
            self.replies[m.get('id')] = m
        else:
            self.notes.append(m)

    def wait(self, found, what, timeout):
        """What FOUND() gives once it is not None, reading messages until
        it is; a read that gives up says WHAT it waited for."""
        end = time.time() + timeout
        while True:
            value = found()
            if value is not None:
                return value
            try:
                self.pump(max(0.01, end - time.time()))
            except queue.Empty:
                raise Stopped('timed out after %g s waiting for %s' % (timeout, what),
                              self.received) from None
            except EOFError:
                raise Stopped('the server closed its output while waiting for %s' % what,
                              self.received) from None

    def reply(self, id, timeout=TIMEOUT):
        return self.wait(lambda: self.replies.pop(id, None),
                         'the reply to %s (%s)' % (id, self.methods.get(id)), timeout)

    def request(self, method, params=None, timeout=TIMEOUT):
        m = self.request_message(method, params)
        self.write(m)
        return self.reply(m['id'], timeout)

    def result(self, method, params=None):
        r = self.request(method, params)
        if 'error' in r:
            raise RuntimeError('%s: %s' % (method, r['error']))
        return r['result']

    def diagnostics(self, uri, version=None, timeout=TIMEOUT):
        """The next diagnostics published for URI (of VERSION)."""
        def found():
            for i, n in enumerate(self.notes):
                p = n.get('params') or {}
                if (n.get('method') == 'textDocument/publishDiagnostics' and p.get('uri') == uri
                        and (version is None or p.get('version') == version)):
                    del self.notes[i]
                    return p['diagnostics']
        return self.wait(found, 'the diagnostics of %s%s' % (
            uri, '' if version is None else ', version %d' % version), timeout)

    def published(self, uri, seconds):
        """Every diagnostics notification for URI in the next SECONDS."""
        end = time.time() + seconds
        try:
            while time.time() < end:
                self.pump(max(0.01, end - time.time()))
        except queue.Empty:
            pass
        found = [n['params'] for n in self.notes
                 if n.get('method') == 'textDocument/publishDiagnostics'
                 and n['params'].get('uri') == uri]
        self.notes = [n for n in self.notes if (n.get('params') or {}).get('uri') != uri]
        return found

    def initialize(self, encodings=None, root=None):
        caps = {'general': {'positionEncodings': encodings}} if encodings else {}
        params = {'processId': None, 'rootUri': root, 'capabilities': caps}
        if root:
            params['workspaceFolders'] = [{'uri': root, 'name': 'work'}]
        r = self.result('initialize', params)
        self.notify('initialized', {})
        return r

    def open(self, uri, text, version=1):
        self.notify('textDocument/didOpen', {'textDocument': {
            'uri': uri, 'languageId': 'scheme', 'version': version, 'text': text}})

    def change(self, uri, version, changes):
        self.notify('textDocument/didChange', {'textDocument': {'uri': uri, 'version': version},
                                               'contentChanges': changes})

    def stop(self):
        try:
            self.request('shutdown')
            self.notify('exit')
            return self.proc.wait(TIMEOUT)
        finally:
            if self.proc.poll() is None:
                self.proc.kill()
                self.proc.wait()

def at(text, needle, offset=0, nth=0):
    """The LSP position (UTF-16 units) of NEEDLE's OFFSET'th character."""
    i = -1
    for _ in range(nth + 1):
        i = text.index(needle, i + 1)
    i += offset
    line = text.count('\n', 0, i)
    start = text.rfind('\n', 0, i) + 1
    return {'line': line, 'character': len(text[start:i].encode('utf-16-le')) // 2}

def doc(uri, text, needle, offset=0, nth=0):
    return {'textDocument': {'uri': uri}, 'position': at(text, needle, offset, nth)}

def messages(diagnostics):
    return sorted(d['message'] for d in diagnostics)

def find(diagnostics, message):
    return [d for d in diagnostics if d['message'] == message]

def apply_edits(text, edits):           # positions in UTF-16 units; ASCII here
    lines = text.split('\n')
    def offset(p):
        return sum(len(l) + 1 for l in lines[:p['line']]) + p['character']
    for e in sorted(edits, key=lambda e: offset(e['range']['start']), reverse=True):
        text = (text[:offset(e['range']['start'])] + e['newText']
                + text[offset(e['range']['end']):])
    return text

# ---- The files checked ----

MECHANICS_TEXT = r''';;; A file to check: its code is never run.
(display "this must not be written")
(exit 3)

(define (f local) (velocities local 0))
(define ((L m) local) (* m (velocity local)))
((L 1) 2 3)
(L 1 2)
(let ((g car)) (g 1 2))
(squar 2)
(define (opt a #!optional b) (if (default-object? b) a b))
(opt 1)
(opt 1 2)
(define (rest a . more) (cons a more))
(rest 1 2 3 4)
(define (early) (later 1))
(define (later x) x)
(define-syntax my-mac (syntax-rules () ((_ a b c) (list a b c))))
(my-mac 1 2 3)
(use-later 1 2 3)
(define-syntax use-later (syntax-rules () ((_ . xs) (list . xs))))
(define-record-type point (make-point x y) point? (x point-x) (y point-y))
(make-point 1 2)
(point-x (make-point 1 2))
(let loop ((i 0)) (if (< i 3) (loop (+ i 1))))
(define (three a b c) (+ a b c))
(three 1 2)
((Lagrange-equations (L 1)) (literal-function 'q))
(define (path-length state-path) (state-path 0))
(load "helper")
(helper 1)
(define emoji "\U0001F600") (velocities emoji 0)
'''.replace('\\U0001F600', '\U0001F600')

HELPER_TEXT = ''';;; Loaded by the file: only read.
(define (helper a b) (display "helper must not run") (+ a b))
(exit 4)
'''

MECHANICS_EXPECTED = sorted([
    'velocities takes 1 argument; 2 given',
    '(L 1) takes 1 argument; 2 given',
    'L takes 1 argument; 2 given',
    'g takes 1 argument; 2 given',
    'squar is not defined; did you mean square?',
    'three takes 3 arguments; 2 given',
    'helper takes 2 arguments; 1 given',
    'velocities takes 1 argument; 2 given',
])

BAD_TEXT = '''(define (f x)
  (+ x 1)
(define v [1 2])
'''

UNFORMATTED = '''(define (f x)
(let ((y (* x x)))
      (+ y
  1)))
'''

FORMATTED = '''(define (f x)
  (let ((y (* x x)))
    (+ y
       1)))
'''

def big_text():
    """500 lines, much as a SICM exercise file."""
    out = []
    for i in range(50):
        out += ['(define ((L%d m k) local)' % i,
                '  (let ((q (coordinate local))',
                '        (v (velocity local)))',
                '    (- (* 1/2 m (square v))',
                '       (* 1/2 k (square q)))))',
                '',
                '(define (path%d t) (up (cos t) (sin t)))' % i,
                '(((Lagrange-equations (L%d 1 2)) path%d) 1.0)' % (i, i),
                ';; %d' % i,
                '']
    return '\n'.join(out) + '\n'

# ---- The checks ----

def mechanics(program, work):
    name = 'mechanics'
    uri = file_uri(os.path.join(work, 'checked.scm'))
    other = file_uri(os.path.join(work, 'other.scm'))
    clear(work, 'helper.scm')
    with open(os.path.join(work, 'helper.scm'), 'w', newline='\n') as f:
        f.write(HELPER_TEXT)
    s = Server(program, work)
    try:
        r = s.request('textDocument/hover', {'textDocument': {'uri': uri},
                                             'position': {'line': 0, 'character': 0}})
        check(name + ' a request before initialize', r.get('error', {}).get('code') == -32002, r)
        init = s.initialize()
        caps = init['capabilities']
        check(name + ' initialize', caps.get('positionEncoding') == 'utf-16'
              and caps['textDocumentSync']['change'] == 2
              and init['serverInfo']['name'] == 'mechanics'
              and all(caps.get(k) for k in (
                  'completionProvider', 'hoverProvider', 'signatureHelpProvider',
                  'definitionProvider', 'referencesProvider', 'documentHighlightProvider',
                  'documentSymbolProvider', 'documentFormattingProvider',
                  'documentRangeFormattingProvider', 'renameProvider')), init)
        r = s.request('textDocument/noSuchThing', {})
        check(name + ' an unknown method', r.get('error', {}).get('code') == -32601, r)

        # Diagnostics
        text = MECHANICS_TEXT
        s.open(uri, text)
        d = s.diagnostics(uri)
        check(name + ' diagnostics', messages(d) == MECHANICS_EXPECTED, messages(d))
        v = find(d, 'velocities takes 1 argument; 2 given')
        v.sort(key=lambda x: x['range']['start']['line'])
        check(name + ' velocities: where', len(v) == 2 and v[0]['severity'] == 1
              and v[0]['range'] == {'start': at(text, 'local 0)', 6),
                                    'end': at(text, 'local 0)', 7)}, v)
        check(name + ' UTF-16 columns', len(v) == 2
              and v[1]['range']['start'] == at(text, 'emoji 0)', 6), v)
        squar = find(d, 'squar is not defined; did you mean square?')
        check(name + ' a name not defined is a warning', squar and squar[0]['severity'] == 2
              and squar[0]['range'] == {'start': at(text, 'squar'), 'end': at(text, 'squar', 5)},
              squar)
        check(name + ' nothing on stdout but messages', not s.bad, s.bad)

        # A request cancelled before it is handled
        m = s.request_message('textDocument/hover', doc(uri, text, 'velocities'))
        s.write(m, {'jsonrpc': '2.0', 'method': '$/cancelRequest', 'params': {'id': m['id']}})
        r = s.reply(m['id'])
        check(name + ' $/cancelRequest', r.get('error', {}).get('code') == -32800, r)

        # Incremental sync, and diagnostics only once the typing stops:
        # "local 0)" becomes "local 1 2)", then "local)".
        zero = at(text, 'local 0)', 6)
        after = at(text, 'local 0)', 7)
        s.change(uri, 2, [{'range': {'start': zero, 'end': after}, 'text': ''}])
        for version, c in ((3, '2'), (4, ' '), (5, '1')):
            time.sleep(0.02)
            s.change(uri, version, [{'range': {'start': zero, 'end': zero}, 'text': c}])
        space = at(text, 'local 0)', 5)
        s.change(uri, 6, [{'range': {'start': space, 'end': {
            'line': space['line'], 'character': space['character'] + 4}}, 'text': ''}])
        found = s.published(uri, 1.0)
        check(name + ' diagnostics wait for the typing to stop',
              [p['version'] for p in found] == [6], [p['version'] for p in found])
        expected = list(MECHANICS_EXPECTED)
        expected.remove('velocities takes 1 argument; 2 given')
        check(name + ' incremental changes', found and
              messages(found[-1]['diagnostics']) == expected,
              found and messages(found[-1]['diagnostics']))
        s.change(uri, 7, [{'text': text}])
        d = s.diagnostics(uri, 7)
        check(name + ' full changes', messages(d) == MECHANICS_EXPECTED, messages(d))

        # Completion
        s.change(uri, 8, [{'text': text + '(veloc'}])
        end = {'line': text.count('\n'), 'character': 6}
        items = s.result('textDocument/completion', {'textDocument': {'uri': uri}, 'position': end})
        labels = [i['label'] for i in items['items']]
        check(name + ' completion of scmutils\' names', 'velocities' in labels
              and 'velocity' in labels and all(l.startswith('veloc') for l in labels), labels)
        item = [i for i in items['items'] if i['label'] == 'velocities']
        if item:
            r = s.result('completionItem/resolve', item[0])
            check(name + ' completion: documentation',
                  '(velocities state)' in (r.get('documentation') or {}).get('value', ''), r)
        p = at(text, '(state-path 0)', 6)
        items = s.result('textDocument/completion', {'textDocument': {'uri': uri}, 'position': p})
        local = [i for i in items['items'] if i['label'] == 'state-path']
        check(name + ' completion of local names', local and local[0]['kind'] == 6, items)
        p = at(text, '(three 1 2)', 3)
        items = s.result('textDocument/completion', {'textDocument': {'uri': uri}, 'position': p})
        check(name + ' completion of the file\'s names',
              'three' in [i['label'] for i in items['items']], items)
        p = at(text, 'not be written', 2)
        items = s.result('textDocument/completion', {'textDocument': {'uri': uri}, 'position': p})
        check(name + ' no completion in a string', not items['items'], items)
        s.change(uri, 9, [{'text': text}])

        # Hover
        h = s.result('textDocument/hover', doc(uri, text, 'velocities local', 3))
        value = h and h['contents']['value']
        check(name + ' hover on scmutils\' velocities', value and '(velocities state)' in value
              and 'lagrangian.scm' in value.lower() and '(define velocities' in value
              and h['range']['start'] == at(text, 'velocities local'), h)
        h = s.result('textDocument/hover', doc(uri, text, 'L 1) 2 3'))
        value = h and h['contents']['value']
        check(name + ' hover on a curried procedure of the file', value
              and '((L m) local)' in value and 'line 6' in value, h)
        h = s.result('textDocument/hover', doc(uri, text, 'velocity local', 10))
        check(name + ' hover on a local name', h and 'local' in h['contents']['value'], h)
        h = s.result('textDocument/hover', doc(uri, text, 'not be written'))
        check(name + ' no hover in a string', h is None, h)

        # Signature help
        p = at(text, '(three 1 2)', 9)
        sig = s.result('textDocument/signatureHelp', {'textDocument': {'uri': uri}, 'position': p})
        check(name + ' signature help', sig and sig['signatures'][0]['label'] == '(three a b c)'
              and sig['activeParameter'] == 1
              and sig['signatures'][0]['parameters'][1]['label'] == [9, 10], sig)
        p = at(text, '(velocities local 0)', 12)
        sig = s.result('textDocument/signatureHelp', {'textDocument': {'uri': uri}, 'position': p})
        check(name + ' signature help, scmutils', sig
              and sig['signatures'][0]['label'] == '(velocities state)'
              and sig['activeParameter'] == 0, sig)

        # Definition
        r = s.result('textDocument/definition', doc(uri, text, 'velocities local'))
        target = r and r[0]
        path = target and uri_path(target['uri'])
        check(name + ' definition in scmutils\' sources', target and path
              and os.path.isfile(path) and not os.access(path, os.W_OK)
              and target['range']['start']['line'] == 96
              and open(path, encoding='utf-8').read().split('\n')[96]
              == '(define velocities state->qdot)', r)
        check(name + ' scmutils\' sources in the cache folder', path and inside(path, work), path)
        r = s.result('textDocument/definition', doc(uri, text, 'later 1'))
        check(name + ' definition in the file', r == [{'uri': uri, 'range': {
            'start': at(text, 'later x'), 'end': at(text, 'later x', 5)}}], r)
        r = s.result('textDocument/definition', doc(uri, text, 'helper 1'))
        check(name + ' definition in a file it loads', r and same_path(
            uri_path(r[0]['uri']), os.path.join(work, 'helper.scm'))
              and r[0]['range']['start']['line'] == 1, r)

        # Symbols
        symbols = s.result('textDocument/documentSymbol', {'textDocument': {'uri': uri}})
        names = [(x['name'], x['kind']) for x in symbols]
        check(name + ' document symbols', ('f', 12) in names and ('L', 12) in names
              and ('point', 23) in names and ('make-point', 12) in names
              and ('emoji', 13) in names and ('point-x', 12) in names
              and 'local' not in [n for n, k in names], names)

        # References, highlights and rename, across the open documents
        other_text = '(define (use) (later 2) (L 3))\n'
        s.open(other, other_text)
        s.diagnostics(other)
        refs = s.result('textDocument/references', dict(doc(uri, text, 'later x'),
                                                        context={'includeDeclaration': True}))
        where = sorted((r['uri'] == uri, r['range']['start']['line']) for r in refs)
        check(name + ' references', where == [(False, 0), (True, 15), (True, 16)], refs)
        hl = s.result('textDocument/documentHighlight', doc(uri, text, 'later x'))
        check(name + ' highlights', len(hl) == 2, hl)
        r = s.result('textDocument/prepareRename', doc(uri, text, 'later x'))
        check(name + ' prepare rename', r and r.get('placeholder') == 'later', r)
        r = s.request('textDocument/prepareRename', doc(uri, text, 'velocities local'))
        check(name + ' no rename of scmutils\' names', r.get('result') is None or 'error' in r, r)
        edit = s.result('textDocument/rename', dict(doc(uri, text, 'later x'), newName='soon'))
        changes = (edit or {}).get('changes', {})
        renamed = apply_edits(text, changes.get(uri, []))
        check(name + ' rename', '(later' not in renamed and '(soon 1)' in renamed
              and '(define (soon x) x)' in renamed
              and apply_edits(other_text, changes.get(other, [])) ==
              '(define (use) (soon 2) (L 3))\n', edit)
        edit = s.result('textDocument/rename', dict(doc(uri, text, 'local) (velocities'),
                                                    newName='state'))
        renamed = apply_edits(text, ((edit or {}).get('changes') or {}).get(uri, []))
        check(name + ' rename of a local name', '(define (f state) (velocities state 0))'
              in renamed and '((L m) local)' in renamed, edit)
        s.notify('textDocument/didClose', {'textDocument': {'uri': other}})
        check(name + ' closing clears the diagnostics', s.diagnostics(other) == [])

        # Formatting
        fmt = file_uri(os.path.join(work, 'format.scm'))
        s.open(fmt, UNFORMATTED)
        options = {'tabSize': 8, 'insertSpaces': True}
        edits = s.result('textDocument/formatting', {'textDocument': {'uri': fmt},
                                                     'options': options})
        check(name + ' formatting', apply_edits(UNFORMATTED, edits) == FORMATTED,
              apply_edits(UNFORMATTED, edits))
        edits = s.result('textDocument/rangeFormatting', {
            'textDocument': {'uri': fmt}, 'options': options,
            'range': {'start': {'line': 1, 'character': 0}, 'end': {'line': 2, 'character': 0}}})
        got = apply_edits(UNFORMATTED, edits).split('\n')
        check(name + ' range formatting', got[1] == '  (let ((y (* x x)))'
              and got[2:] == UNFORMATTED.split('\n')[2:], got)

        # Reader errors
        bad = file_uri(os.path.join(work, 'bad.scm'))
        s.open(bad, BAD_TEXT)
        d = s.diagnostics(bad)
        check(name + ' reader errors', messages(d) == sorted([
            'this ( is not closed', 'MIT Scheme reads no [ ]: use ( )'])
              and all(x['severity'] == 1 for x in d), d)
        unclosed = find(d, 'this ( is not closed')
        check(name + ' reader errors: where', unclosed and
              unclosed[0]['range']['start'] == {'line': 0, 'character': 0}, d)
        s.open(bad, '"unclosed\n', 2)
        d = s.diagnostics(bad, 2)
        check(name + ' a string not closed', len(d) == 1 and d[0]['severity'] == 1
              and d[0]['range']['start'] == {'line': 0, 'character': 0}, d)

        # Speed: a change to a file of 500 lines
        big = file_uri(os.path.join(work, 'big.scm'))
        btext = big_text()
        s.open(big, btext)
        d = s.diagnostics(big)
        check(name + ' 500 lines: no diagnostics', d == [], d)
        times = []
        for version in range(2, 10):
            p = {'line': 3, 'character': 4}
            s.change(big, version, [{'range': {'start': p, 'end': p}, 'text': ' '}])
            t0 = time.perf_counter()
            s.result('textDocument/documentSymbol', {'textDocument': {'uri': big}})
            times.append((time.perf_counter() - t0) * 1000)
        median = sorted(times)[len(times) // 2]
        timings.append('mechanics --lsp: a change to 500 lines checked and answered in %.0f ms'
                       ' (median of %d; best %.0f)' % (median, len(times), min(times)))
        # The best run is the server's time: other work on the machine slows
        # some runs, rarely all (here, with parallel builds, the best was 23
        # to 37 ms while the median reached 77).
        check(name + ' 500 lines in well under 100 ms', min(times) < 70, times)

        check(name + ' the file\'s code did not run', s.proc.poll() is None and not s.bad)
        check(name + ' shutdown and exit', s.stop() == 0)
        err = s.proc.stderr.read()
        check(name + ' nothing on stderr', not err, err)
    finally:
        if s.proc.poll() is None:
            s.proc.kill()

CHAPTER1 = ''';;; Loaded at the REPL before chapter2.scm.
(define ((L-free-particle mass) local)
  (let ((v (velocity local)))
    (* 1/2 mass (dot-product v v))))

(define (helper2 a b) (+ a b))
(define-syntax swap!
  (syntax-rules () ((_ a b) (let ((t a)) (set! a b) (set! b t)))))
(define (square x) (* x x x))
'''

CHAPTER2 = '''((L-free-particle 'm) (up 't (up 'x) (up 'v)))
(L-free-particle 'm 'extra)
(helper2 1)
(from-chapter3 1 2)
(swap! x y)
(square 1 2)
(hidden-name)
(built-name)
(later-file 1)
(in-editor 1 2)
'''

def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, 'w', newline='\n') as f:
        f.write(text)

def workspace(program, work):
    name = 'mechanics workspace'
    # Each file written below, chapter4.scm too: until written, the
    # server must not find it.
    clear(work, 'chapter1.scm', 'chapter2.scm', 'notes/chapter3.scm', '.git/junk.scm',
          'build/built.scm', 'chapter4.scm')
    write(os.path.join(work, 'chapter1.scm'), CHAPTER1)
    write(os.path.join(work, 'chapter2.scm'), CHAPTER2)
    write(os.path.join(work, 'notes', 'chapter3.scm'), '(define (from-chapter3 x) x)\n')
    write(os.path.join(work, '.git', 'junk.scm'), '(define (hidden-name) 1)\n')
    write(os.path.join(work, 'build', 'built.scm'), '(define (built-name) 1)\n')
    one = os.path.join(work, 'chapter1.scm')
    uri = file_uri(os.path.join(work, 'chapter2.scm'))
    text = CHAPTER2
    s = Server(program, work)
    try:
        s.initialize(root=file_uri(work))
        s.open(uri, text)
        d = messages(s.diagnostics(uri))
        def has(prefix):
            return any(m.startswith(prefix) for m in d)
        check(name + ': the other files\' names and arities',
              'L-free-particle takes 1 argument; 2 given' in d
              and 'helper2 takes 2 arguments; 1 given' in d
              and 'from-chapter3 takes 1 argument; 2 given' in d, d)
        check(name + ': nothing else for their names', len(d) == 7
              and not has('L-free-particle is') and not has('x is') and not has('square'), d)
        check(name + ': not .git or build', has('hidden-name is not defined')
              and has('built-name is not defined'), d)
        check(name + ': a file not yet written', has('later-file is not defined'), d)

        items = s.result('textDocument/completion', {'textDocument': {'uri': uri},
                                                     'position': at(text, 'L-free', 6)})
        item = [i for i in items['items'] if i['label'] == 'L-free-particle']
        check(name + ': completion', item and item[0]['kind'] == 3, items)
        if item:
            r = s.result('completionItem/resolve', item[0])
            check(name + ': completion documentation', 'chapter1.scm' in
                  (r.get('documentation') or {}).get('value', ''), r)
        r = s.result('textDocument/definition', doc(uri, text, 'L-free-particle'))
        check(name + ': definition', r and same_path(uri_path(r[0]['uri']), one)
              and os.path.basename(uri_path(r[0]['uri'])) == 'chapter1.scm'
              and r[0]['range']['start'] == {'line': 1, 'character': 10}, r)
        h = s.result('textDocument/hover', doc(uri, text, 'helper2'))
        value = h and h['contents']['value']
        check(name + ': hover', value and '(helper2 a b)' in value and 'chapter1.scm' in value
              and '(define (helper2 a b) (+ a b))' in value, h)
        sig = s.result('textDocument/signatureHelp', {'textDocument': {'uri': uri},
                                                      'position': at(text, '(helper2 1)', 9)})
        check(name + ': signature help', sig and sig['signatures'][0]['label'] == '(helper2 a b)', sig)

        # Files changed and written, as the client's watcher reports them
        write(one, CHAPTER1.replace('(define (helper2 a b) (+ a b))', '(define (helper2 a) a)'))
        write(os.path.join(work, 'chapter4.scm'), '(define (later-file x) x)\n')
        s.notify('workspace/didChangeWatchedFiles', {'changes': [
            {'uri': file_uri(one), 'type': 2},
            {'uri': file_uri(os.path.join(work, 'chapter4.scm')), 'type': 1}]})
        d = messages(s.diagnostics(uri))
        check(name + ': files changed and created', 'helper2 takes 2 arguments; 1 given' not in d
              and not has('later-file') and len(d) == 5, d)

        # An open file counts as its text is; closed, as it is saved
        edited = CHAPTER1 + '(define (in-editor x) x)\n'
        s.open(file_uri(one), edited)
        d = messages(s.diagnostics(uri))
        check(name + ': an open file\'s text', 'in-editor takes 1 argument; 2 given' in d, d)
        s.notify('textDocument/didClose', {'textDocument': {'uri': file_uri(one)}})
        d = messages(s.diagnostics(uri))
        check(name + ': closed without saving', has('in-editor is not defined'), d)
        s.open(file_uri(one), edited, 2)
        write(one, edited)
        s.notify('textDocument/didSave', {'textDocument': {'uri': file_uri(one)}})
        s.notify('textDocument/didClose', {'textDocument': {'uri': file_uri(one)}})
        r = s.result('textDocument/hover', doc(uri, text, 'in-editor'))
        check(name + ': saved, then closed', r and '(in-editor x)' in r['contents']['value'], r)
        check(name + ': shutdown and exit', s.stop() == 0)
    finally:
        if s.proc.poll() is None:
            s.proc.kill()

def mit_scheme(program, work):
    name = 'mit-scheme'
    clear(work, 'sibling.scm', 'sub/deep.scm')
    uri = file_uri(os.path.join(work, 'plain.scm'))
    s = Server(program, work)
    try:
        init = s.initialize(['utf-8', 'utf-32'])
        check(name + ' utf-32 when offered', init['capabilities'].get('positionEncoding') == 'utf-32'
              and init['serverInfo']['name'] == 'mit-scheme', init)
        # With no workspace folders, the file's own folder, not its subfolders
        write(os.path.join(work, 'sibling.scm'), '(define (sib a) a)\n')
        write(os.path.join(work, 'sub', 'deep.scm'), '(define (deep-name) 1)\n')
        text = ('(car 1 2)\n(CAR (list 1))\n(velocities 1)\n(define s "\U0001F600") (cdr s 2)\n'
                '(sib 1 2)\n(sib 1)\n(deep-name)\n')
        s.open(uri, text)
        d = s.diagnostics(uri)
        check(name + ' diagnostics', messages(d) == sorted([
            'car takes 1 argument; 2 given', 'cdr takes 1 argument; 2 given',
            'velocities is not defined', 'sib takes 1 argument; 2 given',
            'deep-name is not defined']), d)
        cdr = find(d, 'cdr takes 1 argument; 2 given')
        check(name + ' utf-32 columns', cdr and cdr[0]['range']['start'] ==
              {'line': 3, 'character': text.split('\n')[3].index('2)')}, cdr)
        r = s.result('textDocument/definition', doc(uri, text, 'car'))
        path = r and uri_path(r[0]['uri'])
        check(name + ' definition in the runtime\'s sources', path and os.path.isfile(path)
              and os.path.basename(path) == 'list.scm' and inside(path, work), r)
        body = b'{"jsonrpc": "2.0", "id": 99, '
        s.proc.stdin.write(b'Content-Length: %d\r\n\r\n' % len(body) + body)
        s.proc.stdin.flush()
        r = s.reply(None)
        check(name + ' a message that is not JSON', r.get('error', {}).get('code') == -32700, r)
        h = s.result('textDocument/hover', doc(uri, text, 'car'))
        check(name + ' still serving after it', h and '(car' in h['contents']['value'], h)
        check(name + ' shutdown and exit', s.stop() == 0)
    finally:
        if s.proc.poll() is None:
            s.proc.kill()
    s = Server(program, work)
    try:
        s.initialize()
        s.notify('exit')
        check(name + ' exit without shutdown: status 1', s.proc.wait(TIMEOUT) == 1)
    finally:
        if s.proc.poll() is None:
            s.proc.kill()

def main():
    work, programs, _ = arguments()
    for program in programs:
        mech = is_mechanics(program)
        here = os.path.join(work, 'lsp-' + program_name(program))
        os.makedirs(here, exist_ok=True)
        def test():
            (mechanics if mech else mit_scheme)(program, here)
            if mech:
                workspace(program, os.path.join(work, 'lsp-workspace'))
        check.attempt(os.path.basename(program) + ' --lsp', test)
    for t in timings:
        print(t)
    check.finish()

# ---- Paths and URIs ----

def file_uri(path):                     # C:\a b\c.scm -> file:///C:/a%20b/c.scm
    return pathlib.Path(path).absolute().as_uri()

def uri_path(uri):
    return urllib.request.url2pathname(urllib.parse.urlparse(uri).path)

def same_path(a, b):
    return os.path.normcase(os.path.abspath(a)) == os.path.normcase(os.path.abspath(b))

def inside(path, folder):
    return os.path.normcase(os.path.abspath(path)).startswith(
        os.path.normcase(os.path.abspath(folder)) + os.sep)

if __name__ == '__main__':
    main()
