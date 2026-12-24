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

;;;; Debugger Utilities
;;; package: (runtime debugger-utilities)

(declare (usual-integrations))

(define (print-user-friendly-name environment port)
  (let ((name (environment-procedure-name environment)))
    (if name
	(let ((rename (special-form-procedure-name? name)))
	  (if rename
	      (begin
		(note port "a ")
		(write-styled (string-upcase rename) 'keyword port)
		(note port " special form"))
	      (begin
		(note port "the procedure: ")
		(call-with-styled-output port 'procedure
		  (lambda (port)
		    (write-dbg-upcase-name name port))))))
	(note port "an unknown procedure"))))

(define (show-environment-procedure environment port)
  (let ((scode-lambda (environment-lambda environment)))
    (if scode-lambda
	(debugger-presentation port
	  (lambda ()
	    (call-with-styled-output port 'code
	      (lambda (port)
		(pretty-print scode-lambda port)))))
	(debugger-failure port "No procedure for this environment."))))

(define (write-dbg-name name port)
  (cond ((string? name)
	 (write-string name port))
	((interned-symbol? name)
	 (write-string (symbol->string name) port))
	(else
	 (write name port))))

(define (write-dbg-upcase-name name port)
  (cond ((string? name)
	 (write-string (string-upcase name) port))
	((interned-symbol? name)
	 (write-string (string-upcase (symbol->string name)) port))
	(else
	 (write name port))))

;; Windows port: the value is written as the REPL writes values (in
;; mechanics, as scmutils does), when the REPL writes to this port.
(define (debug/read-eval-print-1 environment port)
  (let* ((expression (prompt-for-expression "Evaluate expression" port))
	 (value (debug/eval expression environment)))
    (cond ((let ((repl (nearest-repl)))
	     (and repl (eq? port (cmdl/port repl))))
	   (fresh-line port)
	   (repl-write (list value) expression))
	  ((undefined-value? value)
	   (debugger-message port "No value"))
	  (else
	   (debugger-message port "Value: " value)))))

(define (output-to-string length thunk)
  (let ((thunk
	 (lambda ()
	   (call-with-current-continuation
	    (lambda (exit)
	      (bind-condition-handler (list condition-type:error)
		  (lambda (condition)
		    (write-string "<Error while printing: ")
		    (write-condition-report condition (current-output-port))
		    (write-string ">")
		    (exit unspecific))
		thunk))))))
    (let ((x
	   (call-with-truncated-output-string length
	     (lambda (port)
	       (parameterize ((current-output-port port))
		 (thunk))))))
      (if (and (car x) (> length 4))
	  (string-append (string-slice (cdr x) 0 (- length 4))
			 " ...")
	  (cdr x)))))

(define (show-frames environment depth port)
  (debugger-presentation port
    (lambda ()
      (let loop ((environment environment) (depth depth))
	(note port "----------------------------------------")
	(newline port)
	(show-frame environment depth true port)
	(if (environment-has-parent? environment)
	    (begin
	      (newline port)
	      (newline port)
	      (loop (environment-parent environment) (+ depth 1))))))))

(define (show-frame environment depth brief? port)
  (show-environment-name environment port)
  (if (not (negative? depth))
      (begin
	(note port "Depth (relative to initial environment): " depth)
	(newline port)))
  (if (not (and (environment-has-name? environment) brief?))
      (show-environment-bindings environment brief? port)))

(define (show-environment-name environment port)
  (note port "Environment ")
  (let ((name (environment-name environment)))
    (if name
	(begin
	  (note port "named: ")
	  (write name port))
	(begin
	  (note port "created by ")
	  (print-user-friendly-name environment port))))
  (newline port))

(define (show-environment-bindings environment brief? port)
  (let ((bindings
	 (sort (environment-bindings environment)
	   (lambda (a b) (symbol<? (car a) (car b))))))
    (let ((n-bindings (length bindings))
	  (finish
	   (lambda (bindings)
	     (newline port)
	     (for-each (lambda (binding)
			 (print-binding binding port))
		       bindings))))
      (cond ((= n-bindings 0)
	     (note port " has no bindings")
	     (newline port))
	    ((and brief? (> n-bindings brief-bindings-limit))
	     (note port " has " n-bindings " bindings (first "
		   brief-bindings-limit " shown):")
	     (newline port)
	     (finish (take bindings brief-bindings-limit)))
	    (else
	     (note port " has bindings:")
	     (newline port)
	     (finish bindings))))))

(define brief-bindings-limit
  16)

;; Windows port: the name in the style it has in input (a keyword's or a
;; procedure's, or plain), and the value in the style of the REPL's values.
(define (print-binding binding port)
  (let ((x-size (- (output-port/x-size port) 1)))
    (let ((name
	   (output-to-string (quotient x-size 2)
	     (lambda ()
	       (write-dbg-name (car binding) (current-output-port))))))
      (cond ((not (pair? (cdr binding)))
	     (write-string name port)
	     (note port " is unassigned"))
	    ((macro-reference-trap? (cadr binding))
	     (write-styled name 'keyword port)
	     (note port " is a syntactic keyword"))
	    (else
	     (let ((s (string-append name " = ")))
	       (if (procedure? (cadr binding))
		   (write-styled name 'procedure port)
		   (write-string name port))
	       (write-string " = " port)
	       (write-styled
		(output-to-string (max (- x-size (string-length s)) 0)
				  (lambda ()
				    (write (debugger-form (cadr binding) #f))))
		'value
		port))))))
  (newline port))

(define (debugger-failure port . objects)
  (port/debugger-failure port (message-arguments->string objects)))

(define (debugger-message port . objects)
  (port/debugger-message port (message-arguments->string objects)))

(define (message-arguments->string objects)
  (apply string-append
	 (map (lambda (x) (if (string? x) x (write-to-string x)))
	      objects)))

(define (debugger-presentation port thunk)
  (port/debugger-presentation port thunk))

;;;; Source locations

;;; Windows port: where OBJECT's code was read from, (FILE LINE COLUMN),
;;; FILE's name absolute (as ->namestring writes it), LINE and COLUMN
;;; from 0, in characters; or #f, never an error.  OBJECT is a compound
;;; procedure, scode, or a stack frame or continuation (where its
;;; subexpression being executed is, else its expression).  Code has a
;;; location when load read it from a source file that is still there
;;; ("Source positions" in syntax.scm).
(define (source-location object)
  (let ((position
	 (without-errors (lambda () (object-source-position object)))))
    (and position
	 (list (vector-ref position 0)
	       (vector-ref position 1)
	       (vector-ref position 2)))))

(define (without-errors thunk)
  (call-with-current-continuation
    (lambda (k)
      (with-exception-handler
	  (lambda (condition)
	    (declare (ignore condition))
	    (k #f))
	thunk))))

(define (object-source-position object)
  (cond ((compound-procedure? object)
	 (scode-position (procedure-lambda object)))
	((stack-frame? object)
	 (receive (expression environment subexpression)
	     (stack-frame/debugging-info object)
	   (declare (ignore environment))
	   (code-source-position expression subexpression)))
	((continuation? object)
	 (let ((frame (continuation/first-subproblem object)))
	   (and frame
		(object-source-position frame))))
	(else
	 (scode-position object))))

(define (code-source-position expression subexpression)
  (or (scode-position subexpression)
      (scode-position expression)))

(define (scode-position scode)
  (let ((position (scode-source-position scode)))
    (and position
	 (file-exists? (vector-ref position 0))
	 position)))

;;; For the debugger, on a line of its own, " at FILE:LINE": where
;;; SUBEXPRESSION, else EXPRESSION, came from.  Nothing if neither has a
;;; location.
(define (show-source-location expression subexpression port)
  (let ((position
	 (without-errors
	  (lambda ()
	    (code-source-position expression subexpression)))))
    (if position
	(begin
	  (newline port)
	  (note port " at " (source-line-string position))))))

;;; "FILE:LINE", FILE from the working directory and LINE from 1.
(define (source-line-string position)
  (string-append (enough-namestring (vector-ref position 0))
		 ":"
		 (number->string (+ (vector-ref position 1) 1))))

;;; For the REPL's ";at FILE:LINE" after an error's report: "FILE:LINE"
;;; from CONDITION-SOURCE-POSITION, or #f.
(define (condition-source-line condition)
  (let ((position (condition-source-position condition)))
    (and position
	 (source-line-string position))))

;;; Where CONDITION happened, #(FILE LINE COLUMN), or #f: the location of
;;; the innermost subproblem of its stack whose code has one, looking at
;;; the first 100 and no further than the REPL evaluation the error came
;;; from (an error REPL runs on top of the frames of the error before).
;;; A subproblem's location is its subexpression's, its expression's, or
;;; else the latest of its reductions' that has one, as when it is a
;;; primitive's call that the debugger made again: so an error in a
;;; primitive names the line that called it.  Compiled code has no
;;; locations, and its frames are not looked at, so as not to read their
;;; debugging information.  For the REPL and command-line.scm's one-line
;;; reports.
(define (condition-source-position condition)
  (without-errors
   (lambda ()
     (let ((continuation (condition/continuation condition)))
       (and continuation
	    (let loop
		((frame (continuation/first-subproblem continuation))
		 (n 0))
	      (cond ((or (not frame) (>= n 100))
		     #f)
		    ((stack-frame/repl-eval-boundary? frame)
		     (and (= n 0)
			  (loop (stack-frame/next-subproblem frame) 1)))
		    (else
		     (or (frame-source-position frame)
			 (loop (stack-frame/next-subproblem frame)
			       (+ n 1)))))))))))

(define (frame-source-position frame)
  (and (not (stack-frame/compiled-code? frame))
       (or (object-source-position frame)
	   (any (lambda (reduction)
		  (scode-position (car reduction)))
		(stack-frame/reductions frame)))))
