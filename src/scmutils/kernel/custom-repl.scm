#| -*- Scheme -*-

Copyright (c) 1987, 1988, 1989, 1990, 1991, 1995, 1997, 1998,
              1999, 2000, 2001, 2002, 2003, 2004, 2005, 2006,
              2007, 2008, 2009, 2010, 2011, 2012, 2013, 2014,
              2015, 2016, 2017, 2018, 2019, 2020
            Massachusetts Institute of Technology

This file is part of MIT scmutils.

Changed for the native Windows build of MIT/GNU Scheme: the Edwin
procedures are looked up when used, so that Edwin need not be loaded,
a value can be shown laid out as mathematics
(scmutils/math-display?), and ";No return value." and the comment
brackets around a value are notes (with-note-style), grey at the line
editor; ";No return value." starts on a fresh line, not after an empty
one; the debugger shows scmutils' objects as the REPL writes them,
but without simplifying them (scmutils/debugger-form); where the console
is not a terminal, a simplified value is written by MIT's own printer,
";Value: (* 2 x)"; and Geiser's Scheme side, once loaded, shows values
and names as the REPL does (scmutils/adapt-geiser!).

MIT scmutils is free software; you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation; either version 2 of the License, or (at
your option) any later version.

MIT scmutils is distributed in the hope that it will be useful, but
WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
General Public License for more details.

You should have received a copy of the GNU General Public License
along with MIT scmutils; if not, write to the Free Software
Foundation, Inc., 51 Franklin St, Fifth Floor, Boston, MA 02110-1301,
USA.

|#

(declare (usual-integrations))

