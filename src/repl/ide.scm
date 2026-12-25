;;;; What editors ask of Scheme: definitions, arglists, documentation
;;;
;;; The core shared by the editors' servers: swank.scm (SLIME), slynk
;;; (SLY) and lsp.scm (the language server).  install.scm loads this,
;;; after ide-system.scm (the little that differs between Windows and
;;; macOS: ide-library-files, ide-cache-directory, ide-file-read-only!,
;;; ide-file-writable!, ide-file-name=? and ide-true-name), into an
;;; environment of its own, and defines these globally:
;;;
;;; (ide-definitions symbol env)   => ((file line column) ...)
;;; (ide-definition-texts symbol env) => ((file line column text) ...)
;;; (ide-source-text file)         => string, or #f
;;; (ide-arglist symbol env quick?) => "(name a b #!optional c)", or #f
;;; (ide-documentation symbol env) => string, or #f
;;; (ide-documentation-parts symbol env)
;;;                                => (arglist sentence location comment code), or #f
;;; (ide-completions prefix env)   => sorted list of strings
;;; (ide-apropos string env)       => ((name . kind) ...)
;;; (ide-frame-location frame)     => (file line column), or #f
;;; (ide-note-file! file)          the definitions in FILE are found too
;;; (ide-references symbol env calls?) => ((file line column caller) ...)
;;; (ide-arity-text arity)         => "2 or 3 arguments", or #f
;;; (ide-definer symbol)           => name, syntax, names or #f (how it defines)
;;;
;;; Lines and columns count from 0, columns in characters; a file is an
;;; absolute namestring of a file that exists, as ide-true-name writes it
;;; (on Windows with C: and backslashes, each part in its own case).
;;; SYMBOL may be a string, ENV anything ->environment takes (#f or left
;;; out: the REPL's).  KIND is procedure, macro or variable.  None of
;;; these signals an error.
;;;
;;; Definitions are found in three places:
;;; - the files loaded since Scheme started: `load' is wrapped to note
;;;   each source file it reads (or the .scm next to the .com it reads),
;;;   and a file's top-level definitions are read again when it changes;
;;; - the runtime's sources and scmutils', which the library carries
;;;   (ide-library-files; on Windows runtime-sources.fasl, made by
;;;   src/bands/all-band.scm, and scmutils-sources.fasl): a definition
;;;   in them is in a copy written when it is asked for, read-only, in
;;;   the cache folder of ide-system.scm, so that editors open it as any
;;;   file;
;;; - (source-location object), if that is defined: where the reader saw
;;;   a procedure or expression.
;;; A definition is a top-level form (or one in a top-level begin) whose
;;; operator is define or one of its kin, below; its position is where
;;; the form starts.

(declare (usual-integrations))

;;;; Small things

(define (safely thunk default)		;THUNK's value, or DEFAULT on an error
  (call-with-current-continuation
    (lambda (k)
      (bind-condition-handler (list condition-type:error)
	  (lambda (condition) condition (k default))
	thunk))))

(define (->symbol name)
  (if (string? name) (string->symbol name) name))

(define (->env env)
  (if (or (default-object? env) (not env))
      (nearest-repl/environment)
      (->environment env)))

(define (global name)			;its value, or #f if it has none
  (and (environment-bound? system-global-environment name)
       (environment-assigned? system-global-environment name)
       (environment-lookup system-global-environment name)))

(define (package-value package name)	;of a runtime package
  (safely (lambda () (environment-lookup (->environment package) name)) #f))

(define (value-of symbol env)		;SYMBOL's value in ENV, or #f
  (and (eq? 'normal (environment-reference-type env symbol))
       (environment-lookup env symbol)))

(define (kind-of symbol env)		;procedure, macro, variable or #f
  (case (environment-reference-type env symbol)
    ((macro) 'macro)
    ((normal)
     (if (procedure? (environment-lookup env symbol)) 'procedure 'variable))
    ((unassigned) 'variable)
    (else #f)))

(define (file-text pathname)		;UTF-8, or else Latin-1
  (let ((bytes (call-with-port (open-binary-input-file pathname)
		 (lambda (port)
		   (read-bytevector (file-length pathname) port)))))
    (cond ((not (bytevector? bytes)) "")
	  ((safely (lambda () (utf8->string bytes)) #f))
	  (else (iso8859-1->string bytes)))))

(define (ide-source-text file)
  (safely (lambda ()
	    (let ((pathname (merge-pathnames file)))
	      (and (file-regular? pathname)
		   (file-text pathname))))
	  #f))

;;; Where the lines of TEXT start, and which line an index is on.
(define (line-starts text)
  (let loop ((i 0) (starts (list 0)))
    (let ((nl (string-search-forward "\n" text i)))
      (if nl
	  (loop (+ nl 1) (cons (+ nl 1) starts))
	  (list->vector (reverse! starts))))))

(define (index-line starts i)
  (let loop ((low 0) (high (- (vector-length starts) 1)))
    (if (< low high)
	(let ((middle (quotient (+ low high 1) 2)))
	  (if (<= (vector-ref starts middle) i)
	      (loop middle high)
	      (loop low (- middle 1))))
	low)))

;;;; The top-level definitions in a text

;;; The forms that define names, and how: NAME, the form's second element
;;; is the name it defines, or a list whose first element (or its first,
;;; ...) is, as in (define ((f a) b) ...); SYNTAX, the same for a macro;
;;; NAMES, it defines several, found from the whole form, read.
;;; ide-check.scm finds definitions by this list too (ide-definer).
(define definers
  '((define . name) (define-integrable . name) (define-inline . name)
    (define-deferred . name) (define-constant . name) (define-generic . name)
    (define-syntax . syntax) (define-macro . syntax) (define-syntax-rule . syntax)
    (define-record-type . names) (define-structure . names)
    (define-values . names) (define-values-deferred . names)
    (define-primitives . names) (define-guarantee . names)
    (define-coordinates . names)))

(define (ide-definer symbol)		;name, syntax, names or #f
  (let ((entry (assq symbol definers)))
    (and entry (cdr entry))))

;;; ((name start end) ...): the definitions in TEXT, in order; START and
;;; END are where the form begins and ends.
(define (scan-definitions text)
  (let ((n (string-length text))
	(found '()))

    (define (delimiter? c)
      (or (char-whitespace? c)
	  (memv c '(#\( #\) #\[ #\] #\" #\;))))

    (define (skip-atmosphere i end)	;whitespace and comments
      (if (< i end)
	  (let ((c (string-ref text i)))
	    (cond ((char-whitespace? c) (skip-atmosphere (+ i 1) end))
		  ((char=? c #\;)
		   (let ((nl (string-search-forward "\n" text i)))
		     (if (and nl (< nl end)) (skip-atmosphere (+ nl 1) end) end)))
		  ((and (char=? c #\#) (< (+ i 1) end))
		   (case (string-ref text (+ i 1))
		     ((#\|) (skip-atmosphere (block-comment-end (+ i 2) end) end))
		     ((#\;) (skip-atmosphere
			     (skip-datum (skip-atmosphere (+ i 2) end) end)
			     end))
		     (else i)))
		  (else i)))
	  end))

    (define (block-comment-end i end)	;just after the |# that closes it
      (let loop ((i i) (depth 1))
	(cond ((>= (+ i 1) end) end)
	      ((and (char=? (string-ref text i) #\|)
		    (char=? (string-ref text (+ i 1)) #\#))
	       (if (= depth 1) (+ i 2) (loop (+ i 2) (- depth 1))))
	      ((and (char=? (string-ref text i) #\#)
		    (char=? (string-ref text (+ i 1)) #\|))
	       (loop (+ i 2) (+ depth 1)))
	      (else (loop (+ i 1) depth)))))

    (define (quoted-end i end quote)	;after the closing QUOTE
      (let loop ((i i))
	(cond ((>= i end) end)
	      ((char=? (string-ref text i) #\\) (loop (+ i 2)))
	      ((char=? (string-ref text i) quote) (+ i 1))
	      (else (loop (+ i 1))))))

    (define (atom-end i end)
      (let loop ((i i))
	(cond ((>= i end) end)
	      ((char=? (string-ref text i) #\|)
	       (loop (quoted-end (+ i 1) end #\|)))
	      ((delimiter? (string-ref text i)) i)
	      (else (loop (+ i 1))))))

    (define (skip-datum i end)		;just after the datum at I
      (if (>= i end)
	  end
	  (let ((c (string-ref text i)))
	    (cond ((memv c '(#\( #\[))
		   (let loop ((j (skip-atmosphere (+ i 1) end)))
		     (cond ((>= j end) end)
			   ((memv (string-ref text j) '(#\) #\])) (+ j 1))
			   (else
			    (loop (skip-atmosphere (skip-datum j end) end))))))
		  ((memv c '(#\) #\])) (+ i 1))
		  ((char=? c #\") (quoted-end (+ i 1) end #\"))
		  ((memv c '(#\' #\`))
		   (skip-datum (skip-atmosphere (+ i 1) end) end))
		  ((char=? c #\,)
		   (let ((j (if (and (< (+ i 1) end)
				     (char=? (string-ref text (+ i 1)) #\@))
				(+ i 2)
				(+ i 1))))
		     (skip-datum (skip-atmosphere j end) end)))
		  ((char=? c #\#)
		   (cond ((>= (+ i 1) end) end)
			 ((char=? (string-ref text (+ i 1)) #\\)
			  (atom-end (min end (+ i 3)) end))
			 ((char=? (string-ref text (+ i 1)) #\()
			  (skip-datum (+ i 1) end))
			 (else
			  (let ((j (atom-end (+ i 1) end)))
			    (if (and (< j end) (char=? (string-ref text j) #\())
				(skip-datum j end) ;#u8(...)
				(max j (+ i 1)))))))
		  (else (max (atom-end i end) (+ i 1)))))))

    (define (symbol-at i end)		;the symbol whose text starts at I, or #f
      (let ((j (atom-end i end)))
	(and (< i j)
	     (let ((s (substring text i j)))
	       (cond ((string->number s) #f)
		     ((char=? (string-ref s 0) #\#) #f)
		     ((or (string-search-forward "|" s 0)
			  (string-search-forward "\\" s 0))
		      (let ((datum (safely (lambda () (read (open-input-string s)))
					   #f)))
			(and (symbol? datum) datum)))
		     (else (string->symbol s)))))))

    (define (form-end i end)		;of the list at I: skip-datum, but quicker
      (let loop ((i (+ i 1)) (depth 1))
	(if (< i end)
	    (let ((c (string-ref text i)))
	      (cond ((or (char=? c #\() (char=? c #\[)) (loop (+ i 1) (+ depth 1)))
		    ((or (char=? c #\)) (char=? c #\]))
		     (if (= depth 1) (+ i 1) (loop (+ i 1) (- depth 1))))
		    ((char=? c #\") (loop (quoted-end (+ i 1) end #\") depth))
		    ((char=? c #\;)
		     (let ((nl (string-search-forward "\n" text i)))
		       (if (and nl (< nl end)) (loop (+ nl 1) depth) end)))
		    ((char=? c #\|) (loop (quoted-end (+ i 1) end #\|) depth))
		    ((and (char=? c #\#) (< (+ i 1) end))
		     (case (string-ref text (+ i 1))
		       ((#\|) (loop (block-comment-end (+ i 2) end) depth))
		       ((#\\) (loop (+ i 3) depth))
		       (else (loop (+ i 1) depth))))
		    (else (loop (+ i 1) depth))))
	    end)))

    (define (scan-forms i end)
      (let loop ((i (skip-atmosphere i end)))
	(if (< i end)
	    (let ((j (if (char=? (string-ref text i) #\()
			 (form-end i end)
			 (skip-datum i end))))
	      (if (char=? (string-ref text i) #\()
		  (scan-form i j))
	      (loop (skip-atmosphere j end))))))

    (define (scan-form start end)
      (let* ((h (skip-atmosphere (+ start 1) end))
	     (head (symbol-at h end)))
	(cond ((not head))
	      ((eq? head 'begin)
	       (scan-forms (atom-end h end)
			   (if (char=? (string-ref text (- end 1)) #\))
			       (- end 1)
			       end)))
	      ((memq (ide-definer head) '(name syntax))
	       (let ((name (let descend ((i (skip-atmosphere (atom-end h end) end)))
			     (cond ((>= i end) #f)
				   ((char=? (string-ref text i) #\()
				    (descend (skip-atmosphere (+ i 1) end)))
				   (else (symbol-at i end))))))
		 (if name (note! name start end))))
	      ((eq? (ide-definer head) 'names)
	       (for-each (lambda (name) (note! name start end))
			 (form-names
			  (safely (lambda ()
				    (read (open-input-string
					   (substring text start end))))
				  #f)))))))

    (define (note! name start end)
      (set! found (cons (list name start end) found)))

    (scan-forms 0 n)
    (reverse! found)))

;;; The names that FORM, of a definer of NAMES, defines.
(define (form-names form)
  (define (symbols formals)		;(a b . c) -> (a b c)
    (let loop ((formals formals))
      (cond ((symbol? formals) (list formals))
	    ((pair? formals)
	     (if (symbol? (car formals))
		 (cons (car formals) (loop (cdr formals)))
		 (loop (cdr formals))))
	    (else '()))))
  (define (name-of x) (if (pair? x) (car x) x))
  (if (and (list? form) (>= (length form) 2))
      (let ((operands (cdr form)))
	(case (car form)
	  ((define-values define-values-deferred) (symbols (car operands)))
	  ((define-primitives)
	   (filter symbol? (map name-of operands)))
	  ((define-guarantee)
	   (if (symbol? (car operands))
	       (list (symbol 'guarantee- (car operands))
		     (symbol 'error:not- (car operands)))
	       '()))
	  ((define-record-type) (record-type-names operands))
	  ((define-structure) (structure-names operands))
	  ((define-coordinates) (coordinate-names (car operands)))
	  (else '())))
      '()))

;;; scmutils' (define-coordinates (up x y) R2-rect) defines x, y, d/dx,
;;; d/dy, dx and dy.
(define (coordinate-names prototype)
  (cond ((symbol? prototype)
	 (list prototype (symbol 'd/d prototype) (symbol 'd prototype)))
	((and (pair? prototype) (memq (car prototype) '(up down)))
	 (append-map coordinate-names (cdr prototype)))
	(else '())))

(define (record-type-names operands)
  ;; type (constructor field ...) predicate (field accessor modifier) ...
  (let ((type (car operands)))
    (filter symbol?
	    (append (list (if (pair? type) (car type) type))
		    (if (pair? (cdr operands))
			(let ((constructor (cadr operands)))
			  (list (if (pair? constructor) (car constructor) constructor)))
			'())
		    (if (and (pair? (cdr operands)) (pair? (cddr operands)))
			(list (caddr operands))
			'())
		    (if (and (pair? (cdr operands)) (pair? (cddr operands)))
			(append-map (lambda (field)
				      (if (and (pair? field) (list? field))
					  (cdr field)
					  '()))
				    (cdddr operands))
			'())))))

(define (structure-names operands)
  ;; name or (name option ...), then the fields, each FIELD or (FIELD ...)
  (let* ((head (car operands))
	 (name (if (pair? head) (car head) head))
	 (options (if (pair? head) (cdr head) '()))
	 (option (lambda (key)		;(key value ...) or #f
		   (find (lambda (o) (and (pair? o) (eq? (car o) key))) options)))
	 (fields (filter symbol?
			 (map (lambda (f) (if (pair? f) (car f) f)) (cdr operands)))))
    (if (not (symbol? name))
	'()
	(let ((prefix
	       (let ((o (option 'conc-name)))
		 (cond ((not o) (string name "-"))
		       ((or (null? (cdr o)) (not (cadr o))) "")
		       (else (string (cadr o))))))
	      (constructors
	       (let ((os (filter (lambda (o)
				   (and (pair? o) (eq? (car o) 'constructor)))
				 options)))
		 (if (null? os)
		     (list (symbol 'make- name))
		     (filter symbol? (map (lambda (o)
					    (and (pair? (cdr o)) (cadr o)))
					  os)))))
	      (predicate
	       (let ((o (option 'predicate)))
		 (cond ((not o) (symbol name '?))
		       ((and (pair? (cdr o)) (symbol? (cadr o))) (cadr o))
		       (else #f)))))
	  (append (list name)
		  constructors
		  (if predicate (list predicate) '())
		  (map (lambda (f) (symbol prefix f)) fields)
		  (map (lambda (f) (symbol 'set- prefix f '!)) fields))))))

;;;; Sources: a file's text and its definitions

(define-record-type source
    (%make-source key get-text get-file text index stamp)
    source?
  (key source-key)			;a file's namestring, or a library name
  (get-text source-get-text)		;() -> its text, or #f
  (get-file source-get-file)		;() -> a namestring for editors, or #f
  (text source-cached-text set-source-text!)
  (index source-cached-index set-source-index!)	;(starts . definitions)
  (stamp source-stamp set-source-stamp!))

(define (make-source key get-text get-file)
  (%make-source key get-text get-file #f #f #f))

(define (source-text source)
  (or (source-cached-text source)
      (let ((text ((source-get-text source))))
	(set-source-text! source text)
	text)))

(define (source-index source)		;(line-starts . definitions), or #f
  (or (source-cached-index source)
      (let ((text (source-text source)))
	(and text
	     (let ((index (cons (line-starts text) (scan-definitions text))))
	       (set-source-index! source index)
	       index)))))

(define (source-definitions source name) ;((name start end) ...)
  (let ((index (source-index source)))
    (if index
	(filter (lambda (d) (eq? (car d) name)) (cdr index))
	'())))

;;; A definition found: in SOURCE, (name start end).
(define-record-type definition
    (make-definition source entry)
    definition?
  (source definition-source)
  (entry definition-entry))

(define (definition-location definition) ;(file line column), or #f
  (let ((file ((source-get-file (definition-source definition)))))
    (and file
	 (let* ((starts (car (source-index (definition-source definition))))
		(start (cadr (definition-entry definition)))
		(line (index-line starts start)))
	   (list file line (- start (vector-ref starts line)))))))

(define (definition-text definition)
  (let ((entry (definition-entry definition)))
    (substring (source-text (definition-source definition))
	       (cadr entry)
	       (caddr entry))))

;;;; The files loaded

(define loaded-files '())		;sources, the last loaded first

(define (file-source pathname)		;PATHNAME's source, made if need be
  (let ((key (->namestring pathname)))
    (or (find (lambda (s) (ide-file-name=? (source-key s) key)) loaded-files)
	(let ((source
	       (make-source key
			    (lambda () (ide-source-text key))
			    (lambda ()
			      (and (file-regular? key) (ide-true-name key))))))
	  (set! loaded-files (cons source loaded-files))
	  source))))

(define (forget-text! source)
  (set-source-text! source #f)
  (set-source-index! source #f))

(define (ide-note-file! file)
  (safely (lambda ()
	    (let ((pathname (pathname-simplify (merge-pathnames file))))
	      (if (file-regular? pathname)
		  (forget-text! (file-source pathname)))))
	  #f)
  unspecific)

;;; The source file that (load NAME) reads, or that the .com or .bin it
;;; reads was compiled from.
(define (loaded-source name)
  (let* ((pathname (pathname-simplify (merge-pathnames name)))
	 (type (pathname-type pathname))
	 (beside (lambda ()
		   (let ((scm (pathname-new-type pathname "scm")))
		     (and (file-regular? scm) scm)))))
    (cond ((and (string? type)
		(member type '("com" "bin" "so") ide-file-name=?))
	   (beside))
	  ((file-regular? pathname) pathname)
	  (else (beside)))))

(define (note-load! name)
  (safely (lambda ()
	    (for-each (lambda (name)
			(let ((source (loaded-source name)))
			  (if source (forget-text! (file-source source)))))
		      (if (list? name) name (list name))))
	  #f))

;;; A loaded file's definitions are read again when the file has changed.
(define (current-file-sources)
  (filter-map (lambda (source)
		(let ((time (safely (lambda ()
				      (file-modification-time (source-key source)))
				    #f)))
		  (and time
		       (begin
			 (if (not (eqv? time (source-stamp source)))
			     (begin
			       (forget-text! source)
			       (set-source-stamp! source time)))
			 source))))
	      loaded-files))

(define (wrap-load!)
  (let ((load (environment-lookup system-global-environment 'load)))
    (environment-assign! system-global-environment 'load
      (named-lambda (load* pathname #!optional environment syntax-table purify?)
	(note-load! pathname)
	(load pathname environment syntax-table purify?)))))

;;;; The sources the library carries

(define-record-type library
    (%make-library name marker active? sources names)
    library?
  (name library-name)			;for ide-library-files; its folder in the cache
  (marker library-marker)		;the directory its compiled files are in
  (active? library-active?)		;() -> whether this band has its code
  (sources library-cached-sources set-library-sources!)
  (names library-cached-names set-library-names!)) ;name -> (source ...)

(define (make-library name marker active?)
  (%make-library name marker active? #f #f))

(define libraries
  (list (make-library "scmutils" "scmutils"
		      (lambda () (global 'user-generic-environment)))
	(make-library "runtime" "runtime"
		      (lambda () #t))))

(define (active-libraries)
  (filter (lambda (library) ((library-active? library))) libraries))

;;; ((key . source) ...), from the library's ((file-name . text) ...).
(define (library-sources library)
  (or (library-cached-sources library)
      (let ((sources
	     (map (lambda (entry)
		    (let* ((key (normalize-key (car entry)))
			   (text (cdr entry))
			   (file #f))
		      (cons key
			    (make-source
			     key
			     (lambda () text)
			     (lambda ()
			       (if (not file)
				   (set! file (cached-file library key text)))
			       file)))))
		  (safely (lambda () (ide-library-files (library-name library)))
			  '()))))
	(set-library-sources! library sources)
	sources)))

(define (library-names library)	;all its files' definitions, read once
  (or (library-cached-names library)
      (let ((table (make-strong-eqv-hash-table)))
	(for-each (lambda (entry)
		    (let ((source (cdr entry)))
		      (for-each (lambda (definition)
				  (hash-table-update!/default table (car definition)
				    (lambda (sources)
				      (if (memq source sources)
					  sources
					  (cons source sources)))
				    '()))
				(cdr (source-index source)))))
		  (library-sources library))
	(set-library-names! library table)
	table)))

(define (normalize-key key)		;file names with / between the parts
  (let ((key (string-copy key)))
    (do ((i 0 (+ i 1)))
	((= i (string-length key)) key)
      (if (char=? (string-ref key i) #\\)
	  (string-set! key i #\/)))))

;;; The library's source for a compiled file of its own, from the
;;; directories that the file's name has after the library's marker.
(define (library-source pathname)
  (let ((directory (pathname-directory pathname))
	(name (pathname-name pathname)))
    (and (pair? directory)
	 (string? name)
	 (any (lambda (library)
		(let ((tail (let loop ((parts (cdr directory)) (tail #f))
			      (cond ((null? parts) tail)
				    ((and (string? (car parts))
					  (ide-file-name=?
					   (car parts)
					   (library-marker library)))
				     (loop (cdr parts) (cdr parts)))
				    (else (loop (cdr parts) tail))))))
		  (and tail
		       (let ((key (apply string-append
					 (append (map (lambda (part)
							(string-append part "/"))
						      tail)
						 (list name ".scm")))))
			 (let ((entry (assoc key (library-sources library)
					     ide-file-name=?)))
			   (and entry (cdr entry)))))))
	      (active-libraries)))))

;;; The cache's copy of KEY, written (read-only) if it is not there or
;;; not the same: its namestring, or #f.
(define (cached-file library key text)
  (safely
   (lambda ()
     (let ((root (ide-cache-directory)))
       (and root
	    (let ((pathname
		   (merge-pathnames (string-append (library-name library) "/" key)
				    (pathname-as-directory root))))
	      (if (not (and (file-regular? pathname)
			    (string=? (file-text pathname) text)))
		  (begin
		    (make-directories (directory-pathname pathname))
		    (if (file-exists? pathname)
			(begin
			  (ide-file-writable! pathname)
			  (delete-file pathname)))
		    (call-with-port (open-binary-output-file pathname)
		      (lambda (port)
			(write-bytevector (string->utf8 text) port)))
		    (ide-file-read-only! pathname)))
	      (ide-true-name (->namestring pathname))))))
   #f))

(define (make-directories directory)
  (if (not (file-directory? directory))
      (let ((file (directory-pathname-as-file directory)))
	(make-directories (directory-pathname file))
	(make-directory file))))

;;; The runtime-sources.fasl of src/bands/all-band.scm, and the
;;; scmutils-sources.fasl of mechanics-band.scm: ((file . text) ...) for
;;; the .scm files in DIRECTORY and its subfolders, each named from
;;; DIRECTORY, sorted by name.
(define (ide-source-files directory)
  (let ((root (pathname-as-directory (merge-pathnames directory))))
    (define (scheme-files directory)
      (append-map (lambda (pathname)
		    (cond ((member (file-namestring pathname) '("." "..")) '())
			  ((let ((type (pathname-type pathname)))
			     (and (string? type) (ide-file-name=? type "scm")))
			   (if (file-regular? pathname) (list pathname) '()))
			  ((file-directory? pathname)
			   (scheme-files (pathname-as-directory pathname)))
			  (else '())))
		  (directory-read directory #f)))
    (sort (map (lambda (pathname)
		 (cons (enough-namestring pathname root) (file-text pathname)))
	       (scheme-files root))
	  (lambda (a b) (string<? (car a) (car b))))))

;;;; Definitions

(define (compiled-file value)		;the debugging file of compiled code
  (and (compiled-procedure? value)
       (safely (lambda ()
		 (call-with-values
		     (lambda () (compiled-entry/filename-and-index value))
		   (lambda (filename . index)
		     index
		     (and filename (merge-pathnames filename)))))
	       #f)))

;;; NAME's definitions, as definition records: in the files loaded, and
;;; in the library's sources.  Compiled code's own file is looked in
;;; first and alone, if it has the definition; a compound procedure
;;; cannot have come from the library.
(define (find-definitions name env)
  (let* ((value (value-of name env))
	 (in (lambda (source)
	       (map (lambda (entry) (make-definition source entry))
		    (source-definitions source name))))
	 (files (append-map in (current-file-sources)))
	 (own (let ((file (compiled-file value)))
		(and file
		     (or (library-source file)
			 (let ((scm (pathname-new-type file "scm")))
			   (and (file-regular? scm)
				(begin
				  (ide-note-file! scm)
				  (file-source scm))))))))
	 (own-definitions (if own (in own) '())))
    (cond ((pair? own-definitions)
	   (append own-definitions
		   (remove (lambda (d) (eq? (definition-source d) own)) files)))
	  ((compound-procedure? value) files)
	  (else
	   (append files
		   (append-map (lambda (library)
				 (append-map in
					     (reverse
					      (hash-table-ref/default
					       (library-names library) name '()))))
			       (active-libraries)))))))

(define (source-locator)		;source-location, if it is defined
  (let ((locate (global 'source-location)))
    (and (procedure? locate)
	 (lambda (object)
	   (let ((location (safely (lambda () (locate object)) #f)))
	     (and (list? location)
		  (= (length location) 3)
		  (string? (car location))
		  (cons (ide-true-name (car location)) (cdr location))))))))

(define (ide-definitions symbol #!optional env)
  (safely
   (lambda ()
     (let* ((name (->symbol symbol))
	    (env (->env env))
	    (value (value-of name env))
	    (locate (source-locator)))
       (delete-duplicates
	(append (if (and locate (procedure? value))
		    (let ((location (locate value)))
		      (if location (list location) '()))
		    '())
		(filter-map definition-location (find-definitions name env)))
	same-line?)))
   '()))

;;; The definitions of ide-definitions that are in the sources, each with
;;; its text, as written: ((file line column text) ...).
(define (ide-definition-texts symbol #!optional env)
  (safely
   (lambda ()
     (delete-duplicates
      (filter-map (lambda (definition)
		    (let ((location (definition-location definition)))
		      (and location
			   (append location (list (definition-text definition))))))
		  (find-definitions (->symbol symbol) (->env env)))
      same-line?))
   '()))

(define (same-line? a b)		;of (file line ...): the first is kept
  (and (equal? (car a) (car b))
       (= (cadr a) (cadr b))))

;;;; Arglists

(define special-form-arglists
  '((define name-or-header . body)
    (define-integrable name-or-header . body)
    (define-syntax name transformer)
    (define-record-type type constructor predicate . fields)
    (define-structure name-and-options . fields)
    (define-values formals expression)
    (lambda parameters . body)
    (named-lambda (name . parameters) . body)
    (let bindings . body)
    (let* bindings . body)
    (letrec bindings . body)
    (letrec* bindings . body)
    (let-values bindings . body)
    (let*-values bindings . body)
    (let-syntax bindings . body)
    (letrec-syntax bindings . body)
    (receive formals expression . body)
    (fluid-let bindings . body)
    (parameterize bindings . body)
    (if test consequent #!optional alternative)
    (cond . clauses)
    (case key . clauses)
    (and . expressions)
    (or . expressions)
    (when test . body)
    (unless test . body)
    (do bindings (test . results) . body)
    (case-lambda . clauses)
    (begin . expressions)
    (set! name value)
    (quote datum)
    (quasiquote template)
    (unquote expression)
    (unquote-splicing expression)
    (delay expression)
    (delay-force expression)
    (make-promise value)
    (cons-stream first rest)
    (syntax-rules literals . rules)
    (er-macro-transformer procedure)
    (rsc-macro-transformer procedure)
    (sc-macro-transformer procedure)
    (guard (variable . clauses) . body)
    (assert expression . messages)
    (the-environment)
    (access name environment)
    (declare . declarations)
    (define-library name . declarations)
    (import . sets)
    (include . files)))

;;; (name . parameters) from what is known of PROCEDURE's code.  An
;;; entity's procedure (map's, for one) gets the entity itself first.
(define (procedure-header name procedure)
  (safely (lambda ()
	    (let ((lambda (procedure-lambda procedure)))
	      (and lambda
		   (let ((parameters (unsyntax-lambda-list lambda)))
		     (cons name
			   (if (and (entity? procedure) (pair? parameters))
			       (cdr parameters)
			       parameters))))))
	  #f))

;;; The header in a definition: (define (f a b) ...) or (define f (lambda
;;; (a b) ...)) gives (f a b), a macro of syntax-rules its first pattern;
;;; (define f g) gives g, whose header is f's.
(define (definition-header definition)
  (let ((name (car (definition-entry definition)))
	(form (safely (lambda ()
			(read (open-input-string (definition-text definition))))
		      #f)))
    (define (lambda-header expression)
      (and (pair? expression)
	   (pair? (cdr expression))
	   (case (car expression)
	     ((lambda) (cons name (cadr expression)))
	     ((named-lambda)
	      (and (pair? (cadr expression))
		   (cons name (cdr (cadr expression)))))
	     (else #f))))
    (define (syntax-rules-header expression)
      (and (pair? expression)
	   (eq? (car expression) 'syntax-rules)
	   (pair? (cdr expression))
	   (pair? (cddr expression))
	   (pair? (caddr expression))
	   (pair? (car (caddr expression)))
	   (cons name (cdr (car (caddr expression))))))
    (define (innermost header)		;of (define ((f a) b) ...): f
      (if (pair? header) (innermost (car header)) header))
    (and (list? form)
	 (>= (length form) 2)
	 (let ((target (cadr form))
	       (value (and (pair? (cddr form)) (caddr form))))
	   (case (car form)
	     ((define define-integrable define-inline)
	      (cond ((and (pair? target) (eq? (innermost target) name)) target)
		    ((not (eq? target name)) #f)
		    ((and (symbol? value) (= (length form) 3)) value) ;another name
		    (else (lambda-header value))))
	     ((define-syntax) (and (eq? target name) (syntax-rules-header value)))
	     ((define-record-type) (record-header name (cdr form)))
	     (else #f))))))

(define (record-header name operands)
  (and (>= (length operands) 3)
       (let ((type (car operands))
	     (constructor (cadr operands))
	     (predicate (caddr operands))
	     (fields (cdddr operands)))
	 (let ((instance (let ((type (if (pair? type) (car type) type)))
			   (if (symbol? type)
			       (let ((s (symbol->string type)))
				 (string->symbol
				  (if (and (> (string-length s) 2)
					   (string-prefix? "<" s)
					   (string-suffix? ">" s))
				      (substring s 1 (- (string-length s) 1))
				      s)))
			       'record))))
	   (cond ((and (pair? constructor) (eq? (car constructor) name)) constructor)
		 ((eq? predicate name) (list name 'object))
		 (else
		  (any (lambda (field)
			 (and (list? field)
			      (cond ((and (>= (length field) 2) (eq? (cadr field) name))
				     (list name instance))
				    ((and (>= (length field) 3) (eq? (caddr field) name))
				     (list name instance (car field)))
				    (else #f))))
		       fields)))))))

;;; QUICK? (for the REPL's Shift-Tab): from the procedure's own code and
;;; the special forms' list only, not from the sources, whose definitions
;;; may take a moment to find the first time.
(define (ide-arglist symbol #!optional env quick?)
  (safely
   (lambda ()
     (let ((header (arglist-header (->symbol symbol) (->env env) 0
				   (and (not (default-object? quick?)) quick?))))
       (and header (write-to-string header))))
   #f))

(define (arglist-header name env depth quick?)
  (let ((value (value-of name env)))
    (or (and (not quick?)
	     (any (lambda (definition)
		    (let ((header (definition-header definition)))
		      (cond ((pair? header) header)
			    ((and (symbol? header) (< depth 4))
			     (let ((other (arglist-header header env (+ depth 1) #f)))
			       (and other (rename-header other name))))
			    (else #f))))
		  (find-definitions name env)))
	(and (procedure? value)
	     (or (procedure-header name value)
		 (generic-operator-header name value env)))
	(and (eq? (kind-of name env) 'macro)
	     (assq name special-form-arglists)))))

;;; scmutils' generic operators (dot-product, sin) are compiled without
;;; their parameters' names, but they have an arity: (dot-product a1 a2),
;;; named as MIT Scheme names a primitive's parameters.
(define (generic-operator-header name operator env)
  (let ((arity-of (or (value-of 'generic-operator-arity env)
		      (let ((scmutils (global 'user-generic-environment)))
			(and scmutils (value-of 'generic-operator-arity scmutils))))))
    (and (procedure? arity-of)
	 (let ((arity (safely (lambda () (arity-of operator)) #f)))
	   (and (procedure-arity? arity)
		(let ((low (procedure-arity-min arity))
		      (high (procedure-arity-max arity))
		      (parameter (lambda (i) (symbol 'a (+ i 1)))))
		  (cons name
			(append (map parameter (iota low))
				(if (and high (> high low))
				    (cons '#!optional (map parameter (iota (- high low) low)))
				    '())
				(if high '() (parameter low))))))))))

(define (rename-header header name)	;((g a) b) -> ((NAME a) b)
  (if (pair? (car header))
      (cons (rename-header (car header) name) (cdr header))
      (cons name (cdr header))))

;;;; Documentation

;;; The parts of what ide-documentation writes, for an editor to show
;;; as it likes: (ARGLIST SENTENCE LOCATION COMMENT CODE).  ARGLIST is
;;; ide-arglist's (or #f); SENTENCE says what the name is ("A
;;; procedure"); LOCATION is the (file line column) of its first
;;; definition (or #f), COMMENT the lines of the comment just above
;;; that, and CODE the lines of the definition.  #f if the name is
;;; neither bound nor defined.
(define (ide-documentation-parts symbol #!optional env)
  (safely
   (lambda ()
     (let* ((name (->symbol symbol))
	    (env (->env env))
	    (kind (kind-of name env))
	    (definitions (filter definition-location (find-definitions name env))))
       (and (or kind (pair? definitions))
	    (let ((definition (and (pair? definitions) (car definitions))))
	      (list (ide-arglist name env)
		    (describe-kind name kind env)
		    (and definition (definition-location definition))
		    (if definition (comment-above definition) '())
		    (if definition (text-lines (definition-text definition)) '()))))))
   #f))

;;; NAME's arglist, what it is and where it is defined, the comment just
;;; above the definition and the definition's first lines.
(define (ide-documentation symbol #!optional env)
  (let ((parts (ide-documentation-parts symbol env)))
    (and parts
	 (safely
	  (lambda ()
	    (apply
	     (lambda (arglist sentence location comment code)
	       (call-with-output-string
		 (lambda (port)
		   (if arglist
		       (begin (write-string arglist port) (newline port)))
		   (write-string sentence port)
		   (if location
		       (begin
			 (write-string ", defined in " port)
			 (write-string (car location) port)
			 (write-string ", line " port)
			 (write (+ (cadr location) 1) port)
			 (write-string "." port)
			 (newline port)
			 (if (pair? comment)
			     (begin
			       (newline port)
			       (for-each (lambda (line)
					   (write-string line port)
					   (newline port))
					 comment)))
			 (newline port)
			 (write-lines code 10 port))
		       (newline port)))))
	     parts))
	  #f))))

(define (describe-kind name kind env)
  (case kind
    ((procedure) "A procedure")
    ((macro)
     (if (assq name special-form-arglists) "A special form" "A macro"))
    ((variable)
     (if (environment-assigned? env name)
	 (string-append "A variable, whose value is "
			(let ((text (write-to-string (environment-lookup env name))))
			  (if (> (string-length text) 60)
			      (string-append (substring text 0 57) "...")
			      text)))
	 "A variable, unassigned"))
    (else "Not bound here")))

(define (text-lines text)
  (let loop ((i 0) (lines '()))
    (let ((nl (string-search-forward "\n" text i)))
      (if nl
	  (loop (+ nl 1) (cons (string-trim-right (substring text i nl)) lines))
	  (reverse! (cons (string-trim-right (substring text i (string-length text)))
			  lines))))))

(define (write-lines lines limit port)	;the first LIMIT of LINES
  (for-each (lambda (line) (write-string line port) (newline port))
	    (if (> (length lines) limit) (list-head lines limit) lines))
  (if (> (length lines) limit)
      (begin (write-string "  ..." port) (newline port))))

;;; The lines of comment just above the definition, up to 8.
(define (comment-above definition)
  (let* ((source (definition-source definition))
	 (text (source-text source))
	 (starts (car (source-index source)))
	 (line (index-line starts (cadr (definition-entry definition)))))
    (let loop ((k (- line 1)) (lines '()))
      (if (or (< k 0) (>= (length lines) 8))
	  lines
	  (let ((s (string-trim
		    (substring text (vector-ref starts k)
			       (- (vector-ref starts (+ k 1)) 1)))))
	    (if (string-prefix? ";" s)
		(loop (- k 1) (cons s lines))
		lines))))))

;;;; References

;;; Where NAME is used, in the files loaded and the library's sources:
;;; each line where it is, outside strings and comments, at the first
;;; place on the line, with the name of the definition it is in (or #f),
;;; but not where NAME is defined.  With CALLS?, only where it is the
;;; operator of a combination.  Found from the text, so a local variable
;;; of the same name counts too.  At most 500, the files loaded first.
(define (ide-references symbol #!optional env calls?)
  (safely
   (lambda ()
     (let* ((name (->symbol symbol))
	    (env (->env env))
	    (calls? (and (not (default-object? calls?)) calls?))
	    (target (symbol->string name))
	    (found '())
	    (count 0))
       (call-with-current-continuation
	 (lambda (enough)
	   (for-each
	    (lambda (source)
	      (let ((text (source-text source)))
		(if (and text (string-search-forward target text 0))
		    (let ((index (source-index source))
			  (places (name-places text target)))
		      (for-each
		       (lambda (place)
			 (let ((definition (enclosing-definition (cdr index) (car place))))
			   (if (and (or (not calls?) (cdr place))
				    (not (and definition
					      (eq? (car definition) name)
					      (defining-place? places definition (car place)))))
			       (let ((file ((source-get-file source))))
				 (if file
				     (let* ((starts (car index))
					    (line (index-line starts (car place))))
				       (if (not (and (pair? found)
						     (same-line? (car found) (list file line))))
					   (begin
					     (set! found
						   (cons (list file line
							       (- (car place)
								  (vector-ref starts line))
							       (and definition (car definition)))
							 found))
					     (set! count (+ count 1))
					     (if (>= count 500) (enough #f))))))))))
		       places)))))
	    (append (current-file-sources)
		    (append-map (lambda (library) (map cdr (library-sources library)))
				(active-libraries))))))
       (reverse! found)))
   '()))

(define (enclosing-definition definitions i) ;(name start end), or #f
  (find (lambda (d) (and (<= (cadr d) i) (< i (caddr d)))) definitions))

(define (defining-place? places definition i) ;the first in its definition
  (let ((first (find (lambda (place) (>= (car place) (cadr definition))) places)))
    (and first (= (car first) i))))

;;; ((index . operator?) ...): where TARGET is a whole name in TEXT,
;;; outside strings, characters and comments.
(define (name-places text target)
  (let ((n (string-length text))
	(m (string-length target))
	(places '()))
    (define (delimiter? c)
      (or (char-whitespace? c)
	  (memv c '(#\( #\) #\[ #\] #\" #\; #\' #\` #\,))))
    (define (atom-end i)
      (if (and (< i n) (not (delimiter? (string-ref text i))))
	  (atom-end (+ i 1))
	  i))
    (define (operator? i)		;after an open parenthesis
      (let back ((j (- i 1)))
	(and (>= j 0)
	     (let ((c (string-ref text j)))
	       (cond ((char-whitespace? c) (back (- j 1)))
		     (else (or (char=? c #\() (char=? c #\[))))))))
    (let loop ((i 0))
      (if (< i n)
	  (let ((c (string-ref text i)))
	    (cond ((char=? c #\;)
		   (let ((nl (string-search-forward "\n" text i)))
		     (if nl (loop (+ nl 1)))))
		  ((char=? c #\")
		   (loop (let skip ((j (+ i 1)))
			   (cond ((>= j n) n)
				 ((char=? (string-ref text j) #\\) (skip (+ j 2)))
				 ((char=? (string-ref text j) #\") (+ j 1))
				 (else (skip (+ j 1)))))))
		  ((and (char=? c #\#) (< (+ i 1) n) (char=? (string-ref text (+ i 1)) #\|))
		   (loop (let skip ((j (+ i 2)) (depth 1))
			   (cond ((>= (+ j 1) n) n)
				 ((and (char=? (string-ref text j) #\|)
				       (char=? (string-ref text (+ j 1)) #\#))
				  (if (= depth 1) (+ j 2) (skip (+ j 2) (- depth 1))))
				 ((and (char=? (string-ref text j) #\#)
				       (char=? (string-ref text (+ j 1)) #\|))
				  (skip (+ j 2) (+ depth 1)))
				 (else (skip (+ j 1) depth))))))
		  ((and (char=? c #\#) (< (+ i 1) n) (char=? (string-ref text (+ i 1)) #\\))
		   (loop (atom-end (min n (+ i 3)))))
		  ((delimiter? c) (loop (+ i 1)))
		  (else
		   (let ((j (atom-end i)))
		     (if (and (= (- j i) m)
			      (string=? (substring text i j) target))
			 (set! places (cons (cons i (operator? i)) places)))
		     (loop j)))))))
    (reverse! places)))

;;;; Arities

;;; What a procedure-arity (as procedure-arity gives, or (MIN . MAX)
;;; with MAX #f for no limit) allows, for "f takes ...": "no
;;; arguments", "1 argument", "2 or 3 arguments", "at least 2
;;; arguments", "1 to 4 arguments".  #f if ARITY is not one.
(define (ide-arity-text arity)
  (safely
   (lambda ()
     (let ((low (procedure-arity-min arity))
	   (high (procedure-arity-max arity)))
       (define (arguments n)
	 (cond ((= n 0) "no arguments")
	       ((= n 1) "1 argument")
	       (else (string-append (number->string n) " arguments"))))
       (cond ((not high) (string-append "at least " (arguments low)))
	     ((= low high) (arguments low))
	     ((= high (+ low 1))
	      (string-append (number->string low) " or " (arguments high)))
	     (else
	      (string-append (number->string low) " to " (arguments high))))))
   #f))

;;;; Completions and apropos

(define (environment-chain env)
  (cons env
	(if (environment-has-parent? env)
	    (environment-chain (environment-parent env))
	    '())))

(define (visible-names env)		;the names bound in ENV, each once
  (let ((table (make-strong-eqv-hash-table)))
    (for-each (lambda (e)
		(for-each (lambda (name) (hash-table-set! table name #t))
			  (environment-bound-names e)))
	      (environment-chain env))
    (hash-table-keys table)))

;;; PREFIX is folded to lower case if the reader folds case, as it does
;;; what is typed.  The names that match are found first, and then made
;;; unique: the REPL's Tab waits for this.
(define (ide-completions prefix #!optional env)
  (safely (lambda ()
	    (let ((prefix (if (param:reader-fold-case?)
			      (string-downcase prefix)
			      prefix)))
	      (let loop ((names
			  (sort (append-map
				 (lambda (env)
				   (filter (lambda (s) (string-prefix? prefix s))
					   (map symbol->string
						(environment-bound-names env))))
				 (environment-chain (->env env)))
				string<?))
			 (unique '()))
		(cond ((null? names) (reverse! unique))
		      ((and (pair? unique) (string=? (car names) (car unique)))
		       (loop (cdr names) unique))
		      (else (loop (cdr names) (cons (car names) unique)))))))
	  '()))

(define (ide-apropos string #!optional env)
  (safely (lambda ()
	    (let ((env (->env env))
		  (target (string-downcase string)))
	      (sort (filter-map
		     (lambda (name)
		       (let ((s (symbol->string name)))
			 (and (string-search-forward target (string-downcase s) 0)
			      (cons s (or (kind-of name env) 'variable)))))
		     (visible-names env))
		    (lambda (a b) (string<? (car a) (car b))))))
	  '()))

;;;; Frames

;;; Where the code of FRAME, a stack frame, is: from source-location if
;;; it knows the frame's expression, else the definition of the
;;; top-level procedure that the frame is in.
(define (ide-frame-location frame)
  (safely
   (lambda ()
     (receive (expression environment subexpression)
	 (stack-frame/debugging-info frame)
       (or (let ((locate (source-locator)))
	     (and locate
		  (any (lambda (object)
			 (and (not (debugging-info/undefined-expression? object))
			      (not (debugging-info/unknown-expression? object))
			      (not (debugging-info/compiled-code? object))
			      (locate object)))
		       (list subexpression expression))))
	   (frame-procedure-location frame environment))))
   #f))

(define (frame-procedure-location frame environment)
  (let ((file (and (stack-frame/compiled-code? frame)
		   (compiled-file (stack-frame/return-address frame))))
	(env (if (environment? environment)
		 environment
		 system-global-environment)))
    (any (lambda (name)
	   (let ((locations (ide-definitions name env)))
	     (and (pair? locations)
		  (or (and file
			   (let ((source (library-source file)))
			     (and source
				  (find (lambda (location)
					  (equal? (car location)
						  ((source-get-file source))))
					locations))))
		      (car locations)))))
	 (append (frame-procedure-names environment)
		 (compiled-procedure-names frame)))))

;;; The names of the procedures whose bodies ENVIRONMENT is in, inside
;;; out, up to a top-level environment.
(define (frame-procedure-names environment)
  (if (environment? environment)
      (let loop ((e environment))
	(if (or (system-global-environment? e)
		(not (environment-has-parent? e)))
	    '()
	    (let ((name (safely (lambda () (environment-procedure-name e)) #f)))
	      (if (and (symbol? name)	;not #[let-procedure] and the like
		       (not (string-prefix? "#[" (symbol->string name))))
		  (cons name (loop (environment-parent e)))
		  (loop (environment-parent e))))))
      '()))

;;; Likewise for compiled code, from its debugging information.
(define (compiled-procedure-names frame)
  (if (stack-frame/compiled-code? frame)
      (safely
       (lambda ()
	 (let ((object (compiled-entry/dbg-object (stack-frame/return-address frame)))
	       (info (lambda (name) (package-value '(runtime compiler-info) name))))
	   (let ((block
		  (cond (((info 'dbg-continuation?) object)
			 ((info 'dbg-continuation/block) object))
			(((info 'dbg-procedure?) object)
			 ((info 'dbg-procedure/block) object))
			(else #f))))
	     (let loop ((block block) (names '()))
	       (if block
		   (loop ((info 'dbg-block/parent) block)
			 (let ((procedure ((info 'dbg-block/procedure) block)))
			   (if procedure
			       (let ((name ((info 'dbg-procedure/name) procedure)))
				 (if (and (symbol? name)
					  (not (string-prefix? "#[" (symbol->string name))))
				     (cons name names)
				     names))
			       names)))
		   (reverse! names))))))
       '())
      '()))

;;;; Starting

;;; Each time Scheme starts: no file loaded yet, nothing read yet.
(define (reset!)
  (set! loaded-files '())
  (for-each (lambda (library)
	      (set-library-sources! library #f)
	      (set-library-names! library #f))
	    libraries))

(define (initialize-ide!)
  (wrap-load!)
  (add-event-receiver! event:after-restore reset!))

(define ide-exports
  '(ide-definitions ide-definition-texts ide-source-text ide-arglist
    ide-documentation ide-documentation-parts ide-completions ide-apropos
    ide-arity-text ide-definer ide-frame-location ide-note-file!
    ide-references))
