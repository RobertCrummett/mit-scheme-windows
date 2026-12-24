#| -*-Scheme-*-

Copyright (C) 2008 Helmut Eller

This file is licensed under the terms of the GNU General Public
License as distributed with Emacs (press C-h C-c for details).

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

;;;; SWANK module for MIT/GNU Scheme
;;; package: (runtime swank)

;;; Suggested for .emacs, for M-x slime to start mit-scheme (or, with
;;; (start-swank) at its REPL, M-x slime-connect).  start-swank is told
;;; SLIME's version, which swank then reports, so that SLIME does not ask
;;; whether to go on with a swank of another version.  (After M-x
;;; slime-connect, swank reports the version of the SLIME installed in
;;; Emacs's packages, in .emacs.d/elpa or the like, if it finds one.)
#|
\(when (require 'slime nil t)

  (defun mit-scheme-start-swank (file encoding)
    (format "%S\n\n"
	    `(start-swank ,file ,(format "%s" slime-protocol-version))))

  (defun mit-scheme-find-buffer-package ()
    (save-excursion
      (let ((case-fold-search t))
	(goto-char (point-min))
	(and (re-search-forward "^;+ package: \\(([^)]+)\\)" nil t)
	     (match-string-no-properties 1)))))

  (defun mit-scheme-slime-mode-init ()
    (slime-mode t)
    (make-local-variable 'slime-find-buffer-package-function)
    (setq slime-find-buffer-package-function 'mit-scheme-find-buffer-package))

  (slime-setup)
  (if (not (memq 'mit-scheme slime-lisp-implementations))
      (setq slime-lisp-implementations
	    (cons '(mit-scheme ("mit-scheme")
			       :init mit-scheme-start-swank)
		  slime-lisp-implementations)))
  (setq slime-default-lisp 'mit-scheme)
  (add-hook 'scheme-mode-hook 'mit-scheme-slime-mode-init))
|#

(declare (usual-integrations))

(add-boot-deps! '(runtime dynamic) '(runtime port))

;;; (start-swank) listens on 127.0.0.1 port 4005, SLIME's default for
;;; M-x slime-connect, and (start-swank 4006) on port 4006.  Given a
;;; file name, as by SLIME's :init, it takes the first free port from
;;; 4005 and writes its number in the file.  VERSION is SLIME's.
(define (start-swank #!optional port version)
  (if (and (not (default-object? version)) (string? version))
      (set! slime-version version))
  (let ((file (and (string? port) port)))
    (serve-one-connection (cond (file #f)
				((default-object? port) 4005)
				(else port))
			  file
			  "Swank"
			  " (M-x slime-connect in Emacs)"
			  serve)))

;;; One connection from an editor, for start-swank and start-slynk: on
;;; 127.0.0.1, port NUMBER, or (if NUMBER is #f) the first free port from
;;; 4005 to 4100.  The port's number is written in FILE if that is a
;;; file name; the console is told ";NAME on 127.0.0.1 port N", with
;;; HINT after it when there is no FILE.  SERVE is given the connection,
;;; and the server's socket is closed after it.
(define (serve-one-connection number file name hint serve)
  (let* ((number&socket
	  (if number
	      (cons number
		    (open-tcp-server-socket number (host-address-loopback)))
	      (free-port 4005)))
	 (number (car number&socket))
	 (socket (cdr number&socket)))
    (dynamic-wind
	(lambda () unspecific)
	(lambda ()
	  (if file
	      (call-with-output-file file
		(lambda (p)
		  (write number p))))
	  (let ((port (notification-output-port)))
	    (fresh-line port)
	    (write-string ";" port)
	    (write-string name port)
	    (write-string " on 127.0.0.1 port " port)
	    (write number port)
	    (if (not file)
		(write-string hint port))
	    (newline port))
	  (serve (tcp-server-binary-connection-accept socket #t #f)))
	(lambda ()
	  (close-tcp-server-socket socket)))))

(define (free-port number)		;(NUMBER . SOCKET), from NUMBER to 4100
  (let ((socket (ignore-errors
		 (lambda ()
		   (open-tcp-server-socket number (host-address-loopback))))))
    (cond ((not (condition? socket)) (cons number socket))
	  ((< number 4100) (free-port (+ number 1)))
	  (else (error "No free port from 4005 to 4100.")))))

(define (serve socket)
  (with-simple-restart 'disconnect "Close connection."
    (lambda ()
      (with-keyboard-interrupt-handler
       (lambda ()
	 (main-loop socket))))))

(define (with-keyboard-interrupt-handler thunk)
  (let ((index (char->integer #\G))
	(new-handler
	 (lambda (char)
	   char
	   (with-simple-restart 'continue "Continue from interrupt."
	     (lambda ()
	       (error "Keyboard Interrupt.")))))
	(old-handler))
    (dynamic-wind
	(lambda ()
	  (let ((v keyboard-interrupt-vector))
	    (set! old-handler (vector-ref v index))
	    (vector-set! v index new-handler)))
	thunk
	(lambda ()
	  (vector-set! keyboard-interrupt-vector index old-handler)
	  (set! old-handler)
	  unspecific))))

(define (disconnect)
  (invoke-restart (find-restart 'disconnect)))

(define (main-loop socket)
  (do () (#f)
    (with-simple-restart 'abort "Return to SLIME top-level."
      (lambda ()
	(parameterize ((*top-level-restart* (find-restart 'abort)))
	  (process-one-message socket 0))))))

(define-deferred *top-level-restart*
   (make-unsettable-parameter unspecific))

(define (get-current-environment)
  (nearest-repl/environment))

(define (set-current-environment! environment)
  (set-repl/environment! (nearest-repl) environment))

(define (top-level-abort)
  (invoke-restart (*top-level-restart*)))

(define (bound-restarts-for-emacs)
  (let loop ((restarts (bound-restarts)))
    (if (pair? restarts)
	(cons (car restarts)
	      (if (eq? (car restarts) (*top-level-restart*))
		  '()
		  (loop (cdr restarts))))
	'())))

(define (process-one-message socket level)
  (dispatch (decode-message socket (next-packet socket)) socket level))

;;;; Interrupts from Emacs

;;; SLIME's C-c C-c sends (:emacs-interrupt THREAD), since swank reports
;;; the :sigio style: while Scheme computes for SLIME, swank looks every
;;; 0.2 s at what Emacs has sent, and keeps for later any other message.
;;; (Not SIGINT, the other way, by which Emacs on Windows types Ctrl-C
;;; into Scheme's hidden console window, bringing it to the front.)

(define pending-packets '())		;read while Scheme computed
(define reading-packet? #f)

(define (next-packet socket)
  (if (pair? pending-packets)
      (let ((packet (car pending-packets)))
	(set! pending-packets (cdr pending-packets))
	packet)
      (fluid-let ((reading-packet? #t))
	(read-packet socket))))

(define (look-at-emacs socket)
  (if (not reading-packet?)
      (let ((interrupt? #f))
	(fluid-let ((reading-packet? #t))
	  (do () ((not (u8-ready? socket)))
	    (let ((packet (read-packet socket)))
	      (if (string-prefix? "(:emacs-interrupt " packet)
		  (set! interrupt? #t)
		  (set! pending-packets (append pending-packets (list packet)))))))
	(if interrupt? (interrupt-from-emacs)))))

(define (with-interrupts-from-emacs socket thunk)
  (let ((record #f)
	(on? #f))
    (define (look)
      (set! record #f)
      (if on?
	  (begin
	    (set! record (register-timer-event 200 look))
	    (look-at-emacs socket))))
    (dynamic-wind
     (lambda ()
       (set! on? #t)
       (set! record (register-timer-event 200 look)))
     thunk
     (lambda ()
       (set! on? #f)
       (if record (deregister-timer-event record))
       (set! record #f)))))

(define emacs-interrupt #f)		;the condition of the last one

(define (interrupt-from-emacs)
  (with-simple-restart 'continue "Continue from interrupt."
    (lambda ()
      (bind-condition-handler (list condition-type:error)
	  (lambda (condition)
	    (set! emacs-interrupt condition))
	(lambda ()
	  (error "Keyboard Interrupt."))))))

;;; Its backtrace starts where the timer interrupt came in, below the
;;; frames of swank and of the timer: at the first subproblem after the
;;; restore-interrupt-mask frame of the interrupt, or of the one before
;;; it, when the timer's events were run by another interrupt's handler
;;; (after a garbage collection).
(define (frame-below-interrupt top)
  (let loop ((frame (frame-below-mark top)))
    (cond ((not frame) top)
	  ((interrupt-handler-frame? frame)
	   (let ((below (frame-below-mark frame)))
	     (if below (loop below) frame)))
	  (else frame))))

(define (frame-below-mark frame)
  (let ((mark (microcode-return/name->type 'restore-interrupt-mask)))
    (let loop ((frame frame))
      (cond ((or (not (stack-frame? frame))
		 (stack-frame/repl-eval-boundary? frame))
	     #f)
	    ((eq? (stack-frame/type frame) mark)
	     (let ((below (ignore-errors
			   (lambda () (stack-frame/next-subproblem frame)))))
	       (and (stack-frame? below)
		    (not (stack-frame/repl-eval-boundary? below))
		    below)))
	    (else
	     (loop (ignore-errors (lambda () (stack-frame/next frame)))))))))

(define (interrupt-handler-frame? frame)	;in the runtime's interrupt.scm
  (and (stack-frame/compiled-code? frame)
       (let ((file
	      (ignore-errors
	       (lambda ()
		 (call-with-values
		     (lambda ()
		       (compiled-entry/filename-and-index
			(stack-frame/return-address frame)))
		   (lambda (file . rest) rest file))))))
	 (and (or (string? file) (pathname? file))
	      (equal? (pathname-name file) "interrupt")))))

;;; A packet is its length in bytes of UTF-8, as 6 hexadecimal digits,
;;; then the message in UTF-8.
(define (read-packet in)
  (let ((read-bytes
	 (lambda (n)
	   (let ((bytes (make-bytevector n)))
	     (let loop ((start 0))
	       (if (< start n)
		   (let ((k (read-bytevector! bytes in start n)))
		     (if (eof-object? k)
			 (disconnect))
		     (loop (+ start k)))
		   bytes))))))
    (if (eof-object? (peek-u8 in))
	(disconnect))
    (utf8->string
     (read-bytes (string->number (utf8->string (read-bytes 6)) 16 #t)))))

(define (decode-message socket packet)
  (bind-condition-handler (list condition-type:serious-condition)
      (lambda (condition)
	(write-message `(:reader-error ,packet
				       ,(condition/report-string condition))
		       socket)
	(top-level-abort))
    (lambda ()
      (read-from-string packet))))

(define (write-message message out)
  (write-packet (call-with-output-string
		  (lambda (port)
		    (write-elisp message port)))
		out))

(define (write-packet packet out)
  (let* ((bytes (string->utf8 packet))
	 (s (number->string (bytevector-length bytes) 16)))
    (if (> (string-length s) 6)
	(error "Expression length exceeds 24 bits:" s))
    (write-bytevector (string->utf8 (string-pad-left s 6 #\0)) out)
    (write-bytevector bytes out))
  (flush-output-port out))

;;; A message as Emacs reads it.  SLIME accepts only lists, symbols,
;;; numbers and strings: #t is t, #f and () are nil, and any other
;;; object is sent as the string WRITE makes of it.
(define (write-elisp object port)
  (cond ((or (null? object) (not object))
	 (write-string "nil" port))
	((eq? object #t)
	 (write-string "t" port))
	((pair? object)
	 (write-char #\( port)
	 (let loop ((object object))
	   (write-elisp (car object) port)
	   (cond ((pair? (cdr object))
		  (write-char #\space port)
		  (loop (cdr object)))
		 ((not (null? (cdr object)))
		  (write-string " . " port)
		  (write-elisp (cdr object) port))))
	 (write-char #\) port))
	((string? object)
	 (write-char #\" port)
	 (string-for-each (lambda (char)
			    (if (or (char=? char #\") (char=? char #\\))
				(write-char #\\ port))
			    (write-char char port))
			  object)
	 (write-char #\" port))
	((symbol? object)
	 (let ((name (symbol->string object)))
	   (if (string-null? name)
	       (write-string "##" port)
	       (begin
		 (if (string->number name)
		     (write-char #\\ port))
		 (string-for-each
		  (lambda (char)
		    (if (and (char-ascii? char)
			     (not (char-alphanumeric? char))
			     (not (memv char elisp-symbol-chars)))
			(write-char #\\ port))
		    (write-char char port))
		  name)))))
	((exact-integer? object)
	 (write-string (number->string object 10) port))
	((and (flo:flonum? object) (flo:finite? object))
	 (write-string (number->string object 10) port))
	(else
	 (write-elisp (write-to-string object) port))))

(define elisp-symbol-chars
  (string->list "-+*/_~!@$%^&=:<>{}"))

;;; A message no handler takes (one for a SLIME feature this server
;;; lacks) is ignored, not an error that would stop the server.
(define (dispatch message socket level)
  (let ((p
	 (find (lambda (p)
		 (syntax-match? (car p) message))
	       message-handlers)))
    (if p
	(apply (cdr p) socket level (cdr message)))))

(define (define-message-handler pattern handler)
  (set! message-handlers
	(cons (cons pattern handler)
	      message-handlers))
  unspecific)

(define message-handlers '())

;;;; Message handlers

;;; Every request gets its :return, as from swank.lisp's eval-for-emacs:
;;; (:ok VALUE) when it returns, else (:abort REPORT) when a restart
;;; leaves it.  An error enters the debugger (sldb), whose restarts are
;;; the ones bound here.
(define-message-handler '(':emacs-rex form datum datum index)
  (lambda (socket level sexp pstring thread id)
    thread
    (let ((value) (done? #f) (condition #f))
      (dynamic-wind
       (lambda () unspecific)
       (lambda ()
	 (bind-condition-handler (list condition-type:serious-condition)
	     (lambda (c)
	       (set! condition c)
	       (invoke-sldb socket (+ level 1) c))
	   (lambda ()
	     (with-interrupts-from-emacs socket
	       (lambda ()
		 (set! value (emacs-rex socket sexp pstring id level))))
	     (set! done? #t)
	     unspecific)))
       (lambda ()
	 (write-message
	  (if done?
	      `(:return (:ok ,value) ,id)
	      `(:return (:abort ,(if condition
				     (condition/report-string condition)
				     "nil"))
			,id))
	  socket))))))
(define-deferred *index*
  (make-unsettable-parameter unspecific))

(define-deferred *rex-level*		;the debugger's level, 0 at the top
  (make-unsettable-parameter 0))

(define-deferred *in-rex?*		;whether a request is being handled
  (make-unsettable-parameter #f))

(define (emacs-rex socket sexp pstring id level)
  (parameterize ((*buffer-pstring* pstring)
		 (*index* id)
		 (*rex-level* level)
		 (*in-rex?* #t))
    (eval (cons* (car sexp) socket (map quote-special (cdr sexp)))
	  swank-env)))

(define-deferred *buffer-pstring*
  (make-unsettable-parameter unspecific))

(define swank-env
  (the-environment))

(define (buffer-env)
  (pstring->env (*buffer-pstring*)))

(define (pstring->env pstring)
  (cond ((or (not (string? pstring))
	     (let ((buffer-pstring (*buffer-pstring*)))
	       (or (not (string? buffer-pstring))
		   (string-ci=? buffer-pstring "COMMON-LISP-USER"))))
	 (get-current-environment))
	((string-prefix? anonymous-package-prefix pstring)
	 (let ((object
		(unhash-object
		 (string->number (string-tail pstring
					      (string-length
					       anonymous-package-prefix))
				 10
				 #t))))
	   (if (not (environment? object))
	       (error:wrong-type-datum object "environment"))
	   object))
	((global-environment-named pstring))
	(else
	 (package/environment (find-package (read-from-string pstring) #t)))))

;;; An environment is named by its package, else by the global variable
;;; whose value it is (user-generic-environment, the REPL's in mechanics),
;;; else by its hash number.  Its prompt is the name, less "-environment".
(define (env->pstring env)
  (let ((name (environment-name env)))
    (cond (name (write-to-string name))
	  ((environment-variable-name env) => symbol->string)
	  (else (string anonymous-package-prefix (hash-object env))))))

(define (env->prompt env)
  (let ((pstring (env->pstring env)))
    (if (and (string-suffix? "-environment" pstring)
	     (not (string-prefix? anonymous-package-prefix pstring)))
	(string-head pstring (- (string-length pstring)
				(string-length "-environment")))
	pstring)))

(define (environment-variable-name env)	;the shortest, or #f
  (let ((names
	 (filter (lambda (name)
		   (and (eq? 'normal
			     (environment-reference-type system-global-environment
							 name))
			(eq? env
			     (environment-lookup system-global-environment name))))
		 (environment-bound-names system-global-environment))))
    (and (pair? names)
	 (reduce (lambda (a b)
		   (if (< (string-length (symbol->string a))
			  (string-length (symbol->string b)))
		       a
		       b))
		 #f
		 (sort names symbol<?)))))

(define (global-environment-named pstring) ;an environment, or #f
  (let ((name (ignore-errors (lambda () (read-from-string pstring)))))
    (and (symbol? name)
	 (eq? 'normal (environment-reference-type system-global-environment name))
	 (let ((value (environment-lookup system-global-environment name)))
	   (and (environment? value) value)))))

(define anonymous-package-prefix
  "environment-")

;;; src/repl/ide.scm, loaded after the runtime: what the editors' servers
;;; share (definitions, arglists, documentation).  (ide 'ide-NAME ...)
;;; calls it, or is #f in a band without it.
(define (ide name . arguments)
  (and (environment-bound? system-global-environment name)
       (let ((procedure (environment-lookup system-global-environment name)))
	 (and (procedure? procedure)
	      (apply procedure arguments)))))

;;;; Evaluation

;;; SLIME also passes options, such as the echo area's size.
(define (swank:interactive-eval socket string . options)
  options
  (interactive-eval (read-from-string string) socket #f))

(define (swank:interactive-eval-region socket string . options)
  options
  (let ((value ""))
    (for-each-sexp (lambda (sexp)
		     (set! value (interactive-eval sexp socket #f)))
		   string)
    value))

(define (swank:listener-eval socket string . options)
  options
  (write-message `(:write-string ,(interactive-eval (read-from-string string)
						    socket
						    #t)
				 :repl-result)
		 socket)
  'nil)

;;; SLIME's REPL (contrib/slime-repl.el) calls these.
(define (swank-repl:listener-eval socket string . options)
  (apply swank:listener-eval socket string options))

(define (swank-repl:create-repl socket . args)
  (apply swank:create-repl socket args))

;;; Values are written as the console's REPL writes them (in mechanics,
;;; simplified, as scmutils' REPL does).
(define (interactive-eval sexp socket nl? #!optional env)
  (receive vals (repl-eval sexp socket env)
    (call-with-output-string
      (lambda (port)
	(hook/repl-write vals sexp (make-repl (nearest-repl) port (buffer-env)))
	(if nl? (fresh-line port))))))

(define (for-each-sexp procedure string)
  (let ((input (open-input-string string)))
    (let loop ()
      (let ((sexp (read input)))
	(if (not (eof-object? sexp))
	    (begin
	      (procedure sexp)
	      (loop)))))))

(define (repl-eval sexp socket #!optional env)
  (with-output-to-repl socket
    (lambda ()
      (with-repl-eval-boundary 'swank
	(lambda ()
	  (eval sexp (if (default-object? env) (buffer-env) env)))))))

;;; While Scheme evaluates for SLIME, its output goes to SLIME's REPL, and
;;; so do its reads: a read that needs more asks Emacs for a line, with
;;; (:read-string THREAD TAG), and SLIME's REPL takes the line, which
;;; comes back as (:emacs-return-string THREAD TAG STRING).  A read left
;;; unfinished, by an abort, is ended in Emacs by (:read-aborted THREAD
;;; TAG).  Prompts for an expression or a string, as use-value's, are in
;;; Emacs's minibuffer, and for a confirmation, y or n.
(define (with-output-to-repl socket thunk)
  (let ((p (make-textual-port repl-port-type (make-repl-port-state socket))))
    (dynamic-wind
	(lambda () unspecific)
	(lambda ()
	  (parameterize ((current-output-port p)
			 (current-input-port p)
			 (interaction-i/o-port p))
	    (thunk)))
	(lambda () (flush-output-port p)))))

(define-record-type repl-port-state
    (%make-repl-port-state socket input index)
    repl-port-state?
  (socket repl-port-state-socket)
  (input repl-port-state-input set-repl-port-state-input!)
  (index repl-port-state-index set-repl-port-state-index!))

(define (make-repl-port-state socket)
  (%make-repl-port-state socket "" 0))

(define (repl-port-socket port)
  (repl-port-state-socket (textual-port-state port)))

;;; The next character of input, or an end of file, without taking it.
(define (repl-port-peek port)
  (let ((state (textual-port-state port)))
    (let loop ()
      (let ((input (repl-port-state-input state))
	    (index (repl-port-state-index state)))
	(cond ((< index (string-length input)) (string-ref input index))
	      ((eof-object? input) input)
	      (else
	       (set-repl-port-state-input! state
					   (read-string-from-emacs
					    (repl-port-state-socket state)))
	       (set-repl-port-state-index! state 0)
	       (loop)))))))

(define (read-string-from-emacs socket)
  (let ((tag (next-tag!))
	(done? #f))
    (dynamic-wind
	(lambda () unspecific)
	(lambda ()
	  (write-message `(:read-string 0 ,tag) socket)
	  (let ((string (wait-for-emacs socket tag)))
	    (set! done? #t)
	    (if (string? string) string (eof-object))))
	(lambda ()
	  (if (not done?)
	      (write-message `(:read-aborted 0 ,tag) socket))))))

(define (emacs-prompt port message)	;MESSAGE: (... TAG) -> the reply
  (let ((socket (repl-port-socket port))
	(tag (next-tag!)))
    (write-message (message tag) socket)
    (wait-for-emacs socket tag)))

(define (prompt-from-emacs port prompt)	;a string, or an abort
  (let ((string
	 (emacs-prompt port
		       (lambda (tag)
			 `(:read-from-minibuffer 0 ,tag ,prompt nil)))))
    (if (string? string)
	string
	(invoke-restart (find-restart 'abort)))))

(define-deferred repl-port-type
  (make-textual-port-type
   `((write-char
      ,(lambda (port char)
	 (write-message `(:write-string ,(string char))
			(repl-port-socket port))
	 1))
     (write-substring
      ,(lambda (port string start end)
	 (if (< start end)
	     (write-message `(:write-string ,(substring string start end))
			    (repl-port-socket port)))
	 (- end start)))
     (read-char
      ,(lambda (port)
	 (let ((char (repl-port-peek port)))
	   (if (char? char)
	       (let ((state (textual-port-state port)))
		 (set-repl-port-state-index! state
					     (+ (repl-port-state-index state) 1))))
	   char)))
     (peek-char ,repl-port-peek)
     (unread-char
      ,(lambda (port char)
	 char
	 (let ((state (textual-port-state port)))
	   (if (> (repl-port-state-index state) 0)
	       (set-repl-port-state-index! state
					   (- (repl-port-state-index state) 1))))))
     (char-ready?
      ,(lambda (port)
	 (let ((state (textual-port-state port)))
	   (let ((input (repl-port-state-input state)))
	     (or (eof-object? input)
		 (< (repl-port-state-index state) (string-length input)))))))
     (prompt-for-expression
      ,(lambda (port prompt)
	 (read-from-string (prompt-from-emacs port prompt))))
     (prompt-for-string ,prompt-from-emacs)
     (prompt-for-confirmation
      ,(lambda (port prompt)
	 (elisp-true?
	  (emacs-prompt port (lambda (tag) `(:y-or-n-p 0 ,tag ,prompt)))))))
   #f))

;;;; Replies from Emacs

;;; Emacs's replies to a read or a prompt, ((TAG . VALUE) ...).  Messages
;;; are handled while one is waited for, as in the loop of the top level.
(define emacs-replies '())
(define last-tag 0)

(define (next-tag!)
  (set! last-tag (+ last-tag 1))
  last-tag)

(define (wait-for-emacs socket tag)
  (let loop ()
    (let ((reply (assv tag emacs-replies)))
      (if reply
	  (begin
	    (set! emacs-replies (del-assv tag emacs-replies))
	    (cdr reply))
	  (begin
	    (process-one-message socket (*rex-level*))
	    (loop))))))

(define (note-emacs-reply! tag value)
  (set! emacs-replies (cons (cons tag value) emacs-replies))
  unspecific)

(define-message-handler '(':emacs-return-string datum datum datum)
  (lambda (socket level thread tag string)
    socket level thread
    (note-emacs-reply! tag string)))

(define-message-handler '(':emacs-return datum datum datum)
  (lambda (socket level thread tag value)
    socket level thread
    (note-emacs-reply! tag value)))

;;; C-c C-c while swank reads, as in SLIME's REPL reading a line, or the
;;; debugger: as a keyboard interrupt; at the top level, nothing.
(define-message-handler '(':emacs-interrupt datum)
  (lambda (socket level thread)
    socket level thread
    (if (*in-rex?*)
	(interrupt-from-emacs))))

(define (swank:pprint-eval socket string)
  socket
  (pprint-to-string (eval (read-from-string string)
			  (buffer-env))))

;;;; Compilation

;;; SLIME's compilation-result: (:compilation-result NOTES SUCCESSP
;;; SECONDS LOADP FASLFILE).  SLIME loads FASLFILE if LOADP.
;;; X is (BUFFER POSITION FILENAME POLICY): the definitions of the
;;; buffer's file are found by M-. from now on.
(define (swank:compile-string-for-emacs socket string . x)
  socket
  (if (and (>= (length x) 3) (string? (caddr x)))
      (ide 'ide-note-file! (caddr x)))
  (let ((sexps (snarf-string string)))
    (call-compiler
     (lambda ()
       (let ((env (buffer-env)))
	 (scode-eval ((environment-lookup #f 'compile-scode)
		      (syntax `(begin ,@sexps) env)
		      #t)
		     env)))
     #f
     #f)))

(define (snarf-string string)
  (let ((port (open-input-string string)))
    (let loop ()
      (let ((e (read port)))
	(if (eof-object? e)
	    '()
	    (cons e (loop)))))))

(define (call-compiler fun load? fasl)
  (let ((time 0))
    (with-timings fun
      (lambda (run-time gc-time real-time)
	run-time gc-time
	(set! time real-time)
	unspecific))
    `(:compilation-result () #t
			  ,(exact->inexact (internal-time/ticks->seconds time))
			  ,load? ,fasl)))

(define (swank:compile-file-for-emacs socket file load? . options)
  options
  (call-compiler
   (lambda ()
     (with-output-to-repl socket
       (lambda ()
	 ((environment-lookup #f 'compile-file) file))))
   (elisp-true? load?)
   (->namestring (pathname-new-type file "com"))))

(define (swank:load-file socket file)
  (with-output-to-repl socket
    (lambda ()
      (load file (buffer-env))))
  #t)

(define (swank:disassemble-symbol socket string)
  socket
  (call-with-output-string
    (lambda (port)
      (parameterize ((current-output-port port))
	((environment-lookup #f 'compiler:disassemble)
	 (eval (read-from-string string)
	       (buffer-env)))))))

;;;; Directory Functions
(define (swank:default-directory socket)
  socket
  (->namestring (working-directory-pathname)))

(define (swank:set-default-directory socket directory)
  socket
  (->namestring (set-working-directory-pathname! directory)))

;;;; Describe
(define (swank:describe-symbol socket symbol)
  socket
  (let* ((env (buffer-env))
	 (package (env->pstring env))
	 (symbol (string->symbol symbol))
	 (type (environment-reference-type env symbol))
	 (binding (if (eq? type 'normal) (environment-lookup env symbol) #f))
	 (binding-type (if binding (get-object-type-name binding) #f))
	 (params
	  (if (and binding (procedure? binding))
	      (ide 'ide-arglist symbol env)
	      #f)))
    (string-append
     (let ((documentation (ide 'ide-documentation symbol env)))
       (if documentation
	   (string-append documentation "\n")
	   ""))
     (format #f "~a in package ~a~a of type ~a.~%~%"
	     (symbol->string symbol)
	     package
	     (let ((env
		    (and (procedure? binding)
			 (ignore-errors
			  (lambda () (procedure-environment binding))))))
	       (if (and env (environment? env))
		   (format #f " [originally defined in package ~a]"
			   (env->pstring env))
		   ""))
	     (if binding-type binding-type type))
     (if binding
	 (format #f "Bound to ~a.~%" binding)
	 "")
     (if params
	 (format #f "~%Signature: ~a.~%~%" params)
	 "")
     (if binding
	 (format #f "It is:~%~%~a~%"
		 (call-with-output-string (lambda (port) (pp binding port))))
	 ""))))

(define (swank:describe-function socket function)
  (swank:describe-symbol socket function))

(define (swank:documentation-symbol socket name)
  (swank:describe-symbol socket name))

(define (swank:describe-definition-for-emacs socket name type)
  type
  (swank:describe-symbol socket name))

(define (get-object-type-name obj)
  (cond ((boolean? obj) "boolean")
	((string? obj) "string")
	((char? obj) "char")
	((fixnum? obj) "fixnum")
	((integer? obj) "integer")
	((rational? obj) "rational")
	((real? obj) "real")
	((complex? obj) "complex")
	((vector? obj) "vector")
	((pair? obj) "pair")
	((null? obj) "empty list")
	((bit-string? obj) "bit-string")
	((cell? obj) "cell")
	((condition? obj) "condition")
	((environment? obj) "environment")
	((port? obj) "port")
	((procedure? obj) "procedure")
	((promise? obj) "promise")
	((symbol? obj) "symbol")
	((weak-pair? obj) "weak-pair")
	((record-type? obj) "record-type")
	(else (user-object-type obj))))

;;;; Miscellaneous

(define (swank:set-package socket pstring)
  socket
  (let ((env (pstring->env pstring)))
    (set-current-environment! env)
    (list (env->pstring env) (env->prompt env))))

;;; The REPL evaluates where the console's REPL does, as SLIME's other
;;; commands do for a file with no package: so in mechanics, with
;;; scmutils.
(define (swank:create-repl socket . args)
  socket args
  (let ((env (get-current-environment)))
    (list (env->pstring env) (env->prompt env))))

(define (swank:init-presentations socket)
  socket
  'nil)

(define (swank:swank-macroexpand-all socket string)
  socket
  (call-with-output-string
    (lambda (port)
      (pp (syntax (read-from-string string)
		  (buffer-env))
	  port))))

(define swank:swank-macroexpand-1 swank:swank-macroexpand-all)
(define swank:swank-macroexpand swank:swank-macroexpand-all)
(define swank:swank-expand-1 swank:swank-macroexpand-all)
(define swank:swank-expand swank:swank-macroexpand-all)

(define (swank:operator-arglist socket name pstring)
  socket
  (or (ignore-errors*
       (lambda ()
	 (ide 'ide-arglist (string->symbol name) (pstring->env pstring))))
      'nil))

(define (carefully-pa o)
  (cond ((arity-dispatched-procedure? o)
	 ;; MIT Scheme crashes for (pa /)
	 (display "arity-dispatched-procedure"))
	((procedure? o) (pa o))
	(else (error "Not a procedure"))))

(define (swank:connection-info socket)
  socket
  (let ((env (buffer-env)))
    `(:pid ,((ucode-primitive current-pid 0))
      :package (:name ,(env->pstring env) :prompt ,(env->prompt env))
      :lisp-implementation
      (:type "MIT/GNU Scheme"
       :name "mit-scheme"
       :version ,(get-subsystem-version-string "release"))
      :version ,(swank-version)
      :style :sigio
      :encoding
      (:coding-systems
       ("utf-8-unix" "iso-latin-1-unix")))))

;;; The version of SLIME, as start-swank was told it, else as slime.el
;;; says where Emacs keeps its packages, if that has one version of
;;; SLIME, else the date of the protocol this swank follows.  (Looked
;;; for when SLIME connects, in a few folders, reading only; a wrong
;;; guess brings back SLIME's question whether to go on.)
(define slime-version #f)

(define (swank-version)
  (or slime-version
      (installed-slime-version)
      "2012-05-02"))

(define (installed-slime-version)
  (let ((versions
	 (delete-duplicates
	  (filter-map (lambda (file)
			(ignore-errors* (lambda () (slime.el-version file))))
		      (append-map slime.el-files (emacs-directories))))))
    (and (= (length versions) 1)
	 (car versions))))

(define (ignore-errors* thunk)		;THUNK's value, or #f on an error
  (let ((value (ignore-errors thunk)))
    (and (not (condition? value)) value)))

(define (emacs-directories)		;where Emacs may keep its packages
  (append-map (lambda (variable)
		(let ((home (get-environment-variable variable)))
		  (if (and home (not (string-null? home)))
		      (let ((home (pathname-as-directory home)))
			(list (merge-pathnames ".emacs.d/" home)
			      (merge-pathnames ".config/emacs/" home)))
		      '())))
	      emacs-home-variables))

(define (slime.el-files directory)
  (if (file-directory? directory)
      (filter file-regular?
	      (append
	       (map (lambda (repos)
		      (merge-pathnames "slime/slime.el"
				       (merge-pathnames repos directory)))
		    '("straight/repos/" "elpaca/repos/"))
	       (let ((elpa (merge-pathnames "elpa/" directory)))
		 (if (file-directory? elpa)
		     (filter-map (lambda (pathname)
				   (and (string-prefix? "slime-"
							(file-namestring pathname))
					(merge-pathnames
					 "slime.el"
					 (pathname-as-directory pathname))))
				 (directory-read elpa #f))
		     '()))))
      '()))

;;; As SLIME's own swank-loader.lisp finds it: the first ";; Version: ",
;;; which is in the header, at the top.
(define (slime.el-version file)
  (call-with-input-file file
    (lambda (port)
      (let loop ((n 0))
	(let ((line (read-line port)))
	  (and (string? line)
	       (< n 50)
	       (if (string-prefix? ";; Version: " line)
		   (string-trim (string-tail line (string-length ";; Version: ")))
		   (loop (+ n 1)))))))))

(define (swank:swank-require socket packages)
  socket
  packages
  '())

(define swank-extra-documentation
  '((let bindings . body)
    (let* bindings . body)
    (letrec bindings . body)
    (receive bindings expression . body)
    (define name . body)
    (quote expression)
    (quasiquote expression)
    (unquote expression)
    (unquote-splicing expression)
    (if test then else)
    (set! name value)))

(define (procedure-parameters symbol env)
  (let ((arglist (ide 'ide-arglist symbol env)))
    (or (and arglist (ignore-errors* (lambda () (read-from-string arglist))))
	(procedure-parameters-1 symbol env))))

(define (procedure-parameters-1 symbol env)
  (let ((type (environment-reference-type env symbol)))
    (let ((ans (if (eq? type 'normal)
		   (let ((binding (environment-lookup env symbol)))
		     ;; pa writes the parameters, or (when the code has no
		     ;; debugging information, as scmutils') a sentence.
		     (and (procedure? binding)
			  (let ((text
				 (string-trim
				  (call-with-output-string
				    (lambda (port)
				      (parameterize ((current-output-port port))
					(pa binding)))))))
			    (and (string-prefix? "(" text)
				 (cons symbol (read-from-string text))))))
		   (let ((extra (assq symbol swank-extra-documentation)))
		     (if extra
			 extra
			 #f)))))
      ans)))

(define (find-string-before-swank-cursor-marker expr)
  (if (list? expr)
      (if (member 'swank::%cursor-marker% expr)
	  (if (string? (car expr))
	      (car expr)
	      #f)
	  (any (lambda (ex)
		 (find-string-before-swank-cursor-marker ex))
	       expr))
      #f))

(define (swank:autodoc socket expr . params)
  socket params
  (let ((op-string (find-string-before-swank-cursor-marker expr)))
    (if op-string
	(let* ((op (string->symbol op-string))
	       (env (buffer-env)))
	  (list (cond ((ide 'ide-arglist op env))
		      ((and (eq? 'normal (environment-reference-type env op))
			    (procedure? (environment-lookup env op)))
		       (string-append "(" op-string " ...): "
				      (or (ide 'ide-arity-text
					       (procedure-arity
						(environment-lookup env op)))
					  "")))
		      (else ':not-available))
		't))
	(list ':not-available 't))))

(define (arity-text arity)
  (let ((low (procedure-arity-min arity))
	(high (procedure-arity-max arity)))
    (define (arguments n)
      (string-append (number->string n)
		     (if (= n 1) " argument" " arguments")))
    (cond ((not high) (string-append "at least " (arguments low)))
	  ((= low high) (arguments low))
	  (else (string-append (number->string low) " to " (arguments high))))))

(define (swank:quit-lisp socket)
  socket
  (exit))

;;;; Some unimplemented stuff.

(define (swank:buffer-first-change socket filename)
  socket filename
  'nil)

;;; M-.: ((DSPEC LOCATION) ...), from ide.scm.  A definition in the
;;; runtime's sources or scmutils' is in a read-only copy of its file.
(define (swank:find-definitions-for-emacs socket name)
  socket
  (map (lambda (location)
	 (list (string-append "(define " name ")")
	       (location->elisp location)))
       (or (ide 'ide-definitions (string->symbol name) (buffer-env))
	   '())))

;;; (file line column), from 0, as SLIME's (:line LINE COLUMN), from 1
;;; and 0; a column other than 0 is left to SLIME, which goes to the
;;; line's first non-blank (it would count a tab as several columns).
(define (location->elisp location)
  `(:location (:file ,(car location))
	      (:line ,(+ (cadr location) 1)
		     ,@(if (= (caddr location) 0) '(0) '()))
	      nil))

;;; Who calls and who refers to a name (C-c C-w c, C-c C-w r), found in
;;; the text of the files loaded and the library's sources.
(define (swank:xref socket type name)
  socket
  (let ((calls? (case type ((:calls) #t) ((:references) #f) (else 'none))))
    (if (eq? calls? 'none)
	':not-implemented
	(map (lambda (reference)
	       (list (if (cadddr reference)
			 (string-append "(define "
					(symbol->string (cadddr reference))
					")")
			 "top level")
		     (location->elisp reference)))
	     (or (ide 'ide-references (string->symbol name) (buffer-env) calls?)
		 '())))))

(define (swank:xrefs socket types name)
  (filter-map (lambda (type)
		(let ((xrefs (swank:xref socket type name)))
		  (and (pair? xrefs)
		       (cons type xrefs))))
	      types))

#|
;;; List of names obtained by grepping through "slime.el" and
;;; "slime-repl.el".

swank:commit-edited-value
swank:compile-file-if-needed
swank:compile-multiple-strings-for-emacs
swank:create-server
swank:debug-nth-thread
swank:default-directory
swank:describe-definition-for-emacs
swank:describe-function
swank:describe-inspectee
swank:describe-symbol
swank:documentation-symbol
swank:eval-and-grab-output
swank:eval-string-in-frame
swank:find-source-location-for-emacs
swank:frame-source-location
swank:inspect-current-condition
swank:inspect-in-frame
swank:inspector-nth-part
swank:inspector-reinspect
swank:inspector-toggle-verbose
swank:io-speed-test
swank:kill-nth-thread
swank:list-threads
swank:pprint-eval-string-in-frame
swank:pprint-inspector-part
swank:profile-package
swank:profile-report
swank:profile-reset
swank:profiled-functions
swank:quit-thread-browser
swank:re-evaluate-defvar
swank:redirect-trace-output
swank:restart-frame
swank:set-default-directory
swank:sldb-break
swank:sldb-break-on-return
swank:sldb-break-with-default-debugger
swank:sldb-disassemble
swank:sldb-next
swank:sldb-out
swank:sldb-return-from-frame
swank:sldb-step
swank:start-server
swank:start-swank-server-in-thread
swank:swank-compiler-macroexpand
swank:swank-compiler-macroexpand-1
swank:swank-format-string-expand
swank:swank-require
swank:swank-toggle-trace
swank:toggle-profile-fdefinition
swank:undefine-function
swank:unprofile-all
swank:untrace-all
swank:update-indentation-information
swank:value-for-editing
swank:xref
|#

;;;; Debugger

(define-structure (sldb-state (conc-name sldb-state.))
  condition
  restarts)

(define-deferred *sldb-state*
  (make-unsettable-parameter #f))

(define (invoke-sldb socket level condition)
  (parameterize ((*sldb-state*
		  (make-sldb-state condition (bound-restarts-for-emacs))))
    (dynamic-wind
     (lambda () #f)
     (lambda ()
       (write-message `(:debug 0 ,level ,@(sldb-info (*sldb-state*) 0 20))
		      socket)
       (sldb-loop level socket))
     (lambda ()
       (write-message `(:debug-return 0 ,level nil) socket)))))

(define (sldb-loop level socket)
  (write-message `(:debug-activate 0 ,level) socket)
  (with-simple-restart 'abort (string "Return to SLDB level " level ".")
    (lambda ()
      (process-one-message socket level)))
  (sldb-loop level socket))

(define (sldb-info state start end)
  (let ((c (sldb-state.condition state))
	(rs (sldb-state.restarts state)))
    (list (list (condition/report-string c)
		(string "  [" (condition-type/name (condition/type c)) "]")
		'nil)
	  (sldb-restarts rs)
	  (sldb-backtrace c start end)
	  ;;'((0 "dummy frame"))
	  (list (*index*)))))

(define (sldb-restarts restarts)
  (map (lambda (r)
	 (list (symbol->string (restart/name r))
	       (call-with-output-string
		(lambda (p) (write-restart-report r p)))))
       restarts))

(define (swank:throw-to-toplevel socket . args)
  socket args
  (top-level-abort))

(define (swank:sldb-abort socket . args)
  socket args
  (abort (sldb-state.restarts (*sldb-state*))))

(define (swank:sldb-continue socket . args)
  socket args
  (continue (sldb-state.restarts (*sldb-state*))))

;;; A restart that needs values, as use-value does, prompts for them in
;;; Emacs's minibuffer (see the REPL port).
(define (swank:invoke-nth-restart-for-emacs socket sldb-level n)
  sldb-level
  (with-output-to-repl socket
    (lambda ()
      (invoke-restart-interactively
       (list-ref (sldb-state.restarts (*sldb-state*)) n)
       (sldb-state.condition (*sldb-state*))))))

(define (swank:debugger-info-for-emacs socket from to)
  socket
  (sldb-info (*sldb-state*) from to))

(define (swank:backtrace socket from to)
  socket
  (sldb-backtrace (sldb-state.condition (*sldb-state*)) from to))

(define (sldb-backtrace condition from to)
  (sldb-backtrace-frames (condition-frames condition) from to))

(define (sldb-backtrace-frames frames from to)
  (let ((l (map frame->string (substream frames from to))))
    (let loop ((i from) (l l))
      (if (null? l)
	  '()
	  (cons (list i (car l)) (loop (+ i 1) (cdr l)))))))

;; Stack parser fails for this:
;; (map (lambda (x) x) "/tmp/x.x")

(define (condition-frames condition)
  (continuation->frames (condition/continuation condition)
			(eq? condition emacs-interrupt)))

(define (continuation->frames k #!optional interrupted?)
  (let loop ((frame
	      (let ((top (continuation->stack-frame k)))
		(if (and (not (default-object? interrupted?)) interrupted?)
		    (frame-below-interrupt top)
		    top))))
    (if (or (not frame)
	    (stack-frame/repl-eval-boundary? frame))
	(stream)
	(cons-stream frame
		     (let ((next
			    (ignore-errors
			     (lambda ()
			       (stack-frame/next-subproblem frame)))))
		       (if (condition? next)
			   (stream next)
			   (loop next)))))))

(define (frame->string frame)
  (if (condition? frame)
      (string "Bogus frame: " frame
	      " " (condition/report-string frame))
      (call-with-output-string (lambda (p) (print-frame frame p)))))

(define (print-frame frame port)
  (receive (expression environment subexpression)
      (stack-frame/debugging-info frame)
    environment
    (cond ((debugging-info/compiled-code? expression)
	   (write-string ";unknown compiled code" port))
	  ((not (debugging-info/undefined-expression? expression))
	   (parameterize ((param:print-primitives-by-name? #t))
	     (write
	      (unsyntax
	       (if (or (debugging-info/undefined-expression? subexpression)
		       (debugging-info/unknown-expression? subexpression))
		   expression
		   subexpression))
	      port)))
	  ((debugging-info/noise? expression)
	   (write-string ";" port)
	   (write-string ((debugging-info/noise expression) #f)
			 port))
	  (else
	   (write-string ";undefined expression" port)))))

(define (substream s from to)
  (let loop ((i 0) (l '()) (s s))
    (cond ((or (= i to) (stream-null? s)) (reverse l))
	  ((< i from) (loop (+ i 1) l (stream-cdr s)))
	  (else (loop (+ i 1) (cons (stream-car s) l) (stream-cdr s))))))

(define (swank:frame-locals-and-catch-tags socket frame)
  socket
  (list (map frame-var>elisp (frame-vars (sldb-get-frame frame)))
	'()))

(define (frame-vars frame)
  (receive (expression environment subexpression)
      (stack-frame/debugging-info frame)
    expression subexpression
    (if (environment? environment)
	(environment>frame-vars environment)
	'())))

;;; The frame's own bindings, and those of the procedures and lets
;;; around it, up to a top-level environment (one with a name, the
;;; REPL's, or an unnamed one made by extend-top-level-environment).
(define (environment>frame-vars environment)
  (let loop ((e environment) (first? #t))
    (if (or (system-global-environment? e)
	    (environment-has-name? e)
	    (eq? e (get-current-environment))
	    (and (not first?)
		 (eq? (environment-procedure-name e)
		      scode-lambda-name:unnamed)))
	'()
	(append (environment-bindings e)
		(if (environment-has-parent? e)
		    (loop (environment-parent e) #f)
		    '())))))

(define (frame-var>elisp b)
  (list ':name (write-to-string (car b))
	':value (cond ((null? (cdr b)) "{unavailable}")
		      (else (->line (cadr b))))
	':id 0))

(define (sldb-get-frame index)
  (stream-ref (condition-frames (sldb-state.condition (*sldb-state*)))
	      index))

(define (frame-var-value frame var)
  (let ((binding (list-ref (frame-vars frame) var)))
    (cond ((cdr binding) (cadr binding))
	  (else unspecific))))

(define (swank:inspect-frame-var socket frame var)
  socket
  (reset-inspector)
  (inspect-object (frame-var-value (sldb-get-frame frame) var)))

;;; sldb's e, and with a prefix argument its pretty-printed value.
(define (swank:eval-string-in-frame socket string index pstring . options)
  pstring options
  (interactive-eval (read-from-string string) socket #f
		    (frame-environment index)))

(define (swank:pprint-eval-string-in-frame socket string index pstring . options)
  socket pstring options
  (pprint-to-string (eval (read-from-string string)
			  (frame-environment index))))

(define (frame-environment index)
  (receive (expression environment subexpression)
      (stack-frame/debugging-info (sldb-get-frame index))
    expression subexpression
    (if (environment? environment)
	environment
	(buffer-env))))

(define (swank:frame-source-location socket index)
  socket
  (let ((location (ide 'ide-frame-location (sldb-get-frame index))))
    (if location
	(location->elisp location)
	'(:error "No source location for this frame."))))

(define (swank:inspect-current-condition socket)
  socket
  (reset-inspector)
  (inspect-object (sldb-state.condition (*sldb-state*))))

;;; sldb's D and R, which SLIME shows as text.
(define (swank:sldb-disassemble socket index)
  socket index
  "MIT Scheme cannot disassemble a frame; C-c M-d disassembles a procedure by its name.")

;;; sldb's r: evaluate the frame's expression again, and go on from
;;; there, as the console debugger's j does with $.  Only an interpreted
;;; frame has an expression and an environment for it.
(define (swank:restart-frame socket index)
  (let ((frame (sldb-get-frame index)))
    (receive (expression environment subexpression)
	(stack-frame/debugging-info frame)
      (if (and (environment? environment)
	       (not (debugging-info/undefined-expression? expression))
	       (not (debugging-info/compiled-code? expression)))
	  ;; The frame's continuation takes the value of what the frame
	  ;; shows (see print-frame): the subexpression, if there is one.
	  (let ((shown
		 (if (or (debugging-info/undefined-expression? subexpression)
			 (debugging-info/unknown-expression? subexpression))
		     expression
		     subexpression)))
	    ((stack-frame->continuation frame)
	     (with-output-to-repl socket
	       (lambda ()
		 (with-repl-eval-boundary 'swank
		   (lambda ()
		     (scode-eval shown environment)))))))
	  "This frame cannot be restarted: it is compiled code, or has no expression."))))

;;; sldb's R: go on from the frame with the value of STRING, evaluated
;;; in the frame's environment, as the console debugger's j does.
(define (swank:sldb-return-from-frame socket index string)
  (let ((frame (sldb-get-frame index)))
    ((stack-frame->continuation frame)
     (repl-eval (read-from-string string) socket (frame-environment index)))))

;;;; Completion

(define (swank:simple-completions socket string pstring)
  socket
  (let ((strings (or (ide 'ide-completions string (pstring->env pstring)) '())))
    (list strings (longest-common-prefix strings))))

(define (all-completions prefix environment)
  (let ((prefix
	 (if (get-param:reader-fold-case?)
	     (string-downcase prefix)
	     prefix))
	(completions '()))
    (for-each-interned-symbol
     (lambda (symbol)
       (if (and (string-prefix? prefix (symbol->string symbol))
		(environment-bound? environment symbol))
	   (set! completions (cons (symbol->string symbol) completions)))
       unspecific))
    completions))

;;; Completions by prefix, as SLIME's fuzzy completion takes them:
;;; (COMPLETION SCORE CHUNKS FLAGS).
(define (swank:fuzzy-completions socket string pstring . options)
  socket options
  (list (map (lambda (completion)
	       (list completion 1 (list (list 0 string)) ""))
	     (or (ide 'ide-completions string (pstring->env pstring)) '()))
	'nil))

(define (swank:fuzzy-completion-selected socket original completion)
  socket original completion
  'nil)

(define (longest-common-prefix strings)
  (reduce (lambda (s1 s2)
	    (substring s1 0 (string-match-forward s1 s2)))
	  ""
	  strings))

;;;; Apropos

;;; A list of plists, (:designator NAME :function DOC), as SLIME's
;;; apropos buffer takes them.
(define (swank:apropos-list-for-emacs socket text external-only? case-sensitive?
				      pstring)
  socket case-sensitive?
  (let ((env
	 (if (elisp-true? external-only?)
	     system-global-environment
	     (pstring->env pstring))))
    (map (lambda (entry)
	   (let ((symbol (string->symbol (car entry))))
	     `(:designator ,(car entry)
	       ,@(case (environment-reference-type env symbol)
		   ((unbound) '())
		   ((unassigned) '(:variable "unassigned"))
		   ((macro) '(:macro "syntax"))
		   (else
		    (let ((v (environment-lookup env symbol)))
		      (if (procedure? v)
			  `(:function ,(or (ide 'ide-arglist symbol env)
					   (write-to-string v)))
			  `(:variable ,(->line v)))))))))
	 (or (ide 'ide-apropos text env) '()))))

(define (swank:list-all-package-names socket . args)
  socket args
  (map (lambda (package) (env->pstring (package/environment package)))
       (all-packages)))

;;;; Inspector

(define-record-type <istate>
    (make-istate object parts next previous content)
    istate?
  (object istate-object)
  (parts istate-parts)
  (next istate-next set-istate-next!)
  (previous istate-previous)
  (content istate-content))

(define istate #f)

(define (reset-inspector)
  (set! istate #f)
  unspecific)

(define (swank:init-inspector socket string . options)
  socket options
  (reset-inspector)
  (inspect-object (eval (read-from-string string)
			(buffer-env))))

(define (inspect-object o)
  (let ((previous istate)
	(content (inspect o))
	(parts (make-strong-eqv-hash-table)))
    (set! istate (make-istate o parts #f previous content))
    (if previous (set-istate-next! previous istate))
    (istate->elisp istate)))

(define (istate->elisp istate)
  `(:title ,(->line (istate-object istate))
    :id ,(assign-index (istate-object istate) (istate-parts istate))
    :content ,(prepare-range (istate-parts istate)
			     (istate-content istate)
			     0 500)))

(define (assign-index o parts)
  (let ((i (hash-table-size parts)))
    (hash-table-set! parts i o)
    i))

(define (prepare-range parts content from to)
  (let* ((cs (substream content from to))
	 (ps (prepare-parts cs parts)))
    (list ps
	  (if (< (length cs) (- to from))
	      (+ from (length cs))
	      (+ to 1000))
	  from to)))

(define (prepare-parts ps parts)
  (define (line label value)
    `(,(string label ": ")
      (:value ,(->line value) ,(assign-index value parts))
      "\n"))
  (append-map (lambda (p)
		(cond ((string? p) (list p))
		      ((symbol? p) (list (symbol->string p)))
		      (else
		       (case (car p)
			 ((line) (apply line (cdr p)))
			 (else (error "Invalid part:" p))))))
	      ps))

(define (swank:inspect-nth-part socket index)
  socket
  (inspect-object
   (hash-table-ref/default (istate-parts istate) index 'no-such-part)))

(define (swank:quit-inspector socket)
  socket
  (reset-inspector)
  'nil)

;;; The inspector's g and v: the object again.
(define (swank:inspector-reinspect socket)
  socket
  (set! istate
	(let ((o (istate-object istate)))
	  (make-istate o (make-strong-eqv-hash-table) #f
		       (istate-previous istate) (inspect o))))
  (istate->elisp istate))

(define swank:inspector-toggle-verbose swank:inspector-reinspect)

;;; The inspector's history: this object, and those it came from.
(define (swank:inspector-history socket)
  socket
  (call-with-output-string
    (lambda (port)
      (let loop ((state istate) (i 0))
	(if state
	    (begin
	      (write-string (string-pad-left (number->string i) 3) port)
	      (write-string ": " port)
	      (write-string (->line (istate-object state)) port)
	      (newline port)
	      (loop (istate-previous state) (+ i 1))))))))

(define (swank:describe-inspectee socket)
  socket
  (pprint-to-string (istate-object istate)))

(define (swank:pprint-inspector-part socket index)
  socket
  (pprint-to-string
   (hash-table-ref/default (istate-parts istate) index 'no-such-part)))

(define (swank:inspector-pop socket)
  socket
  (cond ((istate-previous istate)
	 (set! istate (istate-previous istate))
	 (istate->elisp istate))
	(else 'nil)))

(define (swank:inspector-next socket)
  socket
  (cond ((istate-next istate)
	 (set! istate (istate-next istate))
	 (istate->elisp istate))
	(else 'nil)))

(define (swank:inspector-range socket from to)
  socket
  (prepare-range (istate-parts istate)
		 (istate-content istate)
		 from to))

(define (iline label value)
  `(line ,label ,value))

(define (inspect o)
  (cond ((environment? o) (inspect-environment o))
	((vector? o) (inspect-vector o))
	((procedure? o) (inspect-procedure o))
	((compiled-code-block? o) (inspect-code-block o))
	((pair? o) (inspect-pair o))
	;;((system-pair? o) (inspect-system-pair o))
	((probably-scode? o) (inspect-scode o))
	(else (inspect-fallback o))))

(define (inspect-fallback o)
  (cons-stream (iline "Object" o)
	       (stream)))

#;
(define (inspect-fallback o)
  (let* ((class (object-class o))
	 (slots (class-slots class)))
    (cons-stream (iline "Class" class)
		 (let loop ((slots slots))
		   (if (pair? slots)
		       (let ((n (slot-name (car slots))))
			 (cons-stream (iline n (slot-value o n))
				      (loop (cdr slots))))
		       (stream))))))

(define (inspect-pair pair)
  (if (or (pair? (cdr pair))
	  (null? (cdr pair)))
      (let loop ((l1 pair) (l2 pair) (i 0))
	(cond ((pair? l1)
	       (cons-stream (iline i (car l1))
			    (let ((l1 (cdr l1)))
			      (if (eq? l1 l2)
				  (stream "{circular list detected}")
				  (loop l1
					(if (odd? i) (cdr l2) l2)
					(+ i 1))))))
	      ((null? l1) (stream))
	      (else (stream (iline "tail" (cdr l1))))))
      (stream (iline "car" (car pair))
	      (iline "cdr" (cdr pair)))))

(define (inspect-environment env)
  (let ((tail
	 (let loop ((bindings (environment-bindings env)))
	   (if (pair? bindings)
	       (cons-stream (let ((binding (car bindings)))
			      (iline (car binding)
				     (if (pair? (cdr binding))
					 (cadr binding)
					 (string "{"
						 (environment-reference-type
						  env
						  (car binding))
						 "}"))))
			    (loop (cdr bindings)))
	       (if (environment-has-parent? env)
		   (stream (iline "(<parent>)" (environment-parent env)))
		   (stream))))))
    (let-values (((name type) (environment-name&type env)))
      (if name
	  (cons-stream (iline (string-append "(" type ")") name) tail)
	  tail))))

(define (inspect-vector o)
  (let ((len (vector-length o)))
    (let loop ((i 0))
      (if (< i len)
	  (cons-stream (iline i (vector-ref o i))
		       (loop (+ i 1)))
	  (stream)))))

(define (inspect-procedure o)
  (cond ((primitive-procedure? o)
	 (stream (iline "name" (primitive-procedure-name o))
		 (iline "arity" (primitive-procedure-arity o))
		 (iline "doc" (primitive-procedure-documentation o))))
	((compound-procedure? o)
	 (stream (iline "arity" (procedure-arity o))
		 (iline "lambda" (procedure-lambda o))
		 (iline "env" (ignore-errors
			       (lambda () (procedure-environment o))))))
	(else
	 (stream (iline "block" (compiled-entry/block o))
		 (call-with-output-string
		   (lambda (port)
		     (parameterize ((current-output-port port))
		       ((environment-lookup #f 'compiler:disassemble)
			o))))))))

(define (inspect-code-block block)
  (let loop ((i (compiled-code-block/constants-start block)))
    (if (< i (compiled-code-block/constants-end block))
	(cons-stream (iline i (system-vector-ref block i))
		     (loop (+ i compiled-code-block/bytes-per-object)))
	(stream (iline "debuginfo" (compiled-code-block/debugging-info block))
		(iline "env" (compiled-code-block/environment block))
		(call-with-output-string
		  (lambda (port)
		    (parameterize ((current-output-port port))
		      ((environment-lookup #f 'compiler:disassemble)
		       block))))))))

(define (inspect-scode o)
  (stream (pprint-to-string o)))

(define (probably-scode? o)
  (any (lambda (predicate) (predicate o))
       scode-predicates))

(define scode-predicates
  (list scode-access? scode-assignment? scode-combination? scode-comment?
	scode-conditional? scode-definition? scode-delay? scode-disjunction?
	scode-lambda? scode-quotation? scode-sequence? scode-the-environment?
	scode-variable?))

(define (inspect-system-pair o)
  (stream (iline "car" (system-pair-car o))
	  (iline "cdr" (system-pair-cdr o))))

;;;; Auxilary functions

(define (elisp-false? o) (or (null? o) (eq? o 'nil)))
(define (elisp-true? o) (not (elisp-false? o)))

(define (->line o)
  (let ((r (write-to-string o 100)))
    (if (car r)
	(string-append (cdr r) " ..")
	(cdr r))))

(define (read-from-string s)
  (read (open-input-string s)))

(define (pprint-to-string o)
  (call-with-output-string
    (lambda (p)
      (parameterize ((param:printer-list-breadth-limit 10)
		     (param:printer-list-depth-limit 4)
		     (param:printer-string-length-limit 100))
	(pp o p)))))

;; quote keywords, t and nil
(define (quote-special x)
  (cond ((and (symbol? x)
	      (or
	       (and (> (string-length (symbol->string x)) 0)
		    (char=? #\: (string-ref (symbol->string x) 0)))
	       (eq? x 't)))
	 `(quote ,x))
	((and (symbol? x)
	      (eq? x 'nil))
	 '())
	(else
	 x)))

(define swank:completions swank:simple-completions)

;;;; This system: Windows

;;; Where Emacs's home may be, in which it keeps its packages
;;; (emacs-directories): HOME if it is set, else APPDATA (or the
;;; user's profile folder).
(define emacs-home-variables
  '("HOME" "APPDATA" "USERPROFILE"))
