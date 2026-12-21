;;;; Line editor for the MIT/GNU Scheme REPL on a terminal
;;;
;;; Loaded by install.scm into a private environment that extends the
;;; (runtime emacs-interface) package, which can see the console port's
;;; internals.  It gives the console port its own `prompt-for-command-
;;; expression' operation (the hook the Emacs interface uses), so only the
;;; REPL's "1 ]=>" prompts are edited; everything else (debugger keys,
;;; y-or-n questions, programs that read the console) is unchanged.
;;;
;;; Keys:  Enter submits when the input is a complete expression, and
;;; otherwise starts a new, indented line.  Ctrl-Enter or Alt-Enter (or
;;; Shift-Enter where the terminal tells it apart) always starts a new
;;; line.  Up/Down move between lines and through history.  Left/Right,
;;; Home/End, Ctrl-Left/Right, Ctrl-A/E/B/F/P/N, Backspace, Delete,
;;; Ctrl-K/U/W/Y (kill/yank), Tab completes names (file names inside a
;;; string), Shift-Tab shows the parameters of the call being typed,
;;; Ctrl-R searches history, Ctrl-L redraws, Ctrl-D on an empty line asks
;;; to exit.  Ctrl-C and Ctrl-G keep their MIT meanings.
;;;
;;; Line breaks inside pasted or sent text (vim-slime sends LF) act like
;;; Enter, so sent code runs form by form; a line break typed on its own
;;; with Ctrl-J or Ctrl-Enter only starts a new line.
;;;
;;; Colours: the prompt and the input are coloured as they are typed, and
;;; so are values and error messages (see "Colouring" below).  Colours and
;;; a few other settings come from repl-settings.scm in the user's folder
;;; for MIT Scheme, %APPDATA%\MIT-Scheme (or the file named by
;;; MITSCHEME_REPL_SETTINGS), which is Scheme and is read again at the next
;;; prompt whenever it changes.  NO_COLOR turns colours off.
;;;
;;; Errors: by default an error prints its report and the same prompt comes
;;; back, as in Python; (error-levels #t) keeps MIT's "2 error>" levels.  An
;;; unbound name gets a "Did you mean" of names a typing slip away.  An
;;; evaluation that takes a while says how long it took (show-time).
;;;
;;; History is kept in the file named by MITSCHEME_REPL_HISTORY (default
;;; repl-history in that folder).  MITSCHEME_PLAIN_REPL=1 leaves the REPL
;;; alone.
;;; (line-editor #f) turns it off for the session, (line-editor #t) on.

(declare (usual-integrations))

(define history '())			;newest first
(define history-file #f)
(define pending-port #f)		;rest of the last submitted text
(define base-port-type #f)
(define editor-port-type #f)

(define trace-file #f)			;MITSCHEME_REPL_TRACE, read by install!

(define (trace . items)
  (if trace-file
      (call-with-append-file trace-file
	(lambda (p)
	  (for-each (lambda (x) (display x p) (write-char #\space p)) items)
	  (newline p)))))

(define (env-flag? name)
  (let ((v (get-environment-variable name)))
    (and v (not (string=? v "")) (not (string=? v "0")))))

;;; Both directions must be a terminal: not a pipe or a file, as with
;;; input from a file or Emacs's run-scheme, and not a dumb terminal.
(define (console-terminal? port)
  (let ((in (input-port-channel port))
	(out (output-port-channel port))
	(term (get-environment-variable "TERM")))
    (and in
	 out
	 (channel-type=terminal? in)
	 (channel-type=terminal? out)
	 (not (and term (string=? term "dumb"))))))

(define (line-editor:install!)		;#t if the editor is (now) on
  (let ((port the-console-port))
    (set! trace-file
	  (let ((name (get-environment-variable "MITSCHEME_REPL_TRACE")))
	    (and name (not (string=? name "")) name)))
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
	  (set! base-clear (textual-port-operation port 'clear))
	  (set! editor-port-type
		(make-textual-port-type
		 `((prompt-for-command-expression
		    ,editor/prompt-for-command-expression)
		   (clear ,editor/clear))
		 base-port-type))
	  (refresh-settings! port)
	  (load-history!)
	  (set-textual-port-type! the-console-port editor-port-type)
	  (install-output-colors!)
	  #t))
     (else #f))))

(define (line-editor:uninstall!)
  (if editor-port-type
      (begin
	(uninstall-output-colors!)
	(if (eq? (textual-port-type the-console-port) editor-port-type)
	    (set-textual-port-type! the-console-port base-port-type))
	(set! editor-port-type #f)
	(set! pending-port #f))))

(environment-define system-global-environment 'line-editor
  (lambda (on?)
    (if on? (line-editor:install!) (begin (line-editor:uninstall!) #f))))

;;; (clear) clears the screen and prints nothing: no ";No value" message
;;; for it, and no blank line above the next prompt.
(define base-clear #f)
(define screen-cleared? #f)		;by (clear), in this evaluation
(define prompt-at-top? #f)		;the next prompt goes on the top line

;;; The microcode's clear scrolls the screen's lines into the terminal's
;;; scrollback, as far as the cursor: output still in the port's buffer
;;; must be out first.
(define (editor/clear port)
  (flush-output port)
  (if base-clear (base-clear port))
  (set! screen-cleared? #t))

;;; When a band starts: decide again, for this terminal and these
;;; settings, even if the band was saved with the editor on.
(define (line-editor:restart!)
  (line-editor:uninstall!)
  (line-editor:install!))

;;;; The prompt operation

(define (editor/prompt-for-command-expression port prompt level)
  (trace "op-enter" level)
  (let ((prompt
	 (if (pair? prompt)
	     (string-append (number->string level) " " (cdr prompt))
	     prompt)))
    (refresh-settings! port)
    (or (next-pending-datum port prompt)
	(let ((text (edit-line/safe port prompt)))
	  (cond ((eof-object? text) text)
		((string? text)
		 (let ((p (open-input-string text)))
		   (let ((datum (read p)))
		     (trace "op-return" datum)
		     (set! pending-port p)
		     (if (eof-object? datum)
			 (editor/prompt-for-command-expression port prompt level)
			 datum))))
		(else
		 ;; The editor failed and turned itself off: read plainly.
		 (fresh-line port)
		 (newline port)
		 (write-string prompt port)
		 (flush-output port)
		 (with-input-port-terminal-mode port 'cooked
		   (lambda () (read port)))))))))

;; Several expressions submitted at once run one per prompt, as when they
;; are typed on one line without the editor.
(define (next-pending-datum port prompt)
  (and pending-port
       (let ((p pending-port))
	 (set! pending-port #f)
	 (let ((datum (read p)))
	   (and (not (eof-object? datum))
		(begin
		  (set! pending-port p)
		  (fresh-line port)
		  (newline port)
		  (write-string prompt port)
		  (fresh-line port)
		  (flush-output port)
		  datum))))))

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
;; line-comment, block-comment or bar; stack lists the indexes of the
;; unclosed open parentheses, innermost first.
(define (scan text end)
  (let loop ((i 0) (state 'code) (stack '()) (depth 0))
    (if (>= i end)
	(cons state stack)
	(let ((c (string-ref text i))
	      (next (and (< (+ i 1) end) (string-ref text (+ i 1)))))
	  (case state
	    ((code)
	     (cond ((open-paren? c) (loop (+ i 1) 'code (cons i stack) 0))
		   ((close-paren? c)
		    (loop (+ i 1) 'code (if (pair? stack) (cdr stack) '()) 0))
		   ((char=? c #\") (loop (+ i 1) 'string stack 0))
		   ((char=? c #\;) (loop (+ i 1) 'line-comment stack 0))
		   ((char=? c #\|) (loop (+ i 1) 'bar stack 0))
		   ((and (char=? c #\#) next (char=? next #\|))
		    (loop (+ i 2) 'block-comment stack 1))
		   ((and (char=? c #\#) next (char=? next #\\))
		    (loop (+ i 3) 'code stack 0))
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
       (close-paren? (string-ref text (- pos 1)))
       (let ((s (scan text (- pos 1))))
	 (and (eq? (car s) 'code)
	      (pair? (cdr s))
	      (cadr s)))))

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
		     (head-end (let loop ((i head-start))
				 (if (and (< i pos)
					  (symbol-char? (string-ref text i)))
				     (loop (+ i 1))
				     i)))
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
;;; `history-size', `error-levels', `show-time', `float-digits' and
;;; `math-display'.  It is read when the editor starts, and again before a
;;; prompt whenever it has changed.  If it signals an error, that is
;;; reported in one line and the defaults are used until it is fixed.

(define style-names
  '(prompt keyword definition string number quoted comment paren-match
    hint value error restarts time))

(define default-styles
  '((prompt bold magenta)
    (keyword bold blue)
    (definition bold)
    (string green)
    (number yellow)
    (quoted cyan)
    (comment dim)
    (paren-match reverse)
    (hint dim)
    (value)
    (error bold red)
    (restarts)
    (time dim)))

(define color-names '(black red green yellow blue magenta cyan white))

(define attribute-codes
  '((bold . 1) (dim . 2) (italic . 3) (underline . 4) (reverse . 7)))

;; The settings in force.
(define colors? #t)
(define style-codes '())		;((style-name . escape-sequence) ...)
(define extra-keywords '())		;strings
(define extra-body-forms '())		;strings
(define history-max 2000)
(define error-levels? #f)		;#t: errors open MIT's nested error REPLs
(define show-time-ms 2000)		;report evaluations this long, or #f
(define float-digits #f)		;significant digits of values, or #f

(define sgr-reset (string #\escape #\[ #\0 #\m))

(define (style-code name)		;#f: NAME shows as plain text
  (let ((entry (assq name style-codes)))
    (and entry (cdr entry))))

;; The SGR number for a style word, or #f if it is not one.
(define (style-word-code word)
  (define (color s base)
    (let ((tail (memq (string->symbol s) color-names)))
      (and tail (+ base (- (length color-names) (length tail))))))
  (and (symbol? word)
       (let ((s (symbol->string word)))
	 (cond ((assq word attribute-codes) => cdr)
	       ((eq? word 'default) 39)
	       ((string-prefix? "on-bright-" s) (color (string-tail s 10) 100))
	       ((string-prefix? "on-" s) (color (string-tail s 3) 40))
	       ((string-prefix? "bright-" s) (color (string-tail s 7) 90))
	       (else (color s 30))))))

(define (style-words->sgr words)	;#f for no words
  (and (pair? words)
       (string-append
	(string #\escape) "[0"
	(apply string-append
	       (map (lambda (w) (string-append ";" (number->string (style-word-code w))))
		    words))
	"m")))

(define (default-settings)
  (list (cons 'colors #t)
	(cons 'styles default-styles)
	(cons 'keywords '())
	(cons 'indent-body '())
	(cons 'history-size 2000)
	(cons 'error-levels #f)
	(cons 'show-time 2)
	(cons 'float-digits #f)
	(cons 'math-display #f)))

(define (apply-settings! s)
  (define (get key) (cdr (assq key s)))
  (let ((no-color (get-environment-variable "NO_COLOR")))
    (set! colors? (and (get 'colors) (not (and no-color (not (string=? no-color "")))))))
  ;; Without colours only the parenthesis match (reverse video) is kept.
  (set! style-codes
	(filter-map (lambda (entry)
		      (and (or colors? (eq? (car entry) 'paren-match))
			   (let ((code (style-words->sgr (cdr entry))))
			     (and code (cons (car entry) code)))))
		    (get 'styles)))
  (set! extra-keywords (get 'keywords))
  (set! extra-body-forms (get 'indent-body))
  (set! history-max (get 'history-size))
  (set! error-levels? (get 'error-levels))
  (set! show-time-ms (let ((s (get 'show-time))) (and s (* 1000 s))))
  (set! float-digits (get 'float-digits))
  (set-math-display! (get 'math-display)))

;; The switch is in scmutils' REPL printer (its kernel/custom-repl.scm, as
;; changed for Windows), when scmutils is loaded.
(define (set-math-display! on?)
  (quietly
   (lambda ()
     (let ((env (environment-lookup user-initial-environment
				    'scmutils-base-environment)))
       (if (environment-bound? env 'scmutils/math-display?)
	   (environment-assign! env 'scmutils/math-display? on?))))))

;; The environment the settings file runs in; its procedures change S.
(define (settings-environment s)
  (let ((env (extend-top-level-environment system-global-environment)))
    (define (get key) (cdr (assq key s)))
    (define (put! key value) (set-cdr! (assq key s) value))
    (define (name->string name)
      (cond ((symbol? name) (symbol->string name))
	    ((string? name) name)
	    (else (error "Not a name:" name))))
    (environment-define env 'colors
      (lambda (on?)
	(if (not (boolean? on?)) (error "colors takes #t or #f, not" on?))
	(put! 'colors on?)))
    (environment-define env 'style
      (lambda (name words)
	(if (not (memq name style-names)) (error "Unknown style name:" name))
	(if (not (list? words)) (error "A style is a list of words, not" words))
	(for-each (lambda (w)
		    (if (not (style-word-code w)) (error "Unknown style word:" w)))
		  words)
	(put! 'styles (cons (cons name words) (del-assq name (get 'styles))))))
    (environment-define env 'keywords
      (lambda names
	(put! 'keywords (append (get 'keywords) (map name->string names)))))
    (environment-define env 'indent-body
      (lambda names
	(put! 'indent-body (append (get 'indent-body) (map name->string names)))))
    (environment-define env 'history-size
      (lambda (n)
	(if (not (and (exact-integer? n) (> n 0)))
	    (error "history-size takes a positive whole number, not" n))
	(put! 'history-size n)))
    (environment-define env 'error-levels
      (lambda (on?)
	(if (not (boolean? on?)) (error "error-levels takes #t or #f, not" on?))
	(put! 'error-levels on?)))
    (environment-define env 'show-time
      (lambda (seconds)
	(if (not (or (not seconds) (and (real? seconds) (>= seconds 0))))
	    (error "show-time takes a number of seconds or #f, not" seconds))
	(put! 'show-time seconds)))
    (environment-define env 'float-digits
      (lambda (n)
	(if (not (or (not n) (and (exact-integer? n) (<= 1 n 17))))
	    (error "float-digits takes a number of digits (1 to 17) or #f, not" n))
	(put! 'float-digits n)))
    (environment-define env 'math-display
      (lambda (on?)
	(if (not (boolean? on?)) (error "math-display takes #t or #f, not" on?))
	(put! 'math-display on?)))
    env))

;; The user's folder for MIT Scheme: %APPDATA%\MIT-Scheme on Windows,
;; otherwise ~/.mit-scheme.  Computed when needed, since this file is
;; built into bands that run on other machines.
(define (user-data-directory)
  (let ((appdata (get-environment-variable "APPDATA")))
    (if (and appdata (not (string=? appdata "")))
	(pathname-as-directory
	 (merge-pathnames "MIT-Scheme" (pathname-as-directory appdata)))
	(pathname-as-directory
	 (merge-pathnames ".mit-scheme" (user-homedir-pathname))))))

(define (user-data-file name)
  (->namestring (merge-pathnames name (user-data-directory))))

(define (settings-pathname)
  (let ((v (get-environment-variable "MITSCHEME_REPL_SETTINGS")))
    (if (and v (not (string=? v "")))
	v
	(user-data-file "repl-settings.scm"))))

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
		  (apply-settings! (default-settings))
		  (fresh-line port)
		  (write-string ";" port)
		  (write-string (file-namestring pathname) port)
		  (write-string ": " port)
		  (write-string problem port)
		  (write-string " -- using the default settings." port)
		  (newline port))
		(apply-settings! s)))))))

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

(define special-forms
  '("define" "define-syntax" "define-record-type" "define-integrable"
    "define-structure" "define-values" "lambda" "named-lambda" "let" "let*"
    "letrec" "letrec*" "let-values" "let*-values" "let-syntax"
    "letrec-syntax" "fluid-let" "parameterize" "if" "cond" "case" "and" "or"
    "when" "unless" "do" "begin" "set!" "quote" "quasiquote" "unquote"
    "unquote-splicing" "delay" "delay-force" "cons-stream" "else" "guard"
    "case-lambda" "receive" "syntax-rules" "the-environment"))

(define (keyword? token)
  (or (member token special-forms)
      (member token extra-keywords)))

(define (char-at text i)		;#f past the end
  (and (< i (string-length text)) (string-ref text i)))

(define (token-end text i)
  (let ((n (string-length text)))
    (let loop ((j i))
      (if (and (< j n) (symbol-char? (string-ref text j)))
	  (loop (+ j 1))
	  (min j n)))))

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

;; A vector giving each character of TEXT the name of its style, or #f.
(define (syntax-styles text)
  (let* ((n (string-length text))
	 (styles (make-vector n #f)))
    (define (paint! from to style)
      (do ((i from (+ i 1))) ((>= i to)) (vector-set! styles i style)))
    ;; HEAD?: the next token is the first in a list.  DEF?: the next
    ;; symbol is the name that a define form defines.
    (let loop ((i 0) (head? #f) (def? #f))
      (if (< i n)
	  (let ((c (string-ref text i))
		(next (char-at text (+ i 1))))
	    (cond ((char-whitespace? c) (loop (+ i 1) head? def?))
		  ((open-paren? c) (loop (+ i 1) #t def?))
		  ((close-paren? c) (loop (+ i 1) #f #f))
		  ((char=? c #\;)
		   (let ((e (line-end text i)))
		     (paint! i e 'comment)
		     (loop e head? def?)))
		  ((char=? c #\")
		   (let ((e (string-literal-end text (+ i 1))))
		     (paint! i e 'string)
		     (loop e #f #f)))
		  ((and (char=? c #\#) (eqv? next #\|))
		   (let ((e (block-comment-end text (+ i 2))))
		     (paint! i e 'comment)
		     (loop e head? def?)))
		  ((and (char=? c #\#) (eqv? next #\;))
		   (paint! i (+ i 2) 'comment)
		   (loop (+ i 2) head? def?))
		  ((and (char=? c #\#) (eqv? next #\\)) ;#\a #\space #\(
		   (let ((e (if (< (+ i 3) n) (token-end text (+ i 3)) n)))
		     (paint! i e 'number)
		     (loop e #f #f)))
		  ((char=? c #\|)		;|a symbol|
		   (loop (let ((e (string-search-forward "|" text (+ i 1))))
			   (if e (+ e 1) n))
			 #f #f))
		  ((memv c '(#\' #\` #\,))
		   (let* ((j (if (and (char=? c #\,) (eqv? next #\@)) (+ i 2) (+ i 1)))
			  (e (token-end text j)))
		     (if (= e j)
			 (begin (paint! i j 'quoted) (loop j #f def?))
			 (begin
			   (paint! i e (if (constant-token? (substring text j e))
					   'number
					   'quoted))
			   (loop e #f #f)))))
		  (else
		   (let* ((e (max (+ i 1) (token-end text i)))
			  (token (substring text i e)))
		     (cond ((constant-token? token)
			    (paint! i e 'number)
			    (loop e #f #f))
			   ((and head? (keyword? token))
			    (paint! i e 'keyword)
			    (loop e #f (string-prefix? "define" token)))
			   (def?
			    (paint! i e 'definition)
			    (loop e #f #f))
			   (else (loop e #f #f)))))))
	  styles))))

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
(define port-previous
  (environment-lookup (->environment '(runtime port)) 'textual-port-previous))
(define set-port-previous!
  (environment-lookup (->environment '(runtime port)) 'set-textual-port-previous!))

(define (write-style port name)		;NAME's style from here on; #f: plain
  (let ((previous (port-previous port)))
    (write-string (or (and name (style-code name)) sgr-reset) port)
    (set-port-previous! port previous)))

(define saved-repl-write #f)
(define saved-repl-message #f)
(define saved-restarts-message #f)
(define saved-repl-eval #f)
(define last-eval-start #f)		;when the evaluation being printed began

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
	(start last-eval-start))
    (set! last-eval-start #f)
    (cond ((and screen-cleared?
		(eq? port the-console-port)
		(or (null? vals)
		    (and (null? (cdr vals)) (undefined-value? (car vals)))))
	   (set! prompt-at-top? #t))
	  ((and (eq? port the-console-port) (style-code 'value))
	   (dynamic-wind (lambda () (write-style port 'value))
			 (lambda () (write-values vals s-expression repl))
			 (lambda () (write-style port #f))))
	  (else
	   (write-values vals s-expression repl)))
    (let ((elapsed (and start (- (real-time-clock) start))))
      (if (and elapsed show-time-ms (>= elapsed show-time-ms)
	       (eq? port the-console-port))
	  (begin
	    (fresh-line port)
	    (if (style-code 'time) (write-style port 'time))
	    (write-string (string-append ";Took " (duration-text elapsed)) port)
	    (if (style-code 'time) (write-style port #f)))))))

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
	    (if (and (eq? port the-console-port) (style-code 'error))
		(write-style port 'error))))
	 (if (stay-at-prompt? repl condition)
	     (without-restart-list
	      (lambda () (saved-repl-message repl message)))
	     (saved-repl-message repl message))
	 (cmdl-message/active
	  (lambda (port)
	    (if (and (eq? port the-console-port) (style-code 'error))
		(write-style port #f))
	    (if (eq? port the-console-port)
		(suggest-names port condition)))))
	(saved-repl-message repl message))))

(define (without-restart-list thunk)
  (let ((saved #t))
    (dynamic-wind
     (lambda ()
       (set! saved (environment-lookup rep-environment
				       'repl:allow-restart-notifications?))
       (environment-assign! rep-environment
			    'repl:allow-restart-notifications? #f))
     thunk
     (lambda ()
       (environment-assign! rep-environment
			    'repl:allow-restart-notifications? saved)))))

(define (editor-error-decision repl condition)
  (if (stay-at-prompt? repl condition)
      ;; Back to the level the error came from, quietly (no ";Up!").
      ((restart/effector (parent-abort-restart repl)) (cmdl-message/append))))

(define (colored-restarts-message condition)
  (cmdl-message/append
   (cmdl-message/active
    (lambda (port)
      (if (and (eq? port the-console-port)
	       (or (style-code 'error) (style-code 'restarts)))
	  (write-style port 'restarts))))
   (saved-restarts-message condition)))

(define (install-output-colors!)
  (quietly
   (lambda ()
     (let ((current (environment-lookup rep-environment 'hook/repl-write)))
       (if (not (eq? current colored-repl-write))
	   (begin
	     (set! saved-repl-write current)
	     (environment-assign! rep-environment 'hook/repl-write
				  colored-repl-write))))
     (let ((current
	    (environment-lookup rep-environment 'condition-restarts-message)))
       (if (not (eq? current colored-restarts-message))
	   (begin
	     (set! saved-restarts-message current)
	     (environment-assign! rep-environment 'condition-restarts-message
				  colored-restarts-message))))
     (let ((current (environment-lookup rep-environment 'make-repl-message)))
       (if (not (eq? current colored-repl-message))
	   (begin
	     (set! saved-repl-message current)
	     (environment-assign! rep-environment 'make-repl-message
				  colored-repl-message))))
     (let ((current (environment-lookup rep-environment 'hook/repl-eval)))
       (if (not (eq? current timed-repl-eval))
	   (begin
	     (set! saved-repl-eval current)
	     (environment-assign! rep-environment 'hook/repl-eval
				  timed-repl-eval))))
     ;; Taken only if free: the Emacs interface uses it too.
     (if (not (environment-lookup rep-environment 'hook/error-decision))
	 (environment-assign! rep-environment 'hook/error-decision
			      editor-error-decision)))))

(define (uninstall-output-colors!)
  (quietly
   (lambda ()
     (if (eq? (environment-lookup rep-environment 'hook/repl-write)
	      colored-repl-write)
	 (environment-assign! rep-environment 'hook/repl-write
			      saved-repl-write))
     (if (eq? (environment-lookup rep-environment 'condition-restarts-message)
	      colored-restarts-message)
	 (environment-assign! rep-environment 'condition-restarts-message
			      saved-restarts-message))
     (if (eq? (environment-lookup rep-environment 'make-repl-message)
	      colored-repl-message)
	 (environment-assign! rep-environment 'make-repl-message
			      saved-repl-message))
     (if (eq? (environment-lookup rep-environment 'hook/repl-eval)
	      timed-repl-eval)
	 (environment-assign! rep-environment 'hook/repl-eval
			      saved-repl-eval))
     (if (eq? (environment-lookup rep-environment 'hook/error-decision)
	      editor-error-decision)
	 (environment-assign! rep-environment 'hook/error-decision #f)))))

;;;; Did you mean

;;; After "Unbound variable: foo", the names bound where foo was looked up
;;; that are a few typing slips from it (a letter left out, added or
;;; changed, or two swapped), nearest first.

(define (suggest-names port condition)
  (if (eq? (condition/type condition) condition-type:unbound-variable)
      (let ((names (quietly
		    (lambda ()
		      (similar-names (access-condition condition 'location)
				     (access-condition condition 'environment))))))
	(if (pair? names)
	    (begin
	      (fresh-line port)
	      (if (style-code 'hint) (write-style port 'hint))
	      (write-string ";Did you mean " port)
	      (write-string (names-text names) port)
	      (write-string "?" port)
	      (if (style-code 'hint) (write-style port #f)))))))

(define (names-text names)		;"a", "a or b", "a, b or c"
  (cond ((null? (cdr names)) (car names))
	((null? (cddr names)) (string-append (car names) " or " (cadr names)))
	(else (string-append (car names) ", " (names-text (cdr names))))))

(define (similar-names name env)
  (let* ((s (symbol->string name))
	 (n (string-length s))
	 ;; Every short name is a slip from a name of one or two letters.
	 (limit (cond ((< n 3) 0) ((< n 6) 1) (else (min 3 (quotient n 3))))))
    (define (add-near found candidate)	;(distance . name) ...
      (let ((c (symbol->string candidate)))
	(if (and (<= (abs (- (string-length c) n)) limit)
		 (not (string=? c s)))
	    (let ((d (typing-distance s c limit)))
	      (if d (cons (cons d c) found) found))
	    found)))
    (define (nearer? a b)
      (or (< (car a) (car b))
	  (and (= (car a) (car b)) (string<? (cdr a) (cdr b)))))
    (if (= limit 0)
	'()
	(let loop ((env env) (found '()))
	  (let ((found (fold-left add-near found (environment-bound-names env))))
	    (if (environment-has-parent? env)
		(loop (environment-parent env) found)
		;; A name bound in more than one frame comes once.
		(let ((names (dedupe (map cdr (sort found nearer?)))))
		  (list-head names (min 3 (length names))))))))))

;; The number of slips between A and B, or #f if more than LIMIT (the
;; optimal string alignment distance, a row at a time, given up as soon
;; as a whole row is over the limit).
(define (typing-distance a b limit)
  (let ((n (string-length a))
	(m (string-length b)))
    (let loop ((i 1)
	       (prev2 #f)
	       (prev (make-initialized-vector (+ m 1) (lambda (j) j))))
      (if (> i n)
	  (let ((d (vector-ref prev m)))
	    (and (<= d limit) d))
	  (let ((row (make-vector (+ m 1)))
		(ai (string-ref a (- i 1))))
	    (vector-set! row 0 i)
	    (let columns ((j 1) (best i))
	      (if (> j m)
		  (and (<= best limit) (loop (+ i 1) prev row))
		  (let* ((bj (string-ref b (- j 1)))
			 (d (min (+ 1 (vector-ref prev j))
				 (+ 1 (vector-ref row (- j 1)))
				 (+ (if (char=? ai bj) 0 1)
				    (vector-ref prev (- j 1)))))
			 (d (if (and prev2 (> j 1)
				     (char=? ai (string-ref b (- j 2)))
				     (char=? (string-ref a (- i 2)) bj))
				(min d (+ 1 (vector-ref prev2 (- j 2))))
				d)))
		    (vector-set! row j d)
		    (columns (+ j 1) (min best d))))))))))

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

;; Windows "win32-input-mode" key reports: ESC [ Vk;Sc;Uc;Kd;Cs;Rc _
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
  (let ((buf "")
	(pt 0)
	(cursor-row 0)			;cursor's row within the drawn region
	(region-rows 1)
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
      (for-each (lambda (s) (write-string s port)) strings))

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

    (define (render! show-match?)
      (let* ((w (- (terminal-width port) 1))
	     (hl (and show-match? (matching-open buf pt)))
	     (styles (syntax-styles buf))
	     (pieces '())
	     (row 0)
	     (target-row 0)
	     (target-col 0))
	(define (emit . strings) (set! pieces (append (reverse strings) pieces)))
	(define (emit-line! prefix-text prefix-style s e)
	  ;; PREFIX-TEXT then BUF[S,E), wrapped by hand every W columns.  The
	  ;; colour codes go between pieces of D, never into D: the wrapping
	  ;; and the cursor position are computed from its length.
	  (let* ((d (string-append prefix-text (display-text (substring buf s e))))
		 (n (string-length d))
		 (p (string-length prefix-text)))
	    (define (style-at j)
	      (let ((name (cond ((< j p) prefix-style)
				((eqv? (+ s (- j p)) hl) 'paren-match)
				(else (vector-ref styles (+ s (- j p)))))))
		(and name (style-code name) name)))
	    (if (and (<= s pt) (<= pt e))
		(let ((c (+ p (- pt s))))
		  (set! target-row (+ row (quotient c w)))
		  (set! target-col (remainder c w))))
	    (let chunk ((k 0))
	      (let ((from (* k w))
		    (to (min n (* (+ k 1) w))))
		(if (> k 0) (emit "\r\n"))
		(let run ((i from) (current #f))
		  (if (< i to)
		      (let* ((name (style-at i))
			     (j (let same ((j (+ i 1)))
				  (if (and (< j to) (eq? (style-at j) name))
				      (same (+ j 1))
				      j))))
			(if (not (eq? name current))
			    (emit (if name (style-code name) sgr-reset)))
			(emit (substring d i j))
			(run j name))
		      (if current (emit sgr-reset))))
		(set! row (+ row 1))
		(if (< (* (+ k 1) w) (+ n 1))
		    (chunk (+ k 1)))))))
	(emit sgr-reset (esc "[?25l"))
	(if (> cursor-row 0) (emit (esc "[" (number->string cursor-row) "A")))
	(emit "\r" (esc "[J"))
	(let loop ((lines (region-lines)) (first? #t))
	  (if (pair? lines)
	      (let ((l (car lines)))
		(if (not first?) (emit "\r\n"))
		(emit-line! (car l) (and first? 'prompt) (cadr l) (caddr l))
		(loop (cdr lines) #f))))
	(if search
	    (begin
	      (emit "\r\n")
	      (emit (if (and (< search-pos 0) (> (string-length search) 0))
			"(failed reverse-i-search)`"
			"(reverse-i-search)`")
		    search "'")
	      (set! row (+ row 1))))
	(if hint
	    ;; Under the input, wrapped every W columns, four lines at most.
	    (let* ((text (display-text hint))
		   (n (min (string-length text) (* 4 w))))
	      (let chunk ((i 0))
		(if (< i n)
		    (begin
		      (emit "\r\n")
		      (if (style-code 'hint) (emit (style-code 'hint)))
		      (emit (substring text i (min n (+ i w))))
		      (if (style-code 'hint) (emit sgr-reset))
		      (set! row (+ row 1))
		      (chunk (+ i w)))))))
	(let ((up (- row 1 target-row)))
	  (if (> up 0) (emit (esc "[" (number->string up) "A"))))
	(emit "\r")
	(if (> target-col 0) (emit (esc "[" (number->string target-col) "C")))
	(emit (esc "[?25h"))
	(set! cursor-row target-row)
	(set! region-rows row)
	(write-string (apply string-append (reverse pieces)) port)
	(flush-output port)))

    ;; Leave the cursor on a fresh line below the region.
    (define (leave-region!)
      (let ((down (- region-rows 1 cursor-row)))
	(if (> down 0) (out (esc "[" (number->string down) "B")))
	(out "\r\n")
	(set! cursor-row 0)
	(set! region-rows 1)
	(flush-output port)))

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
	    (let word ((i i))
	      (if (and (> i 0) (symbol-char? (string-ref buf (- i 1))))
		  (word (- i 1))
		  i)))))

    (define (word-right pos)
      (let ((n (string-length buf)))
	(let skip ((i pos))
	  (if (and (< i n) (not (symbol-char? (string-ref buf i))))
	      (skip (+ i 1))
	      (let word ((i i))
		(if (and (< i n) (symbol-char? (string-ref buf i)))
		    (word (+ i 1))
		    i))))))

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
      (let* ((start (let loop ((i pt))
		      (if (and (> i 0) (symbol-char? (string-ref buf (- i 1))))
			  (loop (- i 1))
			  i)))
	     (prefix (substring buf start pt)))
	(if (string=? prefix "")
	    (insert! "  ")
	    (let ((names (completions prefix)))
	      (cond ((null? names) #f)
		    ((null? (cdr names))
		     (insert! (string-tail (car names) (string-length prefix))))
		    (else
		     (let ((common (common-prefix names)))
		       (if (> (string-length common) (string-length prefix))
			   (insert! (string-tail common (string-length prefix)))
			   (if (eqv? last-key #\tab)
			       (list-names! names))))))))))

    ;; In a string: a file name, in the directory typed so far (or the
    ;; working directory).
    (define (complete-file-name!)
      (let* ((open (let loop ((i (- pt 1)))
		     (if (and (char=? (string-ref buf i) #\")
			      (not (eq? 'string (car (scan buf i)))))
			 i
			 (loop (- i 1)))))
	     (typed (string-unescape (substring buf (+ open 1) pt)))
	     (split (let loop ((i (string-length typed)))
		      (if (or (= i 0) (memv (string-ref typed (- i 1)) '(#\/ #\\)))
			  i
			  (loop (- i 1)))))
	     (prefix (string-tail typed split))
	     (names (file-name-completions (string-head typed split) prefix)))
	(define (put! name)		;in place of the typed prefix
	  (delete-range! (- pt (string-length prefix)) pt)
	  (insert! (string-escape name)))
	(cond ((null? names) #f)
	      ((null? (cdr names)) (put! (car names)))
	      (else
	       (let ((common (common-prefix names)))
		 (if (> (string-length common) (string-length prefix))
		     (put! common)
		     (if (eqv? last-key #\tab)
			 (list-names! names))))))))

    (define (list-names! names)
      (render! #f)
      (leave-region!)
      (let* ((shown (list-head names (min 300 (length names))))
	     (width (+ 2 (apply max (map string-length shown))))
	     (cols (max 1 (quotient (- (terminal-width port) 1) width))))
	(let loop ((names shown) (i 0))
	  (if (pair? names)
	      (begin
		(if (and (> i 0) (= 0 (remainder i cols))) (out "\r\n"))
		(out (if (null? (cdr names))
			 (car names)
			 (string-pad-right (car names) width)))
		(loop (cdr names) (+ i 1)))))
	(if (> (length names) (length shown))
	    (out "\r\n... and " (number->string (- (length names) (length shown)))
		 " more"))
	(out "\r\n")))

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

    (define (newline! #!optional sent?)
      ;; SENT?: the break came in sent text, which has its own indentation.
      (insert! (string #\newline))
      (if (not (or (and (not (default-object? sent?)) sent?)
		   (char-ready? port)))	;typed, not pasted: indent
	  (insert! (make-string (indentation buf (- pt 1)) #\space))))

    (define (enter! #!optional sent?)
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
		      (enter!))
		     ((char=? key #\newline)
		      ;; Typed (Ctrl-J, or Ctrl-Enter in some terminals): a new
		      ;; line.  In pasted or sent text (vim-slime sends LF): Enter.
		      (if in-burst? (enter! #t) (begin (newline!) #f)))
		     ((char=? key #\tab)
		      (if (char-ready? port)	;pasted: keep it as text
			  (insert! (string #\tab))
			  (complete!))
		      #f)
		     ((or (= code 127) (= code 8))
		      (if (> pt 0) (delete-range! (- pt 1) pt))
		      #f)
		     ((= code 1) (set! pt (line-start buf pt)) #f)
		     ((= code 5) (set! pt (line-end buf pt)) #f)
		     ((= code 2) (set! pt (max 0 (- pt 1))) #f)
		     ((= code 6) (set! pt (min (string-length buf) (+ pt 1))) #f)
		     ((= code 16) (do-key! 'up))
		     ((= code 14) (do-key! 'down))
		     ((= code 4)
		      (cond ((string=? buf "")
			     (set-text! "(exit)" 6)
			     (finish! buf))
			    (else (delete-range! pt (+ pt 1)) #f)))
		     ((= code 11)
		      (let ((e (line-end buf pt)))
			(set! kill (substring buf pt (if (= e pt) (min (+ e 1) (string-length buf)) e)))
			(delete-range! pt (+ pt (string-length kill)))
			#f))
		     ((= code 21)
		      (let ((s (line-start buf pt)))
			(set! kill (substring buf s pt))
			(delete-range! s pt)
			#f))
		     ((= code 23) (do-key! 'backward-kill-word))
		     ((= code 25) (insert! kill) #f)
		     ((= code 12)	;the lines above the input go to the scrollback
		      (if (> cursor-row 0)
			  (out (esc "[" (number->string cursor-row) "A")))
		      (out "\r" (esc "[J"))
		      (editor/clear port)
		      (set! screen-cleared? #f)
		      (set! cursor-row 0)
		      #f)
		     ((= code 18)
		      (set! search "")
		      (set! search-pos -1)
		      #f)
		     ((< code 32) #f)
		     (else (insert! (string key)) #f))))
	    (else
	     (case key
	       ((newline) (newline!) #f)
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
	     (let* ((key (begin (trace "read-key") (read-key port)))
		    (now (real-time-clock)))
	       (set! in-burst? (or (not rendered?) (< (- now previous-time) 30)))
	       (set! hint #f)		;shown until the next key
	       (let ((result (begin (trace "key" (if (char? key) (char->integer key) key)
					   (if in-burst? "burst" ""))
				    (do-key! key))))
		 (set! last-key key)
		 (or result
		     (begin
		       (trace "char-ready?")
		       (if (char-ready? port)
			   (loop #f now)
			   (begin (trace "render") (render! #t) (loop #t now)))))))))))))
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
      (name-from (let loop ((i pos))
		   (if (and (> i 0) (symbol-char? (string-ref text (- i 1))))
		       (loop (- i 1))
		       i)))))

;; What to show for NAME in ENV: its parameters, if it is a procedure.
(define (parameter-hint name env)
  (let ((symbol (string->symbol name)))
    (case (environment-reference-type env symbol)
      ((unbound) (string-append name " is not defined"))
      ((unassigned) (string-append name " is not assigned yet"))
      ((macro) (string-append name " is a special form"))
      (else
       (let ((object (environment-lookup env symbol)))
	 (if (procedure? object)
	     (procedure-hint symbol object)
	     (string-append name " is not a procedure")))))))

;; The parameter list comes from the debugging information (as for pa).
(define (procedure-hint symbol procedure)
  (let ((parameters
	 (quietly
	  (lambda ()
	    (let ((l (procedure-lambda procedure)))
	      (and l (list (unsyntax-lambda-list l))))))))
    (cond (parameters
	   (let ((parameters (car parameters)))
	     (write-to-string
	      (cons symbol
		    ;; An entity's procedure gets the entity itself first.
		    (if (and (entity? procedure) (pair? parameters))
			(cdr parameters)
			parameters)))))
	  ((and (primitive-procedure? procedure)
		(primitive-procedure-documentation procedure)))
	  (else
	   (string-append (symbol->string symbol) " takes "
			  (arity-text (procedure-arity procedure)))))))

(define (arity-text arity)
  (let ((low (procedure-arity-min arity))
	(high (procedure-arity-max arity)))
    (define (arguments n)
      (cond ((= n 0) "no arguments")
	    ((= n 1) "1 argument")
	    (else (string-append (number->string n) " arguments"))))
    (cond ((not high) (string-append "at least " (arguments low)))
	  ((= low high) (arguments low))
	  (else (string-append (number->string low) " to " (arguments high))))))

;;;; Completion candidates

(define (completions prefix)
  (let loop ((env (nearest-repl/environment)) (acc '()))
    (let ((acc
	   (fold-left (lambda (acc name)
			(let ((s (symbol->string name)))
			  (if (string-prefix? prefix s) (cons s acc) acc)))
		      acc
		      (environment-bound-names env))))
      (if (environment-has-parent? env)
	  (loop (environment-parent env) acc)
	  (dedupe (sort acc string<?))))))

;; The names in directory DIR (as typed: relative to the working
;; directory) that start with PREFIX, ignoring case on Windows; a
;; directory's name ends in "/".
(define (file-name-completions dir prefix)
  (let ((match? (if (eq? microcode-id/operating-system 'nt)
		    string-prefix-ci?
		    string-prefix?)))
    (or (quietly
	 (lambda ()
	   (sort (filter-map
		  (lambda (pathname)
		    (let ((name (file-namestring pathname)))
		      (and (match? prefix name)
			   (not (member name '("." "..")))
			   (if (file-directory? pathname)
			       (string-append name "/")
			       name))))
		  (directory-read (merge-pathnames dir (working-directory-pathname))
				  #f))
		 string<?)))
	'())))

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

(define (dedupe sorted)
  (if (null? sorted)
      '()
      (let loop ((rest (cdr sorted)) (acc (list (car sorted))))
	(cond ((null? rest) (reverse acc))
	      ((string=? (car rest) (car acc)) (loop (cdr rest) acc))
	      (else (loop (cdr rest) (cons (car rest) acc)))))))

(define (common-prefix strings)
  (fold-left (lambda (a b)
	       (let ((n (min (string-length a) (string-length b))))
		 (let loop ((i 0))
		   (if (and (< i n) (char=? (string-ref a i) (string-ref b i)))
		       (loop (+ i 1))
		       (string-head a i)))))
	     (car strings)
	     (cdr strings)))

;;;; History file

(define (history-pathname)
  (let ((v (get-environment-variable "MITSCHEME_REPL_HISTORY")))
    (if (and v (not (string=? v "")))
	v
	(user-data-file "repl-history"))))

(define (quietly thunk)
  (call-with-current-continuation
   (lambda (k)
     (bind-condition-handler (list condition-type:error)
	 (lambda (condition) condition (k #f))
       thunk))))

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
