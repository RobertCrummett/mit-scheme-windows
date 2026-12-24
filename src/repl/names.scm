;;;; What the names in a program's text are
;;;
;;; For the colours of the REPL's line editor (line-edit.scm, whose
;;; environment this is loaded into).  (syntax-styles TEXT ENV DEFINITION?)
;;; gives each character of TEXT the name of its style.  A name is
;;; coloured by what it is where it stands, the same where it is defined
;;; and where it is used: `keyword' for a special form or macro at the
;;; head of a list, `procedure' for a procedure anywhere, `quoted' in
;;; quoted data, and nothing for a variable or a name that is not defined.
;;; If DEFINITION? is true, a name where it is defined is told apart, for
;;; the setting (style 'definition ...): `defined-procedure' or
;;; `definition'.  Nothing in TEXT is evaluated.
;;;
;;; 1. The reader makes data of the text, however unfinished, painting
;;;    comments, strings and numbers.  Each name in the text becomes a
;;;    symbol of its own, a token: an uninterned symbol with that name.
;;; 2. The walk goes through the data as the syntaxer would, with scopes,
;;;    and finds what each token refers to.  It knows the special forms
;;;    itself, so that it can make sense of unfinished ones; any other
;;;    macro is expanded, by the macro's own transformer, and the walk goes
;;;    on in the expansion.  Since every token is unique, those that come
;;;    out show what the macro did with each name of the text: which it
;;;    bound, and where, which it evaluated, and which it quoted.
;;; 3. A variable is a procedure if its value is one, or if the code uses
;;;    it as one: calls it, or gives it to a procedure that calls it.  This
;;;    is found after the walk, from what the walk noted (see "Types").
;;;
;;; Only macros made by syntax-rules, whose expansion runs none of the
;;; user's code, and those that came with the system (trust-macros!) are
;;; expanded; the operands of others are taken for expressions.
;;;
;;; This must be right about programs, and must neither fail nor take long
;;; whatever the text is: errors end the walk, which keeps what it has
;;; found, and so does a limit on its length.

(declare (usual-integrations))

;;;; Tokens

(define-record-type token-record
    (make-token name start end rank meaning)
    token-record?
  (name token-name)			;the interned symbol
  (start token-start*)
  (end token-end*)
  (rank token-rank set-token-rank!)
  (meaning token-meaning set-token-meaning!))

;;; What the analysis of one text has found so far.
(define-record-type analysis
    (make-analysis tokens unfinished applications bindings
		   senvs steps depth guess?)
    analysis?
  (tokens analysis-tokens)		;token symbol -> token-record
  (unfinished analysis-unfinished)	;lists not closed in the text
  (applications analysis-applications set-analysis-applications!)
  (bindings analysis-bindings set-analysis-bindings!)
  (senvs analysis-senvs set-analysis-senvs!) ;((senv or environment . scope) ...)
  (steps analysis-steps set-analysis-steps!) ;left before giving up
  (depth analysis-depth set-analysis-depth!)
  (guess? analysis-guess? set-analysis-guess?!)) ;not known to be code

(define (new-analysis)
  (make-analysis (make-strong-eqv-hash-table) (make-strong-eqv-hash-table)
		 '() '() '() 200000 0 #f))

(define the-analysis #f)		;the one being made

(define (with-analysis analysis thunk)
  (let ((saved the-analysis))
    (dynamic-wind (lambda () (set! the-analysis analysis))
		  thunk
		  (lambda () (set! the-analysis saved)))))

(define (symbol-token symbol)		;SYMBOL's token-record, or #f
  (hash-table-ref/default (analysis-tokens the-analysis) symbol #f))

;;; A token can come to several places of an expansion.  The highest rank
;;; tells what it is.
(define rank:data 1)
(define rank:reference 2)
(define rank:keyword 3)
(define rank:binding 4)

;;; MEANING is keyword, quoted, a type, or (definition . type).
(define (mark! identifier rank meaning)
  (if (syntactic-closure? identifier)
      (mark! (syntactic-closure-form identifier) rank meaning)
      (let ((token (and (symbol? identifier) (symbol-token identifier))))
	(if (and token (> rank (token-rank token)))
	    (begin
	      (set-token-rank! token rank)
	      (set-token-meaning! token meaning))))))

;;;; The reader

(define reader-depth-limit 1000)

;;; The data in TEXT; PAINT! is called with (start end style).
(define (read-text text paint!)
  (let ((n (string-length text))
	(stop (list 'stop))		;no datum: the end or a )
	(dot (list 'dot))
	(tokens (analysis-tokens the-analysis))
	(unfinished (analysis-unfinished the-analysis))
	(fold? (param:reader-fold-case?)) ;#t in mit-scheme, not in mechanics
	(i 0)
	(depth 0))

    (define (next k) (char-at text (+ i k)))

    (define (painted end style datum)
      (paint! i end style)
      (set! i end)
      datum)

    (define (name-token name start end)
      (let ((symbol (string->uninterned-symbol name)))
	(hash-table-set! tokens symbol
			 (make-token (string->symbol name) start end 0 #f))
	symbol))

    (define (read-datum)
      (let ((c (next 0)))
	(cond ((not c) stop)
	      ((char-whitespace? c) (set! i (+ i 1)) (read-datum))
	      ((open-paren? c)
	       (set! i (+ i 1))
	       (if (< depth reader-depth-limit)
		   (begin
		     (set! depth (+ depth 1))
		     (let ((list (read-elements)))
		       (set! depth (- depth 1))
		       list))
		   (read-datum)))
	      ((close-paren? c) stop)
	      ((char=? c #\;)
	       (painted (line-end text i) 'comment #f)
	       (read-datum))
	      ((char=? c #\")
	       (painted (string-literal-end text (+ i 1)) 'string ""))
	      ((char=? c #\|)
	       (let* ((start i)
		      (end (or (string-search-forward "|" text (+ i 1)) n)))
		 (set! i (min n (+ end 1)))
		 (name-token (substring text (+ start 1) end) start i)))
	      ((char=? c #\#) (read-sharp))
	      ((char=? c #\') (read-quotation 1 'quote))
	      ((char=? c #\`) (read-quotation 1 'quasiquote))
	      ((char=? c #\,)
	       (if (eqv? (next 1) #\@)
		   (read-quotation 2 'unquote-splicing)
		   (read-quotation 1 'unquote)))
	      (else (read-atom)))))

    (define (read-atom)
      (let* ((start i)
	     (end (max (+ i 1) (token-end text i)))
	     (string (substring text start end)))
	(cond ((constant-token? string)
	       (painted end 'number (constant-value string)))
	      ((string=? string ".") (set! i end) dot)
	      (else
	       (set! i end)
	       (name-token (if fold? (string-foldcase string) string) start end)))))

    (define (read-sharp)
      (let ((c (next 1)))
	(cond ((eqv? c #\|)
	       (painted (block-comment-end text (+ i 2)) 'comment #f)
	       (read-datum))
	      ((eqv? c #\;)		;and the datum after it
	       (let ((start i))
		 (set! i (+ i 2))
		 (read-datum)
		 (paint! start i 'comment)
		 (read-datum)))
	      ((eqv? c #\\)		;#\a #\space #\(
	       (painted (if (< (+ i 3) n) (token-end text (+ i 3)) n)
			'number #\a))
	      ((and c (open-paren? c))	;#(...), which is data
	       (set! i (+ i 1))
	       (list 'quote (read-datum)))
	      (else (read-atom)))))

    (define (read-quotation length name)
      (painted (min n (+ i length)) 'quoted #f)
      (let ((datum (read-datum)))
	(if (eq? datum stop) stop (list name datum))))

    ;; The elements up to the ), or the end: then the list is unfinished.
    (define (read-elements)
      (let loop ((elements '()))
	(let ((datum (read-datum)))
	  (cond ((eq? datum stop)
		 (let ((list (reverse! elements)))
		   (if (next 0)
		       (set! i (+ i 1))
		       (if (pair? list) (hash-table-set! unfinished list #t)))
		   list))
		((and (eq? datum dot) (pair? elements))
		 (let* ((tail (read-datum))
			(list (append-reverse! elements
					       (if (memq tail (list stop dot)) '() tail))))
		   (skip-to-close)
		   list))
		((eq? datum dot) (loop elements))
		(else (loop (cons datum elements)))))))

    (define (skip-to-close)
      (let ((datum (read-datum)))
	(if (eq? datum stop)
	    (if (next 0) (set! i (+ i 1)))
	    (skip-to-close))))

    (let loop ((forms '()))
      (let ((datum (read-datum)))
	(cond ((eq? datum dot) (loop forms))
	      ((not (eq? datum stop)) (loop (cons datum forms)))
	      ((next 0) (set! i (+ i 1)) (loop forms)) ;a ) too many
	      (else (reverse! forms)))))))

(define (constant-value string)		;#!optional matters in parameters
  (quietly (lambda () (read (open-input-string string)))))

;;;; Scopes

(define-record-type scope
    (make-scope parent environment bindings)
    scope?
  (parent scope-parent)			;#f: the top level of ENVIRONMENT
  (environment scope-environment)
  (bindings scope-bindings set-scope-bindings!)) ;((identifier . binding) ...)

(define (top-scope environment) (make-scope #f environment '()))
(define (inner-scope scope) (make-scope scope (scope-environment scope) '()))
(define (top-scope? scope) (not (scope-parent scope)))

;;; A variable (MACRO is #f) or macro that the text binds.  VALUES are the
;;; types of what it is given, DEMAND how many times over it is called.
;;; MACRO is a transformer or classifier item, or #t if that is not known.
;;; A binding of OPAQUE? is a pattern variable's, which stands for syntax.
(define-record-type binding
    (make-binding values demand macro opaque? state item)
    binding?
  (values binding-values set-binding-values!)
  (demand binding-demand set-binding-demand!)
  (macro binding-macro)
  (opaque? binding-opaque?)
  (state binding-state set-binding-state!) ;#t while its type is being found
  (item binding-item set-binding-item!))   ;for the macros that compare names

(define (variable-binding . values)
  (let ((binding (make-binding values 0 #f #f #f #f)))
    (set-analysis-bindings! the-analysis
			    (cons binding (analysis-bindings the-analysis)))
    binding))

(define (macro-binding item) (make-binding '() 0 (or item #t) #f #f #f))
(define (opaque-binding) (make-binding '() 0 #f #t #f #f))

;;; Names are bound under the symbol they stand for or, when a macro has
;;; introduced them, under the alias (a syntactic closure) it made.
(define (identifier-key identifier)
  (let ((token (and (symbol? identifier) (symbol-token identifier))))
    (if token (token-name token) identifier)))

(define (bind! scope identifier binding)
  (define (add! key)
    (set-scope-bindings! scope
			 (cons (cons key binding) (scope-bindings scope))))
  ;; What a macro defines at the top level has the plain name too.
  (if (and (top-scope? scope) (syntactic-closure? identifier))
      (let loop ((inner identifier))
	(if (syntactic-closure? inner)
	    (loop (syntactic-closure-form inner))
	    (add! (identifier-key inner)))))
  (add! (identifier-key identifier))
  binding)

(define (scope-binding key scope)
  (and scope
       (let ((entry (assq key (scope-bindings scope))))
	 (if entry
	     (cdr entry)
	     (scope-binding key (scope-parent scope))))))

(define (scope-top scope)
  (if (scope-parent scope) (scope-top (scope-parent scope)) scope))

;;; What IDENTIFIER is in SCOPE: a binding, a macro's item, or a global.
(define (resolve identifier scope)
  (let ((key (identifier-key identifier)))
    (cond ((scope-binding key scope))
	  ((symbol? key)
	   (let ((environment (scope-environment (scope-top scope))))
	     (or (environment-lookup-macro* environment key)
		 (make-global key environment))))
	  (else
	   (let ((senv (syntactic-closure-senv key))
		 (inner (syntactic-closure-form key)))
	     (cond ((senv->scope senv)
		    => (lambda (scope) (resolve inner scope)))
		   (else ((senv-lookup* senv) inner))))))))

;;;; Types

;;; A type says how many times over a value can be called: 0 if that is
;;; not known, #f if it is known to be no procedure.  A cube is 1; the L in
;;; (define ((L m) local) ...) is 2, and what (L 'm) returns is 1.  What
;;; the walk notes is one of
;;;   #f or a number
;;;   a binding or global	   the type of that variable
;;;   (lambda-type PARAMETERS BODY) a procedure; PARAMETERS are bindings
;;;   (result-type TYPE)	   what a procedure of TYPE returns
;;;   (union-type TYPES)	   one of them
;;;   (else-type TYPE OTHER)	   OTHER, if TYPE is not known
;;;   (lifted-type TYPES)	   the sum, say, of these: in scmutils a
;;;				   procedure, if one of them is

(define-record-type global
    (make-global name environment)
    global?
  (name global-name)
  (environment global-environment))

(define-record-type lambda-type
    (make-lambda-type parameters body)
    lambda-type?
  (parameters lambda-type-parameters)
  (body lambda-type-body))

(define-record-type result-type
    (make-result-type operator)
    result-type?
  (operator result-type-operator))

(define-record-type union-type
    (make-union-type types)
    union-type?
  (types union-type-types))

(define-record-type else-type
    (make-else-type type other)
    else-type?
  (type else-type-type)
  (other else-type-other))

(define-record-type lifted-type
    (make-lifted-type types)
    lifted-type?
  (types lifted-type-types))

(define type-limit 9)

(define (type-depth type)
  (cond ((or (not type) (number? type)) type)
	((binding? type) (binding-depth type))
	((global? type) (global-depth type))
	((lambda-type? type)
	 (min type-limit (+ 1 (or (type-depth (lambda-type-body type)) 0))))
	((result-type? type)
	 (let ((depth (type-depth (result-type-operator type))))
	   (if (and depth (> depth 1)) (- depth 1) 0)))
	((union-type? type) (union-depth (union-type-types type)))
	((lifted-type? type)
	 (or (union-depth (lifted-type-types type)) 0))
	((else-type? type)
	 (let ((depth (type-depth (else-type-type type))))
	   (if (eqv? depth 0) (type-depth (else-type-other type)) depth)))
	(else 0)))

(define (union-depth types)
  (let ((depths (map type-depth types)))
    (cond ((null? depths) 0)
	  ((every not depths) #f)
	  (else (apply max (map (lambda (depth) (or depth 0)) depths))))))

(define (binding-depth binding)
  (cond ((or (binding-opaque? binding) (binding-macro binding)) #f)
	((binding-state binding) 0)	;defined by itself
	(else
	 (set-binding-state! binding #t)
	 (let ((depth (union-depth (binding-values binding))))
	   (set-binding-state! binding #f)
	   (and depth (max depth (binding-demand binding)))))))

(define (global-depth global)
  (let ((value (global-value global)))
    (cond ((not value) 0)
	  ((procedure? (car value))
	   (max 1 (length (procedure-stages (car value)))))
	  (else #f))))

(define (global-value global)		;in a list, or #f if it has none
  (let ((name (global-name global))
	(environment (global-environment global)))
    (and (eq? (environment-reference-type environment name) 'normal)
	 (list (environment-lookup environment name)))))

;;; Note that a value of TYPE is called DEPTH times over.
(define (demand! type depth)
  (let ((depth (min depth type-limit)))
    (cond ((binding? type)
	   (if (> depth (binding-demand type))
	       (begin
		 (set-binding-demand! type depth)
		 (set! demands-changed? #t))))
	  ((result-type? type)
	   (if (< depth type-limit)
	       (demand! (result-type-operator type) (+ depth 1))))
	  ((lambda-type? type)
	   (if (> depth 1) (demand! (lambda-type-body type) (- depth 1))))
	  ((else-type? type) (demand! (else-type-type type) depth)))))

(define demands-changed? #f)

;;; The demand of the procedure TYPE, once called K times, on its Ith
;;; operand.
(define (operand-demand type k i)
  (let loop ((type type) (k k) (fuel 20))
    (cond ((= fuel 0) 0)
	  ((binding? type)
	   (let ((values (binding-values type)))
	     (if (and (pair? values) (null? (cdr values)))
		 (loop (car values) k (- fuel 1))
		 0)))
	  ((else-type? type) (loop (else-type-type type) k (- fuel 1)))
	  ((result-type? type)
	   (loop (result-type-operator type) (+ k 1) (- fuel 1)))
	  ((lambda-type? type)
	   (if (= k 0)
	       (let ((parameters (lambda-type-parameters type)))
		 (if (< i (length parameters))
		     (binding-demand (list-ref parameters i))
		     0))
	       (loop (lambda-type-body type) (- k 1) (- fuel 1))))
	  ((global? type)
	   (let ((value (global-value type)))
	     (if (and value (procedure? (car value)))
		 (let ((stages (procedure-stages (car value))))
		   (if (< k (length stages))
		       (stage-demand (list-ref stages k) i)
		       0))
		 0)))
	  (else 0))))

;;; Carry the demands from parameters to operands, and from variables to
;;; the variables they were given, until there is nothing new.
(define (settle-demands!)
  (let loop ((rounds 10))
    (set! demands-changed? #f)
    (for-each
     (lambda (application)
       (let ((operator (car application)))
	 (let each ((operands (cdr application)) (i 0))
	   (if (pair? operands)
	       (let ((demand
		      (if (or (binding? (car operands)) (result-type? (car operands)))
			  (operand-demand operator 0 i)
			  0)))
		 (if (> demand 0) (demand! (car operands) demand))
		 (each (cdr operands) (+ i 1)))))))
     (analysis-applications the-analysis))
    (for-each
     (lambda (binding)
       (if (> (binding-demand binding) 0)
	   (for-each (lambda (type) (demand! type (binding-demand binding)))
		     (binding-values binding))))
     (analysis-bindings the-analysis))
    (if (and demands-changed? (> rounds 0))
	(loop (- rounds 1)))))

;;;; What is known of procedures

;;; A procedure's stages, one for each time it can be called: D's are
;;; (((0 . 1)) ()), since (D f) calls f, its operand 0, and is itself
;;; called.  A stage is an alist from operands to the demands on them; its
;;; key #t stands for any operand.

(define (stage-demand stage i)
  (let ((entry (or (assv i stage) (assq #t stage))))
    (if entry (cdr entry) 0)))

(define known-stages (make-key-weak-eqv-hash-table)) ;procedure -> stages

;;; Those of the user's procedures, found from their code when needed, and
;;; again at the next prompt: what they call may have been defined since.
(define derived-stages (make-key-weak-eqv-hash-table))

(define (forget-derived-stages!)
  (hash-table-clear! derived-stages))

(define (procedure-stages procedure)
  (or (hash-table-ref/default known-stages procedure #f)
      (hash-table-ref/default derived-stages procedure #f)
      (if (compound-procedure? procedure)
	  (begin
	    ;; For now, in case it refers to itself.
	    (hash-table-set! derived-stages procedure '(()))
	    (let ((stages (or (quietly (lambda () (derive-stages procedure))) '(()))))
	      (hash-table-set! derived-stages procedure stages)
	      stages))
	  '(()))))

;;; From the code of a procedure that is not compiled.
(define (derive-stages procedure)
  (with-analysis (new-analysis)
    (lambda ()
      (let ((type
	     (walk (unsyntax (procedure-lambda procedure))
		   (top-scope (procedure-environment procedure)))))
	(settle-demands!)
	(type-stages type)))))

(define (type-stages type)
  (let ((depth (or (type-depth type) 0)))
    (let loop ((type type) (depth depth))
      (cond ((<= depth 0) '())
	    ((lambda-type? type)
	     (cons (let each ((parameters (lambda-type-parameters type)) (i 0))
		     (cond ((null? parameters) '())
			   ((> (binding-demand (car parameters)) 0)
			    (cons (cons i (binding-demand (car parameters)))
				  (each (cdr parameters) (+ i 1))))
			   (else (each (cdr parameters) (+ i 1)))))
		   (loop (lambda-type-body type) (- depth 1))))
	    ((and (binding? type) (= 1 (length (binding-values type))))
	     (loop (car (binding-values type)) depth))
	    ((else-type? type) (loop (else-type-type type) depth))
	    (else (make-list depth '()))))))

;;; Those whose value is a procedure if an operand is: in mechanics, the
;;; arithmetic.
(define lifting-procedures (make-key-weak-eqv-hash-table))

;;; ENTRIES are ((stages name ...) ...), of names bound in ENVIRONMENT and
;;; with one stage each; a name can be in several.
(define (learn-standard! entries environment)
  (for-each
   (lambda (entry)
     (for-each
      (lambda (name)
	(let ((value (global-value (make-global name environment))))
	  (if (and value (procedure? (car value)))
	      (let ((known
		     (hash-table-ref/default known-stages (car value) '(()))))
		(hash-table-set! known-stages
				 (car value)
				 (list (append (caar entry) (car known))))))))
      (cdr entry)))
   entries))

(define standard-stages			;each entry has one stage
  (map (lambda (entry) (cons (list (car entry)) (cdr entry)))
       '((((0 . 1))
	  map for-each append-map filter-map vector-map vector-for-each
	  string-for-each filter remove partition reduce reduce-left
	  reduce-right fold-left fold-right fold find find-tail any every
	  count apply list-index string-index call/cc
	  call-with-current-continuation within-continuation
	  call-with-escape-continuation call-with-output-string
	  call-with-values with-values with-exception-handler dynamic-wind
	  hash-table-walk stream-map stream-for-each stream-filter)
	 (((1 . 1))
	  call-with-values with-values with-exception-handler dynamic-wind
	  sort sort! merge-sort make-initialized-vector make-initialized-list
	  list-tabulate call-with-input-file call-with-output-file
	  call-with-port with-output-to-file with-input-from-file)
	 (((2 . 1))
	  dynamic-wind hash-table-ref hash-table-update!
	  hash-table-update!/default))))

;;; Learn the procedures of ENVIRONMENTS from the texts of the files that
;;; define them, analysed as if typed.  Of a name defined more than once
;;; only what all its definitions have in common is taken.  Two rounds: in
;;; the second, the procedures they call are known.  KNOWN, ((name stage
;;; ...) ...), is what the texts do not show, and LIFTING names the
;;; arithmetic, for lifting-procedures.
(define (learn-sources! texts environments known lifting)
  (define (common-stages a b)
    (if (and (pair? a) (pair? b))
	(cons (filter (lambda (entry) (member entry (car b))) (car a))
	      (common-stages (cdr a) (cdr b)))
	'()))
  (define (learn-round!)
    (let ((learned (make-strong-eqv-hash-table)))
      (for-each
       (lambda (text)
	 (for-each
	  (lambda (entry)
	    (hash-table-set! learned (car entry)
			     (let ((other (hash-table-ref/default
					   learned (car entry) #f)))
			       (if other
				   (common-stages (cdr entry) other)
				   (cdr entry)))))
	  (definition-stages text (car environments))))
       texts)
      (hash-table-walk learned
	(lambda (name stages)
	  (if (and (pair? stages) (not (assq name known)))
	      (learn! name stages))))))
  (define (learn! name stages)
    (for-each
     (lambda (environment)
       (let ((value (global-value (make-global name environment))))
	 (if (and value (compiled-procedure? (car value)))
	     (hash-table-set! known-stages (car value) stages))))
     environments))
  (define (learn-known!)
    (for-each (lambda (entry) (learn! (car entry) (cdr entry))) known))
  (learn-known!)
  (for-each
   (lambda (name)
     (let ((value (global-value (make-global name (car environments)))))
       (if value (hash-table-set! lifting-procedures (car value) #t))))
   lifting)
  (learn-round!)
  (learn-round!)
  (learn-known!))			;whatever other names they have

;;; ((name . stages) ...) for the procedures that TEXT defines.
(define (definition-stages text environment)
  (with-analysis (new-analysis)
    (lambda ()
      (let ((scope (top-scope environment)))
	(quietly
	 (lambda ()
	   (walk-forms (read-text text (lambda (start end style) start end style #f))
		       scope)))
	(settle-demands!)
	(filter-map
	 (lambda (entry)
	   (let ((stages (type-stages (definition-type (cdr entry)))))
	     (and (symbol? (car entry)) (pair? stages) (cons (car entry) stages))))
	 (scope-bindings scope))))))

(define (definition-type binding)	;without what the name was before
  (let ((values (binding-values binding)))
    (if (and (= 1 (length values)) (else-type? (car values)))
	(else-type-type (car values))
	binding)))

;;;; Macros

(define syntax-package (->environment '(runtime syntax)))
(define transformer-item? (environment-lookup syntax-package 'transformer-item?))
(define transformer-item-impl
  (environment-lookup syntax-package 'transformer-item-impl))
(define initial-hist (environment-lookup syntax-package 'initial-hist))
(define var-item (environment-lookup syntax-package 'var-item))
(define top-level-senv (environment-lookup syntax-package 'top-level-senv))
(define make-senv
  (environment-lookup (->environment '(runtime syntax environment)) 'make-senv))
(define senv-lookup*
  (environment-lookup (->environment '(runtime syntax environment)) 'senv-lookup))
(define senv-get-type*
  (environment-lookup (->environment '(runtime syntax environment)) 'senv-get-type))
(define senv->runtime
  (environment-lookup syntax-package 'senv->runtime))
(define environment-lookup-macro*
  (environment-lookup (->environment '(runtime environment))
		      'environment-lookup-macro))

(define expandable-macros (make-key-weak-eqv-hash-table)) ;item -> boolean

;;; The macros bound in ENVIRONMENT now can be expanded.
(define (trust-macros! environment)
  (for-each
   (lambda (name)
     (let ((item (environment-lookup-macro* environment name)))
       (if (and item
		(transformer-item? item)
		(not (memq name '(include include-ci)))) ;they read files
	   (hash-table-set! expandable-macros item #t))))
   (environment-bound-names environment)))

(define (expandable? item)
  (and (transformer-item? item)
       (let ((known (hash-table-ref/default expandable-macros item 'unknown)))
	 (if (eq? known 'unknown)
	     (let ((safe? (syntax-rules-item? item)))
	       (hash-table-set! expandable-macros item safe?)
	       safe?)
	     known))))

;;; Whether ITEM's transformer is what syntax-rules makes: a procedure that
;;; only matches its operand with patterns and fills in templates.
(define (syntax-rules-item? item)
  (define (rules? body)			;what the clauses make
    (or (and (pair? body)
	     (eq? (car body) 'ill-formed-syntax))
	(and (pair? body)
	     (eq? (car body) 'let)
	     (= (length body) 3)
	     (let ((bindings (cadr body))
		   (choice (caddr body)))
	       (and (= (length bindings) 1)
		    (call-of? (cadar bindings) 'syntax-rules:match-datum)
		    (pair? choice)
		    (eq? (car choice) 'if)
		    (= (length choice) 4)
		    (symbol? (cadr choice))
		    (call-of? (caddr choice) 'syntax-rules:expand-template)
		    (rules? (cadddr choice)))))))
  (define (call-of? form name)
    (and (pair? form)
	 (eq? (car form) name)
	 (every (lambda (operand)
		  (or (symbol? operand)
		      (and (pair? operand)
			   (or (eq? (car operand) 'quote)
			       (and (eq? (car operand) 'cdr)
				    (symbol? (cadr operand)))))))
		(cdr form))))
  (define (system-names? environment)	;not the user's own procedures
    (every (lambda (name)
	     (eq? (environment-lookup environment name)
		  (environment-lookup system-global-environment name)))
	   '(syntax-rules:match-datum syntax-rules:expand-template cdr
	     ill-formed-syntax)))
  (quietly
   (lambda ()
     (let ((transformer
	    (environment-lookup (procedure-environment (transformer-item-impl item))
				'transformer)))
       (and (compound-procedure? transformer)
	    (let ((form (unsyntax (procedure-lambda transformer))))
	      (and (memq (car form) '(lambda named-lambda))
		   (rules? (last form))
		   (system-names? (procedure-environment transformer)))))))))

;;; The scope of a syntactic environment that a macro's expansion refers
;;; to, or #f for one that only holds a keyword.
(define (senv->scope senv)
  (let ((entry (assq senv (analysis-senvs the-analysis))))
    (cond (entry (cdr entry))
	  ((memq ((senv-get-type* senv)) '(keyword partial)) #f)
	  (else
	   (let ((environment (senv->runtime senv)))
	     (cond ((assq environment (analysis-senvs the-analysis)) => cdr)
		   (else (top-scope environment))))))))

(define (note-senv! senv scope)
  (set-analysis-senvs! the-analysis
		       (cons (cons senv scope) (analysis-senvs the-analysis))))

;;; SCOPE as a syntactic environment, for a transformer to compare names in
;;; and to close what it returns in.
(define (scope->senv scope)
  (define (lookup identifier)
    (if (and (syntactic-closure? identifier) (not (scope-binding identifier scope)))
	#f				;then it looks for the name inside
	(let ((meaning (resolve identifier scope)))
	  (cond ((global? meaning) (var-item (global-name meaning)))
		((not (binding? meaning)) meaning)
		((not (memq (binding-macro meaning) '(#f #t))) (binding-macro meaning))
		((binding-item meaning))
		(else
		 (let ((item (var-item (generate-uninterned-symbol))))
		   (set-binding-item! meaning item)
		   item))))))
  (define (unsupported . arguments)
    arguments
    (error "Not in this syntactic environment"))
  (let ((senv
	 (make-senv (lambda () 'internal)
		    (lambda () (scope-environment (scope-top scope)))
		    lookup
		    unsupported
		    (lambda (identifier) identifier)
		    (lambda () '()))))
    (note-senv! senv scope)
    senv))

;;; What the macro ITEM makes of FORM, in a list, or #f.  If FORM is
;;; unfinished, and does not match as it is, it is tried with holes for
;;; what may follow: at the end of FORM, and of the lists open inside it.
(define (expand-macro item form scope)
  (let ((senv (scope->senv scope)))
    (define (try form)
      (and (step!)
	   (quietly
	    (lambda ()
	      (parameterize ((top-level-senv (scope->senv (scope-top scope))))
		(list
		 ((transformer-item-impl item) form senv (initial-hist form))))))))
    (or (try form)
	(let ((plain (plain-operators form scope)))
	  (and plain (try plain)))
	(and (unfinished? form)
	     (let loop ((ways '((0 . 1) (0 . 2) (1 . 0) (1 . 1) (0 . 3)
				(1 . 2) (2 . 0) (2 . 1) (1 . 3) (2 . 2))))
	       (and (pair? ways)
		    (or (try (add-holes form (caar ways) (cdar ways)))
			(loop (cdr ways)))))))))

;;; FORM with the names of the global procedures that its lists start with
;;; as plain symbols, for a macro that looks for (up x y), say, by the
;;; symbol up and so does not know the token; or #f if there are none.
(define (plain-operators form scope)
  (let ((changed? #f))
    (define (plain form)
      (if (pair? form)
	  (let ((operator (car form)))
	    (if (and (symbol? operator)
		     (symbol-token operator)
		     (let ((meaning (resolve operator scope)))
		       (and (global? meaning)
			    (global-value meaning)
			    (begin
			      (mark! operator rank:data meaning)
			      #t))))
		(begin
		  (set! changed? #t)
		  (cons (identifier-key operator) (map* plain (cdr form))))
		(cons (plain operator) (map* plain (cdr form)))))
	  form))
    (define (map* procedure object)
      (if (pair? object)
	  (cons (procedure (car object)) (map* procedure (cdr object)))
	  object))
    (let ((plain-form (cons (car form) (map* plain (cdr form)))))
      (and changed? plain-form))))

(define (unfinished? form)
  (hash-table-ref/default (analysis-unfinished the-analysis) form #f))

(define (add-holes form inner outer)
  (define (holes n)
    (make-initialized-list n (lambda (i) i (generate-uninterned-symbol))))
  (define (fill form)			;the lists open inside, along the end
    (cond ((and (null? (cdr form)) (pair? (car form)) (unfinished? (car form)))
	   (list (let ((filled (append (fill (car form)) (holes inner))))
		   (hash-table-set! (analysis-unfinished the-analysis) filled #t)
		   filled)))
	  ((pair? (cdr form)) (cons (car form) (fill (cdr form))))
	  (else form)))
  (append (if (> inner 0) (fill form) form) (holes outer)))

;;; The macro that a syntax-rules form in the text stands for, or #f.  It is
;;; made in an environment of its own, whose names are those of SCOPE.
(define (syntax-rules-macro form scope)
  (define (plain datum)			;with the names, not the tokens
    (cond ((pair? datum) (cons (plain (car datum)) (plain (cdr datum))))
	  ((symbol? datum) (identifier-key datum))
	  (else datum)))
  (and (pair? form)
       (identifier? (car form))
       (eq? (resolve (car form) scope) (special-form-item 'syntax-rules))
       (quietly
	(lambda ()
	  (let* ((environment (scope-environment (scope-top scope)))
		 (rules (plain (cdr form)))
		 (made
		  (or (find (lambda (made)
			      (and (eq? (car made) environment)
				   (equal? (cadr made) rules)))
			    made-macros)
		      (let ((inner
			     (extend-top-level-environment system-global-environment)))
			(eval `(define-syntax the-macro (syntax-rules ,@rules)) inner)
			(let ((made (list environment rules inner)))
			  (set! made-macros
				(cons made
				      (if (> (length made-macros) 20)
					  (list-head made-macros 20)
					  made-macros)))
			  made)))))
	    (note-senv! (caddr made) scope)
	    (environment-lookup-macro* (caddr made) 'the-macro))))))

(define made-macros '())		;the last few: (environment rules inner)

;;;; The walk

(define (step!)				;#f: enough
  (let ((left (analysis-steps the-analysis)))
    (set-analysis-steps! the-analysis (- left 1))
    (> left 0)))

(define walk-depth-limit 2000)

;;; Mark what is in FORM, in SCOPE; its value's type.
(define (walk form scope)
  (let ((depth (analysis-depth the-analysis)))
    (if (not (and (step!) (< depth walk-depth-limit)))
	(error "Too long to analyse"))
    (set-analysis-depth! the-analysis (+ depth 1))
    (let ((type
	   (cond ((identifier? form) (walk-reference form scope))
		 ((syntactic-closure? form)
		  (let ((inner (senv->scope (syntactic-closure-senv form))))
		    (walk (syntactic-closure-form form) (or inner scope))))
		 ((pair? form) (walk-list form scope))
		 (else #f))))
      (set-analysis-depth! the-analysis depth)
      type)))

(define (walk-reference identifier scope)
  (let ((meaning (resolve identifier scope)))
    (if (or (global? meaning) (binding? meaning))
	(begin
	  (mark! identifier rank:reference meaning)
	  meaning)
	#f)))

(define (walk-list form scope)
  (let* ((operator (car form))
	 (meaning (and (identifier? operator) (resolve operator scope))))
    (cond ((or (not meaning) (global? meaning))
	   (if (and meaning (extra-keyword? operator))
	       (begin
		 (mark! operator rank:keyword 'keyword)
		 (walk-guess (cdr form) scope))
	       (walk-application form scope)))
	  ((binding? meaning)
	   (if (binding-macro meaning)
	       (walk-macro (binding-macro meaning) form scope)
	       (walk-application form scope)))
	  (else (walk-macro meaning form scope)))))

(define (extra-keyword? identifier)
  (and (pair? extra-keywords)
       (symbol? identifier)
       (member (symbol->string identifier) extra-keywords)
       #t))

(define (walk-application form scope)
  (let* ((operator (walk (car form) scope))
	 (operands (map (lambda (form) (walk form scope))
			(elements (cdr form)))))
    (if (not (analysis-guess? the-analysis))
	(begin
	  (demand! operator 1)
	  (set-analysis-applications! the-analysis
	    (cons (cons operator operands) (analysis-applications the-analysis)))))
    (if (lifting? operator)
	(make-lifted-type operands)
	(make-result-type operator))))

(define (lifting? type)
  (and (global? type)
       (let ((value (global-value type)))
	 (and value
	      (hash-table-ref/default lifting-procedures (car value) #f)))))

(define (walk-macro item form scope)
  (if (not (memq (identifier-key (car form)) '(_ ...)))
      (mark! (car form) rank:keyword 'keyword))
  (cond ((eq? item #t) (walk-guess (cdr form) scope))
	((special-form-walker item) => (lambda (walker) (walker form scope)))
	((and (expandable? item) (expand-macro item form scope))
	 => (lambda (expansion) (walk (car expansion) scope)))
	(else (walk-guess (cdr form) scope))))

;;; FORMS, taken for expressions though they may be something else: so
;;; nothing in them tells that a name is a procedure.
(define (walk-guess forms scope)
  (let ((guess? (analysis-guess? the-analysis)))
    (set-analysis-guess?! the-analysis #t)
    (walk-forms forms (inner-scope scope))
    (set-analysis-guess?! the-analysis guess?)
    0))

(define (walk-forms forms scope)	;the last one's type
  (let loop ((forms forms) (type 0))
    (if (pair? forms)
	(loop (cdr forms) (walk (car forms) scope))
	type)))

(define (elements object)		;those of a list, proper or not
  (if (pair? object)
      (cons (car object) (elements (cdr object)))
      '()))

(define (element form k)		;or #f
  (cond ((not (pair? form)) #f)
	((= k 0) (car form))
	(else (element (cdr form) (- k 1)))))

(define (after form k)			;the elements from the Kth
  (if (and (> k 0) (pair? form)) (after (cdr form) (- k 1)) form))

;;; A body, whose definitions hold in all of it.
(define (walk-body forms scope)
  (let ((scope (inner-scope scope)))
    (for-each
     (lambda (form)
       (let ((name (defined-name form scope)))
	 (if name (bind! scope name (variable-binding)))))
     (elements forms))
    (walk-forms forms scope)))

(define (defined-name form scope)	;if it is a define, else #f
  (and (pair? form)
       (identifier? (car form))
       (pair? (cdr form))
       (eq? (special-form-walker (resolve (car form) scope)) walk-define)
       (let loop ((target (cadr form)))
	 (cond ((pair? target) (loop (car target)))
	       ((identifier? target) target)
	       (else #f)))))

;;; Bind the names of a parameter list; the bindings of those before the
;;; rest.
(define (bind-parameters! parameters scope)
  (define (bind-one! identifier)
    (let ((binding (bind! scope identifier (variable-binding))))
      (mark! identifier rank:binding binding)
      binding))
  (let loop ((parameters parameters) (rest? #f))
    (cond ((pair? parameters)
	   (cond ((identifier? (car parameters))
		  (let ((binding (bind-one! (car parameters))))
		    (if rest?
			'()
			(cons binding (loop (cdr parameters) #f)))))
		 ((pair? (car parameters)) ;a mistake, or not yet a parameter
		  (loop (car parameters) #t)
		  (loop (cdr parameters) rest?))
		 (else
		  (loop (cdr parameters) (or rest? (eq? (car parameters) #!rest))))))
	  ((identifier? parameters) (bind-one! parameters) '())
	  (else '()))))

(define (walk-procedure parameters body scope)
  (let* ((scope (inner-scope scope))
	 (bindings (bind-parameters! parameters scope)))
    (make-lambda-type bindings (walk-body body scope))))

(define (walk-data datum)
  (cond ((pair? datum) (walk-data (car datum)) (walk-data (cdr datum)))
	((symbol? datum) (mark! datum rank:data 'quoted))
	((syntactic-closure? datum) (walk-data (syntactic-closure-form datum))))
  #f)

;;;; Special forms

(define (walk-quote form scope) scope (walk-data (cdr form)))

(define (walk-quasiquote form scope)
  (let loop ((datum (element form 1)) (level 1))
    (if (pair? datum)
	(let ((key (and (identifier? (car datum)) (identifier->symbol (car datum)))))
	  (case (and (pair? (cdr datum))
		     (if (symbol? (car datum)) (identifier-key (car datum)) key))
	    ((unquote unquote-splicing)
	     (if (= level 1)
		 (walk-forms (cdr datum) scope)
		 (loop (cdr datum) (- level 1))))
	    ((quasiquote) (loop (cdr datum) (+ level 1)))
	    (else (loop (car datum) level)
		  (loop (cdr datum) level))))
	(walk-data datum)))
  #f)

(define (walk-lambda form scope)
  (walk-procedure (element form 1) (after form 2) scope))

(define (walk-named-lambda form scope)
  (let ((header (element form 1)))
    (if (pair? header)
	(let* ((inner (inner-scope scope))
	       (binding (variable-binding 1)))
	  ;; The name is not bound in the body, only shown.
	  (mark! (car header) rank:binding binding)
	  (walk-procedure (cdr header) (after form 2) inner))
	0)))

(define (walk-case-lambda form scope)
  (make-union-type
   (cons 1 (map (lambda (clause)
		  (if (pair? clause)
		      (walk-procedure (car clause) (cdr clause) scope)
		      1))
		(elements (cdr form))))))

(define (walk-define form scope)
  (let loop ((target (element form 1))
	     (value (lambda (scope) (walk-forms (after form 2) scope)))
	     (procedure? #f))
    (cond ((pair? target)		;(name . parameters), or curried
	   (loop (car target)
		 (if procedure?
		     (lambda (scope)
		       (let* ((scope (inner-scope scope))
			      (bindings (bind-parameters! (cdr target) scope)))
			 (make-lambda-type bindings (value scope))))
		     (lambda (scope)
		       (walk-procedure (cdr target) (after form 2) scope)))
		 #t))
	  ((identifier? target)
	   (define-name! target value
			 (or procedure? (lambda-form? (element form 2) scope))
			 scope)))
    #f))

(define (lambda-form? form scope)
  (and (pair? form)
       (identifier? (car form))
       (memq (special-form-walker (resolve (car form) scope))
	     (list walk-lambda walk-named-lambda walk-case-lambda))
       #t))

;;; Define NAME as what (VALUE scope) walks.  At the top level a definition
;;; holds from there on; its value, unless a procedure, still sees the
;;; name's old meaning; and if the text does not tell what the value is, the
;;; name is taken to stay what it was.
(define (define-name! name value procedure? scope)
  (define (mark-definition! binding)
    (mark! name rank:binding (cons 'definition binding)))
  (if (top-scope? scope)
      (let ((old (resolve name scope)))
	(define (bind-new!)
	  (bind! scope name (variable-binding)))
	(define (give! binding type)
	  (set-binding-values!
	   binding
	   (list (make-else-type type
				 (if (or (binding? old) (global? old)) old 0)))))
	(if procedure?
	    (let ((binding (bind-new!)))
	      (mark-definition! binding)
	      (give! binding (make-lambda-type '() 0)) ;until it is known
	      (give! binding (value scope)))
	    (let* ((type (value scope))
		   (binding (bind-new!)))
	      (mark-definition! binding)
	      (give! binding type))))
      (let ((binding
	     (let ((entry (assq (identifier-key name) (scope-bindings scope))))
	       (if (and entry (not (binding-macro (cdr entry))))
		   (cdr entry)
		   (bind! scope name (variable-binding))))))
	(mark-definition! binding)
	(add-value! binding (value scope)))))

(define (add-value! binding type)
  (set-binding-values! binding (cons type (binding-values binding))))

(define (walk-set! form scope)
  (let ((target (element form 1)))
    (if (and (identifier? target) (pair? (after form 2)))
	(let ((meaning (resolve target scope)))
	  (if (and (top-scope? scope) (not (analysis-guess? the-analysis)))
	      (define-name! target
			    (lambda (scope) (walk-forms (after form 2) scope))
			    (lambda-form? (element form 2) scope)
			    scope)
	      (begin
		(walk target scope)
		(let ((type (walk-forms (after form 2) scope)))
		  (if (and (binding? meaning) (not (binding-macro meaning)))
		      (add-value! meaning type))))))
	(walk-forms (cdr form) scope))
    0))

;;; A let's binding: (NAME VALUE), (NAME) or NAME.
(define (binding-name form)
  (let ((name (if (pair? form) (car form) form)))
    (and (identifier? name) name)))

(define (binding-value form)
  (if (pair? form) (after form 1) '()))

(define (bind-let-name! name scope . types)
  (let ((binding (bind! scope name (apply variable-binding types))))
    (mark! name rank:binding binding)
    binding))

(define (walk-let form scope)
  (let ((name (element form 1)))
    (if (identifier? name)
	(let* ((bindings (elements (element form 2)))
	       (types (map (lambda (b) (walk-forms (binding-value b) scope)) bindings))
	       (outer (inner-scope scope))
	       (loop-binding (bind-let-name! name outer))
	       (inner (inner-scope outer))
	       (parameters
		(append-map (lambda (b type)
			      (let ((name (binding-name b)))
				(if name (list (bind-let-name! name inner type)) '())))
			    bindings
			    types)))
	  (add-value! loop-binding (make-lambda-type parameters 0))
	  (walk-body (after form 3) inner))
	(let* ((bindings (elements name))
	       (types (map (lambda (b) (walk-forms (binding-value b) scope)) bindings))
	       (inner (inner-scope scope)))
	  (for-each (lambda (b type)
		      (let ((name (binding-name b)))
			(if name (bind-let-name! name inner type))))
		    bindings
		    types)
	  (walk-body (after form 2) inner)))))

(define (walk-let* form scope)
  (let loop ((bindings (elements (element form 1))) (scope scope))
    (if (pair? bindings)
	(let ((type (walk-forms (binding-value (car bindings)) scope))
	      (name (binding-name (car bindings)))
	      (inner (inner-scope scope)))
	  (if name (bind-let-name! name inner type))
	  (loop (cdr bindings) inner))
	(walk-body (after form 2) scope))))

(define (walk-letrec form scope)
  (let* ((inner (inner-scope scope))
	 (forms (elements (element form 1)))
	 (bindings
	  (map (lambda (b)
		 (let ((name (binding-name b)))
		   (and name (bind-let-name! name inner))))
	       forms)))
    (for-each (lambda (b binding)
		(let ((type (walk-forms (binding-value b) inner)))
		  (if binding (add-value! binding type))))
	      forms
	      bindings)
    (walk-body (after form 2) inner)))

(define (walk-do form scope)
  (let* ((forms (elements (element form 1)))
	 (types
	  (map (lambda (b)
		 (if (pair? (binding-value b))
		     (walk (car (binding-value b)) scope)
		     0))
	       forms))
	 (inner (inner-scope scope))
	 (bindings
	  (map (lambda (b type)
		 (let ((name (binding-name b)))
		   (and name (bind-let-name! name inner type))))
	       forms
	       types)))
    (for-each (lambda (b binding)
		(let ((step (after (binding-value b) 1)))
		  (if (pair? step)
		      (let ((type (walk-forms step inner)))
			(if binding (add-value! binding type))))))
	      forms
	      bindings)
    (let ((type (walk-forms (elements (element form 2)) inner)))
      (walk-forms (after form 3) inner)
      type)))

(define (walk-let-values form scope)
  (let ((inner (inner-scope scope)))
    (for-each (lambda (b)
		(if (pair? b)
		    (begin
		      (walk-forms (cdr b) scope)
		      (bind-parameters! (car b) inner))))
	      (elements (element form 1)))
    (walk-body (after form 2) inner)))

(define (walk-let*-values form scope)
  (let loop ((bindings (elements (element form 1))) (scope scope))
    (if (pair? bindings)
	(let ((inner (inner-scope scope)))
	  (if (pair? (car bindings))
	      (begin
		(walk-forms (cdar bindings) scope)
		(bind-parameters! (caar bindings) inner)))
	  (loop (cdr bindings) inner))
	(walk-body (after form 2) scope))))

(define (walk-receive form scope)
  (walk-forms (elements (list-head* (after form 2) 1)) scope)
  (let ((inner (inner-scope scope)))
    (bind-parameters! (element form 1) inner)
    (walk-body (after form 3) inner)))

(define (list-head* list n)
  (if (and (> n 0) (pair? list))
      (cons (car list) (list-head* (cdr list) (- n 1)))
      '()))

(define (walk-define-values form scope)
  (walk-forms (after form 2) scope)
  (bind-parameters! (element form 1) scope)
  #f)

;;; fluid-let and parameterize: ((PLACE VALUE) ...), which bind no names.
(define (walk-fluid-let form scope)
  (for-each (lambda (b) (walk-forms (elements b) scope))
	    (elements (element form 1)))
  (walk-body (after form 2) scope))

(define (walk-if form scope)
  (walk-forms (list-head* (after form 1) 1) scope)
  (make-union-type
   (map (lambda (form) (walk form scope)) (elements (after form 2)))))

(define (walk-sequence form scope) (walk-forms (cdr form) scope))

(define (walk-or form scope)
  (make-union-type (map (lambda (form) (walk form scope)) (elements (cdr form)))))

(define (walk-operands form scope)	;of a form whose value is not theirs
  (walk-forms (cdr form) scope)
  0)

(define (named? form name)		;`else' or `=>'
  (and (identifier? form)
       (eq? (if (symbol? form) (identifier-key form) (identifier->symbol form))
	    name)))

;;; The expressions of a cond's or case's clause, after the test.
(define (walk-clause-body forms scope)
  (if (and (pair? forms) (named? (car forms) '=>))
      (begin
	(mark! (car forms) rank:keyword 'keyword)
	(let ((type (walk-forms (cdr forms) scope)))
	  (demand! type 1)
	  (make-result-type type)))
      (walk-forms forms scope)))

(define (walk-cond-clauses clauses scope)
  (make-union-type
   (map (lambda (clause)
	  (cond ((not (pair? clause)) (walk clause scope))
		((named? (car clause) 'else)
		 (mark! (car clause) rank:keyword 'keyword)
		 (walk-clause-body (cdr clause) scope))
		(else
		 (let ((type (walk (car clause) scope)))
		   (if (pair? (cdr clause))
		       (walk-clause-body (cdr clause) scope)
		       type)))))
	(elements clauses))))

(define (walk-cond form scope) (walk-cond-clauses (cdr form) scope))

(define (walk-case form scope)
  (walk-forms (list-head* (after form 1) 1) scope)
  (make-union-type
   (map (lambda (clause)
	  (if (pair? clause)
	      (begin
		(if (named? (car clause) 'else)
		    (mark! (car clause) rank:keyword 'keyword)
		    (walk-data (car clause)))
		(walk-clause-body (cdr clause) scope))
	      0))
	(elements (after form 2)))))

(define (walk-guard form scope)
  (let ((clauses (element form 1))
	(inner (inner-scope scope)))
    (if (and (pair? clauses) (identifier? (car clauses)))
	(begin
	  (bind-let-name! (car clauses) inner)
	  (walk-cond-clauses (cdr clauses) inner)))
    (walk-body (after form 2) scope)))

(define (walk-define-record-type form scope)
  (define (define-procedure! name)
    (if (identifier? name)
	(mark! name rank:binding
	       (cons 'definition (bind! scope name (variable-binding 1))))))
  (let ((type (element form 1))
	(constructor (element form 2)))
    (let ((name (if (pair? type) (car type) type)))
      (if (identifier? name)
	  (mark! name rank:binding
		 (cons 'definition (bind! scope name (variable-binding #f))))))
    (define-procedure! (if (pair? constructor) (car constructor) constructor))
    (define-procedure! (element form 3))
    (for-each (lambda (field)
		(if (pair? field) (for-each define-procedure! (elements (cdr field)))))
	      (elements (after form 4)))
    #f))

;;; Its procedures, by their usual names: with options they may have others.
(define (walk-define-structure form scope)
  (let ((structure (element form 1)))
    (if (identifier? structure)
	(let ((name (symbol->string (identifier-key structure))))
	  (define (define-procedure! . strings)
	    (bind! scope
		   (string->symbol (apply string-append strings))
		   (variable-binding 1)))
	  (define-procedure! "make-" name)
	  (define-procedure! name "?")
	  (for-each
	   (lambda (field)
	     (let ((field (if (pair? field) (car field) field)))
	       (if (symbol? field)
		   (let ((field (symbol->string (identifier-key field))))
		     (define-procedure! name "-" field)
		     (define-procedure! "set-" name "-" field "!")))))
	   (elements (after form 2)))))
    #f))

(define (bind-macro! name rules scope definition-scope)
  (bind! scope name (macro-binding (syntax-rules-macro rules definition-scope)))
  (mark! name rank:binding 'keyword))

(define (walk-define-syntax form scope)
  (let ((name (element form 1)))
    (if (identifier? name)
	(bind-macro! name (element form 2) scope scope))
    (walk-forms (after form 2) scope)
    #f))

(define (walk-let-syntax form scope)
  (let ((inner (inner-scope scope)))
    (for-each (lambda (b)
		(let ((name (binding-name b)))
		  (if name
		      (begin
			(bind-macro! name (element b 1) inner scope)
			(walk-forms (cdr b) scope)))))
	      (elements (element form 1)))
    (walk-body (after form 2) inner)))

(define (walk-letrec-syntax form scope)
  (let ((inner (inner-scope scope)))
    (for-each (lambda (b)
		(let ((name (binding-name b)))
		  (if name (bind-macro! name (element b 1) inner inner))))
	      (elements (element form 1)))
    (for-each (lambda (b) (walk-forms (binding-value b) inner))
	      (elements (element form 1)))
    (walk-body (after form 2) inner)))

;;; The names of a pattern are syntax, not variables; a template is shown as
;;; the code it mostly is.
(define (walk-syntax-rules form scope)
  (let ((clauses (after form (if (identifier? (element form 1)) 3 2))))
    (for-each
     (lambda (clause)
       (if (pair? clause)
	   (let ((inner (inner-scope scope)))
	     (let loop ((pattern (after (car clause) 1)))
	       (cond ((pair? pattern) (loop (car pattern)) (loop (cdr pattern)))
		     ((and (identifier? pattern)
			   (not (memq (identifier-key pattern) '(... _))))
		      (bind! inner pattern (opaque-binding)))))
	     (walk-guess (cdr clause) inner))))
     (elements clauses))
    0))

(define (walk-nothing form scope) form scope 0)

(define (walk-access form scope)
  (walk-forms (after form 2) scope)
  0)

(define (walk-local-declare form scope) (walk-forms (after form 2) scope))

;;; The walkers, by the special forms' own items, so that another meaning
;;; of the name (scmutils has a define-values) is not taken for them.
(define special-form-walkers
  (append-map
   (lambda (entry)
     (append-map
      (lambda (name)
	(let ((item (environment-lookup-macro* system-global-environment name)))
	  (if item (list (cons item (car entry))) '())))
      (cdr entry)))
   (list (list walk-quote 'quote)
	 (list walk-quasiquote 'quasiquote)
	 (list walk-lambda 'lambda)
	 (list walk-named-lambda 'named-lambda)
	 (list walk-case-lambda 'case-lambda)
	 (list walk-define 'define 'define-integrable)
	 (list walk-set! 'set!)
	 (list walk-let 'let)
	 (list walk-let* 'let*)
	 (list walk-letrec 'letrec 'letrec*)
	 (list walk-do 'do)
	 (list walk-let-values 'let-values)
	 (list walk-let*-values 'let*-values)
	 (list walk-receive 'receive)
	 (list walk-define-values 'define-values)
	 (list walk-fluid-let 'fluid-let 'parameterize)
	 (list walk-if 'if)
	 (list walk-sequence 'begin 'and 'when 'unless)
	 (list walk-or 'or)
	 (list walk-operands 'delay 'delay-force 'cons-stream 'assert 'begin0)
	 (list walk-cond 'cond)
	 (list walk-case 'case)
	 (list walk-guard 'guard)
	 (list walk-define-record-type 'define-record-type)
	 (list walk-define-structure 'define-structure)
	 (list walk-define-syntax 'define-syntax)
	 (list walk-let-syntax 'let-syntax 'let*-syntax)
	 (list walk-letrec-syntax 'letrec-syntax)
	 (list walk-syntax-rules 'syntax-rules)
	 (list walk-access 'access)
	 (list walk-local-declare 'local-declare)
	 (list walk-nothing 'declare 'the-environment 'include 'include-ci))))

(define (special-form-walker item)	;or #f
  (let ((entry (assq item special-form-walkers)))
    (and entry (cdr entry))))

(define (special-form-item name)
  (environment-lookup-macro* system-global-environment name))

;;;; The styles

(define (syntax-styles text environment definition?)
  (let ((styles (make-vector (string-length text) #f))
	(analysis (new-analysis)))
    (define (paint! start end style)
      (do ((i start (+ i 1))) ((>= i end)) (vector-set! styles i style)))
    (define (style meaning)
      (cond ((symbol? meaning) meaning)
	    (else
	     (let* ((defined? (and (pair? meaning) definition?))
		    (depth
		     (type-depth (if (pair? meaning) (cdr meaning) meaning))))
	       (if (and depth (> depth 0))
		   (if defined? 'defined-procedure 'procedure)
		   (and defined? 'definition))))))
    (with-analysis analysis
      (lambda ()
	(let ((forms (read-text text paint!)))
	  (quietly (lambda () (walk-forms forms (top-scope environment))))
	  (quietly settle-demands!)
	  (hash-table-walk (analysis-tokens analysis)
	    (lambda (symbol token)
	      symbol
	      (if (> (token-rank token) 0)
		  (let ((name (quietly (lambda () (style (token-meaning token))))))
		    (if name
			(paint! (token-start* token) (token-end* token) name)))))))))
    styles))

(learn-standard! standard-stages system-global-environment)
(trust-macros! system-global-environment)
