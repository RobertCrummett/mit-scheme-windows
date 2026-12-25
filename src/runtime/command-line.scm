#| -*-Scheme-*-

Copyright (C) 1986, 1987, 1988, 1989, 1990, 1991, 1992, 1993, 1994,
    1995, 1996, 1997, 1998, 1999, 2000, 2001, 2002, 2003, 2004, 2005,
    2006, 2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014, 2015, 2016,
    2017, 2018, 2019, 2020, 2021, 2022 Massachusetts Institute of
    Technology

This file is part of MIT/GNU Scheme.

MIT/GNU Scheme is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

MIT/GNU Scheme is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with MIT/GNU Scheme; if not, write to the Free Software
Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301,
USA.

|#

;;;; Command-line processing
;;; package: (runtime command-line)

(declare (usual-integrations))

(add-boot-deps! '(runtime dynamic))

(define (scheme-program-name)
  (string-from-primitive ((ucode-primitive scheme-program-name 0))))

(define (command-line)
  (map string-from-primitive
       (vector->list ((ucode-primitive get-command-line 0)))))

(define-deferred param:load-init-file?
  (make-settable-parameter #t))

(define *command-line-arguments*)

(define (command-line-arguments)
  *command-line-arguments*)

(define (process-command-line)
  (set! *command-line-arguments* '())
  (set! debug-errors? #f)
  (let ((unused (unused-command-line)))
    ;; Gone before any option acts, so that a band it saves has none.
    (set! checked-command-line #f)
    (if (script-command-line? unused)
	(let ((unused (if (debug-option? unused)
			  (begin
			    (set! debug-errors? #t)
			    (cdr unused))
			  unused)))
	  (set! *command-line-arguments* (cdr unused))
	  (run-script (car unused)))
	(parameterize ((param:load-init-file? #t))
	  (for-each (lambda (action) (action))
		    (parse-command-line unused))
	  (if (and (param:load-init-file?)
		   (not (nearest-cmdl/batch-mode?)))
	      (load-init-file))))))
(add-event-receiver! event:after-restart process-command-line)

;;; Before the banner (runtime/savres.scm): --help and --version print
;;; and exit, and so does a mistake in the options, with one line.
(define (check-command-line)
  (set! *command-line-arguments* '())	;for --args
  (let ((unused (unused-command-line)))
    (set! checked-command-line unused)
    (if (not (script-command-line? unused))
	(begin
	  (parse-command-line unused)
	  (set! *command-line-arguments* '())))))

;;; What the microcode left: its own options come first.  The primitive
;;; gives them once, so check-command-line keeps them for
;;; process-command-line.
(define (unused-command-line)
  (or checked-command-line
      (map string-from-primitive
	   (vector->list
	    (or ((ucode-primitive get-unused-command-line 0)) '#())))))

(define checked-command-line #f)

;;; mit-scheme [--debug] FILE ARG ...
(define (script-command-line? unused)
  (let ((unused (if (debug-option? unused) (cdr unused) unused)))
    (and (pair? unused)
	 (not (option-keyword? (car unused))))))

;;; As the microcode has it, which leaves out the banner for a script.
(define (debug-option? unused)
  (and (pair? unused)
       (string=? "--debug" (car unused))))

;;; --debug: an error or an abort in a script, or in batch mode, goes to
;;; the REPL, as without them, instead of ending Scheme.
(define debug-errors? #f)

;;; The options' actions, in order.  A parser may act at once, as --help
;;; does.
(define (parse-command-line whole)
  (let loop ((command-line whole) (actions '()))
    (if (pair? command-line)
	(let* ((keyword (car command-line))
	       (parser (and (option-keyword? keyword)
			    (find-keyword-parser keyword))))
	  (if (not parser)
	      (command-line-error keyword (car whole)))
	  (receive (next action) (parser command-line)
	    (loop next (if action (cons action actions) actions))))
	(reverse! actions))))

;;; The microcode's options (microcode/option.c).
(define microcode-options
  '("band" "batch-mode" "constant" "emacs" "fasl" "heap" "interactive"
    "library" "nocore" "option-summary" "prepend-library" "quiet" "silent"
    "stack"))

;;; FIRST is the first option the microcode left.
(define (command-line-error argument first)
  (let ((program (program-name)))
    (exit-with-message
     (string-append
      program ": "
      (cond ((not (option-keyword? argument))
	     (string-append "unexpected argument " argument
			    " (a file to run comes first; see "
			    program " --help)"))
	    ((member (strip-leading-hyphens argument) microcode-options)
	     (string-append argument " must come before " first
			    " (see " program " --help)"))
	    (else
	     (let ((option (closest-option argument)))
	       (string-append "unknown option " argument
			      (if option
				  (string-append "; did you mean " option "?")
				  "")
			      " (see " program " --help)"))))))))

(define (closest-option argument)
  (let ((given (strip-leading-hyphens argument))
	(options
	 (append microcode-options
		 (remove string-null? (map car *command-line-parsers*)))))
    (let ((names
	   (if (fix:>= (string-length given) 2)
	       (sort (filter (lambda (option) (string-prefix-ci? given option))
			     options)
		     (lambda (a b) (fix:< (string-length a) (string-length b))))
	       '())))
      (let ((names (if (pair? names) names (close-names given options))))
	(and (pair? names)
	     (string-append "--" (car names)))))))

;;; "mit-scheme" or "mechanics", for messages.
(define (program-name)
  (let ((name (pathname-name (scheme-program-name))))
    (if (and (string? name) (fix:> (string-length name) 0))
	name
	"mit-scheme")))

(define (exit-with-message message #!optional code)
  (let ((port (console-error-port)))
    (fresh-line port)
    (write-string message port)
    (newline port)
    (flush-output port))
  (exit-quietly (if (default-object? code) 1 code)))

;;; Exit with no goodbye, as with --quiet.
(define (exit-quietly code)
  ((ucode-primitive set-batch-mode! 1) #t)
  (exit code))

;;; mit-scheme FILE ARG ...: load FILE, then exit.  An error or an abort
;;; (as when the stack overflows, or memory runs out) ends it with one
;;; line, "FILE:LINE: message", and status 14, MIT's for an error in batch
;;; mode.  (With --debug before FILE, the REPL takes them instead.)
(define (run-script filename)
  (run-in-nearest-repl
   (lambda (repl)
     (let ((abort
	    (call-with-current-continuation
	      (lambda (k)
		(parameterize ((param:script-abort k)
			       (param:suppress-loading-message? #t))
		  (load filename (repl/environment repl)))
		#f))))
       (if abort
	   (begin
	     (set-interrupt-enables! interrupt-mask/all)
	     (write-one-line (car abort)
			     (lambda (port) (write-string (cdr abort) port)))
	     (exit-quietly 14))))
     (exit))))

;;; While a script runs, where an abort goes: a procedure of
;;; (location . message).
(define-deferred param:script-abort
  (make-unsettable-parameter #f))

;;; Called by a REPL's abort restart (rep.scm), before it acts: in a
;;; script, leave the load, with the message, to exit.  (The REPL would go
;;; on reading the console.)
(define (exit-if-script-aborts message)
  (let ((abort (param:script-abort)))
    (if (and abort (not debug-errors?))
	(abort
	 (cons (let ((where (current-load-location)))
		 (and where (cons (car where) (cdr where))))
	       (if (string? message) message "Abort!"))))))

;;; Called by a REPL's abort restart (rep.scm), after exit-if-script-aborts,
;;; for the start of the message that the REPL shows once the stack is
;;; unwound.  In batch mode with input that isn't typed, as from a pipe, it
;;; ends Scheme as an error there does (exit-if-batch-error): one line,
;;; "FILE:LINE: message" while a source file loads, or else "mit-scheme:
;;; message", and status 14.  (The REPL would go on reading the input.)
;;; Little is done before the stack is unwound.  After a stack overflow it
;;; is full, with interrupts off: there, blocking interrupts, as asking
;;; whether the input is a terminal does (it opens a channel), enables the
;;; stack-overflow interrupt (in interrupt-mask/gc-ok), which the microcode
;;; signals again at once, and again, until the stack runs out: a crash.
(define (batch-abort-message message)
  (let ((where (let ((where (current-load-location)))
		 (and where (cons (car where) (cdr where)))))
	(text (cond ((default-object? message) "Abort!")
		    ((string? message) message)
		    (else #f))))
    (cmdl-message/active
     (lambda (port)
       port
       (if (and text
		(not debug-errors?)
		(nearest-cmdl/batch-mode?)
		(not (channel-type=terminal? (tty-input-channel))))
	   (begin
	     (write-one-line where (lambda (port) (write-string text port)))
	     (exit-quietly 14)))))))

;;; An error that no handler took (scmutils' default handlers have had
;;; their turn), where there is no REPL to show it to: in a script, or in
;;; batch mode (--quiet) with input that isn't typed, as from a pipe: one
;;; line, and status 14.  But a script that isn't there is a mistake in
;;; the command line, status 1: its error comes while no file is loading.
;;; With --debug, the REPL takes it.  Called by standard-error-handler.
(define (exit-if-batch-error condition)
  (let ((script? (param:script-abort)))
    (if (and (not debug-errors?)
	     (or script?
		 (and (nearest-cmdl/batch-mode?)
		      (not (channel-type=terminal? (tty-input-channel))))))
	(begin
	  (report-error condition)
	  (exit-quietly (if (and script? (not (current-load-location))) 1 14))))))

;;; Out of memory in a script, or in batch mode: the abort's message
;;; (gc.scm), which ends it as any abort there.
(define out-of-memory-message "out of memory; try a larger --heap.")

(define (running-script?)
  (if (param:script-abort) #t #f))

;;; One line for an error: "FILE:LINE: message" while a source file loads,
;;; or else "mit-scheme: message".
(define (report-error condition)
  (let ((where (error-location condition)))
    (write-one-line
     where
     (lambda (port)
       (cond ((and (not where)
		   (eq? condition-type:file-operation-error
			(condition/type condition)))
	      ;; mit-scheme: can't find nosuch.scm: file does not exist.
	      (let ((filename (access-condition condition 'filename))
		    (reason (access-condition condition 'reason)))
		(write-string "can't " port)
		(write-string (access-condition condition 'verb) port)
		(write-string " " port)
		(write-string (if (string? filename)
				  filename	;as written
				  (->namestring (enough-pathname filename)))
			      port)
		(write-string ": " port)
		(write-string (if (string? reason)
				  reason
				  (string-append "no such "
						 (access-condition condition
								   'noun)))
			      port)
		(write-string "." port)))
	     ((unclosed-form-line condition)
	      ;; Its own report names the port, not where the form starts.
	      (write-string
	       "Premature EOF: the form that starts here is not closed" port))
	     (else
	      (write-condition-report condition port)))
       (write-string (condition-hint condition) port)))))

;;; Where CONDITION happened, (file . line): the line of the innermost
;;; code that has a location (dbgutl.scm), so in a procedure that a file
;;; defines, in the file being loaded (named as given) or another,
;;; relative to the working directory; or else the line of the form being
;;; loaded, or of the form not closed; or #f.
(define (error-location condition)
  (let ((where (current-load-location))
	(position (condition-source-position condition)))
    (cond (position
	   (cons (if (and where
			  (file-name=? (vector-ref position 0)
				       (current-load-file)))
		     (car where)
		     (enough-namestring (vector-ref position 0)))
		 (+ (vector-ref position 1) 1)))
	  ((unclosed-form-line condition)
	   => (lambda (line) (cons (car where) line)))
	  (else where))))

;;; For a premature EOF in reading the source file being loaded, the line
;;; (from 1) where the form that is not closed starts; otherwise #f.
(define (unclosed-form-line condition)
  (let ((where (current-load-location)))
    (and where
	 (not (cdr where))		;reading, not evaluating
	 (let ((line (premature-eof-line condition)))
	   (and line (+ line 1))))))

;;; To the console's error port, after the console's output: "FILE:LINE: "
;;; for WHERE, (file . line) from current-load-location, or else
;;; "mit-scheme: ", then what WRITE-MESSAGE writes, and a newline.
(define (write-one-line where write-message)
  (let ((console (console-i/o-port)))
    (let ((column (output-port/column console)))
      (if (and column (> column 0))
	  (newline console)))
    (flush-output console))
  (let ((port (console-error-port)))
    (fresh-line port)
    (if where
	(begin
	  (write-string (car where) port)
	  (if (cdr where)
	      (begin
		(write-string ":" port)
		(write (cdr where) port))))
	(write-string (program-name) port))
    (write-string ": " port)
    (write-message port)
    (newline port)
    (flush-output port)))

;;;; Hints

;;; For an unbound variable, the bound names a few typing slips from it (a
;;; letter left out, added or changed, or two swapped), nearest first, at
;;; most 3; otherwise ().  The REPL shows them after the error (rep.scm),
;;; and a script's error line ends with them.
(define (condition-suggestions condition)
  (if (eq? condition-type:unbound-variable (condition/type condition))
      (let ((name (access-condition condition 'location))
	    (environment (access-condition condition 'environment)))
	(if (and (symbol? name) (environment? environment))
	    (call-with-current-continuation
	      (lambda (k)
		(bind-condition-handler (list condition-type:error)
		    (lambda (condition)
		      condition
		      (k '()))
		  (lambda ()
		    (let ((names (close-names (symbol->string name)
					      (visible-names environment))))
		      (list-head names (min 3 (length names))))))))
	    '()))
      '()))

;;; "Did you mean a or b?", or #f
(define (did-you-mean condition)
  (let ((names (condition-suggestions condition)))
    (and (pair? names)
	 (string-append "Did you mean " (names-phrase names) "?"))))

;;; "; did you mean a or b?", or "", as for an option (command-line-error)
(define (condition-hint condition)
  (let ((names (condition-suggestions condition)))
    (if (pair? names)
	(string-append "; did you mean " (names-phrase names) "?")
	"")))

;;; The names bound in ENVIRONMENT and its ancestors, as strings.
(define (visible-names environment)
  (let loop ((environment environment) (names '()))
    (let ((names
	   (fold (lambda (name names)
		   (if (symbol? name)
		       (cons (symbol->string name) names)
		       names))
		 names
		 (environment-bound-names environment))))
      (if (environment-has-parent? environment)
	  (loop (environment-parent environment) names)
	  names))))

;;; "a", "a or b", "a, b or c"
(define (names-phrase names)
  (cond ((null? (cdr names)) (car names))
	((null? (cddr names)) (string-append (car names) " or " (cadr names)))
	(else (string-append (car names) ", " (names-phrase (cdr names))))))

;;; The CANDIDATES (strings) nearest to STRING, nearest first: a few
;;; insertions, deletions, changes or swaps of two characters away,
;;; ignoring case.
;;; Every name of one or two letters is a slip from another: none for them.
(define (close-names string candidates)
  (let* ((n (string-length string))
	 (limit (cond ((fix:< n 3) 0)
		      ((fix:< n 6) 1)
		      (else (fix:min 3 (fix:quotient n 3))))))
    (delete-duplicates
     (map cdr
	  (sort (filter-map (lambda (candidate)
			      (and (fix:> limit 0)
				   (not (string=? candidate string))
				   (let ((d (edit-distance string candidate
							   limit)))
				     (and d (cons d candidate)))))
			    candidates)
		(lambda (a b)
		  (or (fix:< (car a) (car b))
		      (and (fix:= (car a) (car b))
			   (string<? (cdr a) (cdr b)))))))
     string=?)))

;;; The optimal-string-alignment distance between A and B, ignoring case,
;;; or #f if it is more than LIMIT.
(define (edit-distance a b limit)
  (let ((n (string-length a))
	(m (string-length b)))
    (and (fix:<= (fix:- (fix:max n m) (fix:min n m)) limit)
	 (let ((first (make-vector (fix:+ m 1) 0)))
	   (do ((j 0 (fix:+ j 1)))
	       ((fix:> j m))
	     (vector-set! first j j))
	   ;; ROW is row I, PREVIOUS row I-1 and BEFORE row I-2.
	   (let loop ((i 1)
		      (before (make-vector (fix:+ m 1) 0))
		      (previous first)
		      (row (make-vector (fix:+ m 1) 0))
		      (previous-least 0))
	     (if (fix:> i n)
		 (let ((d (vector-ref previous m)))
		   (and (fix:<= d limit) d))
		 (let ((ai (string-ref a (fix:- i 1))))
		   (vector-set! row 0 i)
		   (let row-loop ((j 1) (least i))
		     (if (fix:<= j m)
			 (let* ((bj (string-ref b (fix:- j 1)))
				(d (fix:min
				    (fix:+ (vector-ref previous (fix:- j 1))
					   (if (char-ci=? ai bj) 0 1))
				    (fix:+ (fix:min (vector-ref previous j)
						    (vector-ref row (fix:- j 1)))
					   1)))
				(d (if (and (fix:> i 1)
					    (fix:> j 1)
					    (char-ci=? ai (string-ref b (fix:- j 2)))
					    (char-ci=? (string-ref a (fix:- i 2)) bj))
				       (fix:min d
						(fix:+ (vector-ref before (fix:- j 2))
						       1))
				       d)))
			   (vector-set! row j d)
			   (row-loop (fix:+ j 1) (fix:min least d)))
			 ;; Later rows are no less than these two.
			 (and (not (and (fix:> least limit)
					(fix:> previous-least limit)))
			      (loop (fix:+ i 1) previous row before least)))))))))))

;;;; Help

;;; (help) in the REPL, which then writes no value for it.
(define (help)
  (repl-no-value!)
  (let ((port (current-output-port)))
    (fresh-line port)
    (for-each
     (lambda (line)
       (write-string (string-pad-right (car line) 23) port)
       (write-string (cadr line) port)
       (newline port))
     `(("(pp x)" "pretty-print x (a procedure you wrote: its code)")
       ("(pa f)" "the parameters of procedure f")
       ("(apropos \"vector\")" "the bound names that contain \"vector\"")
       ,@(if (environment-bound? (nearest-repl/environment) 'source)
	     '(("(source 'Lagrangian)" "where Lagrangian is defined, and how"))
	     '())
       ("(restart 1)" "after an error, back to level 1; (restart) for more")
       ("(exit)" ,(string-append "leave; " (program-name)
				 " --help shows the options"))))))

;;; mit-scheme --help
(define (show-help)
  (let ((port (current-output-port))
	(program (program-name)))
    (for-each
     (lambda (line)
       (write-string line port)
       (newline port))
     (list
      (string-append "Usage: " program " [OPTION ...] [FILE [ARG ...]]")
      ""
      "  mit-scheme                the REPL"
      "  mit-scheme hello.scm a b  run hello.scm; (command-line-arguments) is (\"a\" \"b\")"
      "  mechanics                 the REPL with scmutils, for SICM"
      ""
      "Options:"
      "  --load FILE ...    load the files, then start the REPL"
      "  --eval EXPR ...    evaluate the expressions, then start the REPL"
      "  --no-init-file     don't load scheme.ini from your home folder"
      "  --quiet            no banner and no goodbye"
      "  --debug            on an error in a script or with --quiet, enter the REPL"
      "  --heap BLOCKS      memory for objects, in blocks of 1024 words (8 KB)"
      "  --version          the version"
      "  --lsp              a language server for editors, on stdin and stdout"
      "Also: --band FILE, --library DIR, --stack BLOCKS, --args ARG ..., -- ARG ..."
      "--heap, --quiet, --band, --library and --stack come before the others,"
      "and --debug before FILE."
      ""
      "In the REPL, (help) shows ways to explore: (pp x), (pa f), (apropos \"name\")."))
    (flush-output port))
  (exit-quietly 0))

;;; mit-scheme --lsp: the language server (src/repl/lsp.scm), on stdin
;;; and stdout, for the REPL's environment.  It never returns.
(define (serve-lsp)
  (let ((env (->environment '(runtime emacs-interface))))
    (if (environment-bound? env 'lsp-serve)
	(run-in-nearest-repl
	 (lambda (repl)
	   ((environment-lookup env 'lsp-serve) (repl/environment repl))))
	(exit-with-message
	 (string-append (program-name) ": --lsp needs the band with the REPL's"
			" editor (all.com or mechanics.com)")))))

;;; mit-scheme --version: one line, as the macOS port's.
(define (show-version)
  (let ((port (current-output-port)))
    (write-string (string-append "MIT/GNU Scheme "
				 (get-subsystem-version-string "Release")
				 ", with scmutils " scmutils-version
				 " (as mechanics), for Windows on x86-64")
		  port)
    (newline port)
    (flush-output port))
  (exit-quietly 0))

;;; What MIT's scmutils release in src/scmutils is called.
(define scmutils-version "20230902")

(define (find-keyword-parser keyword)
  (let ((entry (assoc (strip-leading-hyphens keyword) *command-line-parsers*)))
    (and entry
	 (cddr entry))))

(define (option-keyword? argument)
  (and (fix:> (string-length argument) 1)
       (char=? #\- (string-ref argument 0))))

(define (load-init-file)
  (let ((pathname (init-file-pathname)))
    (if pathname
	(load pathname user-initial-environment)))
  unspecific)

(define *command-line-parsers* '())

(define (set-command-line-parser! keyword proc #!optional description)
  (guarantee string? keyword 'set-command-line-parser!)
  (let ((keyword (strip-leading-hyphens keyword))
	(desc (if (default-object? description)
		  ""
		  (begin
		    (guarantee string? description
			       'set-command-line-parser!)
		    description))))

    (let ((place (assoc keyword *command-line-parsers*)))
      (if place
	  (begin
	    (set-car! (cdr place) desc)
	    (set-cdr! (cdr place) proc))
	  (begin
	    (set! *command-line-parsers*
		  (cons (cons* keyword desc proc)
			*command-line-parsers*))
	    unspecific)))))

(define (strip-leading-hyphens keyword)
  (let ((end (string-length keyword)))
    (let loop ((start 0))
      (cond ((and (fix:< start end)
		  (char=? #\- (string-ref keyword start)))
	     (loop (fix:+ start 1)))
	    ((fix:= start 0)
	     keyword)
	    (else
	     (string-slice keyword start end))))))

(define (command-line-option-description keyword-line description-lines caller)
  (if (pair? description-lines)
      (if (and (null? (cdr description-lines))
	       (not (car description-lines)))
	  ""
	  (begin
	    (for-each (lambda (description-line)
			(guarantee string? description-line caller))
		      description-lines)
	    (decorated-string-append "" "\n  " ""
				     (cons keyword-line description-lines))))
      (string-append keyword-line "\n  (No description.)")))

(define (simple-command-line-parser keyword thunk . description-lines)
  (guarantee string? keyword 'simple-command-line-parser)
  (set-command-line-parser! keyword
    (lambda (command-line)
      (values (cdr command-line) thunk))
    (command-line-option-description
     (string-append "--" keyword)
     description-lines
     'simple-command-line-parser)))

(define (argument-command-line-parser keyword multiple? procedure
				      . description-lines)
  (set-command-line-parser! keyword
    (if multiple?
	(lambda (command-line)
	  (for-each-non-keyword (cdr command-line) procedure))
	(lambda (command-line)
	  (if (pair? (cdr command-line))
	      (values (cddr command-line)
		      (lambda () (procedure (cadr command-line))))
	      (values '()
		      (lambda ()
			(warn "Missing argument to command-line option:"
			      (string-append "--" keyword)))))))
    (command-line-option-description
     (string-append "--" keyword " ARG" (if multiple? " ..." ""))
     description-lines
     'argument-command-line-parser)))

(define (for-each-non-keyword command-line processor)
  (let ((end
	 (lambda (command-line accum)
	   (if (pair? accum)
	       (let ((objects (reverse! accum)))
		 (values command-line
			 (lambda () (for-each processor objects))))
	       (values command-line #f)))))
    (let loop ((command-line command-line) (accum '()))
      (if (pair? command-line)
	  (let ((next (car command-line)))
	    (if (option-keyword? next)
		(end command-line accum)
		(loop (cdr command-line) (cons next accum))))
	  (end '() accum)))))

(define (collect-args command-line)

  (define-integrable (end unused args)
    (set! *command-line-arguments*
	  (append! *command-line-arguments* (reverse! args)))
    (values unused #f))

  (let loop ((unused (cdr command-line)) (args '()))
    (if (pair? unused)
	(let ((next (car unused)))
	  (if (option-keyword? next)
	      (end unused args)
	      (loop (cdr unused) (cons next args))))
	(end unused args))))

(define (collect-remaining-args command-line)
  (set! *command-line-arguments*
	(append! *command-line-arguments* (cdr command-line)))
  (values '() #f))

(add-boot-init!
 (lambda ()

   (simple-command-line-parser "no-init-file"
     (lambda ()
       (param:load-init-file? #f))
     "Inhibits automatic loading of the ~/.scheme.init file.")

   ;; At once, so that an error in a --load before it goes to the REPL.
   (set-command-line-parser! "debug"
     (lambda (command-line)
       (set! debug-errors? #t)
       (values (cdr command-line) #f))
     "On an error in a script, or in batch mode, enters the REPL.")

   (simple-command-line-parser "suspend-file"
     (lambda ()
       (set! generate-suspend-file? #t)
       unspecific)
     "If specified, Scheme saves a band to ~/scheme_suspend on reception"
     "of some signals.  This is unavailable on some operating systems."
     "Under Unix, this is triggered by SIGUSR1 and SIGPWR, and also, if"
     "Scheme is not running under Emacs, SIGHUP.")

   (simple-command-line-parser "no-suspend-file"
     (lambda ()
       (set! generate-suspend-file? #f)
       unspecific)
     "Inhibits automatic saving of bands to ~/scheme_suspend.")

   (argument-command-line-parser "load" #t
     (lambda (arg)
       (run-in-nearest-repl
	(lambda (repl)
	  (parameterize ((param:suppress-loading-message?
			  (cmdl/batch-mode? repl)))
	    (load arg (repl/environment repl))))))
     "Loads the argument files as if in the REPL."
     "In batch mode, loading messages are suppressed.")

   (argument-command-line-parser "eval" #t
     (lambda (arg)
       (run-in-nearest-repl
	(lambda (repl)
	  (let ((environment (repl/environment repl)))
	    (repl-eval/write (read (open-input-string arg))
			     environment
			     repl)))))
     "Evaluates the argument expressions as if in the REPL.")

   (for-each (lambda (keyword)
	       (set-command-line-parser! keyword
		 (lambda (command-line)
		   (declare (ignore command-line))
		   (show-help))))
	     '("help" "h"))

   (set-command-line-parser! "version"
     (lambda (command-line)
       (declare (ignore command-line))
       (show-version)))

   ;; Before the banner, which batch mode leaves out: stdout is the
   ;; editor's.
   (set-command-line-parser! "lsp"
     (lambda (command-line)
       ((ucode-primitive set-batch-mode! 1) #t)
       (values (cdr command-line) serve-lsp)))

   (set-command-line-parser! "args" collect-args
     (command-line-option-description
      "--args ARG ..."
      '("Appends ARGs (until the next keyword)"
	"to the list (command-line-arguments).")
      (default-object)))

   (set-command-line-parser! "" collect-remaining-args
     (command-line-option-description
      "-- ARG ..."
      '("Appends all ARGs (until the end of the command-line)"
	"to the list (command-line-arguments).")
      (default-object)))))