(define saved-repl-eval
  (access default/repl-eval
	  (->environment '(runtime rep))))

(define (scmutils/repl-eval s-expression environment repl)
  ((access clear-notes! scmutils-base-environment))
  (if (not scmutils/geiser-adapted?)
      (scmutils/adapt-geiser!))
  (saved-repl-eval s-expression environment repl))

(set! hook/repl-eval scmutils/repl-eval)

;;; Windows port: Emacs's Geiser (geiser-mit) loads its Scheme side into
;;; the REPL, as the package (runtime geiser).  That evaluates in the
;;; REPL's environment but writes a value as it is, (*number* (expression
;;; (* 2 x))), looks names up in (user), which lacks most of scmutils'
;;; and all of the user's, and takes parameters from pa, which knows
;;; nothing of scmutils' compiled procedures.  Once it is there, it is
;;; given its own eval, which simplifies a value as the REPL does (but
;;; not the answers to Geiser's own requests); its (user) and its
;;; documentation's environment are the REPL's; and parameters come from
;;; the sources, by ide-arglist, where that is defined, or else from pa
;;; only where pa has them.

(define scmutils/geiser-adapted? #f)

(define (scmutils/adapt-geiser!)
  (let ((package (find-package '(runtime geiser) #f)))
    (if package
	(let ((env (package/environment package)))
	  (set! scmutils/geiser-adapted? #t)
	  (environment-define env 'eval
	    (lambda (form environment)
	      (let ((value (eval form environment)))
		(if (scmutils/geiser-request? form)
		    value
		    (scmutils/plain-value value)))))
	  (environment-define env '->environment
	    (lambda (object #!optional caller)
	      (if (equal? object '(user))
		  (nearest-repl/environment)
		  (->environment object caller))))
	  (if (and (environment-bound? env 'geiser-env)
		   (not (environment-lookup env 'geiser-env)))
	      (environment-assign! env 'geiser-env
				   (nearest-repl/environment)))
	  (if (environment-bound? env 'operator-arglist)
	      (let ((from-pa (environment-lookup env 'operator-arglist)))
		(environment-assign! env 'operator-arglist
		  (lambda (symbol environment)
		    (scmutils/geiser-arglist symbol environment
					     from-pa)))))))))

(define (scmutils/geiser-request? form)
  (and (pair? form)
       (symbol? (car form))
       (string-prefix? "geiser:" (symbol->string (car form)))))

;;; (SYMBOL . parameters), or #f.
(define (scmutils/geiser-arglist symbol environment from-pa)
  (define (innermost header)		;((f a) b) is called as (f a)
    (if (pair? (car header)) (innermost (car header)) header))
  (call-with-current-continuation
    (lambda (k)
      (bind-condition-handler (list condition-type:error)
	  (lambda (condition) condition (k #f))
	(lambda ()
	  (let ((header
		 (if (environment-bound? system-global-environment 'ide-arglist)
		     (let ((text ((environment-lookup system-global-environment
						      'ide-arglist)
				  symbol environment)))
		       (and text (read (open-input-string text))))
		     (from-pa symbol environment))))
	    ;; Not (SYMBOL . No), from "No documentation or debugging info".
	    (and (pair? header)
		 (let ((header (innermost header)))
		   (and (or (null? (cdr header)) (pair? (cdr header)))
			(cons symbol (cdr header)))))))))))


(define saved-repl-write
  (access default/repl-write
	  (->environment '(runtime rep))))

;;; Windows port: nothing in batch mode (--quiet), as MIT's own printer.
;;; Where the console is not a terminal (a pipe or a file: Neovim's
;;; Conjure, Emacs's cmuscheme and Geiser, xscheme.el), values are
;;; simplified as here but written by MIT's own printer, ";Value: (* 2 x)"
;;; on one line, which is what editors look for.
(define (scmutils/repl-write objects s-expression repl)
  (cond ((nearest-cmdl/batch-mode?) unspecific)
	((scmutils/plain-values? (cmdl/port repl))
	 (saved-repl-write (map scmutils/plain-value objects) s-expression repl))
	((repl-no-value? objects) unspecific)	;as after (help)
	(else (scmutils/repl-write-values objects repl))))

(define (scmutils/plain-values? port)
  (and (console-i/o-port? port)
       (let ((channel (port/operation port 'output-channel)))
	 (and channel
	      (not (channel-type=terminal? (channel port)))))))

;;; What the REPL simplifies to show OBJECT, or #f if OBJECT is written as
;;; it is.
(define (scmutils/to-simplify object)
  (cond ((unsimplifiable? object) #f)
	((or (symbol? object)
	     (list? object)
	     (vector? object)
	     (procedure? object))
	 object)
	((record? object)
	 `(*record*
	   ,(record-type-name (record-type-descriptor object))
	   ,@(pp-description object)))
	(else #f)))

(define (scmutils/plain-value object)
  (let ((form (scmutils/to-simplify object)))
    (if form
	(begin (prepare-for-printing form simplify)
	       (*last-expression-printed*))
	object)))

(define (scmutils/repl-write-values objects repl)
  (let* ((port (cmdl/port repl))
	 (edwin? (edwin-port? port)))
    (define (maybe-message val)
      (if edwin? (edwin/transcript-write val #f)))
    (define (note string)
      (with-note-style port (lambda () (display string port))))
    (define (simplifiable object)
      (prepare-for-printing object simplify)
      (let ((val (*last-expression-printed*)))
	(if ((disjunction symbol? number?) val)
	    (print-unsimplifiable val)
	    (begin (note "#|")
		   (newline port)
		   (scmutils/show-value val port)
		   (note "|#")
		   (newline port)
		   (maybe-message val)))))
    (define (print-unsimplifiable object)
      (note "#|")
      (display " " port)
      (write object port)
      (display " " port)
      (note "|#")
      (newline port)
      (maybe-message object))
    (define (doit object)
      (let ((form (scmutils/to-simplify object)))
	(cond (form (simplifiable form))
	      ((undefined-value? object)
	       (fresh-line port)
	       (note ";No return value.")
	       (maybe-message object))
	      (else (print-unsimplifiable object)))))
    (if (null? objects)
        (begin (fresh-line port)
               (note ";No return value.")
               (maybe-message ""))
        (for-each doit objects))))

;;; Windows port: when scmutils/math-display? is true (the line editor
;;; sets it from (math-display #t) in repl-settings.scm), a simplified
;;; value is shown by show-expression's 2-D printer, if that fits the
;;; terminal's width; otherwise, as before, by pp.

(define scmutils/math-display? #f)

(define (scmutils/show-value val port)
  (let ((lines (and scmutils/math-display? (scmutils/2d-lines val))))
    (if (and lines
	     (let ((width (output-port/x-size port)))
	       (every (lambda (line) (< (scmutils/display-columns line) width))
		      lines)))
	(for-each (lambda (line) (write-string line port) (newline port))
		  lines)
	(pp val port))))

(define (scmutils/2d-lines val)		;#f if the 2-D printer fails
  (define (drop-blank lines)
    (if (and (pair? lines) (string-null? (car lines)))
	(drop-blank (cdr lines))
	lines))
  (call-with-current-continuation
    (lambda (k)
      (bind-condition-handler (list condition-type:error)
	  (lambda (condition) condition (k #f))
	(lambda ()
	  (let ((lines
		 (map string-trim-right
		      (burst-string (with-output-to-string
				      (lambda () (2d-show-expression val)))
				    #\newline
				    #f))))
	    ;; Without the blank lines it puts around the picture.
	    (reverse (drop-blank (reverse (drop-blank lines))))))))))

(define (start-scmutils-print)
  (set! hook/repl-write scmutils/repl-write)
  (set! debugger:object-form scmutils/debugger-form))

(define (stop-scmutils-print)
  (set! hook/repl-write saved-repl-write)
  (set! debugger:object-form #f))

;;; Windows port: what the debugger shows for an object (a binding's
;;; value, an argument, a constant in an expression; see
;;; debugger:object-form in the runtime).  scmutils' objects are shown as
;;; the REPL writes them, but not simplified, which can be slow or fail in
;;; the middle of an error: an up as (up ...), a down as (down ...), a
;;; literal number as its expression, a literal function or an operator by
;;; its name, a differential, a matrix or a quantity with units as
;;; `expression' gives it.  The rest is left as it is, and so is an object
;;; `expression' fails on.  CODE?: OBJECT is an expression, in which a
;;; quoted object of scmutils' is shown without the quote.  Only so many
;;; pieces are looked at: the debugger shows the start of a line anyway,
;;; and an object may be circular.

(define (scmutils/debugger-form object code?)
  (let ((budget 5000))
    (define (spent?)
      (set! budget (- budget 1))
      (< budget 0))
    (define (own? x)
      (or (vector? x)
	  (down? x)
	  (literal-number? x)
	  (differential? x)
	  (abstract-function? x)
	  (operator? x)
	  (matrix? x)
	  (quaternion? x)
	  (with-units? x)
	  (and (pair? x) (memq (car x) abstract-type-tags) #t)))
    (define (leaf x)
      (call-with-current-continuation
	(lambda (k)
	  (bind-condition-handler (list condition-type:error)
	      (lambda (condition) condition (k x))
	    (lambda () (expression x))))))
    (define (datum x)
      (cond ((spent?) x)
	    ((up? x) (cons 'up (map datum (vector->list x))))
	    ((down? x) (cons 'down (map datum (vector->list (s:->vector x)))))
	    ((own? x) (leaf x))
	    ((pair? x) (cons (datum (car x)) (datum (cdr x))))
	    (else x)))
    (define (code x)
      (cond ((spent?) x)
	    ((and (pair? x)
		  (eq? (car x) 'quote)
		  (pair? (cdr x))
		  (null? (cddr x)))
	     (if (own? (cadr x))
		 (datum (cadr x))
		 (list 'quote (datum (cadr x)))))
	    ((pair? x) (cons (code (car x)) (code (cdr x))))
	    (else (datum x))))
    (if code? (code object) (datum object))))

#|
(define edwin/write-result
  (access operation/write-result (->environment '(edwin inferior-repl))))


(define (edwin-port? port)
  (eq? (port/operation port 'write-result)
       edwin/write-result))

(define (edwin-port? port)
  #f)
|#

;;; Windows port: Edwin is optional (the native Windows build does not
;;; load it), so look its procedures up only if it is there.

(define (edwin-inferior-repl-ref name)
  (let ((package (find-package '(edwin inferior-repl) #f)))
    (and package
	 (environment-lookup (package/environment package) name))))

(define (edwin-port? port)
  (let ((write-values (edwin-inferior-repl-ref 'operation/write-values)))
    (and write-values
	 (eqv? write-values (port/operation port 'write-values)))))

(define (edwin/transcript-write object other)
  ((edwin-inferior-repl-ref 'transcript-write) object other))


(define (display-expression)
  (if (or (undefined-value? (*last-expression-printed*))
	  (and (procedure? (*last-expression-printed*))
	       (not (operator? (*last-expression-printed*)))))
      (*last-expression-printed*)
      (internal-show-expression (*last-expression-printed*))))

(define de display-expression)
