#| -*-Scheme-*-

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

;;;; SLY's server (slynk) for MIT/GNU Scheme
;;; package: (runtime swank)

;;; SLY is SLIME's successor, for Emacs.  (start-slynk) listens on
;;; 127.0.0.1, on the first free port from 4005, for M-x sly-connect;
;;; (start-slynk 4010) on port 4010.  Given a file name, as by SLY's
;;; :init, it writes the port's number in the file, so that M-x sly
;;; starts mit-scheme or mechanics itself.  For .emacs:
#|
(defun sly-mit-scheme-init (port-file _coding-system)
  (format "(start-slynk %S)\n" port-file))
(setq sly-lisp-implementations
      '((mechanics ("mechanics") :init sly-mit-scheme-init)
	(mit-scheme ("mit-scheme") :init sly-mit-scheme-init)))
(add-hook 'scheme-mode-hook 'sly-editing-mode)
|#
;;; The messages are SWANK's, read and written by swank.scm, whose
;;; debugger state, inspector and frame code this uses too.  What SLY
;;; asks, by name (slynk:autodoc, slynk-mrepl:create-mrepl, ...), is
;;; answered by the procedure of that name below; a name that has none
;;; (stickers, the trace dialog, the profiler, stepping) is answered with
;;; an error that says so, never by silence.
;;;
;;; One thread does everything, in turn.  While code from Emacs runs, a
;;; timer every 200 ms sends Emacs its output and reads what Emacs sent:
;;; an interrupt (C-c C-c, sent on the connection: :style is :sigio)
;;; stops the code in the debugger at once; anything else waits until
;;; the evaluation ends.  An error in code from Emacs enters SLY's
;;; debugger, sly-db; an error in answering a request (a completion, say)
;;; is that request's reply, (:abort REPORT).
;;;
;;; The REPL is SLY's mrepl: a channel, on which Emacs sends (:process
;;; STRING) and this answers with the output, the values and a prompt.
;;; Values are written as the console's REPL writes them (in mechanics,
;;; simplified), without its ";Value:" or "#| |#".
;;;
;;; Definitions (M-.), arglists, documentation and completion come from
;;; src/repl/ide.scm, which the bands define globally (ide-definitions
;;; and the rest); without it, this falls back on swank.scm's answers.
;;; What depends on the system (the socket, the port file, the process)
;;; is in the last section.

(declare (usual-integrations))

;;;; State

