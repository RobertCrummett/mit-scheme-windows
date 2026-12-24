;;;; What a file's text defines, and what is wrong in it
;;;
;;; For editors (lsp.scm, and the others' servers), from the text alone:
;;; nothing in it is evaluated, expanded or loaded.
;;;
;;;   (ide-file-symbols TEXT)
;;;     => ((name kind start-line start-col end-line end-col) ...)
;;;     the top-level definitions, in order: NAME a string, KIND procedure,
;;;     variable, macro or record, the range that of the whole form.
;;;   (ide-diagnostics TEXT ENV)
;;;     => ((start-line start-col end-line end-col severity message) ...)
;;;     SEVERITY error, warning or hint, in the order of the text.
;;;
;;; Lines and columns count from 0, a column in characters.  ENV is the
;;; environment the text is meant for: what is bound there, and the
;;; arities of the procedures it holds, are its only knowledge of names
;;; the text does not define.
;;;
;;; What is reported:
;;; - what the reader would refuse: a ( or a string never closed, a ) too
;;;   many, [ ], bad # syntax;
;;; - a name that is neither bound in ENV nor defined anywhere in the
;;;   file, as a warning;
;;; - a call with a number of arguments that the procedure, if its arity
;;;   is known, refuses: (velocities local 0) gets "velocities takes 1
;;;   argument; 2 given".  The procedures of ENV are known, and those the
;;;   file defines, curried or not, also when let or define gives them
;;;   other names, or a call returns them.
;;; Only what is certain is reported.  The operands of a macro that is not
;;; one of the special forms below are not looked into; a name that is
;;; assigned anywhere (set!, fluid-let) or defined twice has no known
;;; arity; and a file that loads or includes what cannot be read defines
;;; names that are not known, so names are not reported in it.
;;;
;;; (check-text TEXT ENV LOADER WORKSPACE) gives lsp.scm the whole
;;; analysis: scopes, what each name refers to, and the calls.  LOADER, if
;;; not #f, is given the string of each (load "file") at the top level and
;;; returns the names that file defines, ((name kind file line column
;;; arity [header]) ...), or #f if it cannot be read.  WORKSPACE, if not
;;; #f, is given a name that the text does not define and returns such an
;;; entry if another file defines it, or #f: those files are loaded at the
;;; REPL, as the files of a book's chapters are.

(declare (usual-integrations))

;;;; The text, read

;;; KIND is symbol (DATUM the name), list or vector (ITEMS the elements;
;;; DATUM a list's dotted tail, or #f), quote, quasiquote, unquote or
;;; unquote-splicing (ITEMS the one datum), string, or constant (DATUM its
;;; value).  CLOSED? is #f for a list the text does not close.
(define-record-type node
    (make-node kind start end datum items closed?)
    node?
  (kind node-kind)
  (start node-start)
  (end node-end)
  (datum node-datum)
  (items node-items)
  (closed? node-closed?))

(define (symbol-node? object)
  (and (node? object) (eq? (node-kind object) 'symbol)))

(define (list-node? object)
  (and (node? object) (eq? (node-kind object) 'list)))

(define (constant-node? object value)
  (and (node? object)
       (eq? (node-kind object) 'constant)
       (eq? (node-datum object) value)))

;;; What the reader made of a text: the top-level FORMS, the reader's
;;; ERRORS ((start end message) ...), every symbol node in order, and
;;; where each line starts.
(define-record-type parsed
    (make-parsed text forms errors symbols line-starts)
    parsed?
  (text parsed-text)
  (forms parsed-forms)
  (errors parsed-errors)
  (symbols parsed-symbols)		;a vector
  (line-starts parsed-line-starts))	;a vector

(define reader-depth-limit 1000)

(define (delimiter? c)
  (or (char-whitespace? c)
      (memv c '(#\( #\) #\[ #\] #\" #\; #\' #\` #\,))))

(define (parse-text text)
  (let ((n (string-length text))
	(i 0)
	(fold? (param:reader-fold-case?))
	(depth 0)
	(errors '())
	(symbols '()))

    (define (error! start end message)
      (set! errors (cons (list start end message) errors)))

    (define (peek k)
      (let ((j (+ i k)))
	(and (< j n) (string-ref text j))))

    (define (token-end j)
      (if (and (< j n) (not (delimiter? (string-ref text j))))
	  (token-end (+ j 1))
	  j))

    ;; Whitespace, comments, and #; with its datum.
    (define (skip-atmosphere!)
      (let ((c (peek 0)))
	(cond ((not c) unspecific)
	      ((char-whitespace? c) (set! i (+ i 1)) (skip-atmosphere!))
	      ((char=? c #\;)
	       (let ((nl (string-search-forward "\n" text i)))
		 (set! i (if nl (+ nl 1) n))
		 (skip-atmosphere!)))
	      ((and (char=? c #\#) (eqv? (peek 1) #\|))
	       (let ((start i))
		 (set! i (+ i 2))
		 (let loop ((level 1))
		   (cond ((>= (+ i 1) n)
			  (set! i n)
			  (error! start (+ start 2) "this #| comment is not closed"))
			 ((and (char=? (string-ref text i) #\|)
			       (char=? (string-ref text (+ i 1)) #\#))
			  (set! i (+ i 2))
			  (if (> level 1) (loop (- level 1))))
			 ((and (char=? (string-ref text i) #\#)
			       (char=? (string-ref text (+ i 1)) #\|))
			  (set! i (+ i 2))
			  (loop (+ level 1)))
			 (else (set! i (+ i 1)) (loop level))))
		 (skip-atmosphere!)))
	      ((and (char=? c #\#) (eqv? (peek 1) #\;))
	       (set! i (+ i 2))
	       (read-datum)
	       (skip-atmosphere!))
	      (else unspecific))))

    ;; A node, or eof, close (at a ")" or "]", not taken) or dot.
    (define (read-datum)
      (skip-atmosphere!)
      (let ((c (peek 0)))
	(cond ((not c) 'eof)
	      ((char=? c #\() (read-list 'list #\) 1))
	      ((char=? c #\[)
	       (error! i (+ i 1) "MIT Scheme reads no [ ]: use ( )")
	       (read-list 'list #\] 1))
	      ((or (char=? c #\)) (char=? c #\])) 'close)
	      ((char=? c #\") (read-string))
	      ((char=? c #\') (read-prefixed 'quote 1))
	      ((char=? c #\`) (read-prefixed 'quasiquote 1))
	      ((char=? c #\,)
	       (if (eqv? (peek 1) #\@)
		   (read-prefixed 'unquote-splicing 2)
		   (read-prefixed 'unquote 1)))
	      ((char=? c #\#) (read-sharp))
	      (else (read-atom)))))

    (define (read-list kind close length)
      (let ((start i))
	(set! i (+ i length))
	(if (>= depth reader-depth-limit)
	    (begin
	      (error! start (+ start 1) "nested too deeply to check")
	      (set! i n)
	      (make-node 'constant start n #f '() #t))
	    (begin
	      (set! depth (+ depth 1))
	      (let loop ((items '()) (tail #f) (after-tail? #f))
		(let ((datum (read-datum)))
		  (cond ((eq? datum 'eof)
			 (set! depth (- depth 1))
			 ;; Each list the end leaves open is inside the one
			 ;; before: the outermost says where to look.
			 (if (= depth 0)
			     (error! start (+ start 1)
				     (if (eq? kind 'list)
					 "this ( is not closed"
					 "this #( is not closed")))
			 (make-node kind start n tail (reverse! items) #f))
			((eq? datum 'close)
			 (if (not (char=? (string-ref text i) close))
			     (error! i (+ i 1)
				     (string-append (string (string-ref text i))
						    " closes a "
						    (string (string-ref text start)))))
			 (set! i (+ i 1))
			 (set! depth (- depth 1))
			 (make-node kind start i tail (reverse! items) #t))
			((eq? datum 'dot)
			 (if (or (null? items) tail (not (eq? kind 'list)))
			     (error! (- i 1) i "a . must come after a datum, before the last"))
			 (let ((next (read-datum)))
			   (if (node? next)
			       (loop items next #f)
			       (loop items tail #f))))
			(tail
			 (if (not after-tail?)
			     (error! (node-start datum) (node-end datum)
				     "only one datum may follow a ."))
			 (loop items tail #t))
			(else (loop (cons datum items) tail #f)))))))))

    (define (read-string)
      (let ((start i))
	(let loop ((j (+ i 1)))
	  (cond ((>= j n)
		 (error! start (+ start 1) "this string is not closed")
		 (set! i n))
		((char=? (string-ref text j) #\\) (loop (+ j 2)))
		((char=? (string-ref text j) #\") (set! i (+ j 1)))
		(else (loop (+ j 1)))))
	(make-node 'string start (min i n) #f '() #t)))

    (define (read-prefixed kind length)
      (let ((start i))
	(set! i (+ i length))
	(let ((datum (read-datum)))
	  (if (node? datum)
	      (make-node kind start (node-end datum) #f (list datum) #t)
	      (begin
		(error! start (+ start length)
			(string-append "nothing follows this "
				       (substring text start (+ start length))))
		(make-node 'constant start (+ start length) #f '() #t))))))

    (define (read-sharp)
      (let ((start i)
	    (c (peek 1)))
	(cond ((eqv? c #\()
	       (read-list 'vector #\) 2))
	      ((and (eqv? c #\u) (eqv? (peek 2) #\8) (eqv? (peek 3) #\())
	       (read-list 'vector #\) 4))
	      ((eqv? c #\\)
	       (let ((end (if (< (+ i 2) n) (token-end (+ i 3)) n)))
		 (set! i end)
		 (if (>= (+ start 2) n)
		     (begin
		       (error! start end "a character must follow #\\")
		       (make-node 'constant start end #f '() #t))
		     (checked-constant start end
				       (string-append "no character is named "
						      (substring text start end))))))
	      ((eqv? c #\[)
	       (let ((close (string-search-forward "]" text i)))
		 (set! i (if close (+ close 1) n))
		 (error! start i "#[...] is how an object is written; it cannot be read")
		 (make-node 'constant start i #f '() #t)))
	      ((label-end (+ i 1))
	       => (lambda (end)
		    (set! i (+ end 1))
		    (if (char=? (string-ref text end) #\#)
			(make-node 'constant start i #f '() #t)
			(let ((datum (read-datum)))	;#N=datum
			  (if (node? datum)
			      datum
			      (begin
				(error! start i "nothing follows this label")
				(make-node 'constant start i #f '() #t)))))))
	      (else
	       (let ((end (token-end (+ i 1))))
		 (set! i end)
		 (let ((token (substring text start end)))
		   (cond ((string=? token "#!fold-case") (set! fold? #t) (read-datum))
			 ((string=? token "#!no-fold-case") (set! fold? #f) (read-datum))
			 ((and (= start 0) (string-prefix? "#!/" token))
			  ;; A script's first line, which Scheme passes over.
			  (let ((nl (string-search-forward "\n" text 0)))
			    (set! i (if nl (+ nl 1) n))
			    (read-datum)))
			 ((string-prefix? "#!" token)
			  (checked-constant start end
					    (string-append token " is not a name the reader knows")))
			 ((memv (string-ref token (min 1 (- (string-length token) 1)))
				'(#\x #\X #\b #\B #\o #\O #\d #\D #\e #\E #\i #\I))
			  (checked-constant start end (string-append token " is not a number")))
			 (else
			  (checked-constant start end
					    (string-append "MIT Scheme reads nothing that starts "
							   (substring token 0 (min 2 (string-length token)))))))))))))

    ;; #N= or #N#: the offset of its = or #.
    (define (label-end j)
      (let loop ((k j))
	(and (< k n)
	     (let ((c (string-ref text k)))
	       (cond ((char-numeric? c) (loop (+ k 1)))
		     ((and (> k j) (memv c '(#\= #\#))) k)
		     (else #f))))))

    ;; A constant that the reader is asked about; MESSAGE if it refuses it.
    (define (checked-constant start end #!optional message)
      (let ((result (reader-verdict (substring text start end))))
	(if (string? result)
	    (begin
	      (error! start end (if (default-object? message) result message))
	      (make-node 'constant start end #f '() #t))
	    (make-node 'constant start end (car result) '() #t))))

    ;; The end of a token with |...| in it, or #f if a | is not closed.
    (define (bar-token-end j)
      (let loop ((k j) (bar #f))
	(cond ((>= k n) (and (not bar) n))
	      (bar
	       (let ((c (string-ref text k)))
		 (cond ((char=? c #\\) (loop (+ k 2) bar))
		       ((char=? c #\|) (loop (+ k 1) #f))
		       (else (loop (+ k 1) bar)))))
	      (else
	       (let ((c (string-ref text k)))
		 (cond ((char=? c #\|) (loop (+ k 1) k))
		       ((char=? c #\\) (loop (+ k 2) bar))
		       ((delimiter? c) k)
		       (else (loop (+ k 1) bar))))))))

    (define (read-atom)
      (let* ((start i)
	     (end (max (+ i 1) (token-end i)))
	     (bar (string-search-forward "|" (substring text start end) 0))
	     (end (if bar (or (bar-token-end start) n) end))
	     (token (substring text start end)))
	(set! i end)
	(cond ((and bar (not (bar-token-end start)))
	       (error! (+ start bar) (+ start bar 1) "this | is not closed")
	       (make-node 'constant start end #f '() #t))
	      ((string=? token ".") 'dot)
	      ((and (memv (string-ref token 0)
			  '(#\0 #\1 #\2 #\3 #\4 #\5 #\6 #\7 #\8 #\9 #\+ #\- #\.))
		    (string->number token))
	       => (lambda (number) (make-node 'constant start end number '() #t)))
	      ((or (string-search-forward "|" token 0)
		   (string-search-forward "\\" token 0))
	       (let ((result (reader-verdict token)))
		 (if (and (pair? result) (symbol? (car result)))
		     (symbol-node (car result) start end)
		     (begin
		       (if (string? result) (error! start end result))
		       (make-node 'constant start end #f '() #t)))))
	      (else
	       (symbol-node (string->symbol (if fold? (string-foldcase token) token))
			    start end)))))

    (define (symbol-node name start end)
      (let ((node (make-node 'symbol start end name '() #t)))
	(set! symbols (cons node symbols))
	node))

    (let loop ((forms '()))
      (let ((datum (read-datum)))
	(cond ((eq? datum 'eof)
	       (make-parsed text
			    (reverse! forms)
			    (reverse! errors)
			    (list->vector (reverse! symbols))
			    (line-starts text)))
	      ((eq? datum 'close)
	       (error! i (+ i 1)
		       (string-append "this " (string (string-ref text i))
				      " closes nothing"))
	       (set! i (+ i 1))
	       (loop forms))
	      ((eq? datum 'dot)
	       (error! (- i 1) i "a . outside a list")
	       (loop forms))
	      (else (loop (cons datum forms))))))))

;;; What MIT's reader makes of TOKEN: (datum), or a string saying what is
;;; wrong with it.  Remembered, as the same tokens come at every change.
(define (reader-verdict token)
  (or (hash-table-ref/default reader-verdicts token #f)
      (let ((verdict
	     (call-with-current-continuation
	       (lambda (k)
		 (with-exception-handler
		     (lambda (condition)
		       (k (if (condition? condition)
			      (condition/report-string condition)
			      "the reader refuses this")))
		   (lambda ()
		     (let ((port (open-input-string token)))
		       (let ((datum (read port)))
			 (if (eof-object? (read port))
			     (list datum)
			     "the reader refuses this")))))))))
	(if (> (hash-table-size reader-verdicts) 2000)
	    (hash-table-clear! reader-verdicts))
	(hash-table-set! reader-verdicts token verdict)
	verdict)))

(define reader-verdicts (make-equal-hash-table))

;;;; Lines

(define (line-starts text)
  (let ((n (string-length text)))
    (let loop ((i 0) (starts (list 0)))
      (let ((nl (and (< i n) (string-search-forward "\n" text i))))
	(if nl
	    (loop (+ nl 1) (cons (+ nl 1) starts))
	    (list->vector (reverse! starts)))))))

;;; (line . column) of the offset I.
(define (offset->position parsed i)
  (let ((starts (parsed-line-starts parsed)))
    (let loop ((low 0) (high (- (vector-length starts) 1)))
      (if (< low high)
	  (let ((middle (quotient (+ low high 1) 2)))
	    (if (<= (vector-ref starts middle) i)
		(loop middle high)
		(loop low (- middle 1))))
	  (cons low (- i (vector-ref starts low)))))))

;;; The offset of LINE and COLUMN, kept inside the text and the line.
(define (position->offset parsed line column)
  (let* ((starts (parsed-line-starts parsed))
	 (text (parsed-text parsed))
	 (n (string-length text)))
    (cond ((< line 0) 0)
	  ((>= line (vector-length starts)) n)
	  (else
	   (let* ((start (vector-ref starts line))
		  (end (if (< (+ line 1) (vector-length starts))
			   (- (vector-ref starts (+ line 1)) 1)
			   n)))
	     (min (+ start (max column 0)) end))))))

;;;; Scopes and bindings

;;; A name the text binds.  KIND is procedure, variable, macro, record or
;;; parameter.  NODE is the symbol node that defines it, or #f; LOCATION,
;;; (file line column), one in a loaded file.  SHAPE is what its value is
;;; known to be (below); COUNT the times it is defined in its scope.
(define-record-type binding
    (make-binding name kind node form shape count location references)
    binding?
  (name binding-name)
  (kind binding-kind set-binding-kind!)
  (node binding-node set-binding-node!)
  (form binding-form set-binding-form!)	;the defining form
  (shape binding-shape set-binding-shape!)
  (count binding-count set-binding-count!)
  (location binding-location)
  (references binding-references set-binding-references!)) ;symbol nodes

(define (new-binding name kind node form)
  (make-binding name kind node form #f 0 #f '()))

;;; The top level is a hash table; inner scopes are alists.
(define-record-type scope
    (make-scope parent bindings)
    scope?
  (parent scope-parent)
  (bindings scope-bindings set-scope-bindings!))

(define (inner-scope scope) (make-scope scope '()))

;;;; Shapes: what a value is known to be

;;; #f is nothing known; else one of these.  A procedure's ARITY is (min
;;; . max), MAX #f for any number; RESULT the shape of what it returns.
(define-record-type proc-shape
    (make-proc-shape arity result)
    proc-shape?
  (arity proc-shape-arity)
  (result proc-shape-result))

(define-record-type ref-shape		;what the variable BINDING holds
    (make-ref-shape binding)
    ref-shape?
  (binding ref-shape-binding))

(define-record-type result-shape	;what calling OPERATOR returns
    (make-result-shape operator)
    result-shape?
  (operator result-shape-operator))

;;; The procedure that SHAPE is, or #f.  Bindings are followed only when
;;; they are certain: defined once and never assigned.
(define (shape-procedure shape)
  (let loop ((shape shape) (fuel 20))
    (and shape
	 (> fuel 0)
	 (cond ((proc-shape? shape) shape)
	       ((ref-shape? shape)
		(let ((binding (ref-shape-binding shape)))
		  (and (certain? binding)
		       (loop (binding-shape binding) (- fuel 1)))))
	       ((result-shape? shape)
		(let ((operator (loop (result-shape-operator shape) (- fuel 1))))
		  (and operator
		       (loop (proc-shape-result operator) (- fuel 1)))))
	       (else #f)))))

(define (certain? binding)
  (and (= (binding-count binding) 1)
       (not (eq? (binding-kind binding) 'parameter))
       (not (hash-table-ref/default (check-assigned the-check)
				    (binding-name binding)
				    #f))))

;;;; The analysis

(define-record-type check
    (make-check parsed environment loader workspace top maybe-defined
		assigned global-kinds meanings calls unbound regions quiet
		uncertain? definitions)
    check?
  (parsed check-parsed)
  (environment check-environment)	;or #f
  (loader check-loader)
  (workspace check-workspace)		;or #f
  (top check-top)			;name -> binding
  (maybe-defined check-maybe-defined)	;name -> #t: what macros may define
  (assigned check-assigned)		;name -> #t
  (global-kinds check-global-kinds)	;name -> its kind in ENVIRONMENT
  (meanings check-meanings)		;symbol node -> binding or global
  (calls check-calls set-check-calls!)	;((node operator-shape) ...)
  (unbound check-unbound set-check-unbound!) ;symbol nodes
  (regions check-regions set-check-regions!) ;((start end scope) ...)
  (quiet check-quiet set-check-quiet!)	;> 0: in what is not known code
  (uncertain? check-uncertain? set-check-uncertain?!)
  (definitions check-definitions set-check-definitions!)) ;top-level, in order

(define the-check #f)

(define (check-text text environment #!optional loader workspace)
  (let ((check
	 (make-check (parse-text text)
		     environment
		     (if (default-object? loader) #f loader)
		     (if (default-object? workspace) #f workspace)
		     (make-strong-eqv-hash-table)
		     (make-strong-eqv-hash-table)
		     (make-strong-eqv-hash-table)
		     (make-strong-eqv-hash-table)
		     (make-strong-eqv-hash-table)
		     '() '() '() 0 #f '())))
    (fluid-let ((the-check check))
      (let ((forms (parsed-forms (check-parsed check))))
	(note-assignments! forms)
	(collect-definitions! forms #f)
	(set-check-definitions! check (reverse! (check-definitions check)))
	(for-each (lambda (form) (walk form #f)) forms)))
    check))

;;; In ENVIRONMENT, NAME is a macro, procedure, variable, or unbound.
;;; Without an environment, the usual special forms are macros.
(define (global-kind name)
  (let ((kinds (check-global-kinds the-check)))
    (or (hash-table-ref/default kinds name #f)
	(let ((kind (environment-kind (check-environment the-check) name)))
	  (hash-table-set! kinds name kind)
	  kind))))

(define (environment-kind environment name)
  (if environment
      (call-with-current-continuation
	(lambda (k)
	  (with-exception-handler
	      (lambda (condition) condition (k 'variable))
	    (lambda ()
	      (case (environment-reference-type environment name)
		((unbound) 'unbound)
		((macro) 'macro)
		((normal)
		 (if (procedure? (environment-lookup environment name))
		     'procedure
		     'variable))
		(else 'variable))))))
      (if (assq name special-forms) 'macro 'unbound)))

;;; The shape of the global NAME's value: a procedure whose arity can be
;;; trusted (not an entity, which may take anything), unless the file
;;; assigns it.
(define (global-shape name)
  (and (eq? (global-kind name) 'procedure)
       (not (hash-table-ref/default (check-assigned the-check) name #f))
       (let ((value (environment-lookup (check-environment the-check) name)))
	 (and (or (compiled-procedure? value)
		  (compound-procedure? value)
		  (primitive-procedure? value)
		  (apply-hook? value))
	      (let ((arity (procedure-arity value)))
		(make-proc-shape (cons (procedure-arity-min arity)
				       (procedure-arity-max arity))
				 #f))))))

(define (lookup name scope)		;a binding, or #f for a global
  (if scope
      (let ((entry (assq name (scope-bindings scope))))
	(if entry
	    (cdr entry)
	    (lookup name (scope-parent scope))))
      (or (hash-table-ref/default (check-top the-check) name #f)
	  (workspace-binding name))))

;;; A name another file of the workspace defines, as if loaded.  If
;;; ENVIRONMENT binds it too, its arity is not known: which is in force
;;; depends on what was loaded last.
(define (workspace-binding name)
  (let ((workspace (check-workspace the-check)))
    (and workspace
	 (let ((entry (workspace name)))
	   (and entry
		(let ((binding
		       (loaded-binding entry
				       (not (eq? (global-kind name) 'unbound)))))
		  (hash-table-set! (check-top the-check) name binding)
		  binding))))))

(define (own-binding name scope)	;bound in SCOPE itself
  (if scope
      (let ((entry (assq name (scope-bindings scope))))
	(and entry (cdr entry)))
      (hash-table-ref/default (check-top the-check) name #f)))

(define (bind! name binding scope)
  (if scope
      (set-scope-bindings! scope (cons (cons name binding) (scope-bindings scope)))
      (hash-table-set! (check-top the-check) name binding))
  binding)

;;; Define NAME (a symbol node, or a symbol for a name the text does not
;;; spell) in SCOPE, once more.
(define (define! name kind form scope #!optional shape)
  (let* ((node (and (node? name) name))
	 (symbol (if node (node-datum node) name))
	 (binding (or (own-binding symbol scope)
		      (bind! symbol (new-binding symbol kind node form) scope))))
    (set-binding-count! binding (+ (binding-count binding) 1))
    (if (and node (not (binding-node binding)))
	(begin
	  (set-binding-node! binding node)
	  (set-binding-form! binding form)
	  (set-binding-kind! binding kind)))
    (if (not (default-object? shape))
	(set-binding-shape! binding shape))
    (if (and node (not scope))
	(set-check-definitions! the-check
				(cons (list node kind form)
				      (check-definitions the-check))))
    (if node (note-meaning! node binding))
    binding))

(define (note-meaning! node meaning)
  (let ((meanings (check-meanings the-check)))
    (if (not (eq? (hash-table-ref/default meanings node #f) meaning))
	(begin
	  (hash-table-set! meanings node meaning)
	  (if (binding? meaning)
	      (set-binding-references! meaning
				       (cons node (binding-references meaning))))))))

(define (note-region! start end scope)
  (set-check-regions! the-check (cons (list start end scope) (check-regions the-check))))

(define (quiet?) (> (check-quiet the-check) 0))

(define (without-reports thunk)
  (set-check-quiet! the-check (+ (check-quiet the-check) 1))
  (let ((value (thunk)))
    (set-check-quiet! the-check (- (check-quiet the-check) 1))
    value))

;;; Names that set! or fluid-let assign anywhere: their values are not
;;; known.
(define (note-assignments! forms)
  (let ((assigned (check-assigned the-check)))
    (let walk ((node-list forms))
      (for-each
       (lambda (node)
	 (if (memq (node-kind node) '(list vector quote quasiquote unquote unquote-splicing))
	     (let ((items (node-items node)))
	       (if (and (eq? (node-kind node) 'list) (pair? items) (symbol-node? (car items)))
		   (case (node-datum (car items))
		     ((set!)
		      (if (and (pair? (cdr items)) (symbol-node? (cadr items)))
			  (hash-table-set! assigned (node-datum (cadr items)) #t)))
		     ((fluid-let)
		      (if (and (pair? (cdr items)) (list-node? (cadr items)))
			  (for-each (lambda (b)
				      (if (and (list-node? b) (pair? (node-items b))
					       (symbol-node? (car (node-items b))))
					  (hash-table-set! assigned
							   (node-datum (car (node-items b)))
							   #t)))
				    (node-items (cadr items)))))))
	       (walk items))))
       node-list))))

;;;; Definitions, found before the code is walked

;;; The special form NAME stands for where FORM is, or #f.
(define (special-form-name form scope)
  (and (list-node? form)
       (pair? (node-items form))
       (let ((head (car (node-items form))))
	 (and (symbol-node? head)
	      (let ((name (node-datum head)))
		(and (not (lookup name scope))
		     (eq? (global-kind name) 'macro)
		     name))))))

;;; Bind in SCOPE (#f: the top level) what FORMS define.
(define (collect-definitions! forms scope)
  (for-each (lambda (form) (collect-definition! form scope)) forms))

(define (collect-definition! form scope)
  (let ((items (and (list-node? form) (node-items form))))
    (case (special-form-name form scope)
      ((define define-integrable)
       (if (pair? (cdr items))
	   (let loop ((target (cadr items)) (curried? #f))
	     (cond ((symbol-node? target)
		    (define! target
			     (if (or curried?
				     (and (pair? (cddr items))
					  (memq (special-form-name (caddr items) scope)
						'(lambda named-lambda case-lambda))))
				 'procedure
				 'variable)
			     form scope))
		   ((and (list-node? target) (pair? (node-items target)))
		    (loop (car (node-items target)) #t))))))
      ((begin) (collect-definitions! (cdr items) scope))
      ((define-syntax)
       (if (and (pair? (cdr items)) (symbol-node? (cadr items)))
	   (define! (cadr items) 'macro form scope)))
      ((define-values)
       (if (pair? (cdr items))
	   (for-each-formal (lambda (node) (define! node 'variable form scope))
			    (cadr items))))
      ((define-record-type) (collect-record-type! form items scope))
      ((define-structure) (collect-structure! form items scope))
      ((define-coordinates)
       (if (pair? (cdr items))
	   (for-each (lambda (node) (define-coordinate! node form scope))
		     (coordinate-names (cadr items)))))
      ((cond-expand)
       (for-each (lambda (clause)
		   (if (list-node? clause)
		       (collect-definitions! (cdr (node-items clause)) scope)))
		 (cdr items)))
      ((include include-ci) (set-check-uncertain?! the-check #t))
      ((#f)
       (if (and items (pair? items) (symbol-node? (car items)))
	   (let ((binding (lookup (node-datum (car items)) scope)))
	     (cond ((and binding (eq? (binding-kind binding) 'macro))
		    (note-maybe-defined! form))
		   ((not scope) (collect-load! items))))))
      (else
       ;; Another macro may define anything it is given.
       (if (not (assq (special-form-name form scope) special-forms))
	   (note-maybe-defined! form))))))

(define (note-maybe-defined! node)
  (let ((table (check-maybe-defined the-check)))
    (let loop ((node node))
      (if (symbol-node? node)
	  (hash-table-set! table (node-datum node) #t)
	  (begin
	    (for-each loop (node-items node))
	    (if (node? (node-datum node)) (loop (node-datum node))))))))

;;; (load "file") and (load-option 'name) at the top level.
(define (collect-load! items)
  (let ((head (car items)))
    (if (symbol-node? head)
	(case (node-datum head)
	  ((load)
	   (if (and (not (lookup 'load #f)) (pair? (cdr items)))
	       (let ((definitions
		      (and (check-loader the-check)
			   (eq? (node-kind (cadr items)) 'string)
			   (let ((name (string-node-value (cadr items))))
			     (and name ((check-loader the-check) name))))))
		 (if definitions
		     (for-each define-loaded! definitions)
		     (set-check-uncertain?! the-check #t)))))
	  ((load-option)
	   (if (not (lookup 'load-option #f))
	       (set-check-uncertain?! the-check #t)))))))

;;; ENTRY is (name kind file line column arity [header]).
(define (define-loaded! entry)
  (let ((name (car entry)))
    (if (not (hash-table-ref/default (check-top the-check) name #f))
	(hash-table-set! (check-top the-check) name (loaded-binding entry #f)))))

;;; Its location is (file line column header).
(define (loaded-binding entry no-arity?)
  (let ((arity (and (not no-arity?) (list-ref entry 5))))
    (make-binding (car entry) (cadr entry) #f #f
		  (and arity (make-proc-shape arity #f))
		  1
		  (list (list-ref entry 2) (list-ref entry 3) (list-ref entry 4)
			(and (> (length entry) 6) (list-ref entry 6)))
		  '())))

(define (string-node-value node)
  (let ((parsed (check-parsed the-check)))
    (let ((verdict (reader-verdict (substring (parsed-text parsed)
					      (node-start node)
					      (node-end node)))))
      (and (pair? verdict) (string? (car verdict)) (car verdict)))))

;;; (define-record-type type (constructor field ...) predicate
;;;   (field accessor [modifier]) ...)
(define (collect-record-type! form items scope)
  (if (>= (length items) 3)
      (let* ((type (cadr items))
	     (constructor (caddr items))
	     (fields (if (>= (length items) 4) (cddddr items) '()))
	     (field-count (length fields)))
	(define (procedure! node arity)
	  (if (symbol-node? node)
	      (define! node 'procedure form scope (make-proc-shape arity #f))))
	(let ((type-name (if (list-node? type)
			     (and (pair? (node-items type)) (car (node-items type)))
			     type)))
	  (if (symbol-node? type-name)
	      (define! type-name 'record form scope)))
	(cond ((symbol-node? constructor)
	       (procedure! constructor (cons field-count field-count)))
	      ((and (list-node? constructor) (pair? (node-items constructor)))
	       (let ((count (length (cdr (node-items constructor)))))
		 (procedure! (car (node-items constructor)) (cons count count)))))
	(if (>= (length items) 4)
	    (procedure! (cadddr items) '(1 . 1)))
	(for-each (lambda (field)
		    (if (list-node? field)
			(let ((procedures (cdr (node-items field))))
			  (if (pair? procedures)
			      (begin
				(procedure! (car procedures) '(1 . 1))
				(if (pair? (cdr procedures))
				    (procedure! (cadr procedures) '(2 . 2))))))))
		  fields))))

;;; (define-structure name field ...), or (define-structure (name option
;;; ...) field ...): make-NAME, NAME?, NAME-FIELD, set-NAME-FIELD!.  The
;;; options conc-name, constructor, predicate and copier are understood;
;;; with any other, whatever the form names may be defined.
(define (collect-structure! form items scope)
  (if (pair? (cdr items))
      (let* ((head (cadr items))
	     (name-node (if (list-node? head)
			    (and (pair? (node-items head)) (car (node-items head)))
			    head))
	     (options (if (list-node? head) (cdr (node-items head)) '()))
	     (fields (filter-map (lambda (field)
				   (cond ((symbol-node? field) (node-datum field))
					 ((and (list-node? field)
					       (pair? (node-items field))
					       (symbol-node? (car (node-items field))))
					  (node-datum (car (node-items field))))
					 (else #f)))
				 (cddr items))))
	(if (symbol-node? name-node)
	    (let ((name (symbol->string (node-datum name-node)))
		  (conc (string-append (symbol->string (node-datum name-node)) "-"))
		  (constructor #t)
		  (predicate #t)
		  (copier #f))
	      (define (option-value option)
		(and (list-node? option)
		     (pair? (cdr (node-items option)))
		     (cadr (node-items option))))
	      (for-each
	       (lambda (option)
		 (let ((key (cond ((symbol-node? option) (node-datum option))
				  ((and (list-node? option) (pair? (node-items option))
					(symbol-node? (car (node-items option))))
				   (node-datum (car (node-items option))))
				  (else #f)))
		       (value (option-value option)))
		   (case key
		     ((conc-name)
		      (set! conc (cond ((symbol-node? value) (symbol->string (node-datum value)))
				       ((eq? (node-kind (or value option)) 'string)
					(or (string-node-value value) ""))
				       (else ""))))
		     ((constructor) (set! constructor (or value #t)))
		     ((predicate) (set! predicate (or value #t)))
		     ((copier) (set! copier (or value #t)))
		     (else (note-maybe-defined! form)))))
	       options)
	      (define (procedure! symbol arity)
		(define! symbol 'procedure form scope
			 (and arity (make-proc-shape arity #f))))
	      (define! name-node 'record form scope)
	      (let ((count (length fields)))
		(cond ((eq? constructor #t)
		       (procedure! (symbol "make-" name) (cons count count)))
		      ((symbol-node? constructor) (procedure! constructor #f))))
	      (cond ((eq? predicate #t) (procedure! (symbol name "?") '(1 . 1)))
		    ((symbol-node? predicate) (procedure! predicate '(1 . 1))))
	      (cond ((eq? copier #t) (procedure! (symbol "copy-" name) '(1 . 1)))
		    ((symbol-node? copier) (procedure! copier '(1 . 1))))
	      (for-each (lambda (field)
			  (procedure! (symbol conc field) '(1 . 1))
			  (procedure! (symbol "set-" conc field "!") '(2 . 2)))
			fields))))))

;;; scmutils' (define-coordinates (up x y) R2-rect) defines x, y, d/dx,
;;; d/dy, dx and dy.
(define (coordinate-names prototype)
  (cond ((symbol-node? prototype) (list prototype))
	((and (list-node? prototype)
	      (pair? (node-items prototype))
	      (symbol-node? (car (node-items prototype)))
	      (memq (node-datum (car (node-items prototype))) '(up down)))
	 (append-map coordinate-names (cdr (node-items prototype))))
	(else '())))

(define (define-coordinate! node form scope)
  (define! node 'variable form scope)
  (for-each (lambda (prefix)
	      (let ((binding (define! (symbol prefix (node-datum node)) 'variable form scope)))
		(if (not (binding-node binding))
		    (set-binding-node! binding node))))
	    '("d/d" "d")))

;;; Call PROCEDURE on each name of the formals FORMALS: (a b #!optional c
;;; . d) or a.  The arity they give.
(define (for-each-formal procedure formals)
  (cond ((symbol-node? formals) (procedure formals) '(0 . #f))
	((list-node? formals)
	 (let loop ((items (node-items formals)) (mode 'required) (required 0) (optional 0))
	   (cond ((pair? items)
		  (let ((item (car items)))
		    (cond ((symbol-node? item)
			   (procedure item)
			   (case mode
			     ((required) (loop (cdr items) mode (+ required 1) optional))
			     ((optional) (loop (cdr items) mode required (+ optional 1)))
			     (else (loop (cdr items) 'after required optional))))
			  ((constant-node? item '#!optional)
			   (loop (cdr items) 'optional required optional))
			  ((constant-node? item '#!rest)
			   (loop (cdr items) 'rest required optional))
			  (else (loop (cdr items) mode required optional)))))
		 ((symbol-node? (node-datum formals))
		  (procedure (node-datum formals))
		  (cons required #f))
		 ((memq mode '(rest after)) (cons required #f))
		 (else (cons required (+ required optional))))))
	(else #f)))

;;;; The walk

;;; Walk NODE, an expression, in SCOPE (#f: the top level); its shape.
(define (walk node scope)
  (case (node-kind node)
    ((symbol) (walk-reference node scope))
    ((list) (walk-list node scope))
    ((quasiquote) (walk-quasiquote (car (node-items node)) 1 scope) #f)
    ((unquote unquote-splicing) (walk (car (node-items node)) scope) #f)
    (else #f)))

(define (walk-forms nodes scope)	;the last one's shape
  (let loop ((nodes nodes) (shape #f))
    (if (pair? nodes)
	(loop (cdr nodes) (walk (car nodes) scope))
	shape)))

(define (walk-reference node scope)
  (let* ((name (node-datum node))
	 (binding (lookup name scope)))
    (if binding
	(begin
	  (note-meaning! node binding)
	  (make-ref-shape binding))
	(begin
	  (hash-table-set! (check-meanings the-check) node 'global)
	  (if (and (eq? (global-kind name) 'unbound) (not (quiet?)))
	      (set-check-unbound! the-check (cons node (check-unbound the-check))))
	  (global-shape name)))))

(define (walk-list node scope)
  (let ((items (node-items node)))
    (if (null? items)
	#f
	(let ((head (car items)))
	  (if (symbol-node? head)
	      (let* ((name (node-datum head))
		     (binding (lookup name scope)))
		(cond (binding
		       (if (eq? (binding-kind binding) 'macro)
			   (begin
			     (note-meaning! head binding)
			     (walk-loosely (cdr items) scope))
			   (walk-call node scope)))
		      ((eq? (global-kind name) 'macro)
		       (hash-table-set! (check-meanings the-check) head 'global)
		       (let ((walker (assq name special-forms)))
			 (if walker
			     ((cdr walker) node items scope)
			     (walk-loosely (cdr items) scope))))
		      (else (walk-call node scope))))
	      (walk-call node scope))))))

(define (walk-call node scope)
  (let* ((items (node-items node))
	 (operator (walk (car items) scope)))
    (for-each (lambda (operand) (walk operand scope)) (cdr items))
    (if (node? (node-datum node))
	(walk (node-datum node) scope)
	(if (not (quiet?))
	    (set-check-calls! the-check
			      (cons (cons node operator) (check-calls the-check)))))
    (make-result-shape operator)))

;;; What a macro the walk does not know is given: whatever names in it
;;; refer to are noted, for hover and rename, but nothing is reported.
(define (walk-loosely nodes scope)
  (without-reports
   (lambda ()
     (let loop ((nodes nodes))
       (for-each (lambda (node)
		   (if (symbol-node? node)
		       (let ((binding (lookup (node-datum node) scope)))
			 (if binding (note-meaning! node binding)))
		       (begin
			 (loop (node-items node))
			 (if (node? (node-datum node)) (loop (list (node-datum node)))))))
		 nodes))))
  #f)

(define (walk-quasiquote node level scope)
  (case (node-kind node)
    ((unquote unquote-splicing)
     (if (= level 1)
	 (walk (car (node-items node)) scope)
	 (walk-quasiquote (car (node-items node)) (- level 1) scope)))
    ((quasiquote) (walk-quasiquote (car (node-items node)) (+ level 1) scope))
    ((list vector)
     (let ((items (node-items node)))
       (if (and (eq? (node-kind node) 'list)
		(pair? items)
		(symbol-node? (car items))
		(memq (node-datum (car items)) '(unquote unquote-splicing))
		(pair? (cdr items)))
	   (if (= level 1)
	       (walk-forms (cdr items) scope)
	       (for-each (lambda (item) (walk-quasiquote item (- level 1) scope))
			 (cdr items)))
	   (begin
	     (for-each (lambda (item) (walk-quasiquote item level scope)) items)
	     (if (node? (node-datum node))
		 (walk-quasiquote (node-datum node) level scope))))))
    (else unspecific)))

;;; A body: its definitions hold in all of it.  SCOPE is its own.
(define (walk-body nodes scope)
  (collect-definitions! nodes scope)
  (walk-forms nodes scope))

;;; A procedure of FORMALS whose body BODY (a procedure of the scope)
;;; walks; FROM is where the scope starts, for completion.
(define (walk-procedure formals body scope from to)
  (let* ((inner (inner-scope scope))
	 (arity (for-each-formal
		 (lambda (node) (define! node 'parameter #f inner))
		 formals)))
    (let ((result (body inner)))
      (note-region! from to inner)
      (make-proc-shape arity result))))

(define (form-end node) (node-end node))

;;;; Special forms

(define (walk-quote node items scope) node items scope #f)

(define (walk-quasiquote-form node items scope)
  node
  (if (pair? (cdr items)) (walk-quasiquote (cadr items) 1 scope))
  #f)

(define (walk-lambda node items scope)
  (if (pair? (cdr items))
      (walk-procedure (cadr items)
		      (lambda (inner) (walk-body (cddr items) inner))
		      scope (node-end (cadr items)) (form-end node))
      #f))

(define (walk-named-lambda node items scope)
  (if (and (pair? (cdr items)) (list-node? (cadr items)) (pair? (node-items (cadr items))))
      (let ((header (cadr items)))
	(walk-procedure (make-node 'list (node-start header) (node-end header)
				   (node-datum header) (cdr (node-items header)) #t)
			(lambda (inner) (walk-body (cddr items) inner))
			scope (node-end header) (form-end node)))
      #f))

(define (walk-case-lambda node items scope)
  node
  (let ((arities '()))
    (for-each
     (lambda (clause)
       (if (and (list-node? clause) (pair? (node-items clause)))
	   (let ((shape (walk-procedure (car (node-items clause))
					(lambda (inner) (walk-body (cdr (node-items clause)) inner))
					scope (node-end (car (node-items clause)))
					(node-end clause))))
	     (set! arities (cons (proc-shape-arity shape) arities)))))
     (cdr items))
    (and (pair? arities)
	 (every (lambda (arity) arity) arities)
	 (make-proc-shape (cons (apply min (map car arities))
				(and (every cdr arities) (apply max (map cdr arities))))
			  #f))))

;;; (define name value), (define (name . formals) body ...), and curried:
;;; (define ((name . formals) . more) body ...).
(define (walk-define node items scope)
  (if (pair? (cdr items))
      (let ((target (cadr items))
	    (body (cddr items)))
	(if (symbol-node? target)
	    (define-value! target node scope (and (pair? body) (walk-forms body scope)))
	    (let loop ((target target)
		       (walk-inner (lambda (inner) (walk-body body inner))))
	      (if (and (list-node? target) (pair? (node-items target)))
		  (let* ((formals (make-node 'list (node-start target) (node-end target)
					     (node-datum target) (cdr (node-items target)) #t))
			 (walk-this
			  (lambda (scope)
			    (walk-procedure formals walk-inner scope
					    (node-end target) (node-end node))))
			 (head (car (node-items target))))
		    (if (symbol-node? head)
			(define-value! head node scope (walk-this scope))
			(loop head walk-this))))))))
  #f)

(define (define-value! name form scope shape)
  (let ((binding (or (own-binding (node-datum name) scope)
		     (define! name 'variable form scope))))
    (note-meaning! name binding)
    (if (and (eq? (binding-node binding) name)
	     (not (binding-location binding)))
	(set-binding-shape! binding shape))))

(define (walk-set! node items scope)
  node
  (if (pair? (cdr items))
      (begin
	(walk (cadr items) scope)
	(walk-forms (cddr items) scope)))
  #f)

;;; (let ((name value) ...) body ...), (let loop (...) body ...)
(define (walk-let node items scope)
  (if (pair? (cdr items))
      (let* ((named? (symbol-node? (cadr items)))
	     (bindings (if named?
			   (and (pair? (cddr items)) (caddr items))
			   (cadr items)))
	     (body (if named? (if (pair? (cddr items)) (cdddr items) '()) (cddr items)))
	     (specs (binding-specs bindings))
	     (shapes (map (lambda (spec) (walk-forms (cdr spec) scope)) specs))
	     (outer (if named? (inner-scope scope) scope))
	     (inner (inner-scope outer)))
	(if named?
	    (let ((count (length specs)))
	      (define! (cadr items) 'procedure node outer
		       (make-proc-shape (cons count count) #f))))
	(for-each (lambda (spec shape) (define! (car spec) 'variable node inner shape))
		  specs shapes)
	(note-region! (if bindings (node-end bindings) (node-end node)) (form-end node) inner)
	(walk-body body inner))
      #f))

;;; ((name value ...) ...) as ((name-node value-node ...) ...); a lone
;;; name is (name).
(define (binding-specs node)
  (if (list-node? node)
      (filter-map (lambda (item)
		    (cond ((symbol-node? item) (list item))
			  ((and (list-node? item)
				(pair? (node-items item))
				(symbol-node? (car (node-items item))))
			   (node-items item))
			  (else #f)))
		  (node-items node))
      '()))

(define (walk-let* node items scope)
  (if (pair? (cdr items))
      (let loop ((specs (binding-specs (cadr items))) (scope scope))
	(if (pair? specs)
	    (let* ((shape (walk-forms (cdar specs) scope))
		   (inner (inner-scope scope)))
	      (define! (caar specs) 'variable node inner shape)
	      (loop (cdr specs) inner))
	    (let ((inner (inner-scope scope)))
	      (note-region! (node-end (cadr items)) (form-end node) inner)
	      (walk-body (cddr items) inner))))
      #f))

(define (walk-letrec node items scope)
  (if (pair? (cdr items))
      (let* ((specs (binding-specs (cadr items)))
	     (inner (inner-scope scope))
	     (bindings (map (lambda (spec) (define! (car spec) 'variable node inner)) specs)))
	(note-region! (node-start (cadr items)) (form-end node) inner)
	(for-each (lambda (spec binding)
		    (set-binding-shape! binding (walk-forms (cdr spec) inner)))
		  specs bindings)
	(walk-body (cddr items) (inner-scope inner)))
      #f))

;;; (do ((name init step) ...) (test expression ...) command ...)
(define (walk-do node items scope)
  (if (pair? (cdr items))
      (let* ((specs (binding-specs (cadr items)))
	     (inner (inner-scope scope)))
	(for-each (lambda (spec)
		    (if (pair? (cdr spec)) (walk (cadr spec) scope)))
		  specs)
	(for-each (lambda (spec) (define! (car spec) 'variable node inner #f)) specs)
	(note-region! (node-end (cadr items)) (form-end node) inner)
	(for-each (lambda (spec)
		    (if (and (pair? (cdr spec)) (pair? (cddr spec)))
			(walk-forms (cddr spec) inner)))
		  specs)
	(if (pair? (cddr items))
	    (begin
	      (if (list-node? (caddr items))
		  (walk-forms (node-items (caddr items)) inner))
	      (walk-forms (cdddr items) inner)))))
  #f)

;;; (let-values (((formals) value) ...) body ...), and let*-values.
(define (walk-let-values node items scope)
  (walk-values-form node items scope #f))

(define (walk-let*-values node items scope)
  (walk-values-form node items scope #t))

(define (walk-values-form node items scope sequential?)
  (if (and (pair? (cdr items)) (list-node? (cadr items)))
      (let loop ((specs (node-items (cadr items)))
		 (outer scope)
		 (inner (inner-scope scope)))
	(if (pair? specs)
	    (let ((spec (car specs)))
	      (if (and (list-node? spec) (pair? (node-items spec)))
		  (begin
		    (walk-forms (cdr (node-items spec)) (if sequential? inner outer))
		    (for-each-formal (lambda (name) (define! name 'variable node inner #f))
				     (car (node-items spec)))))
	      (if sequential?
		  (loop (cdr specs) inner (inner-scope inner))
		  (loop (cdr specs) outer inner)))
	    (begin
	      (note-region! (node-end (cadr items)) (form-end node) inner)
	      (walk-body (cddr items) inner))))
      #f))

;;; (receive formals expression body ...)
(define (walk-receive node items scope)
  (if (and (pair? (cdr items)) (pair? (cddr items)))
      (begin
	(walk (caddr items) scope)
	(let ((inner (inner-scope scope)))
	  (for-each-formal (lambda (name) (define! name 'variable node inner #f))
			   (cadr items))
	  (note-region! (node-end (caddr items)) (form-end node) inner)
	  (walk-body (cdddr items) inner)))
      #f))

(define (walk-define-values node items scope)
  node
  (if (pair? (cdr items))
      (begin
	(for-each-formal (lambda (name)
			   (let ((binding (own-binding (node-datum name) scope)))
			     (if binding (note-meaning! name binding))))
			 (cadr items))
	(walk-forms (cddr items) scope)))
  #f)

;;; fluid-let and parameterize: ((place value) ...) body ...
(define (walk-fluid-let node items scope)
  (if (pair? (cdr items))
      (begin
	(if (list-node? (cadr items))
	    (for-each (lambda (spec)
			(if (list-node? spec) (walk-forms (node-items spec) scope)))
		      (node-items (cadr items))))
	(let ((inner (inner-scope scope)))
	  (note-region! (node-end (cadr items)) (form-end node) inner)
	  (walk-body (cddr items) inner)))
      #f))

(define (walk-if node items scope)
  node
  (walk-forms (cdr items) scope)
  #f)

(define (walk-begin node items scope)
  node
  (if scope
      (walk-forms (cdr items) scope)
      (walk-forms (cdr items) #f)))

(define (walk-operands node items scope)	;when, unless, and, or, ...
  node
  (walk-forms (cdr items) scope)
  #f)

(define (named? node name)
  (and (symbol-node? node) (eq? (node-datum node) name)))

;;; A cond or case clause's expressions after its test: maybe => f.
(define (walk-clause-body nodes scope)
  (if (and (pair? nodes) (named? (car nodes) '=>))
      (walk-forms (cdr nodes) scope)
      (walk-forms nodes scope)))

(define (walk-cond-clauses clauses scope)
  (for-each (lambda (clause)
	      (if (and (list-node? clause) (pair? (node-items clause)))
		  (let ((items (node-items clause)))
		    (if (not (and (named? (car items) 'else) (not (lookup 'else scope))))
			(walk (car items) scope))
		    (walk-clause-body (cdr items) scope))))
	    clauses))

(define (walk-cond node items scope)
  node
  (walk-cond-clauses (cdr items) scope)
  #f)

(define (walk-case node items scope)
  node
  (if (pair? (cdr items))
      (begin
	(walk (cadr items) scope)
	(for-each (lambda (clause)
		    (if (and (list-node? clause) (pair? (node-items clause)))
			(walk-clause-body (cdr (node-items clause)) scope)))
		  (cddr items))))
  #f)

;;; (guard (var clause ...) body ...)
(define (walk-guard node items scope)
  (if (pair? (cdr items))
      (let ((spec (cadr items))
	    (inner (inner-scope scope)))
	(if (and (list-node? spec) (pair? (node-items spec)) (symbol-node? (car (node-items spec))))
	    (begin
	      (define! (car (node-items spec)) 'variable node inner #f)
	      (note-region! (node-start spec) (node-end spec) inner)
	      (walk-cond-clauses (cdr (node-items spec)) inner)))
	(walk-body (cddr items) (inner-scope scope))))
  #f)

(define (walk-define-record-type node items scope)
  ;; The names were bound by collect-definitions!; note where they are.
  (for-each (lambda (item)
	      (let loop ((item item))
		(cond ((symbol-node? item)
		       (let ((binding (own-binding (node-datum item) scope)))
			 (if (and binding (eq? (binding-form binding) node))
			     (note-meaning! item binding))))
		      ((list-node? item) (for-each loop (node-items item))))))
	    (cdr items))
  #f)

(define (walk-define-structure node items scope)
  node items scope
  #f)

(define (walk-define-syntax node items scope)
  node
  (if (and (pair? (cdr items)) (symbol-node? (cadr items)))
      (let ((binding (own-binding (node-datum (cadr items)) scope)))
	(if binding (note-meaning! (cadr items) binding))))
  #f)

(define (walk-let-syntax node items scope)
  (if (pair? (cdr items))
      (let ((inner (inner-scope scope)))
	(for-each (lambda (spec) (define! (car spec) 'macro node inner))
		  (binding-specs (cadr items)))
	(note-region! (node-end (cadr items)) (form-end node) inner)
	(walk-body (cddr items) inner))
      #f))

(define (walk-nothing node items scope) node items scope #f)

(define (walk-access node items scope)	;(access name environment)
  node
  (if (and (pair? (cdr items)) (pair? (cddr items)))
      (walk-forms (cddr items) scope))
  #f)

(define (walk-local-declare node items scope)
  node
  (if (pair? (cdr items))
      (walk-body (cddr items) (inner-scope scope))
      #f))

(define (walk-cond-expand node items scope)
  node
  (without-reports
   (lambda ()
     (for-each (lambda (clause)
		 (if (list-node? clause)
		     (walk-forms (cdr (node-items clause)) scope)))
	       (cdr items))))
  #f)

(define (walk-define-coordinates node items scope)
  node
  (if (pair? (cdr items))
      (begin
	(for-each (lambda (name)
		    (let ((binding (own-binding (node-datum name) scope)))
		      (if binding (note-meaning! name binding))))
		  (coordinate-names (cadr items)))
	(walk-forms (cddr items) scope)))
  #f)

;;; (using-coordinates (up x y) R2-rect body ...)
(define (walk-using-coordinates node items scope)
  (if (and (pair? (cdr items)) (pair? (cddr items)))
      (let ((inner (inner-scope scope)))
	(walk (caddr items) scope)
	(for-each (lambda (name) (define-coordinate! name node inner))
		  (coordinate-names (cadr items)))
	(note-region! (node-end (caddr items)) (form-end node) inner)
	(walk-body (cdddr items) inner))
      #f))

;;; By name: they count only where the name is a macro of the environment
;;; that the file does not rebind.
(define special-forms
  `((quote . ,walk-quote)
    (quasiquote . ,walk-quasiquote-form)
    (lambda . ,walk-lambda)
    (named-lambda . ,walk-named-lambda)
    (case-lambda . ,walk-case-lambda)
    (define . ,walk-define)
    (define-integrable . ,walk-define)
    (set! . ,walk-set!)
    (let . ,walk-let)
    (let* . ,walk-let*)
    (letrec . ,walk-letrec)
    (letrec* . ,walk-letrec)
    (do . ,walk-do)
    (let-values . ,walk-let-values)
    (let*-values . ,walk-let*-values)
    (receive . ,walk-receive)
    (define-values . ,walk-define-values)
    (fluid-let . ,walk-fluid-let)
    (parameterize . ,walk-fluid-let)
    (if . ,walk-if)
    (begin . ,walk-begin)
    (when . ,walk-operands)
    (unless . ,walk-operands)
    (and . ,walk-operands)
    (or . ,walk-operands)
    (delay . ,walk-operands)
    (delay-force . ,walk-operands)
    (make-promise . ,walk-operands)
    (cons-stream . ,walk-operands)
    (assert . ,walk-operands)
    (begin0 . ,walk-operands)
    (cond . ,walk-cond)
    (case . ,walk-case)
    (guard . ,walk-guard)
    (define-record-type . ,walk-define-record-type)
    (define-structure . ,walk-define-structure)
    (define-syntax . ,walk-define-syntax)
    (let-syntax . ,walk-let-syntax)
    (let*-syntax . ,walk-let-syntax)
    (letrec-syntax . ,walk-let-syntax)
    (syntax-rules . ,walk-nothing)
    (er-macro-transformer . ,walk-nothing)
    (rsc-macro-transformer . ,walk-nothing)
    (sc-macro-transformer . ,walk-nothing)
    (the-environment . ,walk-nothing)
    (declare . ,walk-nothing)
    (include . ,walk-nothing)
    (include-ci . ,walk-nothing)
    (access . ,walk-access)
    (local-declare . ,walk-local-declare)
    (cond-expand . ,walk-cond-expand)
    (define-coordinates . ,walk-define-coordinates)
    (using-coordinates . ,walk-using-coordinates)))

;;;; Diagnostics

;;; ((start end severity message) ...), by offsets, in order.
(define (check-diagnostics check)
  (fluid-let ((the-check check))
    (sort (append (map (lambda (error) (list (car error) (cadr error) 'error (caddr error)))
		       (parsed-errors (check-parsed check)))
		  (arity-diagnostics check)
		  (unbound-diagnostics check))
	  (lambda (a b) (< (car a) (car b))))))

(define (arity-diagnostics check)
  (filter-map
   (lambda (call)
     (let* ((node (car call))
	    (procedure (shape-procedure (cdr call)))
	    (arity (and procedure (proc-shape-arity procedure)))
	    (operands (cdr (node-items node)))
	    (given (length operands)))
       (and arity
	    (or (< given (car arity))
		(and (cdr arity) (> given (cdr arity))))
	    ;; A call not yet closed is being typed: too few is no news.
	    (or (node-closed? node) (and (cdr arity) (> given (cdr arity))))
	    (let ((message
		   (string-append (operator-text (car (node-items node)))
				  " takes " (arity-phrase arity) "; "
				  (number->string given) " given")))
	      (if (< given (car arity))
		  (let ((operator (car (node-items node))))
		    (list (node-start operator) (node-end operator) 'error message))
		  (let ((surplus (list-tail operands (cdr arity))))
		    (list (node-start (car surplus))
			  (node-end (last surplus))
			  'error message)))))))
   (reverse (check-calls check))))

(define (operator-text node)
  (let ((text (parsed-text (check-parsed the-check))))
    (if (symbol-node? node)
	(substring text (node-start node) (node-end node))
	(let ((string (substring text (node-start node) (node-end node))))
	  (if (and (<= (string-length string) 40)
		   (not (string-search-forward "\n" string 0)))
	      string
	      "this procedure")))))

;;; NODE's name as the text writes it, in one short line.
(define (name-text node)
  (let* ((text (parsed-text (check-parsed the-check)))
	 (string (substring text (node-start node) (node-end node)))
	 (nl (string-search-forward "\n" string 0)))
    (if (or nl (> (string-length string) 40))
	(string-append (string-head string (min 30 (or nl 30))) "...")
	string)))

(define (arity-phrase arity)
  (let ((low (car arity))
	(high (cdr arity)))
    (define (arguments n)
      (cond ((= n 0) "no arguments")
	    ((= n 1) "1 argument")
	    (else (string-append (number->string n) " arguments"))))
    (cond ((not high) (string-append "at least " (arguments low)))
	  ((= low high) (arguments low))
	  ((= high (+ low 1))
	   (string-append (number->string low) " or " (arguments high)))
	  (else (string-append (number->string low) " to " (arguments high))))))

(define (unbound-diagnostics check)
  (if (check-uncertain? check)
      '()
      (let ((maybe (check-maybe-defined check))
	    (suggested 0))
	(filter-map
	 (lambda (node)
	   (let ((name (node-datum node)))
	     (and (not (hash-table-ref/default maybe name #f))
		  (not (hash-table-ref/default (check-top check) name #f))
		  (let ((suggestions
			 (if (< suggested 5)
			     (begin
			       (set! suggested (+ suggested 1))
			       (name-suggestions name node))
			     '())))
		    (list (node-start node) (node-end node) 'warning
			  (string-append
			   (name-text node) " is not defined"
			   (if (pair? suggestions)
			       (string-append "; did you mean "
					      (names-phrase suggestions) "?")
			       "")))))))
	 (reverse (check-unbound check))))))

;;; The names a few typing slips from NAME, as the REPL suggests them:
;;; those of the environment, the file's, and those in scope at NODE.
(define (name-suggestions name node)
  (let* ((string (symbol->string name))
	 (environment (check-environment the-check))
	 (global-names (environment-names environment))
	 (global
	  (or (hash-table-ref/default environment-suggestions string #f)
	      (let ((names (close-names string global-names)))
		(hash-table-set! environment-suggestions string names)
		names)))
	 (local (close-names string
			     (with-letter-counts
			      (map symbol->string
				   (scope-names-at the-check (node-start node))))))
	 (names (delete-duplicates (append local global) string=?)))
    (list-head names (min 3 (length names)))))

;;; As the REPL's close-names (command-line.scm), which compares every
;;; name: here only those whose letters differ in few places are.  An edit
;;; changes a count of the letters by at most 2 in all.  CANDIDATES are
;;; ((name . letter-counts) ...).
(define (close-names string candidates)
  (let* ((n (string-length string))
	 (limit (cond ((< n 3) 0) ((< n 6) 1) (else (min 3 (quotient n 3)))))
	 (counts (letter-counts string)))
    (if (= limit 0)
	'()
	(map cdr
	     (sort (filter-map
		    (lambda (candidate)
		      (let ((name (car candidate)))
			(and (<= (abs (- (string-length name) n)) limit)
			     (not (string=? name string))
			     (<= (counts-distance counts (cdr candidate) (* 2 limit))
				 (* 2 limit))
			     (let ((d (edit-distance string name limit)))
			       (and d (cons d name))))))
		    candidates)
		   (lambda (a b)
		     (or (< (car a) (car b))
			 (and (= (car a) (car b)) (string<? (cdr a) (cdr b))))))))))

(define (with-letter-counts names)
  (map (lambda (name) (cons name (letter-counts name))) names))

(define (letter-counts string)
  (let ((counts (make-bytevector 32 0)))
    (string-for-each
     (lambda (c)
       (let ((k (fix:and (char->integer (char-downcase c)) 31)))
	 (bytevector-u8-set! counts k (min 255 (+ 1 (bytevector-u8-ref counts k))))))
     string)
    counts))

(define (counts-distance a b limit)	;more than LIMIT stops early
  (let loop ((k 0) (d 0))
    (if (or (= k 32) (> d limit))
	d
	(loop (+ k 1)
	      (+ d (abs (- (bytevector-u8-ref a k) (bytevector-u8-ref b k))))))))

(define edit-distance (access edit-distance (->environment '(runtime command-line))))
(define names-phrase (access names-phrase (->environment '(runtime command-line))))

;;; The names bound in ENVIRONMENT and its ancestors, as strings with
;;; their letter counts, and the suggestions made from them: kept while the environment has the same
;;; number of names of its own.
(define (environment-names environment)
  (if (not environment)
      '()
      (let ((stamp (length (environment-bound-names environment))))
	(if (not (and (eq? environment (car environment-names-cache))
		      (eqv? stamp (cadr environment-names-cache))))
	    (begin
	      (hash-table-clear! environment-suggestions)
	      (set! environment-names-cache
		    (list environment
			  stamp
			  (let loop ((environment environment) (names '()))
			    (let ((names (fold (lambda (name names)
						 (if (symbol? name)
						     (let ((string (symbol->string name)))
						       (cons (cons string (letter-counts string))
							     names))
						     names))
					       names
					       (environment-bound-names environment))))
			      (if (environment-has-parent? environment)
				  (loop (environment-parent environment) names)
				  names)))))))
	(caddr environment-names-cache))))

(define environment-names-cache (list #f #f '()))
(define environment-suggestions (make-equal-hash-table))

;;;; Questions about a text

;;; The symbol node at OFFSET, or just before it.
(define (check-symbol-at check offset)
  (let ((symbols (parsed-symbols (check-parsed check))))
    (let loop ((low 0) (high (- (vector-length symbols) 1)) (found #f))
      (if (> low high)
	  (and found
	       (<= (node-start found) offset (node-end found))
	       found)
	  (let* ((middle (quotient (+ low high) 2))
		 (node (vector-ref symbols middle)))
	    (if (<= (node-start node) offset)
		(loop (+ middle 1) high node)
		(loop low (- middle 1) found)))))))

;;; What the symbol NODE refers to: a binding, global, or #f (data).
(define (check-meaning check node)
  (hash-table-ref/default (check-meanings check) node #f))

;;; The innermost scope at OFFSET.
(define (scope-at check offset)
  (let loop ((regions (check-regions check)) (best #f))
    (if (pair? regions)
	(let ((region (car regions)))
	  (loop (cdr regions)
		(if (and (<= (car region) offset)
			 (<= offset (cadr region))
			 (or (not best)
			     (> (car region) (car best))
			     (and (= (car region) (car best))
				  (> (scope-depth (caddr region))
				     (scope-depth (caddr best))))))
		    region
		    best)))
	(and best (caddr best)))))

(define (scope-depth scope)
  (if scope (+ 1 (scope-depth (scope-parent scope))) 0))

;;; The names that the text binds and are seen at OFFSET, innermost first.
(define (scope-names-at check offset)
  (map car (scope-bindings-at check offset)))

(define (scope-bindings-at check offset)	;((name . binding) ...)
  (let loop ((scope (scope-at check offset)) (found '()))
    (if scope
	(loop (scope-parent scope)
	      (append found
		      (filter (lambda (entry) (not (assq (car entry) found)))
			      (scope-bindings scope))))
	(append found
		(filter (lambda (entry) (not (assq (car entry) found)))
			(hash-table->alist (check-top check)))))))

;;; The symbol nodes that refer to the top-level NAME (defined in the
;;; text or not), in order.
(define (check-top-references check name)
  (let ((top (hash-table-ref/default (check-top check) name #f)))
    (sort (filter (lambda (node)
		    (and (eq? (node-datum node) name)
			 (let ((meaning (check-meaning check node)))
			   (or (eq? meaning 'global)
			       (and top (eq? meaning top))))))
		  (vector->list (parsed-symbols (check-parsed check))))
	  (lambda (a b) (< (node-start a) (node-start b))))))

(define (check-position check offset)
  (offset->position (check-parsed check) offset))

(define (check-offset check line column)
  (position->offset (check-parsed check) line column))

(define (check-text-string check)
  (parsed-text (check-parsed check)))

;;; The top-level definitions: ((name-node kind form) ...), in order.
(define (file-definitions parsed)
  (let ((check (make-check parsed #f #f #f
			   (make-strong-eqv-hash-table) (make-strong-eqv-hash-table)
			   (make-strong-eqv-hash-table) (make-strong-eqv-hash-table)
			   (make-strong-eqv-hash-table) '() '() '() 0 #f '())))
    (fluid-let ((the-check check))
      (collect-definitions! (parsed-forms parsed) #f))
    (reverse (check-definitions check))))

;;; How the top-level definition FORM of NAME-NODE in TEXT is called:
;;; (arity . header), each #f if it is not a procedure's.  The arity is
;;; as for-each-formal gives it; the header, "(name a b)", as the text
;;; spells it.  Of a curried definition, (define ((f a) b) ...), those
;;; of (f a).
(define (definition-signature text name-node form)
  (or (and (list-node? form)
	   (let ((items (node-items form)))
	     (and (pair? items)
		  (pair? (cdr items))
		  (let ((target (let loop ((target (cadr items)))
				  (if (and (list-node? target)
					   (pair? (node-items target))
					   (list-node? (car (node-items target))))
				      (loop (car (node-items target)))
				      target))))
		    (cond ((and (list-node? target)
				(pair? (node-items target))
				(eq? (car (node-items target)) name-node))
			   (cons (for-each-formal
				  (lambda (node) node)
				  (make-node 'list 0 0 (node-datum target)
					     (cdr (node-items target)) #t))
				 (one-line (node-text text target))))
			  ((and (eq? target name-node)
				(pair? (cddr items))
				(list-node? (caddr items)))
			   (let ((value (node-items (caddr items))))
			     (and (pair? value)
				  (named? (car value) 'lambda)
				  (pair? (cdr value))
				  (let ((formals (cadr value)))
				    (cons (for-each-formal (lambda (node) node) formals)
					  (lambda-header text name-node formals))))))
			  (else #f))))))
      '(#f . #f)))

;;; "(name a b)" for (define name (lambda (a b) ...)).
(define (lambda-header text name-node formals)
  (string-append "(" (symbol->string (node-datum name-node))
		 (let ((s (node-text text formals)))
		   (cond ((not (list-node? formals)) (string-append " . " s ")"))
			 ((> (string-length s) 2)
			  (string-append " " (substring s 1 (string-length s))))
			 (else ")")))))

(define (node-text text node)
  (substring text (node-start node) (node-end node)))

(define (one-line string)
  (decorated-string-append "" " " ""
			   (burst-string string char-whitespace? #t)))

;;;; What other editors call

(define (ide-file-symbols text)
  (let ((parsed (parse-text text)))
    (map (lambda (definition)
	   (let ((node (car definition))
		 (form (caddr definition)))
	     (let ((start (offset->position parsed (node-start form)))
		   (end (offset->position parsed (node-end form))))
	       (list (symbol->string (node-datum node))
		     (cadr definition)
		     (car start) (cdr start) (car end) (cdr end)))))
	 (file-definitions parsed))))

(define (ide-diagnostics text environment)
  (let ((check (check-text text environment)))
    (map (lambda (diagnostic)
	   (let ((start (check-position check (car diagnostic)))
		 (end (check-position check (cadr diagnostic))))
	     (list (car start) (cdr start) (car end) (cdr end)
		   (caddr diagnostic) (cadddr diagnostic))))
	 (check-diagnostics check))))
