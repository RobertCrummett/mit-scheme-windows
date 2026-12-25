;;;; Line editor for the MIT/GNU Scheme REPL on a terminal
;;;
;;; Loaded by install.scm into a private environment that extends the
;;; (runtime emacs-interface) package, which can see the console port's
;;; internals.  It gives the console port its own `prompt-for-command-
;;; expression' operation (the hook the Emacs interface uses), so only the
;;; REPL's "1 ]=>" prompts are edited; everything else (debugger keys,
;;; y-or-n questions, programs that read the console) is read as before.
;;;
;;; Keys:  Enter submits when the input is a complete expression, and
;;; otherwise starts a new, indented line.  Ctrl-Enter or Alt-Enter (or
;;; Shift-Enter where the terminal tells it apart) always starts a new
;;; line.  Up/Down move between lines and through history.  Left/Right,
;;; Home/End, Ctrl-Left/Right, Ctrl-A/E/F/P/N, Backspace, Delete,
;;; Ctrl-K/W/Y (kill/yank), Tab completes names (file names inside a
;;; string), Shift-Tab shows the parameters of the call being typed,
;;; Ctrl-R searches history, Ctrl-L clears the screen, Ctrl-D on an empty
;;; line exits.  Ctrl-C, Ctrl-G, Ctrl-U, Ctrl-B and Ctrl-X are the
;;; microcode's interrupt keys, which it takes before the editor sees them
;;; (on Windows Ctrl-C is Ctrl-G; on Unix it asks what to do).
;;;
;;; Line breaks inside pasted or sent text (vim-slime sends LF) act like
;;; Enter, so sent code runs form by form; a line break typed on its own
;;; with Ctrl-J or Ctrl-Enter only starts a new line.  Several forms in one
;;; entry run in turn, as in a body, and only the last one's value is
;;; printed; an error stops the rest.
;;;
;;; Colours: the prompt and the input are coloured as they are typed, and
;;; so are values and error messages (see "Colouring" below); the REPL's
;;; own words (the banner, ";Value:", ";Loading ... done", the goodbye) are
;;; grey notes.  Colours and a few other settings come from
;;; repl-settings.scm in the user's folder for MIT Scheme,
;;; %APPDATA%\MIT-Scheme on Windows and ~/.mit-scheme elsewhere (or the
;;; file named by MITSCHEME_REPL_SETTINGS), which is Scheme and is read
;;; again at the next prompt whenever it changes.  NO_COLOR turns colours
;;; off.
;;;
;;; Errors: by default an error prints its report and the same prompt comes
;;; back, as in Python; (error-levels #t) keeps MIT's "2 error>" levels.  (An
;;; unbound name's "Did you mean" is the runtime's, in its message.)  An
;;; evaluation that takes a while says how long it took (show-time).
;;;
;;; History is kept in the file named by MITSCHEME_REPL_HISTORY (default
;;; repl-history in that folder).  MITSCHEME_PLAIN_REPL=1 leaves the REPL
;;; alone.
;;; (line-editor #f) turns it off for the session, (line-editor #t) on;
;;; (line-editor 'style 'procedure '(cyan)) changes a setting for the
;;; session, and (line-editor 'styles) shows the styles.  When styles
;;; change, the session is shown again in the new ones (screen.scm).

(declare (usual-integrations))

(define history '())			;newest first
(define history-file #f)
(define pending-forms '())		;the rest of the entry being run
(define pending-repl #f)		;the REPL it was entered at
(define pending-ready? #f)		;#t: the form before them returned
(define base-port-type #f)
(define editor-port-type #f)
(define base-error-port-type #f)	;#f: standard error is not a terminal

(define trace-file #f)			;MITSCHEME_REPL_TRACE, read by install!

(define (trace . items)
  (if trace-file
      (call-with-append-file trace-file
	(lambda (p)
	  (for-each (lambda (x) (display x p) (write-char #\space p)) items)
	  (newline p)))))

(define (env-value name)                ;#f if unset or empty
  (let ((v (get-environment-variable name)))
    (and v (not (string=? v "")) v)))

(define (env-flag? name)
  (let ((v (env-value name)))
    (and v (not (string=? v "0")))))

;; THUNK's value, or #f if it signals an error.
(define (quietly thunk)
  (call-with-current-continuation
   (lambda (k)
     (bind-condition-handler (list condition-type:error)
	 (lambda (condition) condition (k #f))
       thunk))))

;;; Both directions must be a terminal: not a pipe or a file, as with
;;; input from a file or Emacs's run-scheme, and not a dumb terminal:
;;; TERM=dumb (or dumb-emacs-ansi), or Emacs's comint (M-x shell, or
;;; run-scheme on a pty), which sets TERM=emacs or INSIDE_EMACS=...,comint.
(define (console-terminal? port)
  (let ((in (input-port-channel port))
	(out (output-port-channel port))
	(term (get-environment-variable "TERM"))
	(emacs (get-environment-variable "INSIDE_EMACS")))
    (and in
	 out
	 (channel-type=terminal? in)
	 (channel-type=terminal? out)
	 (not (and term
		   (or (string-prefix? "dumb" term)
		       (string=? term "emacs"))))
	 (not (and emacs (string-search-forward ",comint" emacs 0))))))

;; #t if the editor is (now) on.  STARTING?: Scheme is starting.
(define (line-editor:install! #!optional starting?)
  (let ((port the-console-port))
    (set! trace-file (env-value "MITSCHEME_REPL_TRACE"))
    (cond
     ((and editor-port-type
	   (eq? (textual-port-type port) editor-port-type))
      #t)
     ((and (not editor-port-type)
	     (console-terminal? port)
	     (not ((make-primitive-procedure 'under-emacs? 0)))
	     (not ((make-primitive-procedure 'batch-mode? 0)))
	     (not (env-flag? "MITSCHEME_PLAIN_REPL")))
	(begin
	  (set! base-port-type (textual-port-type port))
	  (set! editor-port-type
		(make-textual-port-type
		 `((prompt-for-command-expression
		    ,editor/prompt-for-command-expression)
		   (clear ,editor/clear)
		   (note-style ,(lambda (port thunk) (with-style port 'note thunk)))
		   (write-styled ,editor/write-styled)
		   (prompt-for-command-char ,editor/prompt-for-command-char)
		   ,@(recording-operations base-port-type)
		   ,@(echo-recording-operations base-port-type))
		 base-port-type))
	  (reset-style!)
	  (start-record! port
			 (and (not (default-object? starting?)) starting?))
	  (refresh-settings! port)
	  (set! styles-changed? #f)	;nothing has been recorded yet
	  (load-history!)
	  (set-textual-port-type! the-console-port editor-port-type)
	  (if (channel-type=terminal? (output-port-channel (console-error-port)))
	      (begin
		(set! base-error-port-type (textual-port-type (console-error-port)))
		(set-textual-port-type! (console-error-port)
		  (make-textual-port-type
		   (recording-operations base-error-port-type)
		   base-error-port-type))))
	  (install-output-colors!)
	  #t))
     (else #f))))

(define (line-editor:uninstall!)
  (if editor-port-type
      (begin
	(uninstall-output-colors!)
	(set-farewell-style! #f)
	(set! settings-read-from #f)	;all applied again if it comes back
	(if (eq? (textual-port-type the-console-port) editor-port-type)
	    (set-textual-port-type! the-console-port base-port-type))
	(if base-error-port-type
	    (begin
	      (set-textual-port-type! (console-error-port) base-error-port-type)
	      (set! base-error-port-type #f)))
	(set! editor-port-type #f)
	(stop-record!)
	(set! pending-forms '()))))

(environment-define system-global-environment 'line-editor
  (lambda (what . arguments)
    (cond ((eq? what #t) (line-editor:install!))
	  ((not what) (line-editor:uninstall!) #f)
	  ((not editor-port-type) (error "The line editor is off."))
	  ((eq? what 'styles) (show-styles the-console-port))
	  (else (change-setting! what arguments)))))

;;; (clear) clears the screen and prints nothing: no ";No return value."
;;; (or ";Unspecified return value") for it, and no blank line above the
;;; next prompt.
(define screen-cleared? #f)		;by (clear), in this evaluation
(define prompt-at-top? #f)		;the next prompt goes on the top line

(define (editor/clear port)
  (clear-screen! port)
  (set! screen-cleared? #t))

;;; When a band starts: decide again, for this terminal and these
;;; settings, even if the band was saved with the editor on.
(define (line-editor:restart!)
  (line-editor:uninstall!)
  (line-editor:install! #t))

;;;; The prompt operation

(define (editor/prompt-for-command-expression port prompt level)
  (trace "op-enter" level)
  (let ((prompt
	 (if (pair? prompt)
	     (string-append (number->string level) " " (cdr prompt))
	     prompt)))
    (refresh-settings! port)
    (reset-style!)			;in case a report was cut short
    (repaint! port)
    (or (next-pending-datum)
	(let ((text (edit-line/safe port prompt)))
	  (cond ((eof-object? text) text)
		((string? text)
		 (let ((forms (read-forms text)))
		   (trace "op-return" forms)
		   (set! held-start #f)
		   (if (pair? forms)
		       (begin
			 (set! pending-forms (cdr forms))
			 (set! pending-repl (nearest-cmdl))
			 (set! pending-ready? #f)
			 (car forms))
		       (editor/prompt-for-command-expression port prompt level))))
		(else
		 ;; The editor failed and turned itself off: read plainly.
		 (fresh-line port)
		 (newline port)
		 (write-string prompt port)
		 (flush-output port)
		 (with-input-port-terminal-mode port 'cooked
		   (lambda () (read port)))))))))

;; Several forms entered at once run one at a time, so that a definition
;; or a (load ...) is in force for the forms after it (a (begin ...) of
;; them would syntax them all first), but as one entry: no prompt between
;; them, and only the last one's value is printed (see colored-repl-write).
;; The next form runs only if the one before it returned to this REPL; an
;; error, ^G or a restart drops the rest.
(define (next-pending-datum)
  (and (pair? pending-forms)
       (eq? (nearest-cmdl) pending-repl) ;not a nested REPL's prompt
       (if pending-ready?
	   (let ((datum (car pending-forms)))
	     (trace "op-return" datum)
	     (set! pending-forms (cdr pending-forms))
	     (set! pending-ready? #f)
	     datum)
	   (begin
	     (set! pending-forms '())
	     #f))))

;; All the data in TEXT; a reader error in any of them runs none.
(define (read-forms text)
  (let ((port (open-input-string text)))
    (let loop ((forms '()))
      (let ((datum (read port)))
	(if (eof-object? datum)
	    (reverse! forms)
	    (loop (cons datum forms)))))))

;; Returns the text to evaluate, an eof object, or #f if the editor failed.
(define (edit-line/safe port prompt)
  (let* ((cmdl (nearest-cmdl))
	 (result
	  (call-with-current-continuation
	   (lambda (k)
	     (bind-condition-handler (list condition-type:error)
		 (lambda (condition)
		   ;; Errors from a nested REPL (a ^C breakpoint, say) are
		   ;; not ours.
		   (if (eq? (nearest-cmdl) cmdl)
		       (k condition)))
	       (lambda ()
		 (edit-line port prompt)))))))
    (if (condition? result)
	(begin
	  (line-editor:uninstall!)
	  (fresh-line port)
	  (write-string ";Line editor turned off after an internal error: " port)
	  (write-string (condition/report-string result) port)
	  (newline port)
	  #f)
	result)))

;;;; Reading the text

;; 'complete, 'incomplete or 'empty, by asking the real reader.
(define (classify text)
  (call-with-current-continuation
   (lambda (k)
     (bind-condition-handler (list condition-type:error)
	 (lambda (condition)
	   (k (if (string-prefix? "Premature EOF"
				  (condition/report-string condition))
		  'incomplete
		  'complete)))		;let the REPL report the error
       (lambda ()
	 (let ((p (open-input-string text)))
	   (let loop ((n 0))
	     (if (eof-object? (read p))
		 (if (> n 0) 'complete 'empty)
		 (loop (+ n 1))))))))))

;;;; Scanning for parentheses

(define (open-paren? c) (or (char=? c #\() (char=? c #\[)))
(define (close-paren? c) (or (char=? c #\)) (char=? c #\])))

(define (symbol-char? c)
  (not (or (char-whitespace? c)
	   (memv c '(#\( #\) #\[ #\] #\" #\; #\' #\` #\, #\|)))))

;; Scan TEXT[0,END).  Returns (state . stack): state is code, string,
;; line-comment, block-comment, bar or char (END is inside #\x); stack
;; lists the indexes of the unclosed open parentheses, innermost first.
;; ON-CLOSE, if given, is called with the indexes of each pair closed.
(define (scan text end #!optional on-close)
  (let loop ((i 0) (state 'code) (stack '()) (depth 0))
    (if (>= i end)
	(cons state stack)
	(let ((c (string-ref text i))
	      (next (and (< (+ i 1) end) (string-ref text (+ i 1)))))
	  (case state
	    ((code)
	     (cond ((open-paren? c) (loop (+ i 1) 'code (cons i stack) 0))
		   ((close-paren? c)
		    (if (and (pair? stack) (not (default-object? on-close)))
			(on-close (car stack) i))
		    (loop (+ i 1) 'code (if (pair? stack) (cdr stack) '()) 0))
		   ((char=? c #\") (loop (+ i 1) 'string stack 0))
		   ((char=? c #\;) (loop (+ i 1) 'line-comment stack 0))
		   ((char=? c #\|) (loop (+ i 1) 'bar stack 0))
		   ((and (char=? c #\#) next (char=? next #\|))
		    (loop (+ i 2) 'block-comment stack 1))
		   ((and (char=? c #\#) next (char=? next #\\))
		    (if (< (+ i 2) end)
			(loop (+ i 3) 'code stack 0)
			(cons 'char stack)))
		   (else (loop (+ i 1) 'code stack 0))))
	    ((string)
	     (cond ((char=? c #\\) (loop (+ i 2) 'string stack 0))
		   ((char=? c #\") (loop (+ i 1) 'code stack 0))
		   (else (loop (+ i 1) 'string stack 0))))
	    ((bar) (loop (+ i 1) (if (char=? c #\|) 'code 'bar) stack 0))
	    ((line-comment)
	     (loop (+ i 1) (if (char=? c #\newline) 'code 'line-comment) stack 0))
	    (else			;block-comment
	     (cond ((and (char=? c #\|) next (char=? next #\#))
		    (if (= depth 1)
			(loop (+ i 2) 'code stack 0)
			(loop (+ i 2) 'block-comment stack (- depth 1))))
		   ((and (char=? c #\#) next (char=? next #\|))
		    (loop (+ i 2) 'block-comment stack (+ depth 1)))
		   (else (loop (+ i 1) 'block-comment stack depth)))))))))

;; Index of the open parenthesis matching a close parenthesis just before
;; POS, or #f.
(define (matching-open text pos)
  (and (> pos 0)
       (matching-paren text (- pos 1) close-paren?)))

;; Index of the parenthesis or bracket matching the one at I, if the code
;; has one there (not a string, a comment, |a name| or #\( ) and it is
;; matched, else #f.  KIND? says which ones count.
(define (matching-paren text i #!optional kind?)
  (let ((c (string-ref text i))
	(kind? (if (default-object? kind?)
		   (lambda (c) (or (open-paren? c) (close-paren? c)))
		   kind?)))
    (and (kind? c)
	 (let ((s (scan text i)))
	   (and (eq? (car s) 'code)
		(if (close-paren? c)
		    (and (pair? (cdr s)) (cadr s))
		    (call-with-current-continuation
		     (lambda (k)
		       (scan text (string-length text)
			     (lambda (open close) (if (= open i) (k close))))
		       #f))))))))

;; The parentheses shown as a pair, with the cursor at POS: the one it is
;; on and its match, else the open one matching a close one just before
;; it.  One that has no match is left alone.
(define (paren-highlights text pos)
  (let ((match (and (< pos (string-length text)) (matching-paren text pos))))
    (cond (match (list pos match))
	  ((matching-open text pos) => list)
	  (else '()))))

(define (line-start text pos)
  (let loop ((i pos))
    (if (and (> i 0) (not (char=? (string-ref text (- i 1)) #\newline)))
	(loop (- i 1))
	i)))

(define (line-end text pos)
  (let ((n (string-length text)))
    (let loop ((i pos))
      (if (and (< i n) (not (char=? (string-ref text i) #\newline)))
	  (loop (+ i 1))
	  i))))

(define body-forms
  '("lambda" "named-lambda" "let" "let*" "letrec" "letrec*" "let-values"
    "let*-values" "let-syntax" "letrec-syntax" "fluid-let" "parameterize"
    "when" "unless" "do" "case" "case-lambda" "syntax-rules" "guard"
    "receive" "with-values" "begin" "dynamic-wind" "call-with-values"))

;; Indentation for a new line started at POS.
(define (indentation text pos)
  (let ((s (scan text pos)))
    (if (memq (car s) '(string bar block-comment))
	0
	(let ((stack (cdr s)))
	  (if (null? stack)
	      0
	      (let* ((open (car stack))
		     (ls (line-start text open))
		     (col (- open ls))
		     (head-start (+ open 1))
		     (head-end (min pos (token-end text head-start)))
		     (head (substring text head-start head-end)))
		(cond ((= head-start head-end) (+ col 1))
		      ((or (member head body-forms)
			   (member head extra-body-forms)
			   (string-prefix? "def" head))
		       (+ col 2))
		      (else
		       (let ((arg (let loop ((i head-end))
				    (if (and (< i pos)
					     (memv (string-ref text i)
						   '(#\space #\tab)))
					(loop (+ i 1))
					i))))
			 (if (and (< arg pos)
				  (not (char=? (string-ref text arg) #\newline)))
			     (- arg ls)
			     (+ col 1)))))))))))

;;;; Settings

;;; repl-settings.scm in the user's folder for MIT Scheme (or the file named
;;; by MITSCHEME_REPL_SETTINGS) is evaluated in an environment of its own that
;;; has the procedures `colors', `style', `keywords', `indent-body',
;;; `history-size', `error-levels', `show-time', `float-digits',
;;; `math-display', `unicode-math', `color-depth' and `scrollback'.  It is
;;; read when the editor starts, and again before a prompt whenever it has
;;; changed.  If it signals an error, that is reported in one line and the
;;; defaults are used until it is fixed.

(define default-styles
  '((prompt bold magenta)
    (keyword bold blue)
    (procedure bold)			;a procedure's name, defined or used
    (definition)			;a name in a define, if set
    (string green)
    (number yellow)
    (quoted cyan)
    (comment bright-black)
    (paren-match reverse)
    (hint bright-black)
    (value)
    (error bold red)
    (debug-mark bold red)		;the debugger's <!>
    (note bright-black)			;";Value:", ";Loading ... done"
    (restarts bright-black)		;";Use (restart 1) to return ..."
    (time bright-black)))		;";Took 2.5 s"
;; (Grey is bright-black: Windows' console shows no dim.)

;; The settings in force, set by apply-settings! (the defaults are in
;; default-settings; the styles in force are in screen.scm).
(define colors? #t)
(define scrollback? #t)		;repaint what has scrolled away too
(define extra-keywords '())		;strings
(define extra-body-forms '())		;strings
(define history-max 2000)
(define error-levels? #f)		;#t: errors open MIT's nested error REPLs
(define show-time-ms 2000)		;report evaluations this long, or #f
(define float-digits #f)		;significant digits of values, or #f

(define (default-settings)
  (list (cons 'colors #t)
	(cons 'styles default-styles)
	(cons 'color-depth 'auto)
	(cons 'scrollback #t)
	(cons 'keywords '())
	(cons 'indent-body '())
	(cons 'history-size 2000)
	(cons 'error-levels #f)
	(cons 'show-time 2)
	(cons 'float-digits #f)
	(cons 'math-display #f)
	(cons 'unicode-math #t)))

(define (apply-settings! s)
  (define (get key) (cdr (assq key s)))
  (define depth
    (let ((depth (get 'color-depth)))
      (if (eq? depth 'auto) (terminal-color-depth) depth)))
  (set! colors? (and (get 'colors) (not (env-value "NO_COLOR"))))
  ;; Without colours only the parenthesis match (reverse video) is kept.
  (set-styles!
   (filter-map (lambda (entry)
		 (and (or colors? (eq? (car entry) 'paren-match))
		      (let ((code (style-words->sgr (cdr entry) depth)))
			(and code (cons (car entry) code)))))
	       (get 'styles)))
  (set! scrollback? (get 'scrollback))
  (set! extra-keywords (get 'keywords))
  (set! extra-body-forms (get 'indent-body))
  (set! history-max (get 'history-size))
  (set! error-levels? (get 'error-levels))
  (set! show-time-ms (let ((s (get 'show-time))) (and s (* 1000 s))))
  (set! float-digits (get 'float-digits))
  (set-scmutils-switch! 'scmutils/math-display? (get 'math-display))
  (set-scmutils-switch! 'scmutils/unicode-display? (get 'unicode-math))
  (set-farewell-style! (style-code 'note)))

;; The goodbye at exit ("Moriturus te salutat."), which the microcode
;; writes, is a note too; CODE #f: plain.
(define (set-farewell-style! code)
  ((make-primitive-procedure 'set-farewell-style! 1)
   ;; The microcode has room for 127 characters.
   (string-for-primitive (if (and code (< (string-length code) 128)) code ""))))

;; The switches are in scmutils' REPL printer and 2-D display (its
;; kernel/custom-repl.scm and display/exdisplay.scm, as changed for
;; Windows), when scmutils is loaded.
(define (set-scmutils-switch! name on?)
  (quietly
   (lambda ()
     (let ((env (environment-lookup user-initial-environment
				    'scmutils-base-environment)))
       (if (environment-bound? env name)
	   (environment-assign! env name on?))))))

;; The environment the settings file runs in; its procedures change S.
(define (settings-environment s)
  (let ((env (extend-top-level-environment system-global-environment)))
    (define (get key) (cdr (assq key s)))
    (define (put! key value) (set-cdr! (assq key s) value))
    (define (name->string name)
      (cond ((symbol? name) (symbol->string name))
	    ((string? name) name)
	    (else (error "Not a name:" name))))
    (define (setting! name valid? expected)   ;a procedure taking one value
      (environment-define env name
	(lambda (value)
	  (if (not (valid? value))
	      (error (string-append (symbol->string name) " takes " expected ", not")
		     value))
	  (put! name value))))
    (environment-define env 'style
      (lambda (name words)
	(if (not (assq name default-styles)) (error "Unknown style name:" name))
	(if (not (list? words)) (error "A style is a list of words, not" words))
	(for-each (lambda (w)
		    (if (not (style-word-code w 24)) (error "Unknown style word:" w)))
		  words)
	(put! 'styles (cons (cons name words) (del-assq name (get 'styles))))))
    (environment-define env 'keywords
      (lambda names
	(put! 'keywords (append (get 'keywords) (map name->string names)))))
    (environment-define env 'indent-body
      (lambda names
	(put! 'indent-body (append (get 'indent-body) (map name->string names)))))
    (setting! 'colors boolean? "#t or #f")
    (setting! 'scrollback boolean? "#t or #f")
    (setting! 'color-depth (lambda (x) (memv x '(auto 4 8 24)))
	      "'auto, 24, 8 or 4 (bits)")
    (setting! 'error-levels boolean? "#t or #f")
    (setting! 'math-display boolean? "#t or #f")
    (setting! 'unicode-math boolean? "#t or #f")
    (setting! 'history-size exact-positive-integer? "a positive whole number")
    (setting! 'show-time (lambda (x) (or (not x) (and (real? x) (>= x 0))))
	      "a number of seconds or #f")
    (setting! 'float-digits
	      (lambda (n) (or (not n) (and (exact-integer? n) (<= 1 n 17))))
	      "a number of digits (1 to 17) or #f")
    env))

;; The user's folder for MIT Scheme: %APPDATA%\MIT-Scheme on Windows,
;; otherwise ~/.mit-scheme.  Computed when needed, since this file is
;; built into bands that run on other machines.
(define (user-data-directory)
  (let ((appdata (env-value "APPDATA")))
    (if appdata
	(pathname-as-directory
	 (merge-pathnames "MIT-Scheme" (pathname-as-directory appdata)))
	(pathname-as-directory
	 (merge-pathnames ".mit-scheme" (user-homedir-pathname))))))

(define (user-data-file name)
  (->namestring (merge-pathnames name (user-data-directory))))

(define (settings-pathname)
  (or (env-value "MITSCHEME_REPL_SETTINGS")
      (user-data-file "repl-settings.scm")))

(define settings (default-settings))	;those last applied

;; Do for this session what (NAME ARGUMENT ...) does in the settings file.
(define (change-setting! name arguments)
  (if (not (memq name setting-names))
      (error (string-append "Not a setting of the line editor ("
			    (decorated-string-append "" ", " ""
			      (map symbol->string (cons 'styles setting-names)))
			    "):")
	     name))
  (let ((s (alist-copy settings)))
    (apply (environment-lookup (settings-environment s) name) arguments)
    (use-settings! s)
    unspecific))

(define setting-names
  '(style colors color-depth scrollback keywords indent-body error-levels
    math-display unicode-math history-size show-time float-digits))

(define (use-settings! s)
  (set! settings s)
  (apply-settings! s))

;; Each style's name, in that style, and its words.
(define (show-styles port)
  (fresh-line port)
  (for-each
   (lambda (entry)
     (let ((name (car entry)))
       (with-style port name
	 (lambda () (write-string (symbol->string name) port)))
       (write-string (make-string (- 14 (string-length (symbol->string name)))
				  #\space)
		     port)
       (write (cdr (assq name (cdr (assq 'styles settings)))) port)
       (newline port)))
   default-styles))

(define settings-read-from #f)		;(pathname modification-time . length)

;; Read the settings file if it is new or has changed since it was last
;; read, and report an error in it on PORT.
(define (refresh-settings! port)
  (let* ((pathname (settings-pathname))
	 (stamp (cons pathname
		      (quietly
		       (lambda ()
			 ;; Times are in whole seconds: the length catches a
			 ;; second save within the same second, mostly.
			 (and (file-exists? pathname)
			      (cons (file-modification-time pathname)
				    (file-length pathname))))))))
    (if (not (equal? stamp settings-read-from))
	(let ((s (default-settings)))
	  (set! settings-read-from stamp)
	  (let ((problem (and (cdr stamp) (read-settings! pathname s))))
	    (if problem
		(begin
		  (use-settings! (default-settings))
		  (fresh-line port)
		  (write-string ";" port)
		  (write-string (file-namestring pathname) port)
		  (write-string ": " port)
		  (write-string problem port)
		  (write-string " -- using the default settings." port)
		  (newline port))
		(use-settings! s)))))))

(define (read-settings! pathname s)	;#f, or what went wrong
  (call-with-current-continuation
   (lambda (k)
     (bind-condition-handler (list condition-type:error)
	 (lambda (condition) (k (condition/report-string condition)))
       (lambda ()
	 (parameterize ((param:suppress-loading-message? #t))
	   (load pathname (settings-environment s)))
	 #f)))))

;;;; Syntax colouring

;;; What the names are is found by names.scm, which install.scm loads into
;;; this environment too; here are the pieces of text it reads.

(define (char-at text i)		;#f past the end
  (and (< i (string-length text)) (string-ref text i)))

(define (token-end text i)
  (let ((n (string-length text)))
    (let loop ((j i))
      (if (and (< j n) (symbol-char? (string-ref text j)))
	  (loop (+ j 1))
	  (min j n)))))

(define (token-start text i)            ;start of the name that ends at I
  (if (and (> i 0) (symbol-char? (string-ref text (- i 1))))
      (token-start text (- i 1))
      i))

;; End of a string literal whose opening quote is just before I.
(define (string-literal-end text i)
  (let ((n (string-length text)))
    (let loop ((j i))
      (cond ((>= j n) n)
	    ((char=? (string-ref text j) #\\) (loop (+ j 2)))
	    ((char=? (string-ref text j) #\") (+ j 1))
	    (else (loop (+ j 1)))))))

;; End of a #| ... |# comment (they nest) whose #| is just before I.
(define (block-comment-end text i)
  (let ((n (string-length text)))
    (let loop ((j i) (depth 1))
      (cond ((>= (+ j 1) n) n)
	    ((and (char=? (string-ref text j) #\|)
		  (char=? (string-ref text (+ j 1)) #\#))
	     (if (= depth 1) (+ j 2) (loop (+ j 2) (- depth 1))))
	    ((and (char=? (string-ref text j) #\#)
		  (char=? (string-ref text (+ j 1)) #\|))
	     (loop (+ j 2) (+ depth 1)))
	    (else (loop (+ j 1) depth))))))

(define (constant-token? token)
  (or (string->number token)
      (member token '("#t" "#f" "#true" "#false"))
      (string-prefix? "#!" token)))

(define styled-text #f)			;the last text coloured, its
(define styled-environment #f)		;environment, and its styles
(define styled-styles #f)

;; A vector giving each character of TEXT the name of its style, or #f.
(define (text-styles text)
  (let ((environment (nearest-repl/environment)))
    (if (not (and styled-text
		  (string=? text styled-text)
		  (eq? environment styled-environment)))
	(begin
	  (set! styled-styles
		(syntax-styles text environment #t))
	  (set! styled-text text)
	  (set! styled-environment environment)))
    styled-styles))

;; Styles for TEXT without the analysis: those of the text last analysed,
;; moved with the edit.  What is before and after the edit keeps its
;; style, and what was typed takes the style of the character before.
(define (carried-styles text)
  (if (or (not styled-text)
	  (not (eq? (nearest-repl/environment) styled-environment)))
      (text-styles text)
      (let* ((old styled-text)
	     (n (string-length text))
	     (m (string-length old))
	     (same? (lambda (i j)
		      (char=? (string-ref text i) (string-ref old j))))
	     (before (let loop ((i 0))
		       (if (and (< i n) (< i m) (same? i i)) (loop (+ i 1)) i)))
	     (after (let loop ((i 0))
		      (if (and (< i (- n before)) (< i (- m before))
			       (same? (- n i 1) (- m i 1)))
			  (loop (+ i 1))
			  i)))
	     (styles (make-vector n #f)))
	(subvector-move-left! styled-styles 0 before styles 0)
	(subvector-move-left! styled-styles (- m after) m styles (- n after))
	(do ((i before (+ i 1)))
	    ((= i (- n after)))
	  (if (> i 0) (vector-set! styles i (vector-ref styles (- i 1)))))
	styles)))

(define (forget-styles!)		;when what names are may have changed
  (forget-derived-stages!)
  (set! styled-text #f))

;;;; Values, errors and timing

;;; Values are printed by the procedure in hook/repl-write (scmutils puts
;;; its own there, which prints #| ... |#), and error reports by the message
;;; that make-repl-message builds for an error REPL.  The editor wraps both,
;;; and condition-restarts-message too, so that the list of restarts after
;;; the report gets its own style.  (Not standard-error-hook: setting that
;;; variable would override param:standard-error-hook, which FFI callbacks
;;; bind to keep an error from starting a REPL inside C.)  The escape
;;; sequences go through the console port but do not count as text:
;;; fresh-line still sees the character before them.
;;;
;;; Unless error-levels is on, an error at the console does not leave you in
;;; the error REPL: the report is printed without the list of restarts, and
;;; hook/error-decision, which an error REPL calls before its first prompt
;;; (the Emacs interface uses it the same way), goes back to the level the
;;; error came from.  hook/repl-eval (scmutils' own, in mechanics) is
;;; wrapped to note when each evaluation started; the time is taken when
;;; the value has been printed, since scmutils simplifies while printing,
;;; which can take longer than the evaluation itself.

(define rep-environment (->environment '(runtime rep)))
(define saved-repl-write #f)
(define saved-repl-message #f)
(define saved-restarts-message #f)
(define saved-repl-eval #f)
(define last-eval-start #f)		;when the evaluation being printed began
(define held-start #f)			;when the entry being run began

(define (timed-repl-eval s-expression environment repl)
  (let ((start (real-time-clock)))
    (call-with-values
	(lambda () (saved-repl-eval s-expression environment repl))
      (lambda vals
	;; Set on return, so an evaluation in a nested REPL meanwhile (a
	;; breakpoint, say) does not take it.
	(set! last-eval-start start)
	(apply values vals)))))

(define (colored-repl-write vals s-expression repl)
  (let ((port (cmdl/port repl))
	(start (or held-start last-eval-start)))
    (set! last-eval-start #f)
    (set! held-start #f)
    (if (and (pair? pending-forms) (eq? repl pending-repl))
	;; Not the last form of the entry: no value, and the time goes on.
	(begin
	  (set! held-start start)
	  (set! pending-ready? #t))
	(begin
	  (cond ((and screen-cleared?
		      (eq? port the-console-port)
		      (or (null? vals)
			  (and (null? (cdr vals))
			       (undefined-value? (car vals)))))
		 (set! prompt-at-top? #t))
		((eq? port the-console-port)
		 (with-style port 'value
		   (lambda () (write-values vals s-expression repl))))
		(else
		 (write-values vals s-expression repl)))
	  (write-time start port)))))

(define (write-time start port)		;";Took 2.5 s", if it took a while
  (let ((elapsed (and start (- (real-time-clock) start))))
    (if (and elapsed show-time-ms (>= elapsed show-time-ms)
	     (eq? port the-console-port))
	(begin
	  (fresh-line port)
	  (with-style port 'time
	    (lambda ()
	      (write-string (string-append ";Took " (duration-text elapsed))
			    port)))))))

;; Values at the console, with float-digits significant digits if set.
(define (write-values vals s-expression repl)
  (if (and float-digits (eq? (cmdl/port repl) the-console-port))
      (parameterize ((param:flonum-printer-cutoff (list 'relative float-digits)))
	(saved-repl-write vals s-expression repl))
      (saved-repl-write vals s-expression repl)))

;; "0.4 s", "12 s", "2 min 5 s".
(define (duration-text ms)
  (let ((tenths (exact (round (/ ms 100)))))
    (if (< tenths 100)
	(string-append (number->string (quotient tenths 10)) "."
		       (number->string (remainder tenths 10)) " s")
	(let ((s (exact (round (/ ms 1000)))))
	  (if (< s 60)
	      (string-append (number->string s) " s")
	      (string-append (number->string (quotient s 60)) " min "
			     (number->string (remainder s 60)) " s"))))))

;; The abort restart of the level that REPL (an error REPL) was started
;; from, or #f.
(define (parent-abort-restart repl)
  (let ((parent (cmdl/parent repl))
	(tag (environment-lookup rep-environment 'cmdl-abort-restart-tag)))
    (and parent
	 (find (lambda (restart)
		 (and (eq? 'abort (restart/name restart))
		      (eq? parent (restart/get restart tag))))
	       (bound-restarts)))))

;; Python's way for this error: report it and stay at the same prompt.
(define (stay-at-prompt? repl condition)
  (and (not error-levels?)
       condition
       (condition/error? condition)
       (eq? (cmdl/port repl) the-console-port)
       (parent-abort-restart repl)
       #t))

(define (colored-repl-message repl message)
  (let ((condition (repl/condition repl)))
    (if (and (not message) condition (condition/error? condition))
	(cmdl-message/append
	 (cmdl-message/active
	  (lambda (port)
	    (if (eq? port the-console-port)
		(write-style port 'error))))
	 (if (stay-at-prompt? repl condition)
	     (fluid-let ((repl:allow-restart-notifications? #f))
	       (saved-repl-message repl message))
	     (saved-repl-message repl message))
	 (cmdl-message/active
	  (lambda (port)
	    (if (eq? port the-console-port)
		(write-style port #f)))))
	(saved-repl-message repl message))))

(define (editor-error-decision repl condition)
  (if (stay-at-prompt? repl condition)
      ;; Back to the level the error came from, quietly (no ";Up!").
      ((restart/effector (parent-abort-restart repl)) (cmdl-message/append))))

(define (colored-restarts-message condition)
  (cmdl-message/append
   (cmdl-message/active
    (lambda (port)
      (if (eq? port the-console-port)
	  (write-style port 'restarts))))
   (saved-restarts-message condition)))

;; Put PROCEDURE in the (runtime rep) variable NAME, unless it is there
;; already, and hand SAVE! the procedure it replaces.
(define (replace-hook! name procedure save!)
  (let ((current (environment-lookup rep-environment name)))
    (if (not (eq? current procedure))
	(begin
	  (save! current)
	  (environment-assign! rep-environment name procedure)))))

(define (restore-hook! name procedure saved)    ;if PROCEDURE is still there
  (if (eq? (environment-lookup rep-environment name) procedure)
      (environment-assign! rep-environment name saved)))

(define (install-output-colors!)
  (quietly
   (lambda ()
     (replace-hook! 'hook/repl-write colored-repl-write
		    (lambda (p) (set! saved-repl-write p)))
     (replace-hook! 'condition-restarts-message colored-restarts-message
		    (lambda (p) (set! saved-restarts-message p)))
     (replace-hook! 'make-repl-message colored-repl-message
		    (lambda (p) (set! saved-repl-message p)))
     (replace-hook! 'hook/repl-eval timed-repl-eval
		    (lambda (p) (set! saved-repl-eval p)))
     ;; Taken only if free: the Emacs interface uses it too.
     (if (not (environment-lookup rep-environment 'hook/error-decision))
	 (environment-assign! rep-environment 'hook/error-decision
			      editor-error-decision)))))

(define (uninstall-output-colors!)
  (quietly
   (lambda ()
     (restore-hook! 'hook/repl-write colored-repl-write saved-repl-write)
     (restore-hook! 'condition-restarts-message colored-restarts-message
		    saved-restarts-message)
     (restore-hook! 'make-repl-message colored-repl-message saved-repl-message)
     (restore-hook! 'hook/repl-eval timed-repl-eval saved-repl-eval)
     (restore-hook! 'hook/error-decision editor-error-decision #f))))

;;;; The debugger

;;; The debugger writes its text with write-styled (in the runtime's
;;; usrint.scm): Scheme code (the subproblem's expression, `l', `o', `h'),
;;; data (the arguments a procedure was applied to), or text in a style it
;;; names (its own words as notes, a binding's value as a value).  Code is
;;; coloured as input is, and the <!> that marks the subexpression being
;;; executed is in the debug-mark style; an object written as #[...] is
;;; plain.  Its prompt, "3 debug>", is a note: there a key is a command, and
;;; nothing is evaluated.

(define (editor/write-styled port string kind)
  (cond ((not colors?)
	 (write-string string port))
	((memq kind '(code datum))
	 (write-painted port string
			(or (quietly
			     (lambda ()
			       (unpaint-objects!
				string
				(if (eq? kind 'code)
				    (code-styles string)
				    (datum-styles string)))))
			    (make-vector (string-length string) #f))))
	(else
	 (with-style port kind (lambda () (write-string string port))))))

(define (code-styles text)
  (let ((styles (syntax-styles text (nearest-repl/environment) #t))
	(n (string-length text)))
    (let loop ((start 0))
      (let ((i (string-search-forward "<!>" text start)))
	(if i
	    (begin
	      (if (not (memq (vector-ref styles i) '(string comment)))
		  (do ((j i (+ j 1))) ((= j (+ i 3)))
		    (vector-set! styles j 'debug-mark)))
	      (if (< (+ i 3) n) (loop (+ i 3)))))))
    styles))

(define (datum-styles text)		;as if quoted
  (let ((styles
	 (syntax-styles (string-append "'" text) (nearest-repl/environment) #f)))
    (subvector styles 1 (vector-length styles))))

;; #[compound-procedure 12 f] and the like, outside strings, made plain.
(define (unpaint-objects! text styles)
  (let ((n (string-length text)))
    (let loop ((start 0))
      (let ((i (and (< start n) (string-search-forward "#[" text start))))
	(if i
	    (let ((end
		   (let scan ((j (+ i 2)) (depth 1))
		     (cond ((>= j n) n)
			   ((char=? (string-ref text j) #\])
			    (if (= depth 1) (+ j 1) (scan (+ j 1) (- depth 1))))
			   ((char=? (string-ref text j) #\[)
			    (scan (+ j 1) (+ depth 1)))
			   (else (scan (+ j 1) depth))))))
	      (if (memq (vector-ref styles i) '(string comment))
		  (loop (+ i 2))
		  (begin
		    (do ((j i (+ j 1))) ((= j end))
		      (vector-set! styles j #f))
		    (loop end))))))))
  styles)

;; TEXT, each character in the style STYLES gives it (#f: plain).
(define (write-painted port text styles)
  (let ((outer current-style)
	(n (string-length text)))
    (dynamic-wind
     (lambda () unspecific)
     (lambda ()
       (let loop ((i 0))
	 (if (< i n)
	     (let ((style (vector-ref styles i)))
	       (let run ((j (+ i 1)))
		 (if (and (< j n) (eq? (vector-ref styles j) style))
		     (run (+ j 1))
		     (begin
		       (write-style port (or style outer))
		       (write-string text port i j)
		       (loop j))))))))
     (lambda () (write-style port outer)))))

;; As the runtime's default, with the prompt as a note.
(define (editor/prompt-for-command-char port prompt level)
  (with-output-port-terminal-mode port 'cooked
    (lambda ()
      (fresh-line port)
      (newline port)
      (with-style port 'note
	(lambda ()
	  (if (and (pair? prompt) (eq? 'standard (car prompt)))
	      (begin
		(write level port)
		(write-string " " port)
		(write-string (cdr prompt) port))
	      (write-string prompt port))))
      (flush-output port)))
  (let loop ()
    (let ((char
	   (with-input-port-terminal-mode port 'raw
	     (lambda ()
	       (read-char port)))))
      (cond ((eof-object? char) (exit 14))
	    ((char-graphic? char)
	     (with-output-port-terminal-mode port 'cooked
	       (lambda ()
		 (write-char char port)
		 (flush-output port)))
	     char)
	    (else (loop))))))

;;;; Keys

(define (esc . strings) (apply string-append (string #\escape) strings))

(define (read-key port)
  (let ((c (read-char port)))
    (cond ((eof-object? c) 'eof)
	  ((char=? c #\escape) (read-escape port))
	  (else c))))

(define (input-waiting? port)
  (or (char-ready? port)
      (begin (sleep-current-thread 15) (char-ready? port))))

(define (read-escape port)
  (if (not (input-waiting? port))
      'escape
      (let ((c (read-char port)))
	(cond ((eof-object? c) 'eof)
	      ((char=? c #\[) (read-csi port))
	      ((char=? c #\O)
	       (let ((d (read-char port)))
		 (if (eof-object? d) 'eof (csi-key "" d))))
	      ((or (char=? c #\newline) (char=? c #\return)) 'newline)
	      ((char=? c #\b) 'word-left)
	      ((char=? c #\f) 'word-right)
	      ((char=? c #\d) 'kill-word)
	      ((or (char=? c #\delete) (char=? c #\backspace))
	       'backward-kill-word)
	      (else 'ignore)))))

(define (read-csi port)
  (let loop ((chars '()))
    (let ((c (read-char port)))
      (cond ((eof-object? c) 'eof)
	    ((and (char>=? c #\@) (char<=? c #\~))
	     (csi-key (list->string (reverse chars)) c))
	    ((> (length chars) 40) 'ignore)
	    (else (loop (cons c chars)))))))

(define (csi-params params)
  (map (lambda (s) (or (string->number s) 0))
       (burst-string params #\; #f)))

(define (csi-key params final)
  (let ((ps (if (string=? params "") '() (csi-params params)))
	(ctrl? (or (string-suffix? ";5" params) (string-suffix? ";3" params))))
    (case final
      ((#\A) 'up)
      ((#\B) 'down)
      ((#\C) (if ctrl? 'word-right 'right))
      ((#\D) (if ctrl? 'word-left 'left))
      ((#\H) 'home)
      ((#\F) 'end)
      ((#\Z) 'show-parameters)		;Shift-Tab
      ((#\u) (if (and (pair? ps) (= (car ps) 13)) 'newline 'ignore))
      ((#\~)
       (cond ((equal? ps '(1)) 'home)
	     ((equal? ps '(7)) 'home)
	     ((equal? ps '(4)) 'end)
	     ((equal? ps '(8)) 'end)
	     ((equal? ps '(3)) 'delete)
	     ((and (= (length ps) 3) (= (car ps) 27) (= (caddr ps) 13)) 'newline)
	     (else 'ignore)))
      ((#\_) (win32-key ps))
      (else 'ignore))))

;; Windows "win32-input-mode" key reports: ESC [ Vk;Sc;Uc;Kd;Cs;Rc _, from a
;; terminal that passes them through (Cygwin's console can; this
;; microcode's console gives plain bytes).  Control keys that come this way
;; miss the microcode's interrupt characters: Ctrl-C is then ignored.
(define (win32-key ps)
  (if (< (length ps) 5)
      'ignore
      (let ((vk (list-ref ps 0))
	    (uc (list-ref ps 2))
	    (down? (= 1 (list-ref ps 3)))
	    (cs (list-ref ps 4)))
	(let ((ctrl? (not (= 0 (bitwise-and cs #x0C))))
	      (mod? (not (= 0 (bitwise-and cs #x1F)))))
	  (cond ((not down?) 'ignore)
		((= vk 13) (if mod? 'newline #\return))
		((= vk 37) (if ctrl? 'word-left 'left))
		((= vk 38) 'up)
		((= vk 39) (if ctrl? 'word-right 'right))
		((= vk 40) 'down)
		((= vk 36) 'home)
		((= vk 35) 'end)
		((= vk 46) 'delete)
		((= vk 8) #\delete)
		((and (= vk 9) (not (= 0 (bitwise-and cs #x10))))
		 'show-parameters)		;Shift-Tab
		((<= #xD800 uc #xDBFF)	;first half of a UTF-16 pair
		 (set! pending-high-surrogate uc)
		 'ignore)
		((<= #xDC00 uc #xDFFF)
		 (let ((high pending-high-surrogate))
		   (set! pending-high-surrogate #f)
		   (if high
		       (integer->char
			(+ #x10000 (* (- high #xD800) #x400) (- uc #xDC00)))
		       'ignore)))
		((> uc 0) (integer->char uc))
		(else 'ignore))))))

(define pending-high-surrogate #f)

;;;; The editor

(define (terminal-width port)
  (let ((w (output-port/x-size port)))
    (if (and (exact-nonnegative-integer? w) (> w 10)) w 80)))

(define (edit-line port prompt)
  (forget-styles!)
  (let ((buf "")
	(pt 0)
	(cursor-row 0)			;cursor's row within the drawn region
	(drawn-screen #f)		;its rows as written, or #f: none yet
	(drawn-width #f)		;and the window's size then
	(drawn-height #f)
	(view-top #f)			;see write-rows!
	(view-rows #f)
	(history-pos -1)		;-1: editing the new entry
	(draft "")
	(kill "")
	(last-key #f)
	(search #f)			;#f, or the reverse-search query
	(search-pos -1)
	(in-burst? #f)                  ;this key came with others: pasted or sent
	(hint #f)                       ;text shown under the input until the next key
	(done? #f))

    (define (out . strings)
      (write-unrecorded (apply string-append strings) port))

    (define (set-text! text point)
      (set! buf text)
      (set! pt point))

    (define (insert! s)
      (set-text! (string-append (string-head buf pt) s (string-tail buf pt))
		 (+ pt (string-length s))))

    (define (delete-range! from to)
      (if (< from to)
	  (set-text! (string-append (string-head buf from) (string-tail buf to))
		     (if (> pt to) (- pt (- to from)) (if (> pt from) from pt)))))

    ;; -- drawing --

    (define (display-text s)
      (list->string
       (map (lambda (c) (if (or (char=? c #\tab) (char<? c #\space)) #\space c))
	    (string->list s))))

    ;; Lines of the region: list of (prefix text-start text-end).
    (define (region-lines)
      (let ((pad (make-string (string-length prompt) #\space)))
	(let loop ((start 0) (first? #t) (acc '()))
	  (let ((end (line-end buf start)))
	    (let ((acc (cons (list (if first? prompt pad) start end) acc)))
	      (if (< end (string-length buf))
		  (loop (+ end 1) #f acc)
		  (reverse acc)))))))

    ;; QUICK?: in the styles of the text last analysed (carried-styles).
    (define (render! show-match? #!optional quick?)
      (let* ((w (- (terminal-width port) 1))
	     (hl (if show-match? (paren-highlights buf pt) '()))
	     (quick (and (not (default-object? quick?)) quick?))
	     (styles (if quick (carried-styles buf) (text-styles buf)))
	     (pieces '())		;of the row
	     (screen-rows '())		;the rows before, as written
	     (runs '())			;of the row: (style-name . string)
	     (rows '())
	     (row 0)
	     (target-row 0)
	     (target-col 0))
	(define (emit . strings) (set! pieces (append (reverse strings) pieces)))
	(define (end-row!)
	  (set! screen-rows (cons (apply string-append (reverse pieces)) screen-rows))
	  (set! pieces '()))
	(define (emit-line! prefix-text prefix-style s e)
	  ;; PREFIX-TEXT then BUF[S,E), wrapped by hand every W columns.  The
	  ;; colour codes go between pieces of D, never into D: the wrapping
	  ;; and the cursor position are computed from its length.
	  (let* ((d (string-append prefix-text (display-text (substring buf s e))))
		 (n (string-length d))
		 (p (string-length prefix-text)))
	    (define (style-at j)
	      (cond ((< j p) prefix-style)
		    ((memv (+ s (- j p)) hl) 'paren-match)
		    (else (vector-ref styles (+ s (- j p))))))
	    (if (and (<= s pt) (<= pt e))
		(let ((c (+ p (- pt s))))
		  (set! target-row (+ row (quotient c w)))
		  (set! target-col (remainder c w))))
	    (let chunk ((k 0))
	      (let ((from (* k w))
		    (to (min n (* (+ k 1) w))))
		(let run ((i from) (current #f))
		  (if (< i to)
		      (let* ((name (style-at i))
			     (j (let same ((j (+ i 1)))
				  (if (and (< j to) (eq? (style-at j) name))
				      (same (+ j 1))
				      j))))
			(if (not (eq? name current))
			    (emit (style-escape name)))
			(emit (substring d i j))
			(set! runs (cons (cons name (substring d i j)) runs))
			(run j name))
		      (if current (emit sgr-reset))))
		(set! rows (cons (reverse runs) rows))
		(set! runs '())
		(end-row!)
		(set! row (+ row 1))
		(if (< (* (+ k 1) w) (+ n 1))
		    (chunk (+ k 1)))))))
	(let loop ((lines (region-lines)) (first? #t))
	  (if (pair? lines)
	      (let ((l (car lines)))
		(emit-line! (car l) (and first? 'prompt) (cadr l) (caddr l))
		(loop (cdr lines) #f))))
	(if search
	    (begin
	      (emit (if (and (< search-pos 0) (> (string-length search) 0))
			"(failed reverse-i-search)`"
			"(reverse-i-search)`")
		    search "'")
	      (end-row!)
	      (set! row (+ row 1))))
	(if hint
	    ;; Under the input, wrapped every W columns, four lines at most.
	    (let* ((text (display-text hint))
		   (n (min (string-length text) (* 4 w))))
	      (let chunk ((i 0))
		(if (< i n)
		    (begin
		      (emit (style-escape 'hint)
			    (substring text i (min n (+ i w)))
			    sgr-reset)
		      (end-row!)
		      (set! row (+ row 1))
		      (chunk (+ i w)))))))
	(let ((written
	       (write-rows! (list->vector (reverse screen-rows))
			    w target-row target-col)))
	  (set! drawn-rows (reverse rows))
	  (set! drawn-styles styles)
	  ;; How much was written, and the cursor's row as {style}text.
	  (if trace-file
	      (trace "draw" (if quick "quick" "full") written
		     (apply string-append
			    (map (lambda (run)
				   (string-append
				    "{" (if (car run) (symbol->string (car run)) "")
				    "}" (cdr run)))
				 (list-ref drawn-rows target-row))))))))

    ;; Show the region's ROWS (strings), and put the cursor at TARGET-ROW
    ;; and TARGET-COL.  Only what changed is written: a key in a long input
    ;; writes a row, not the input.  (ConPTY shows a write of more than the
    ;; port's buffer, 4 kB or some 70 rows, in two frames 16 ms apart, the
    ;; first half drawn.)
    ;;
    ;; A region that fits in the window is where it was written, and new
    ;; rows at its end scroll the window up, as text does.  One taller than
    ;; the window is shown as a full-screen editor shows a file, on the
    ;; terminal's alternate screen: the window's rows, VIEW-ROWS, are the
    ;; region's from VIEW-TOP, and follow the cursor, moved by line feeds
    ;; at the window's bottom or by lines inserted at its top.  The
    ;; alternate screen has no scrollback, and so none of the region goes
    ;; there until it is left (leave-region!), not even when the window is
    ;; made smaller, which on the main screen puts the rows above the
    ;; cursor there.
    (define (write-rows! rows w target-row target-col)
      (let* ((n (vector-length rows))
	     (height (let ((h (output-port/y-size port)))
		       (and (exact-positive-integer? h) h)))
	     (tall? (and height (> n height)))
	     (same-size? (and drawn-screen
			      (eqv? w drawn-width)
			      (eqv? height drawn-height)))
	     (top (or view-top 0))
	     (cur (- cursor-row top))	;the cursor's row, from the top
	     (pieces (list (esc "[?25l") sgr-reset)))
	(define (emit . strings) (set! pieces (append (reverse strings) pieces)))
	(define (go! row)		;to ROW, counted from the top
	  (cond ((< row cur) (emit (esc "[" (number->string (- cur row)) "A")))
		((> row cur) (emit (esc "[" (number->string (- row cur)) "B"))))
	  (set! cur row))
	;; ROWS where OLD are: those that differ are written again, and
	;; those beyond OLD's below them.
	(define (fit! rows old)
	  (let ((n (vector-length rows))
		(m (vector-length old)))
	    (do ((i 0 (+ i 1)))
		((= i n))
	      (cond ((>= i m)
		     (go! (- i 1))
		     (emit "\r\n" (vector-ref rows i) (esc "[K"))
		     (set! cur i))
		    ((not (string=? (vector-ref rows i) (vector-ref old i)))
		     (go! i)
		     (emit "\r" (vector-ref rows i) (esc "[K")))))
	    (if (< n m)
		(begin (go! n) (emit "\r" (esc "[J"))))))
	;; Where the view of ROWS starts: the window follows the cursor, and
	;; the end if AT-END?.
	(define (view-start at-end?)
	  (max 0
	       (min (- n height)
		    (max (- target-row (- height 1))
			 (min target-row (if at-end? (- n height) top))))))
	;; The window's row J, as the view from TOP shows it.
	(define (wanted j)
	  (if (< (+ top j) n) (vector-ref rows (+ top j)) ""))
	;; The view's rows written, those that differ from VIEW-ROWS.
	(define (show!)
	  (do ((j 0 (+ j 1)))
	      ((= j height))
	    (let ((want (wanted j)))
	      (if (not (equal? want (vector-ref view-rows j)))
		  (begin
		    (go! j)
		    (emit "\r" want (esc "[K"))
		    (vector-set! view-rows j want))))))
	;; The view moved, if need be, and the window's rows with it.  Rows
	;; that come in at the bottom come as text scrolls, each written
	;; after its own line feed at the window's bottom row; those that
	;; come in at the top, into lines inserted there.  (Windows' ConPTY,
	;; and WezTerm's, send a line feed at the bottom on as one, with what
	;; was drawn before it at once; any other scroll, lines deleted or
	;; inserted, a reverse index or scroll margins, they send as every
	;; row of the window.)
	(define (view! at-end?)
	  (let ((d (- (view-start at-end?) top)))
	    (set! top (+ top d))
	    (cond ((>= (abs d) height) (vector-fill! view-rows #f))
		  ((> d 0)
		   (shift! d)
		   (go! (- height 1))
		   (do ((j (- height d) (+ j 1)))
		       ((= j height))
		     (let ((want (wanted j)))
		       (emit "\r\n" want (esc "[K"))
		       (vector-set! view-rows j want))))
		  ((< d 0)
		   (shift! d)
		   (go! 0)
		   (emit "\r" (esc "[" (number->string (- d)) "L"))))
	    (show!)))
	;; VIEW-ROWS once the window's rows have moved up D rows (down, if D
	;; is negative): those that come in are blank.
	(define (shift! d)
	  (let ((shifted (make-vector height "")))
	    (do ((j 0 (+ j 1)))
		((= j height))
	      (let ((k (+ j d)))
		(if (< -1 k height)
		    (vector-set! shifted j (vector-ref view-rows k)))))
	    (set! view-rows shifted)))
	;; The whole view, from the window's top.
	(define (fill! at-end?)
	  (set! top (view-start at-end?))
	  (set! view-rows (make-vector height #f))
	  (emit (esc "[H"))
	  (set! cur 0)
	  (show!))
	(cond ((not view-top)
	       (if (and same-size? (not tall?))
		   (fit! rows drawn-screen)
		   ;; A new region; or the window's size changed, and the
		   ;; console host and the terminal have each wrapped the rows
		   ;; anew; or the region no longer fits.
		   (begin
		     (go! 0)
		     (emit "\r" (esc "[J"))
		     (set! top 0)
		     (set! cur 0)
		     (if tall?
			 (begin
			   ;; The cursor shown, or OpenConsole sends where it is
			   ;; only after the switch, and the terminal saves (and
			   ;; keeps on the main screen) the wrong place.
			   (emit (esc "[?25h") (esc "[?1049h") (esc "[?25l"))
			   (fill! #t))
			 (fit! rows (vector ""))))))
	      ((not tall?)
	       ;; Back to the main screen, at the region's top.
	       (emit (esc "[?1049l") "\r" (esc "[J"))
	       (set! top 0)
	       (set! cur 0)
	       (fit! rows (vector "")))
	      (else
	       (let ((at-end? (= top (- (vector-length drawn-screen) drawn-height))))
		 (if same-size?
		     (view! at-end?)
		     (fill! at-end?)))))
	(go! (- target-row top))
	(emit "\r")
	(if (> target-col 0) (emit (esc "[" (number->string target-col) "C")))
	(emit (esc "[?25h"))
	(set! view-top (and tall? top))
	(set! cursor-row target-row)
	(set! drawn-screen rows)
	(set! drawn-width w)
	(set! drawn-height height)
	(let ((written (apply string-append (reverse pieces))))
	  (out written)
	  (flush-output port)
	  (string-length written))))

    ;; Leave the cursor on a fresh line below the region.  From a view, the
    ;; region is written whole on the main screen, from its top, so that
    ;; the scrollback has it once, in order.
    (define (leave-region!)
      (if view-top
	  (begin
	    (out (esc "[?25l") sgr-reset (esc "[?1049l") "\r" (esc "[J"))
	    (do ((i 0 (+ i 1)))
		((= i (vector-length drawn-screen)))
	      (if (> i 0) (out "\r\n"))
	      (out (vector-ref drawn-screen i)))
	    (out (esc "[?25h")))
	  (let ((down (if drawn-screen
			  (- (vector-length drawn-screen) 1 cursor-row)
			  0)))
	    (if (> down 0) (out (esc "[" (number->string down) "B")))))
      (out "\r\n")
      (check-size! port)
      (record-drawn-rows!)
      (set-port-previous! port #\newline)
      (set! cursor-row 0)
      (set! drawn-screen #f)
      (set! view-top #f)
      (flush-output port))

    ;; After a key, drawn at once in the styles the text had; then, unless
    ;; another key has come, the text is analysed and drawn again if that
    ;; changes its styles.  The analysis of a long text takes longer than
    ;; a key should.
    (define drawn-styles #f)
    (define (redraw!)
      (render! #t #t)
      (if (and (not (char-ready? port))
	       (not (equal? (text-styles buf) drawn-styles)))
	  (render! #t)))

    (define (finish! text)
      (set! search #f)
      (set! hint #f)
      (render! #f)
      (leave-region!)
      (set! done? #t)
      text)

    ;; -- history --

    (define (history-ref i) (list-ref history i))

    (define (history-move! delta)
      (let ((new (+ history-pos delta)))
	(if (and (>= new -1) (< new (length history)))
	    (begin
	      (if (= history-pos -1) (set! draft buf))
	      (set! history-pos new)
	      (let ((text (if (= new -1) draft (history-ref new))))
		;; Going back, land on the first line, so Up keeps going back;
		;; going forward, land on the last line.
		(set-text! text
			   (if (and (> delta 0) (>= new 0))
			       (line-end text 0)
			       (string-length text))))))))

    ;; -- motion --

    (define (word-left pos)
      (let skip ((i pos))
	(if (and (> i 0) (not (symbol-char? (string-ref buf (- i 1)))))
	    (skip (- i 1))
	    (token-start buf i))))

    (define (word-right pos)
      (let skip ((i pos))
	(if (and (< i (string-length buf)) (not (symbol-char? (string-ref buf i))))
	    (skip (+ i 1))
	    (token-end buf i))))

    (define (vertical! delta)
      ;; Move up or down a line inside BUF; #f if there is no such line.
      (let* ((ls (line-start buf pt))
	     (col (- pt ls)))
	(cond ((and (< delta 0) (> ls 0))
	       (let ((pls (line-start buf (- ls 1))))
		 (set! pt (min (+ pls col) (- ls 1)))
		 #t))
	      ((and (> delta 0) (< (line-end buf pt) (string-length buf)))
	       (let* ((nls (+ (line-end buf pt) 1))
		      (nle (line-end buf nls)))
		 (set! pt (min (+ nls col) nle))
		 #t))
	      (else #f))))

    ;; -- completion --

    (define (complete!)
      (if (eq? 'string (car (scan buf pt)))
	  (complete-file-name!)
	  (complete-name!)))

    (define (complete-name!)
      (let* ((start (token-start buf pt))
	     (prefix (substring buf start pt)))
	(if (string=? prefix "")
	    (insert! "  ")
	    ;; A prefix in capitals completes in lower case, where the
	    ;; reader folds case (ide-completions).
	    (complete-from! prefix (ide-completions prefix) string=?
			    (lambda (name)
			      (delete-range! start pt)
			      (insert! name))))))

    ;; In a string: a file name, in the directory typed so far (or the
    ;; working directory).  FROM is where its last part starts in BUF, after
    ;; the last / or \\ (an escaped backslash).  The name, and the
    ;; directory's folders, get the case they are listed in: "casetest/my"
    ;; is "CaseTest/MyFile.scm".
    (define (complete-file-name!)
      (let* ((open (let loop ((i (- pt 1)))
		     (if (and (char=? (string-ref buf i) #\")
			      (not (eq? 'string (car (scan buf i)))))
			 i
			 (loop (- i 1)))))
	     (from (let loop ((i (+ open 1)) (from (+ open 1)))
		     (cond ((>= i pt) from)
			   ((char=? (string-ref buf i) #\/) (loop (+ i 1) (+ i 1)))
			   ((char=? (string-ref buf i) #\\)
			    (if (and (< (+ i 1) pt)
				     (char=? (string-ref buf (+ i 1)) #\\))
				(loop (+ i 2) (+ i 2))
				(loop (+ i 2) from)))
			   (else (loop (+ i 1) from)))))
	     (dir (string-unescape (substring buf (+ open 1) from)))
	     (prefix (string-unescape (substring buf from pt))))
	(complete-from! prefix
			(file-name-completions dir prefix)
			file-name=?
			(lambda (name)
			  (let ((listed (listed-directory dir)))
			    (if (string=? listed dir)
				(delete-range! from pt)
				(begin
				  (delete-range! (+ open 1) pt)
				  (insert! (string-escape listed)))))
			  (insert! (string-escape name))))))

    ;; NAMES all start with PREFIX, as SAME? compares them: PUT! puts
    ;; their common start in its place, as the first has it; if that adds
    ;; nothing, a second Tab lists them.
    (define (complete-from! prefix names same? put!)
      (if (pair? names)
	  (let ((common (common-prefix names same?)))
	    (cond ((or (null? (cdr names))
		       (> (string-length common) (string-length prefix)))
		   (put! common))
		  ((eqv? last-key #\tab) (list-names! names))))))

    (define (list-names! names)
      (define (show . strings)		;recorded, as output is
	(write-string (apply string-append strings) port))
      (render! #f)
      (leave-region!)
      (let* ((shown (list-head names (min 300 (length names))))
	     (width (+ 2 (apply max (map string-length shown))))
	     (cols (max 1 (quotient (- (terminal-width port) 1) width))))
	(let loop ((names shown) (i 0))
	  (if (pair? names)
	      (begin
		(if (and (> i 0) (= 0 (remainder i cols))) (show "\n"))
		(show (if (null? (cdr names))
			  (car names)
			  (string-pad-right (car names) width)))
		(loop (cdr names) (+ i 1)))))
	(if (> (length names) (length shown))
	    (show "\n... and " (number->string (- (length names) (length shown)))
		 " more"))
	(show "\n")))

    ;; -- parameter hints --

    (define (show-hint!)
      (set! hint
	    (or (quietly
		 (lambda ()
		   (let ((name (call-name buf pt)))
		     (and name
			  (parameter-hint name (nearest-repl/environment))))))
		"(no procedure call here)")))

    ;; -- search --

    (define (search-from! start)
      (let loop ((i start))
	(cond ((>= i (length history)) (set! search-pos -1))
	      ((string-search-forward search (history-ref i) 0)
	       => (lambda (at)
		    (set! search-pos i)
		    (set-text! (history-ref i) at)))
	      (else (loop (+ i 1))))))

    (define (search-key! key)
      ;; Returns #t if the key was used by the search.
      (cond ((and (char? key) (char>=? key #\space) (not (char=? key #\delete)))
	     (set! search (string-append search (string key)))
	     (search-from! (max 0 search-pos))
	     #t)
	    ((or (eqv? key #\delete) (eqv? key #\backspace))
	     (if (> (string-length search) 0)
		 (set! search (string-head search (- (string-length search) 1))))
	     (search-from! 0)
	     #t)
	    ((eqv? key (integer->char 18))
	     (search-from! (+ search-pos 1))
	     #t)
	    (else
	     (set! search #f)
	     (eq? key 'escape))))

    ;; -- the key loop --

    (define (newline! sent?)
      ;; SENT?: the break came in sent text, which has its own indentation.
      (insert! (string #\newline))
      (if (not (or sent? (char-ready? port)))   ;typed, not pasted: indent
	  (insert! (make-string (indentation buf (- pt 1)) #\space))))

    (define (enter! sent?)
      (case (classify buf)
	((complete)
	 (add-history! buf)
	 (finish! buf))
	((incomplete) (newline! sent?) #f)
	(else
	 ;; Nothing to evaluate: a fresh prompt, like an empty line in Python.
	 (render! #f)
	 (leave-region!)
	 (set-text! "" 0)
	 #f)))

    (define (do-key! key)
      ;; Returns the text to submit, or #f to keep editing.
      (cond ((eq? key 'eof) (finish! (eof-object)))
	    ((and search (search-key! key)) #f)
	    ((char? key)
	     (let ((code (char->integer key)))
	       (cond ((char=? key #\return)
		      ;; A pasted CR LF is one line break.
		      (if (and (char-ready? port) (eqv? (peek-char port) #\newline))
			  (read-char port))
		      (enter! #f))
		     ((char=? key #\newline)
		      ;; Typed (Ctrl-J, or Ctrl-Enter in some terminals): a new
		      ;; line.  In pasted or sent text (vim-slime sends LF): Enter.
		      (if in-burst? (enter! #t) (begin (newline! #f) #f)))
		     ((char=? key #\tab)
		      (if (char-ready? port)	;pasted: keep it as text
			  (insert! (string #\tab))
			  (complete!))
		      #f)
		     ((or (= code 127) (= code 8))
		      (if (> pt 0) (delete-range! (- pt 1) pt))
		      #f)
		     ;; Ctrl-A, E, F, N, P and W, as in Emacs.
		     ((assv code '((1 . home) (5 . end) (6 . right) (14 . down) (16 . up)
				   (23 . backward-kill-word)))
		      => (lambda (alias) (do-key! (cdr alias))))
		     ((= code 4)
		      (cond ((string=? buf "")
			     (set-text! "(exit)" 6)
			     (finish! buf))
			    (else (do-key! 'delete))))
		     ((= code 11)
		      (let ((e (line-end buf pt)))
			(set! kill (substring buf pt (if (= e pt) (min (+ e 1) (string-length buf)) e)))
			(delete-range! pt (+ pt (string-length kill)))
			#f))
		     ((= code 25) (insert! kill) #f)
		     ((= code 12)	;the lines above the input go to the scrollback
		      (cond (view-top (out (esc "[?1049l")))
			    ((> cursor-row 0)
			     (out (esc "[" (number->string cursor-row) "A"))))
		      (out "\r" (esc "[J"))
		      (editor/clear port)
		      (set! screen-cleared? #f)
		      (set! cursor-row 0)
		      (set! drawn-screen #f)
		      (set! view-top #f)
		      #f)
		     ((= code 18)
		      (set! search "")
		      (set! search-pos -1)
		      #f)
		     ((< code 32) #f)
		     (else (insert! (string key)) #f))))
	    (else
	     (case key
	       ((newline) (newline! #f) #f)
	       ((show-parameters) (show-hint!) #f)
	       ((left) (set! pt (max 0 (- pt 1))) #f)
	       ((right) (set! pt (min (string-length buf) (+ pt 1))) #f)
	       ((home) (set! pt (line-start buf pt)) #f)
	       ((end) (set! pt (line-end buf pt)) #f)
	       ((word-left) (set! pt (word-left pt)) #f)
	       ((word-right) (set! pt (word-right pt)) #f)
	       ((delete) (delete-range! pt (min (string-length buf) (+ pt 1))) #f)
	       ((kill-word)
		(let ((e (word-right pt)))
		  (set! kill (substring buf pt e))
		  (delete-range! pt e)
		  #f))
	       ((backward-kill-word)
		(let ((s (word-left pt)))
		  (set! kill (substring buf s pt))
		  (delete-range! s pt)
		  #f))
	       ((up) (if (not (vertical! -1)) (history-move! 1)) #f)
	       ((down) (if (not (vertical! 1)) (history-move! -1)) #f)
	       (else #f)))))

    (dynamic-wind
     (lambda () #f)
     (lambda ()
       (fresh-line port)
       (if (not prompt-at-top?) (newline port))
       (set! prompt-at-top? #f)
       (set! screen-cleared? #f)
       ;; Raw input, and no CR/LF folding: with it, the port holds each CR
       ;; back until the next key shows whether an LF follows.
       (with-input-port-terminal-mode port 'raw
	 (lambda ()
	  (with-line-ending port 'newline
	   (lambda ()
	   (render! #t)
	   ;; A key read with no redraw since the one before, or within
	   ;; 30 ms of it, came in a burst: pasted or sent, not typed.
	   (let loop ((rendered? #t) (previous-time (real-time-clock)))
	     (let* ((key (read-key port))
		    (now (real-time-clock)))
	       (set! in-burst? (or (not rendered?) (< (- now previous-time) 30)))
	       (set! hint #f)           ;shown until the next key
	       (trace "key" (if (char? key) (char->integer key) key)
		      (if in-burst? "burst" ""))
	       (let ((result (do-key! key)))
		 (set! last-key key)
		 (or result
		     (if (char-ready? port)
			 (loop #f now)
			 (begin (redraw!) (loop #t now))))))))))))
     (lambda ()
       ;; Left by ^G, an error, ...: put the cursor below the input.
       (if (not done?)
	   (begin
	     (leave-region!)
	     (set! done? #t)))))))

;; Run THUNK with PORT's input line ending set to NAME.
(define (with-line-ending port name thunk)
  (let ((saved (port/line-ending port)))
    (dynamic-wind (lambda () (port/set-line-ending port name))
		  thunk
		  (lambda () (port/set-line-ending port saved)))))

;;;; Parameter hints (Shift-Tab)

;; The name of the call around POS in TEXT: the first word of the innermost
;; unclosed list that starts with a name, or else the name just before POS.
(define (call-name text pos)
  (define (name-from i)
    (let ((e (token-end text i)))
      (and (> e i)
	   (let ((s (substring text i e)))
	     (and (not (constant-token? s)) s)))))
  (or (let loop ((stack (cdr (scan text pos))))
	(and (pair? stack)
	     (or (name-from (+ (car stack) 1))
		 (loop (cdr stack)))))
      (name-from (token-start text pos))))

;; What to show for NAME in ENV: its parameters, if it is a procedure or
;; a special form.  They come from ide-arglist, quick: from the code's
;; debugging information (as for pa), or the special forms' list.
(define (parameter-hint name env)
  (let ((symbol (string->symbol name)))
    (case (environment-reference-type env symbol)
      ((unbound) (string-append name " is not defined"))
      ((unassigned) (string-append name " is not assigned yet"))
      ((macro)
       (or (ide-arglist symbol env #t)
	   (string-append name " is a special form")))
      (else
       (let ((object (environment-lookup env symbol)))
	 (cond ((not (procedure? object))
		(string-append name " is not a procedure"))
	       ((ide-arglist symbol env #t))
	       ((and (primitive-procedure? object)
		     (primitive-procedure-documentation object)))
	       (else
		(string-append name " takes "
			       (ide-arity-text (procedure-arity object))))))))))

;;;; Completion candidates

;; The names in directory DIR (as typed: relative to the working
;; directory) that start with PREFIX, as the system matches names
;; (file-name=?: without regard to case on Windows), in directory-read's
;; order; a directory's name ends in "/".
(define (file-name-completions dir prefix)
  (let ((n (string-length prefix)))
    (or (quietly
	 (lambda ()
	   (filter-map
	    (lambda (pathname)
	      (let ((name (file-namestring pathname)))
		(and (>= (string-length name) n)
		     (file-name=? prefix (string-head name n))
		     (if (file-directory? pathname)
			 (string-append name "/")
			 name))))
	    (directory-read
	     (merge-pathnames dir (working-directory-pathname))))))
	'())))

;; DIR, a directory as typed, with each folder named as its parent lists
;; it: "casetest/" is "CaseTest/" on Windows, which matches names without
;; regard to case.  The slashes, ".", ".." and a drive stay as typed.
(define (listed-directory dir)
  (let loop ((start 0) (i 0) (done ""))
    (cond ((= i (string-length dir))
	   (string-append done (substring dir start i)))
	  ((memv (string-ref dir i) '(#\/ #\\))
	   (loop (+ i 1)
		 (+ i 1)
		 (string-append done
				(listed-name done (substring dir start i))
				(string (string-ref dir i)))))
	  (else
	   (loop start (+ i 1) done)))))

(define (listed-name folder name)	;as FOLDER lists NAME, or as it is
  (or (and (not (member name '("" "." "..")))
	   (not (string-suffix? ":" name))
	   (quietly
	    (lambda ()
	      (find (lambda (listed) (file-name=? listed name))
		    (map file-namestring
			 (directory-read
			  (merge-pathnames folder (working-directory-pathname))
			  #f))))))
      name))

;; The text of a string literal's contents, and back.
(define (string-unescape text)
  (call-with-output-string
    (lambda (out)
      (let loop ((i 0))
	(if (< i (string-length text))
	    (if (and (char=? (string-ref text i) #\\)
		     (< (+ i 1) (string-length text)))
		(begin (write-char (string-ref text (+ i 1)) out)
		       (loop (+ i 2)))
		(begin (write-char (string-ref text i) out)
		       (loop (+ i 1)))))))))

(define (string-escape text)
  (call-with-output-string
    (lambda (out)
      (string-for-each (lambda (c)
			 (if (memv c '(#\\ #\")) (write-char #\\ out))
			 (write-char c out))
		       text))))

;; The longest start that STRINGS share, as SAME? compares strings, as
;; the first has it.
(define (common-prefix strings same?)
  (let ((first (car strings)))
    (string-head
     first
     (fold-left (lambda (n string)
		  (let loop ((i (min n (string-length string))))
		    (if (same? (string-head first i) (string-head string i))
			i
			(loop (- i 1)))))
		(string-length first)
		(cdr strings)))))

;;;; History file

(define (history-pathname)
  (or (env-value "MITSCHEME_REPL_HISTORY")
      (user-data-file "repl-history")))

(define (escape-entry s)
  (call-with-output-string
    (lambda (p)
      (for-each (lambda (c)
		  (cond ((char=? c #\\) (write-string "\\\\" p))
			((char=? c #\newline) (write-string "\\n" p))
			(else (write-char c p))))
		(string->list s)))))

(define (unescape-entry s)
  (call-with-output-string
    (lambda (p)
      (let loop ((cs (string->list s)))
	(if (pair? cs)
	    (if (and (char=? (car cs) #\\) (pair? (cdr cs)))
		(begin
		  (write-char (if (char=? (cadr cs) #\n) #\newline (cadr cs)) p)
		  (loop (cddr cs)))
		(begin
		  (write-char (car cs) p)
		  (loop (cdr cs)))))))))

(define (load-history!)
  (set! history-file (history-pathname))
  (quietly
   (lambda ()
     (if (file-exists? history-file)
	 (let ((entries
		(call-with-input-file history-file
		  (lambda (p)
		    (let loop ((acc '()))
		      (let ((line (read-line p)))
			(if (eof-object? line)
			    acc
			    (loop (if (string=? line "")
				      acc
				      (cons (unescape-entry line) acc))))))))))
	   (set! history (list-head entries (min history-max (length entries))))
	   (if (> (length entries) (* 2 history-max))
	       (call-with-output-file history-file
		 (lambda (p)
		   (for-each (lambda (e) (write-string (escape-entry e) p) (newline p))
			     (reverse history))))))))))

(define (add-history! text)
  (let ((text (string-trim-right text)))
    (if (and (not (string=? text ""))
	     (not (and (pair? history) (string=? text (car history)))))
	(begin
	  (set! history (cons text history))
	  (if (> (length history) history-max)
	      (set! history (list-head history history-max)))
	  (if history-file
	      (quietly
	       (lambda ()
		 (let ((directory (directory-pathname history-file)))
		   (if (not (file-directory? directory))
		       (make-directory directory)))
		 (call-with-append-file history-file
		   (lambda (p)
		     (write-string (escape-entry text) p)
		     (newline p))))))))))