;;; One connection at a time.
(define slynk-environment (the-environment))
(define slynk-socket #f)		;the connection, a binary port
(define slynk-connected? #f)		;#f after a failed write
(define slynk-console #f)		;the console's output port
(define slynk-queue '())		;messages read while busy, oldest first
(define slynk-repls '())		;the mrepls, oldest first
(define slynk-next-channel 1)
(define slynk-answers '())		;((tag . value) ...), from :emacs-return
(define slynk-next-tag 1)
(define slynk-busy? #f)			;code from Emacs is running
(define slynk-locked? #f)		;output or the socket being changed
(define slynk-poll-timer #f)
(define slynk-resync? #f)		;a debugger level just ended
(define slynk-saved '())		;globally-save-object's values
(define slynk-output '())		;output not yet sent, latest first
(define slynk-output-size 0)
(define slynk-input "")			;input from Emacs not yet read
(define slynk-input-index 0)

(define-deferred slynk-level		;the debugger's level, 0 outside it
  (make-unsettable-parameter 0))

(define-deferred slynk-repl		;the mrepl whose evaluation is running
  (make-unsettable-parameter #f))

(define-deferred slynk-condition-cell	;where the request's error is kept
  (make-unsettable-parameter #f))

(define-deferred slynk-waiting?		;waiting for input from Emacs
  (make-unsettable-parameter #f))

;;; SLY asks to go on when this differs from its own version (sly.el's
;;; Version: header): this server answers as slynk 1.0.43 does.
(define slynk-protocol-version "1.0.43")

;;; The contribs that SLY's sly-fancy loads.  Their server halves are
;;; here, or answer "not supported"; SLY would otherwise ask for them.
(define slynk-modules
  '("slynk/arglists" "slynk/fancy-inspector" "slynk/indentation"
    "slynk/mrepl" "slynk/package-fu" "slynk/profiler" "slynk/retro"
    "slynk/stickers" "slynk/trace-dialog"))

;;;; Serving a connection

(define (slynk-serve socket)
  (set! slynk-socket socket)
  (set! slynk-connected? #t)
  (set! slynk-console (current-output-port))
  (set! slynk-queue '())
  (set! slynk-repls '())
  (set! slynk-answers '())
  (set! slynk-output '())
  (set! slynk-output-size 0)
  (set! slynk-input "")
  (set! slynk-input-index 0)
  (set! slynk-busy? #f)
  (set! slynk-locked? #f)
  (set! slynk-resync? #f)
  (dynamic-wind
   (lambda () unspecific)
   (lambda ()
     (with-simple-restart 'disconnect "Close SLY's connection."
       (lambda ()
	 (with-keyboard-interrupt-handler
	  (lambda ()
	    (parameterize ((current-output-port slynk-output-port)
			   (notification-output-port slynk-output-port)
			   (trace-output-port slynk-output-port)
			   (current-input-port slynk-input-port))
	      (do () (#f)
		(with-simple-restart 'abort "Return to SLY's top level."
		  (lambda ()
		    (parameterize ((*top-level-restart* (find-restart 'abort)))
		      (slynk-loop (lambda () #f))))))))))))
   (lambda ()
     (slynk-stop-poll)
     (set! slynk-busy? #f)
     (set! slynk-socket #f)
     (set! slynk-connected? #f)
     (set! slynk-repls '())
     (set! slynk-queue '())
     (ignore-errors (lambda () (close-port socket))))))

;;; Handle Emacs's messages until (DONE?).  AFTER-EACH runs after each.
;;; An error that nothing else handles (a bug here, or ^G at the console)
;;; is shown in Emacs, and the next message is read.
(define (slynk-loop done? #!optional after-each)
  (let loop ()
    (if (not (done?))
	(begin
	  (with-interrupt-mask interrupt-mask/all
	    (lambda (mask)
	      mask
	      (unblock-thread-events)
	      (call-with-current-continuation
		(lambda (k)
		  (bind-condition-handler (list condition-type:serious-condition)
		      (lambda (condition)
			(slynk-send `(:background-message
				      ,(string-append "slynk: "
						      (slynk-report condition))))
			(k unspecific))
		    (lambda ()
		      (slynk-dispatch (slynk-next-message))))))))
	  (if (not (default-object? after-each))
	      (after-each))
	  (loop)))))

(define (slynk-dispatch message)
  (if (and (pair? message) (list? message))
      (let ((args (cdr message)))
	(case (car message)
	  ((:emacs-rex)
	   (if (>= (length args) 4)
	       (slynk-rex (car args) (cadr args) (cadddr args))))
	  ((:emacs-channel-send)
	   (if (and (= (length args) 2) (pair? (cadr args)))
	       (slynk-channel-send (car args) (cadr args))))
	  ((:emacs-interrupt)
	   (if (slynk-waiting?)
	       (slynk-interrupt)))
	  ((:emacs-return :emacs-return-string)
	   (if (= (length args) 3)
	       (set! slynk-answers
		     (cons (cons (cadr args) (caddr args)) slynk-answers))))
	  (else unspecific)))))

;;;; Messages

;;; Before a message, the output written before it.
(define (slynk-send message)
  (slynk-flush-output)
  (slynk-send-now message))

(define (slynk-send-now message)
  (if slynk-connected?
      (slynk-locked
       (lambda ()
	 (if (condition?
	      (ignore-errors
	       (lambda ()
		 (write-message message slynk-socket)
		 #f)))
	     (set! slynk-connected? #f))))))

;;; While THUNK runs, the timer leaves the output and the socket alone.
(define (slynk-locked thunk)
  (let ((outer slynk-locked?))
    (dynamic-wind
     (lambda () (set! slynk-locked? #t))
     thunk
     (lambda () (set! slynk-locked? outer)))))

(define (slynk-next-message)
  (if (pair? slynk-queue)
      (let ((message (car slynk-queue)))
	(set! slynk-queue (cdr slynk-queue))
	message)
      (slynk-read-message)))

;;; The next message from Emacs, or #f if it cannot be read.  At the end
;;; of the connection, read-packet invokes the disconnect restart.
(define (slynk-read-message)
  (let* ((packet (read-packet slynk-socket))
	 (message (ignore-errors (lambda () (read-from-string packet)))))
    (if (condition? message)
	(begin
	  (slynk-send `(:reader-error ,packet ,(slynk-report message)))
	  #f)
	message)))

(define (slynk-report condition)
  (call-with-current-continuation
    (lambda (k)
      (bind-condition-handler (list condition-type:error)
	  (lambda (c) c (k "an error that cannot be reported"))
	(lambda ()
	  (parameterize ((param:printer-list-depth-limit 10)
			 (param:printer-list-breadth-limit 50)
			 (param:printer-string-length-limit 300))
	    (condition/report-string condition)))))))

;;;; Running code from Emacs

;;; THUNK runs code from Emacs: an error in it enters the debugger.
(define (slynk-with-debugger thunk)
  (bind-condition-handler (list condition-type:serious-condition)
      (lambda (condition)
	(let ((cell (slynk-condition-cell)))
	  (if cell (set-cell-contents! cell condition)))
	(slynk-debug condition))
    (lambda ()
      (slynk-with-busy #t thunk))))

;;; While busy, the timer runs every 200 ms.
(define (slynk-with-busy busy? thunk)
  (let ((outer slynk-busy?))
    (dynamic-wind
     (lambda () (set! slynk-busy? busy?) (slynk-update-poll))
     thunk
     (lambda () (set! slynk-busy? outer) (slynk-update-poll)))))

(define (slynk-update-poll)
  (if slynk-busy?
      (if (not slynk-poll-timer)
	  (set! slynk-poll-timer (register-timer-event 200 slynk-poll)))
      (slynk-stop-poll)))

(define (slynk-stop-poll)
  (if slynk-poll-timer
      (begin
	(deregister-timer-event slynk-poll-timer)
	(set! slynk-poll-timer #f))))

;;; The timer, a thread event in the middle of the code that runs.
;;; Completion and arglists, which only look, are answered at once (SLY
;;; waits for a completion); other requests wait.
(define (slynk-poll)
  (set! slynk-poll-timer #f)
  (if (and slynk-busy? slynk-connected? (not slynk-locked?))
      (begin
	(slynk-flush-output)
	(let loop ()
	  (if (and slynk-busy? (u8-ready? slynk-socket))
	      (let ((message (slynk-read-message)))
		(cond ((and (pair? message) (eq? (car message) ':emacs-interrupt))
		       (slynk-interrupt))
		      ((slynk-answer-now? message)
		       (slynk-dispatch message))
		      (message
		       (set! slynk-queue (append! slynk-queue (list message)))))
		(loop))))))
  (slynk-update-poll))

(define (slynk-answer-now? message)
  (and (list? message)
       (>= (length message) 5)
       (eq? (car message) ':emacs-rex)
       (pair? (cadr message))
       (memq (slynk-function-name (car (cadr message)))
	     '(slynk:autodoc slynk:operator-arglist
	       slynk-completion:flex-completions
	       slynk-completion:simple-completions))
       #t))

;;; C-c C-c in Emacs: the debugger, from which continue goes on.
(define (slynk-interrupt)
  (with-simple-restart 'continue "Continue from the interrupt."
    (lambda ()
      (call-with-current-continuation
	(lambda (k)
	  (let ((condition
		 (make-condition condition-type:simple-error k 'bound-restarts
				 (list 'message "Interrupted by Emacs."
				       'irritants '())))
		(cell (slynk-condition-cell)))
	    (if cell (set-cell-contents! cell condition))
	    (slynk-debug condition)))))))

;;;; Requests

;;; (:emacs-rex FORM PACKAGE THREAD ID): FORM is (NAME ARG ...), with
;;; arguments as Emacs writes them.  The reply is (:return (:ok VALUE)
;;; ID), or (:abort REPORT) when an error, or a restart, leaves it.
(define (slynk-rex form package id)
  (let ((reply #f)
	(cell (make-cell #f)))
    (dynamic-wind
     (lambda () unspecific)
     (lambda ()
       (set! reply
	     (call-with-current-continuation
	       (lambda (k)
		 (bind-condition-handler (list condition-type:serious-condition)
		     (lambda (condition)
		       (k (list ':abort (slynk-report condition))))
		   (lambda ()
		     (parameterize ((*buffer-pstring*
				     (and (string? package) package))
				    (*index* id)
				    (slynk-condition-cell cell))
		       (list ':ok (slynk-call form)))))))))
     (lambda ()
       (slynk-send
	`(:return ,(or reply
		       (list ':abort
			     (let ((condition (cell-contents cell)))
			       (if condition (slynk-report condition) "nil"))))
		  ,id))))))

(define (slynk-call form)
  (if (not (and (pair? form) (symbol? (car form)) (list? (cdr form))))
      (error "Not a request:" form))
  (apply (slynk-function (car form))
	 (map slynk-argument (cdr form))))

;;; slynk:foo, SLYNK::FOO and the like are the procedure slynk:foo here.
(define (slynk-function name)
  (let ((symbol (slynk-function-name name)))
    (if (and (slynk-own-name? (symbol->string symbol))
	     (environment-bound? slynk-environment symbol)
	     (environment-assigned? slynk-environment symbol))
	(environment-lookup slynk-environment symbol)
	(error (string-append "Not supported by MIT/GNU Scheme's slynk: "
			      (if (symbol? name)
				  (symbol->string name)
				  (write-to-string name))
			      ".")))))

(define (slynk-function-name name)
  (if (symbol? name)
      (let ((s (string-downcase (symbol->string name))))
	(string->symbol
	 (let ((i (string-search-forward "::" s 0)))
	   (if i
	       (string-append (string-head s i) (string-tail s (+ i 1)))
	       s))))
      'slynk:not-a-name))

(define (slynk-own-name? s)
  (or (string-prefix? "slynk" s)
      (string-prefix? "common-lisp:" s)
      (string-prefix? "cl:" s)))

;;; 'X is X, nil the empty list and t #t.
(define (slynk-argument x)
  (cond ((and (pair? x) (eq? (car x) 'quote) (pair? (cdr x)) (null? (cddr x)))
	 (cadr x))
	((eq? x 'nil) '())
	((eq? x 't) #t)
	(else x)))

;;; The value given for KEY in OPTIONS, (:key value ...), or DEFAULT.
(define (slynk-option options key default)
  (let loop ((options options))
    (cond ((not (and (pair? options) (pair? (cdr options)))) default)
	  ((eq? (car options) key) (cadr options))
	  (else (loop (cddr options))))))

;;; The environment for PACKAGE, as SLY names one ("(user)", from the
;;; REPL's prompt), or the REPL's.
(define (slynk-package-env package)
  (or (and (string? package)
	   (let ((env (ignore-errors
		       (lambda ()
			 (parameterize ((*buffer-pstring* package))
			   (pstring->env package))))))
	     (and (environment? env) env)))
      (nearest-repl/environment)))

(define (slynk-buffer-env)
  (slynk-package-env (*buffer-pstring*)))

(define (slynk-env-name env)
  (env->pstring env))

;;; The name in the REPL's prompt: user for (user), mechanics for
;;; scmutils' environment.
(define (slynk-env-nickname env)
  (let ((name (environment-name env)))
    (cond ((and (pair? name) (list? name))
	   (slynk-join (map (lambda (part)
			      (if (symbol? part)
				  (symbol->string part)
				  (write-to-string part)))
			    name)
		       " "))
	  ((null? name) "system-global")
	  ((slynk-scmutils-env? env) "mechanics")
	  (else (env->pstring env)))))

(define (slynk-scmutils-env? env)
  (and (environment-bound? system-global-environment 'user-generic-environment)
       (environment-assigned? system-global-environment 'user-generic-environment)
       (eq? env (environment-lookup system-global-environment
				    'user-generic-environment))))

(define (slynk-join strings separator)
  (if (pair? strings)
      (apply string-append
	     (car strings)
	     (append-map (lambda (s) (list separator s)) (cdr strings)))
      ""))

;;; ide.scm's NAME, applied to ARGS, or DEFAULT applied to them when
;;; there is no ide.scm.
(define (slynk-ide name default . args)
  (let ((procedure
	 (and (environment-bound? system-global-environment name)
	      (environment-assigned? system-global-environment name)
	      (environment-lookup system-global-environment name))))
    (apply (if (procedure? procedure) procedure default) args)))

;;;; Output and input

(define-deferred slynk-output-port
  (make-textual-port
   (make-textual-port-type
    `((write-char
       ,(lambda (port char)
	  port
	  (slynk-write (string char))
	  1))
      (write-substring
       ,(lambda (port string start end)
	  port
	  (if (< start end)
	      (slynk-write (substring string start end)))
	  (- end start)))
      (flush-output
       ,(lambda (port)
	  port
	  (slynk-flush-output))))
    #f)
   #f))

(define (slynk-write string)
  (slynk-locked
   (lambda ()
     (set! slynk-output (cons string slynk-output))
     (set! slynk-output-size (+ slynk-output-size (string-length string)))))
  (if (> slynk-output-size 4000)
      (slynk-flush-output)))

;;; The output so far goes to the REPL that runs the code (else the first
;;; REPL, else the console).
(define (slynk-flush-output)
  (if (pair? slynk-output)
      (slynk-locked
       (lambda ()
	 (let ((text (apply string-append (reverse! slynk-output)))
	       (repl (or (slynk-repl) (slynk-default-repl))))
	   (set! slynk-output '())
	   (set! slynk-output-size 0)
	   (if repl
	       (slynk-send-now
		`(:channel-send ,(mrepl-remote repl) (:write-string ,text)))
	       (if slynk-console
		   (begin
		     (write-string text slynk-console)
		     (flush-output slynk-console)))))))))

(define-deferred slynk-input-port
  (make-textual-port
   (make-textual-port-type
    `((read-char ,(lambda (port) port (slynk-read-char #t)))
      (peek-char ,(lambda (port) port (slynk-read-char #f)))
      (unread-char
       ,(lambda (port char)
	  port char
	  (if (> slynk-input-index 0)
	      (set! slynk-input-index (- slynk-input-index 1)))))
      (char-ready?
       ,(lambda (port)
	  port
	  (< slynk-input-index (string-length slynk-input)))))
    #f)
   #f))

(define (slynk-read-char consume?)
  (if (< slynk-input-index (string-length slynk-input))
      (let ((char (string-ref slynk-input slynk-input-index)))
	(if consume? (set! slynk-input-index (+ slynk-input-index 1)))
	char)
      (let ((string (slynk-read-input)))
	(if string
	    (begin
	      (set! slynk-input string)
	      (set! slynk-input-index 0)
	      (slynk-read-char consume?))
	    (eof-object)))))

;;; A line from Emacs: typed in the REPL when the code runs from one, else
;;; in the minibuffer.  #f at the end of the input.
(define (slynk-read-input)
  (slynk-flush-output)
  (let ((repl (or (slynk-repl) (slynk-default-repl))))
    (slynk-with-busy #f
      (lambda ()
	(parameterize ((slynk-waiting? #t))
	  (if repl
	      (slynk-read-from-repl repl)
	      (slynk-read-from-minibuffer)))))))

(define (slynk-read-from-repl repl)
  (let ((mode (mrepl-mode repl)))
    (dynamic-wind
     (lambda ()
       (set-mrepl-mode! repl 'read)
       (set-mrepl-input! repl #f)
       (slynk-send-to-repl repl '(:set-read-mode :read)))
     (lambda ()
       (slynk-loop (lambda () (mrepl-input repl)))
       (mrepl-input repl))
     (lambda ()
       (set-mrepl-input! repl #f)
       (set-mrepl-mode! repl mode)
       (slynk-send-to-repl repl '(:set-read-mode :finished-reading))))))

(define (slynk-read-from-minibuffer)
  (let ((tag slynk-next-tag))
    (set! slynk-next-tag (+ tag 1))
    (slynk-send `(:read-from-minibuffer 0 ,tag "Input: " #f))
    (slynk-loop (lambda () (assv tag slynk-answers)))
    (let ((answer (cdr (assv tag slynk-answers))))
      (set! slynk-answers (del-assv tag slynk-answers))
      (and (string? answer)
	   (string-append answer "\n")))))

;;;; Evaluation

;;; ((value . text) ...): the values of the last form in STRING, each
;;; with the text the REPL writes for it (#f where it writes none, as for
;;; an unspecified value).  The forms are evaluated as the console's REPL
;;; evaluates them, by repl-eval: in mechanics, as scmutils does.
(define (slynk-eval-string string env)
  (let ((port (open-input-string string)))
    (let loop ((results '()))
      (let ((sexp (read port)))
	(if (eof-object? sexp)
	    results
	    (loop (slynk-eval sexp env)))))))

(define (slynk-eval sexp env)
  (receive vals
      ;; The runtime's repl-eval, not swank.scm's.
      ((environment-lookup system-global-environment 'repl-eval)
       sexp env (make-repl (nearest-repl) slynk-output-port env))
    (map (lambda (value)
	   (cons value (slynk-value-text value sexp env)))
	 vals)))

;;; The text the REPL writes for VALUE, without ";Value:" or "#| |#".
(define (slynk-value-text value sexp env)
  (slynk-strip-value
   (call-with-output-string
     (lambda (port)
       (slynk-without-batch-mode
	(lambda ()
	  (hook/repl-write (list value)
			   sexp
			   (make-repl (nearest-repl) port env))))))))

;;; The REPL writes no values in batch mode (--quiet): not so here.
(define (slynk-without-batch-mode thunk)
  (let ((batch-mode? (ucode-primitive batch-mode? 0))
	(set-batch-mode! (ucode-primitive set-batch-mode! 1)))
    (if (and (implemented-primitive-procedure? batch-mode?)
	     (implemented-primitive-procedure? set-batch-mode!)
	     (batch-mode?))
	(dynamic-wind
	 (lambda () (set-batch-mode! #f))
	 thunk
	 (lambda () (set-batch-mode! #t)))
	(thunk))))

(define (slynk-strip-value text)
  (let ((text (string-trim (slynk-drop-lines ";Took" text))))
    (cond ((string-null? text) #f)
	  ((and (>= (string-length text) 4)
		(string-prefix? "#|" text)
		(string-suffix? "|#" text))
	   (let ((inner (string-trim
			 (substring text 2 (- (string-length text) 2)))))
	     (and (not (string-null? inner)) inner)))
	  ((string-prefix? ";Value" text)
	   (let ((colon (string-search-forward ": " text 0)))
	     (if colon (string-tail text (+ colon 2)) text)))
	  ((string-prefix? ";" text) #f)
	  (else text))))

(define (slynk-drop-lines prefix text)
  (let loop ((start 0) (lines '()))
    (let* ((nl (string-search-forward "\n" text start))
	   (line (substring text start (or nl (string-length text))))
	   (lines (if (string-prefix? prefix line) lines (cons line lines))))
      (if nl
	  (loop (+ nl 1) lines)
	  (slynk-join (reverse! lines) "\n")))))

;;; What C-x C-e shows: "; No value", or the values.
(define (slynk-echo results)
  (let ((texts (filter-map cdr results)))
    (cond ((null? texts) "; No value")
	  ((any (lambda (s) (string-search-forward "\n" s 0)) texts)
	   (slynk-join texts "\n"))
	  (else (slynk-join texts ", ")))))

(define (slynk-user-eval string env)
  (slynk-with-debugger (lambda () (slynk-eval-string string env))))

;;;; The REPL (mrepl)

(define-record-type <slynk-mrepl>
    (make-slynk-mrepl id remote env mode errors history count input)
    slynk-mrepl?
  (id mrepl-id)
  (remote mrepl-remote)			;Emacs's channel
  (env mrepl-env set-mrepl-env!)
  (mode mrepl-mode set-mrepl-mode!)	;eval, busy, read or teardown
  (errors mrepl-errors set-mrepl-errors!) ;the debugger's conditions
  (history mrepl-history set-mrepl-history!) ;value lists, latest first
  (count mrepl-count set-mrepl-count!)
  (input mrepl-input set-mrepl-input!))	;a line typed for (read-line)

(define (slynk-default-repl)
  (and (pair? slynk-repls) (car slynk-repls)))

(define (slynk-find-repl id)
  (find (lambda (repl) (eqv? (mrepl-id repl) id)) slynk-repls))

(define (slynk-send-to-repl repl message)
  (slynk-send `(:channel-send ,(mrepl-remote repl) ,message)))

(define (slynk-prompt-arguments repl #!optional condition)
  (let ((env (mrepl-env repl)))
    `(,(slynk-env-name env)
      ,(slynk-env-nickname env)
      ,(length (mrepl-errors repl))
      ,(mrepl-count repl)
      ,@(if (and (not (default-object? condition)) condition)
	    (list (slynk-report condition))
	    '()))))

(define (slynk-send-prompt repl #!optional condition)
  (slynk-send-to-repl repl `(:prompt ,@(slynk-prompt-arguments repl condition)))
  (set-mrepl-mode! repl 'eval))

(define (slynk-channel-send id message)
  (let ((repl (slynk-find-repl id))
	(args (cdr message)))
    (if (not repl)
	(slynk-send `(:invalid-channel ,id "No such channel."))
	(case (car message)
	  ((:process)
	   (if (and (pair? args) (string? (car args)))
	       (case (mrepl-mode repl)
		 ((eval) (slynk-mrepl-eval repl (car args)))
		 ((read) (set-mrepl-input! repl (car args)))
		 (else unspecific))))
	  ((:teardown)
	   (set-mrepl-mode! repl 'teardown)
	   (set! slynk-repls (remove (lambda (r) (eq? r repl)) slynk-repls)))
	  ((:clear-repl-history)
	   (set-mrepl-history! repl '())
	   (set-mrepl-count! repl 0)
	   (slynk-send-to-repl repl '(:clear-repl-history))
	   (slynk-send-prompt repl))
	  (else unspecific)))))

;;; The REPL's environment follows (ge ENV) in the code it runs.
(define (slynk-mrepl-eval repl string)
  (set-mrepl-mode! repl 'busy)
  (let ((results #f)
	(cell (make-cell #f))
	(before (nearest-repl/environment)))
    (dynamic-wind
     (lambda () unspecific)
     (lambda ()
       (parameterize ((slynk-repl repl)
		      (slynk-condition-cell cell))
	 (set! results
	       (filter cdr (slynk-user-eval string (mrepl-env repl))))
	 (slynk-flush-output)))
     (lambda ()
       (if (not (eq? (mrepl-mode repl) 'teardown))
	   (parameterize ((slynk-repl repl))
	     (let ((after (nearest-repl/environment)))
	       (if (not (eq? after before))
		   (set-mrepl-env! repl after)))
	     (if results
		 (slynk-send-to-repl repl
				     `(:write-values
				       ,(slynk-record-results repl results)))
		 (slynk-send-to-repl repl
				     `(:evaluation-aborted
				       ,(let ((c (cell-contents cell)))
					  (if c (slynk-report c) "nil")))))
	     (slynk-send-prompt repl)))))))

;;; RESULTS, ((value . text) ...), become the REPL's next history entry,
;;; and the list for :write-values: ((text entry literal) ...).
(define (slynk-record-results repl results)
  (let ((entry (mrepl-count repl)))
    (set-mrepl-history! repl (cons (map car results) (mrepl-history repl)))
    (set-mrepl-count! repl (+ entry 1))
    (map (lambda (result)
	   (let ((value (car result))
		 (text (cdr result)))
	     (list text
		   entry
		   (cond ((number? value) text)
			 ((symbol? value) (string-append "'" text))
			 (else #f)))))
	 results)))

(define (slynk-history-entry repl entry)
  (let ((history (mrepl-history repl))
	(count (mrepl-count repl)))
    (if (not (and (exact-nonnegative-integer? entry) (< entry count)))
	(error "No such REPL history entry:" entry))
    (list-ref history (- count entry 1))))

(define (slynk-history-object repl entry value)
  (let ((values (slynk-history-entry repl entry)))
    (if (not (and (exact-nonnegative-integer? value) (< value (length values))))
	(error "No such value in REPL history entry:" entry value))
    (list-ref values value)))

(define (slynk-banner)
  (string-append "; SLY " slynk-protocol-version " on MIT/GNU Scheme "
		 (get-subsystem-version-string "release")
		 (if (slynk-scmutils?) ", with scmutils" "")
		 "\n"))

(define (slynk-scmutils?)
  (and (member "ScmUtils" (get-subsystem-names)) #t))

;;;; The debugger (sly-db)

;;; CONDITION enters the debugger at the next level.  Emacs shows it in
;;; the buffer sly-db, which it closes at :debug-return; so when a level
;;; inside this one ends, this one is sent again.
(define (slynk-debug condition)
  (let ((level (+ (slynk-level) 1))
	(repl (slynk-repl)))
    (parameterize ((slynk-level level)
		   (*sldb-state*
		    (make-sldb-state condition (bound-restarts-for-emacs))))
      (slynk-with-busy #f
	(lambda ()
	  (dynamic-wind
	   (lambda ()
	     (if repl
		 (begin
		   (set-mrepl-errors! repl (cons condition (mrepl-errors repl)))
		   (slynk-send-prompt repl condition))))
	   (lambda ()
	     (do () (#f)
	       (with-simple-restart 'abort
		   (string "Return to SLY's debugger level " level ".")
		 (lambda ()
		   (set! slynk-resync? #f)
		   (slynk-send-debug level)
		   (slynk-loop (lambda () #f)
			       (lambda ()
				 (if slynk-resync?
				     (begin
				       (set! slynk-resync? #f)
				       (slynk-send-debug level)))))))))
	   (lambda ()
	     (slynk-send `(:debug-return 0 ,level #f))
	     (set! slynk-resync? (> level 1))
	     (if repl
		 (begin
		   (if (pair? (mrepl-errors repl))
		       (set-mrepl-errors! repl (cdr (mrepl-errors repl))))
		   (if (not (eq? (mrepl-mode repl) 'teardown))
		       (set-mrepl-mode! repl 'busy)))))))))))

(define (slynk-send-debug level)
  (slynk-send `(:debug 0 ,level ,@(slynk-debugger-info 0 20)))
  (slynk-send `(:debug-activate 0 ,level)))

;;; (CONDITION RESTARTS FRAMES CONTINUATIONS), as sly-db shows them.
(define (slynk-debugger-info start end)
  (let* ((state (*sldb-state*))
	 (condition (sldb-state.condition state)))
    (list (list (slynk-report condition)
		(string "  [" (condition-type/name (condition/type condition)) "]")
		'())
	  (sldb-restarts (sldb-state.restarts state))
	  (slynk-backtrace start end)
	  (let ((id (*index*)))
	    (if (exact-integer? id) (list id) '())))))

(define (slynk-backtrace start end)
  (let ((frames
	 (ignore-errors
	  (lambda ()
	    (sldb-backtrace (sldb-state.condition (*sldb-state*))
			    (if (exact-nonnegative-integer? start) start 0)
			    (if (exact-nonnegative-integer? end) end 100000))))))
    (if (condition? frames)
	(list (list 0 (string-append "Bad stack: " (slynk-report frames))))
	frames)))

(define (slynk-frame-value-text value)
  (or (slynk-value-text value #f (nearest-repl/environment))
      (->line value)))

;;;; slynk: connecting

(define (slynk:connection-info)
  (let ((env (slynk-buffer-env)))
    `(:pid ,(slynk-pid)
      :style :sigio
      :encoding (:coding-systems ("utf-8-unix" "iso-latin-1-unix"))
      :lisp-implementation
      (:type "MIT/GNU Scheme"
       :name ,(if (slynk-scmutils?) "mechanics" "mit-scheme")
       :version ,(get-subsystem-version-string "release")
       :program ,(slynk-program))
      :machine (:instance ,(slynk-machine-instance)
		:type ,(slynk-machine-type)
		:version ,(slynk-machine-version))
      :features ()
      :modules ,slynk-modules
      :package (:name ,(slynk-env-name env) :prompt ,(slynk-env-nickname env))
      :version ,slynk-protocol-version)))

(define (slynk:slynk-add-load-paths . paths)
  paths
  '())

(define (slynk:slynk-require modules . options)
  options
  (list slynk-modules (if (list? modules) modules (list modules))))

(define (slynk:quit-lisp)
  (exit))

(define (slynk:ping . args)
  args
  "pong")

;;;; slynk: evaluation, compilation, loading

(define (slynk:interactive-eval string . options)
  options
  (slynk-echo (slynk-user-eval string (slynk-buffer-env))))

(define slynk:interactive-eval-region slynk:interactive-eval)
(define slynk:re-evaluate-defvar slynk:interactive-eval)

(define (slynk:eval-and-grab-output string . options)
  options
  (let* ((results #f)
	 (output
	  (call-with-output-string
	    (lambda (port)
	      (parameterize ((current-output-port port))
		(set! results
		      (slynk-user-eval string (slynk-buffer-env))))))))
    (list output (slynk-echo results))))

(define (slynk:pprint-eval string . options)
  options
  (let ((texts (filter-map cdr (slynk-user-eval string (slynk-buffer-env)))))
    (if (null? texts) "; No value" (slynk-join texts "\n"))))

;;; C-c C-c: the definition is evaluated (not compiled, so that the
;;; debugger shows its code).  Its file is noted for M-.
(define (slynk:compile-string-for-emacs string buffer position filename . policy)
  buffer position policy
  (if (string? filename)
      (slynk-ide 'ide-note-file! (lambda (file) file) filename))
  (call-compiler (lambda ()
		   (slynk-user-eval string (slynk-buffer-env)))
		 #f
		 #f))

;;; C-c C-k: the file is compiled (cf), and SLY then loads the .com.
(define (slynk:compile-file-for-emacs filename load? . options)
  options
  (slynk-ide 'ide-note-file! (lambda (file) file) filename)
  (call-compiler (lambda ()
		   (slynk-with-debugger
		    (lambda ()
		      ((environment-lookup system-global-environment 'compile-file)
		       filename))))
		 (elisp-true? load?)
		 (->namestring (pathname-new-type (merge-pathnames filename) "com"))))

(define (slynk:load-file filename)
  (slynk-with-debugger
   (lambda ()
     (load filename (slynk-buffer-env))))
  (string-append "Loaded " (->namestring (merge-pathnames filename))))

(define (slynk:slynk-macroexpand-all string . options)
  options
  (swank:swank-macroexpand-all #f string))

(define slynk:slynk-macroexpand-1 slynk:slynk-macroexpand-all)
(define slynk:slynk-macroexpand slynk:slynk-macroexpand-all)
(define slynk:slynk-expand-1 slynk:slynk-macroexpand-all)
(define slynk:slynk-expand slynk:slynk-macroexpand-all)

(define (slynk:disassemble-form string)
  (swank:disassemble-symbol #f string))

(define (slynk:default-directory)
  (->namestring (working-directory-pathname)))

(define (slynk:set-default-directory directory)
  (->namestring (set-working-directory-pathname! directory)))

(define (slynk:set-package name)
  (let ((env (slynk-package-env name)))
    (set-repl/environment! (nearest-repl) env)
    (list (slynk-env-name env) (slynk-env-nickname env))))

(define (slynk:list-all-package-names . options)
  options
  (swank:list-all-package-names #f))

(define (slynk:buffer-first-change . args)
  args
  '())

(define (slynk:update-indentation-information)
  '())

;;;; slynk: documentation and arglists

(define (slynk-symbol-name name)	;an apropos item is ":car"
  (let ((s (if (symbol? name) (symbol->string name) name)))
    (if (and (string? s) (string-prefix? ":" s) (> (string-length s) 1))
	(string-tail s 1)
	s)))

(define (slynk:describe-symbol name)
  (let ((name (slynk-symbol-name name)))
    (or (slynk-ide 'ide-documentation (lambda (name env) name env #f)
		   name (slynk-buffer-env))
	(swank:describe-symbol #f name))))

(define slynk:describe-function slynk:describe-symbol)
(define slynk:documentation-symbol slynk:describe-symbol)

(define (slynk:describe-definition-for-emacs name kind)
  kind
  (slynk:describe-symbol name))

(define (slynk-arglist name env)	;"(name a b)", or #f
  (slynk-ide 'ide-arglist
	     (lambda (name env)
	       (let ((parameters
		      (ignore-errors
		       (lambda () (procedure-parameters (string->symbol name) env)))))
		 (and (pair? parameters) (write-to-string parameters))))
	     name
	     env))

(define (slynk:operator-arglist name package)
  (or (slynk-arglist (slynk-symbol-name name) (slynk-package-env package))
      '()))

;;; The arglist of the innermost call around the cursor, with the
;;; argument at the cursor between ===> and <===.  FORM is as SLY
;;; parses it: ("foo" "a" "" slynk::%cursor-marker%).
(define (slynk:autodoc form . options)
  options
  (let* ((context (slynk-autodoc-context form))
	 (arglist (and context (slynk-arglist (car context) (slynk-buffer-env)))))
    (if arglist
	(list (slynk-highlight-argument arglist (cdr context)) #t)
	(list ':not-available #t))))

(define (slynk-cursor-marker? object)
  (and (symbol? object)
       (string=? (symbol->string object) "slynk::%cursor-marker%")))

;;; (operator-name . argument-index), or #f.
(define (slynk-autodoc-context form)
  (and (pair? form)
       (list? form)
       (let ((tail (find-tail slynk-cursor-marker? form)))
	 (if tail
	     (and (string? (car form))
		  (not (string-null? (car form)))
		  (cons (car form) (- (length form) (length tail) 2)))
	     (let ((last (car (last-pair form))))
	       (and (pair? last) (slynk-autodoc-context last)))))))

(define (slynk-highlight-argument arglist index)
  (let ((header (ignore-errors (lambda () (read-from-string arglist)))))
    (if (and (pair? header) (>= index 0))
	(call-with-output-string
	  (lambda (port)
	    (define (put text mark?)
	      (write-string (if mark? (string-append "===> " text " <===") text)
			    port))
	    (write-string "(" port)
	    (write (car header) port)
	    (let loop ((parameters (cdr header)) (k 0) (rest? #f))
	      (cond ((pair? parameters)
		     (let ((text (write-to-string (car parameters))))
		       (write-string " " port)
		       (cond ((string=? text "#!optional")
			      (put text #f)
			      (loop (cdr parameters) k #f))
			     ((string=? text "#!rest")
			      (put text #f)
			      (loop (cdr parameters) k #t))
			     (else
			      (put text (or (= k index) (and rest? (> index k))))
			      (loop (cdr parameters) (+ k 1) rest?)))))
		    ((not (null? parameters))
		     (write-string " . " port)
		     (put (write-to-string parameters) (>= index k)))))
	    (write-string ")" port)))
	arglist)))

;;;; slynk: completion and apropos

(define (slynk-names prefix env)	;sorted strings
  (slynk-ide 'ide-completions
	     (lambda (prefix env) (sort (all-completions prefix env) string<?))
	     prefix
	     env))

(define (slynk-completion:simple-completions prefix package . options)
  options
  (let ((strings (slynk-names prefix (slynk-package-env package))))
    (list strings (longest-common-prefix strings))))

;;; Names that have PATTERN's characters in order, best first: those
;;; that start with it, then those that have it whole, then the rest.
;;; Each is (NAME SCORE CHUNKS KIND), CHUNKS ((index text) ...) where
;;; PATTERN matched.
(define (slynk-completion:flex-completions pattern package . options)
  (let* ((env (slynk-package-env package))
	 (limit (let ((n (slynk-option options ':limit 300)))
		  (if (exact-positive-integer? n) n 300)))
	 (target (string-downcase pattern))
	 (scored
	  (sort (filter-map (lambda (name) (slynk-flex-match target name))
			    (slynk-names "" env))
		(lambda (a b) (> (cadr a) (cadr b))))))
    (list (map (lambda (match)
		 (append match (list (slynk-name-kind (car match) env))))
	       (list-head scored (min limit (length scored))))
	  '())))

(define (slynk-flex-match target name)
  (let ((folded (string-downcase name))
	(n (string-length name))
	(m (string-length target)))
    (cond ((= m 0) (list name 1 '()))
	  ((string-prefix? target folded)
	   (list name (- 3000 n) (list (list 0 (substring name 0 m)))))
	  ((string-search-forward target folded 0)
	   => (lambda (i)
		(list name (- 2000 (* 10 i) n)
		      (list (list i (substring name i (+ i m)))))))
	  (else
	   (let loop ((i 0) (j 0) (positions '()))
	     (cond ((= j m)
		    (let ((positions (reverse! positions)))
		      (list name
			    (- 1000 (* 10 (- (last positions) (car positions))) n)
			    (slynk-chunks name positions))))
		   ((= i n) #f)
		   ((char=? (string-ref folded i) (string-ref target j))
		    (loop (+ i 1) (+ j 1) (cons i positions)))
		   (else (loop (+ i 1) j positions))))))))

(define (slynk-chunks name positions)	;runs of adjacent positions
  (let loop ((positions positions) (chunks '()))
    (if (pair? positions)
	(let run ((end (+ (car positions) 1)) (rest (cdr positions)))
	  (if (and (pair? rest) (= (car rest) end))
	      (run (+ end 1) (cdr rest))
	      (loop rest
		    (cons (list (car positions) (substring name (car positions) end))
			  chunks))))
	(reverse! chunks))))

(define (slynk-name-kind name env)
  (let ((symbol (string->symbol name)))
    (case (environment-reference-type env symbol)
      ((macro) "macro")
      ((normal)
       (if (procedure? (environment-lookup env symbol)) "fn" "var"))
      (else "var"))))

;;; ((:designator (NAME "" t) :bounds ((START END)) :function DOC) ...).
;;; SLY writes the designator as ":NAME", with no package before it.
(define (slynk-apropos:apropos-list-for-emacs pattern #!optional
					      external-only? case-sensitive?
					      package)
  external-only?
  (let* ((package (and (not (default-object? package)) (string? package) package))
	 (env (slynk-package-env package))
	 (offset (if package 0 1))
	 (case-sensitive? (and (not (default-object? case-sensitive?))
			       (elisp-true? case-sensitive?))))
    (filter-map
     (lambda (match)
       (let* ((name (car match))
	      (index (if case-sensitive?
			 (string-search-forward pattern name 0)
			 (string-search-forward (string-downcase pattern)
						(string-downcase name)
						0))))
	 (and index
	      `(:designator (,name "" #t)
		:bounds ((,(+ index offset)
			  ,(+ index offset (string-length pattern))))
		,@(slynk-apropos-kind name (cdr match) env)))))
     (slynk-ide 'ide-apropos
		(lambda (string env)
		  (map (lambda (symbol)
			 (cons (symbol->string symbol)
			       (slynk-name-kind (symbol->string symbol) env)))
		       (apropos-list string env #t)))
		pattern
		env))))

(define (slynk-apropos-kind name kind env)
  (cond ((member kind '(procedure "fn"))
	 (list ':function (or (slynk-arglist name env) ':not-documented)))
	((member kind '(macro "macro"))
	 (list ':macro (or (slynk-arglist name env) ':not-documented)))
	(else
	 (let ((symbol (string->symbol name)))
	   (list ':variable
		 (if (eq? 'normal (environment-reference-type env symbol))
		     (->line (environment-lookup env symbol))
		     "unassigned"))))))

;;;; slynk: definitions and cross references

;;; M-.: ((DSPEC LOCATION) ...), nil when there is none.
(define (slynk:find-definitions-for-emacs name)
  (let ((name (slynk-symbol-name name)))
    (map (lambda (location)
	   (list (string-append "(define " name ")")
		 (slynk-location location)))
	 (slynk-ide 'ide-definitions (lambda (name env) name env '())
		    name (slynk-buffer-env)))))

;;; ide.scm's (file line column), each from 0, columns in characters, as
;;; SLY's (:location (:file FILE) (:line LINE COLUMN) nil): its line from
;;; 1, its column where Emacs shows it (move-to-column: a tab is 8 wide).
(define (slynk-location location)
  (let ((file (car location))
	(line (cadr location))
	(column (caddr location)))
    `(:location (:file ,file)
		(:line ,(+ line 1) ,(slynk-display-column file line column))
		())))

(define (slynk-display-column file line column)
  (if (> column 0)
      (let ((text (slynk-ide 'ide-source-text (lambda (file) file #f) file)))
	(if (string? text)
	    (let find-line ((start 0) (k 0))
	      (if (< k line)
		  (let ((nl (string-search-forward "\n" text start)))
		    (if nl (find-line (+ nl 1) (+ k 1)) column))
		  (let loop ((i 0) (width 0))
		    (if (and (< i column) (< (+ start i) (string-length text)))
			(loop (+ i 1)
			      (if (char=? (string-ref text (+ start i)) #\tab)
				  (* 8 (+ (quotient width 8) 1))
				  (+ width 1)))
			width))))
	    column))
      column))

(define (slynk:find-definition-for-thing thing)
  thing
  '())

(define (slynk:xref type name)
  type name
  ':not-implemented)

(define (slynk:xrefs types name)
  types name
  '())

;;;; slynk: the debugger

(define (slynk:debugger-info-for-emacs start end)
  (slynk-debugger-info start end))

(define (slynk:backtrace start end)
  (slynk-backtrace start end))

(define (slynk:frame-locals-and-catch-tags index)
  (list (map (lambda (binding)
	       (list ':name (write-to-string (car binding))
		     ':id 0
		     ':value (if (pair? (cdr binding))
				 (->line (cadr binding))
				 "{unavailable}")))
	     (frame-vars (sldb-get-frame index)))
	'()))

(define (slynk:invoke-nth-restart-for-emacs level n)
  level
  (invoke-restart (list-ref (sldb-state.restarts (*sldb-state*)) n)))

(define (slynk:sly-db-abort . args)
  args
  (abort (sldb-state.restarts (*sldb-state*))))

(define (slynk:sly-db-continue . args)
  args
  (continue (sldb-state.restarts (*sldb-state*)))
  '())

(define (slynk:throw-to-toplevel . args)
  args
  (top-level-abort))

(define (slynk:eval-string-in-frame string index . options)
  options
  (slynk-echo (slynk-user-eval string (frame-environment index))))

(define (slynk:pprint-eval-string-in-frame string index . options)
  options
  (let ((texts (filter-map cdr (slynk-user-eval string (frame-environment index)))))
    (if (null? texts) "; No value" (slynk-join texts "\n"))))

(define (slynk:frame-package-name index)
  (slynk-env-name (frame-environment index)))

(define (slynk:frame-source-location index)
  (let ((location
	 (slynk-ide 'ide-frame-location (lambda (frame) frame #f)
		    (sldb-get-frame index))))
    (if location
	(slynk-location location)
	'(:error "No source location: MIT Scheme's frames do not record one."))))

(define (slynk:inspect-frame-var frame var)
  (swank:inspect-frame-var #f frame var))

(define (slynk:pprint-frame-var frame var)
  (pprint-to-string (frame-var-value (sldb-get-frame frame) var)))

(define slynk:describe-frame-var slynk:pprint-frame-var)

(define (slynk:inspect-current-condition)
  (swank:inspect-current-condition #f))

(define (slynk:inspect-in-frame string index)
  (reset-inspector)
  (inspect-object (eval (read-from-string string) (frame-environment index))))

(define (slynk:sdlb-print-condition)
  (slynk-report (sldb-state.condition (*sldb-state*))))

(define (slynk:sly-db-disassemble index)
  (swank:sldb-disassemble #f index))

(define (slynk:restart-frame index)
  (swank:restart-frame #f index))

(define (slynk-backend:frame-var-value frame var)
  (frame-var-value (sldb-get-frame frame) var))

;;;; slynk: the inspector

;;; One inspector: CURRENT and TARGET, SLY's names for several, are
;;; ignored.
(define (slynk:eval-for-inspector current target slyfun . args)
  current target
  (apply (slynk-function slyfun) args))

(define (slynk:init-inspector string)
  (reset-inspector)
  (inspect-object (eval (read-from-string string) (slynk-buffer-env))))

(define (slynk:inspect-nth-part n) (swank:inspect-nth-part #f n))
(define (slynk:inspector-pop) (swank:inspector-pop #f))
(define (slynk:inspector-next) (swank:inspector-next #f))
(define (slynk:inspector-reinspect) (swank:inspector-reinspect #f))
(define (slynk:inspector-toggle-verbose) (swank:inspector-reinspect #f))
(define (slynk:inspector-range from to) (swank:inspector-range #f from to))
(define (slynk:inspector-history) (swank:inspector-history #f))
(define (slynk:quit-inspector) (swank:quit-inspector #f))
(define (slynk:describe-inspectee) (swank:describe-inspectee #f))
(define (slynk:pprint-inspector-part n) (swank:pprint-inspector-part #f n))
(define slynk:describe-inspector-part slynk:pprint-inspector-part)

(define (slynk:inspector-nth-part-or-lose n)
  (if (not istate) (error "Nothing is being inspected."))
  (hash-table-ref (istate-parts istate) n
		  (lambda () (error "No such part of the inspected object:" n))))

(define (slynk:inspector-eval string)
  (slynk-echo (slynk-user-eval string (slynk-buffer-env))))

;;;; slynk-mrepl: the REPL's requests

;;; Emacs's channel REMOTE gets this one, (ID THREAD).
(define (slynk-mrepl:create-mrepl remote)
  (let ((repl (make-slynk-mrepl slynk-next-channel remote
				(nearest-repl/environment)
				'eval '() '() 0 #f)))
    (set! slynk-next-channel (+ slynk-next-channel 1))
    (set! slynk-repls (append slynk-repls (list repl)))
    (slynk-send-to-repl repl `(:write-string ,(slynk-banner)))
    (slynk-send-prompt repl)
    (list (mrepl-id repl) 0)))

(define (slynk-mrepl-or-lose remote)
  (or (find (lambda (repl) (eqv? (mrepl-remote repl) remote)) slynk-repls)
      (slynk-find-repl remote)
      (error "No such REPL:" remote)))

;;; SLYFUN on ARGS in the REPL REMOTE: (PROMPT-ARGUMENTS VALUES).
(define (slynk-mrepl:eval-for-mrepl remote slyfun . args)
  (let ((repl (slynk-mrepl-or-lose remote)))
    (parameterize ((slynk-repl repl))
      (let ((objects
	     (call-with-values (lambda () (apply (slynk-function slyfun) args))
	       list)))
	(list (slynk-prompt-arguments repl) objects)))))

(define (slynk-mrepl:copy-to-repl #!optional entry value)
  (let* ((repl (or (slynk-repl) (slynk-default-repl) (error "No REPL.")))
	 (entry (if (default-object? entry) '() entry))
	 (value (if (default-object? value) '() value))
	 (objects
	  (cond ((and (exact-integer? entry) (exact-integer? value))
		 (list (slynk-history-object repl entry value)))
		((exact-integer? entry) (slynk-history-entry repl entry))
		(else slynk-saved))))
    (apply values
	   (slynk-record-results
	    repl
	    (map (lambda (object)
		   (cons object (slynk-frame-value-text object)))
		 objects)))))

(define (slynk-mrepl:globally-save-object slyfun . args)
  (set! slynk-saved
	(call-with-values (lambda () (apply (slynk-function slyfun) args))
	  list))
  #t)

(define (slynk-mrepl:guess-and-set-package name)
  (let ((repl (or (slynk-repl) (slynk-default-repl) (error "No REPL."))))
    (set-mrepl-env! repl (slynk-package-env name))
    #t))

(define (slynk-mrepl:sync-package-and-default-directory . options)
  (let ((repl (or (slynk-repl) (slynk-default-repl) (error "No REPL.")))
	(package (slynk-option options ':package-name #f))
	(directory (slynk-option options ':directory #f)))
    (if (string? directory)
	(set-working-directory-pathname! directory))
    (if (string? package)
	(set-mrepl-env! repl (slynk-package-env package)))
    (values (slynk-env-name (mrepl-env repl))
	    (->namestring (working-directory-pathname)))))

(define (slynk-mrepl:inspect-entry remote entry value)
  (reset-inspector)
  (inspect-object (slynk-history-object (slynk-mrepl-or-lose remote) entry value)))

(define (slynk-mrepl:describe-entry remote entry value)
  (pprint-to-string
   (slynk-history-object (slynk-mrepl-or-lose remote) entry value)))

(define slynk-mrepl:pprint-entry slynk-mrepl:describe-entry)

(define (common-lisp:identity object) object)
(define cl:identity common-lisp:identity)

;;;; The system: listening, the port file, the process

;;; Plain MIT Scheme, the same on Windows and macOS: TCP on 127.0.0.1,
;;; SLY's port file (a name it gives, in its temporary folder) and the
;;; console's interrupt key, which swank.scm's with-keyboard-interrupt-
;;; handler takes (^G, which Ctrl-C is on Windows) for the debugger.
;;; Emacs's interrupt, C-c C-c, comes on the connection (:style :sigio):
;;; no signal is sent to the process.

;;; (start-slynk): the first free port from 4005; (start-slynk N): port
;;; N; (start-slynk FILE): the first free port from 4005, written in FILE;
;;; (start-slynk FILE N): port N, written in FILE.  It serves one
;;; connection, then returns to the console's REPL.
(define (start-slynk #!optional port number)
  (let* ((file (and (not (default-object? port)) (string? port) port))
	 (number
	  (cond ((exact-nonnegative-integer? port) port)
		((and (not (default-object? number))
		      (exact-nonnegative-integer? number))
		 number)
		(else #f)))
	 (number&socket
	  (if number
	      (cons number
		    (open-tcp-server-socket number (host-address-loopback)))
	      (slynk-free-port 4005)))
	 (number (car number&socket))
	 (socket (cdr number&socket)))
    (dynamic-wind
     (lambda () unspecific)
     (lambda ()
       (if file
	   (call-with-output-file file
	     (lambda (p) (write number p))))
       (let ((port (notification-output-port)))
	 (fresh-line port)
	 (write-string ";Slynk on 127.0.0.1 port " port)
	 (write number port)
	 (if (not file)
	     (write-string " (M-x sly-connect in Emacs)" port))
	 (newline port))
       (slynk-serve (tcp-server-binary-connection-accept socket #t #f)))
     (lambda ()
       (close-tcp-server-socket socket)))))

(define (slynk-free-port number)
  (let ((socket (ignore-errors
		 (lambda ()
		   (open-tcp-server-socket number (host-address-loopback))))))
    (cond ((not (condition? socket)) (cons number socket))
	  ((< number 4100) (slynk-free-port (+ number 1)))
	  (else (error "No free port from 4005 to 4100.")))))

(define (slynk-pid)
  ((ucode-primitive current-pid 0)))

(define (slynk-program)			;the executable's file name
  ((ucode-primitive scheme-program-name 0)))

(define (slynk-machine-instance)
  (machine-name))

(define (slynk-machine-type)
  (cpu-architecture))

(define (slynk-machine-version)
  (os-version))
